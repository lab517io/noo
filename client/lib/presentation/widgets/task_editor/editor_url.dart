import 'package:flutter/widgets.dart' show TextSelection;
import 'package:flutter_quill/flutter_quill.dart';

import '../../../core/utils/task_link.dart';

/// A URL written out in the text: anything with a `scheme://`, a `mailto:` or
/// `tel:` address, or a bare `www.` host. It runs to the next whitespace,
/// quote or angle bracket, embed, or full-width CJK punctuation — Chinese and
/// Japanese put no space between a URL and the sentence going on after it.
final _urlPattern = RegExp(
  r'(?<![A-Za-z0-9+.\-])'
  r'(?:[A-Za-z][A-Za-z0-9+.\-]*://|(?:mailto|tel):|www\.)'
  r'[^\s<>"\uFFFC\u3001\u3002\u300C-\u300F\uFF08\uFF09\uFF0C]+',
  caseSensitive: false,
);

/// The schemes a link can be opened with as it is; anything else is a host
/// name somebody linked without its `https://`.
final _schemePattern = RegExp(
  r'^(?:[a-z][a-z0-9+.\-]*://|'
  r'(?:mailto|tel|sms|callto|skype|sip|whatsapp|geo|urn|magnet):)',
  caseSensitive: false,
);

/// The URL [selection] is in, or null: the target of a link, whatever its
/// text says, or else a URL written out in the text. A caret counts at either
/// end of the URL too, since a click on its last character lands behind it; a
/// selection has to lie within the URL.
///
/// A link to another note is not a URL: its address means nothing outside
/// this database.
String? urlAtSelection(Document document, TextSelection selection) {
  if (!selection.isValid || selection.end >= document.length) return null;
  final line = document.queryChild(selection.start).node;
  if (line is! Line) return null;

  final start = selection.start - line.documentOffset;
  final end = selection.end - line.documentOffset;

  // Neighbouring runs with the same target are one link: a bold word in the
  // middle of it splits the text, not the link.
  String? link;
  var from = 0;
  var to = 0;
  for (final node in line.children) {
    final value = node.style.attributes[Attribute.link.key]?.value;
    final target = value is String && value.trim().isNotEmpty
        ? value.trim()
        : null;
    if (target != link) {
      link = target;
      from = to;
    }
    to += node.length;
    if (link != null && start >= from && start <= to && end <= to) {
      return taskLinkWorldIdOf(link) == null ? link : null;
    }
  }

  for (final match in _urlPattern.allMatches(line.toPlainText())) {
    final url = _withoutTrailingPunctuation(match[0]!);
    if (start >= match.start && end <= match.start + url.length) return url;
  }
  return null;
}

/// [url] in a form that can be opened: `www.example.com` gets `https://`.
String launchableUrl(String url) =>
    _schemePattern.hasMatch(url) ? url : 'https://$url';

/// Drops what belongs to the sentence around the URL: a closing full stop or
/// comma, and a bracket the URL did not open — `(see https://a.b/c)` against
/// `https://en.wikipedia.org/wiki/Dart_(language)`.
String _withoutTrailingPunctuation(String url) {
  const brackets = {')': '(', ']': '[', '}': '{'};
  var end = url.length;
  while (end > 0) {
    final last = url[end - 1];
    final open = brackets[last];
    if (open != null) {
      final text = url.substring(0, end);
      if (last.allMatches(text).length <= open.allMatches(text).length) break;
    } else if (!".,;:!?'".contains(last)) {
      break;
    }
    end--;
  }
  return url.substring(0, end);
}
