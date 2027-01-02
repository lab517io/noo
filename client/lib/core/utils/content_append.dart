import 'dart:convert';

import 'package:dart_quill_delta/dart_quill_delta.dart';
import 'package:flutter_quill_delta_from_html/flutter_quill_delta_from_html.dart';

/// Adding to a note's stored content without the editor — what text and
/// images shared into the app from another one become (see
/// `presentation/widgets/share/`).
///
/// The note keeps every bit of its formatting: the existing document is
/// parsed and extended, never round-tripped through plain text the way the
/// MCP server's plain-text writes are.

/// [content] with [text] and then one image per entry of [imageSources]
/// appended as new paragraphs, as Delta JSON.
///
/// An empty note becomes just the new material; a non-empty one gets a blank
/// line first, so successive shares into one note — a bookmarked inbox, say —
/// stay apart. A [text] that is nothing but a web address is stored as a
/// link. [imageSources] are `noo-attachment://` references (see
/// `attachment_uri.dart`).
///
/// [fontFamily] sets the added text in that family, leaving the note's own
/// text as it is — the "Pasted font" preference, which covers everything that
/// comes from another app.
///
/// Legacy HTML content is converted to a delta first, as the editor would
/// convert it on opening the note.
String appendToContent(
  String? content, {
  String? text,
  List<String> imageSources = const [],
  String? fontFamily,
}) {
  final existing = _parse(content);
  final out = Delta();
  if (!_isBlank(existing)) {
    for (final op in existing.toList()) {
      out.push(op);
    }
    if (!_endsWithNewline(out)) out.insert('\n');
    out.insert('\n');
  }

  final body = text?.replaceAll('\r\n', '\n').replaceAll('\r', '\n').trim();
  if (body != null && body.isNotEmpty) {
    final attributes = <String, dynamic>{
      if (_isLink(body)) 'link': body,
      'font': ?fontFamily,
    };
    // Line by line: a line end carries no inline formatting.
    for (final line in body.split('\n')) {
      if (line.isNotEmpty) {
        out.insert(line, attributes.isEmpty ? null : attributes);
      }
      out.insert('\n');
    }
  }

  for (final source in imageSources) {
    out.insert({'image': source});
    out.insert('\n');
  }

  // Document.fromJson throws on a delta that does not end in a newline.
  if (out.isEmpty) out.insert('\n');
  return jsonEncode(out.toJson());
}

/// The title a note created from shared material gets: [subject] when the
/// sending app gave one, else the first line of [text], else [fallback] —
/// the first file's name. Kept to one line of reasonable length.
String titleForShare({String? subject, String? text, String? fallback}) {
  for (final candidate in [subject, text, fallback]) {
    final line = candidate
        ?.split(RegExp(r'[\r\n]'))
        .map((l) => l.trim())
        .firstWhere((l) => l.isNotEmpty, orElse: () => '');
    if (line == null || line.isEmpty) continue;
    const max = 80;
    return line.length <= max ? line : '${line.substring(0, max - 1)}…';
  }
  return '';
}

Delta _parse(String? content) {
  if (content == null || content.trim().isEmpty) return Delta();
  final trimmed = content.trim();
  if (trimmed.startsWith('[') && trimmed.endsWith(']')) {
    try {
      return Delta.fromJson(jsonDecode(trimmed) as List<dynamic>);
    } catch (_) {
      // Not a delta after all; try it as HTML.
    }
  }
  try {
    return HtmlToDelta().convert(content);
  } catch (_) {
    // Unreadable either way: keep the text rather than lose it.
    return Delta()..insert('$trimmed\n');
  }
}

bool _isBlank(Delta doc) {
  for (final op in doc.toList()) {
    if (!op.isInsert) continue;
    final data = op.data;
    if (data is! String) return false; // an embed is content
    if (data.trim().isNotEmpty) return false;
  }
  return true;
}

bool _endsWithNewline(Delta doc) {
  if (doc.isEmpty) return true;
  final data = doc.last.data;
  return data is String && data.endsWith('\n');
}

final _linkPattern = RegExp(r'^https?://\S+$', caseSensitive: false);

bool _isLink(String text) => _linkPattern.hasMatch(text);
