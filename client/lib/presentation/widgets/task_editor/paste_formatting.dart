import 'package:dart_quill_delta/dart_quill_delta.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_quill/flutter_quill.dart';

/// Cleaning up the formatting that rides along with pasted rich text.
///
/// Text copied out of a browser or an office suite arrives as HTML, which
/// flutter_quill converts to a [Delta] carrying the source page's colours,
/// fonts and sizes. Those rarely suit the note it lands in — and a colour
/// chosen for a white page can come out unreadable against the dark theme —
/// so `Preferences → Behavior → Editor → Paste` decides how much of it
/// survives. See `PasteFormatting`.

/// Attributes that describe *appearance* rather than structure or emphasis.
///
/// Stripping these leaves bold, italic, underline, links, lists, headers and
/// code blocks intact: the pasted text keeps what it means and loses only how
/// the source happened to paint it.
const Set<String> kAppearanceAttributeKeys = {
  'color',
  'background',
  'font',
  'size',
};

/// [delta] with every [kAppearanceAttributeKeys] attribute removed.
///
/// Returns the delta unchanged when it carries none of them, so the common
/// case of pasting from a plain source costs nothing.
Delta stripAppearanceAttributes(Delta delta) {
  if (!delta.toList().any(_hasAppearanceAttribute)) return delta;

  final result = Delta();
  for (final op in delta.toList()) {
    final attributes = _withoutAppearance(op.attributes);
    if (op.isInsert) {
      result.insert(op.data, attributes);
    } else if (op.isRetain) {
      result.retain(op.length!, attributes);
    } else {
      result.delete(op.length!);
    }
  }
  return result;
}

bool _hasAppearanceAttribute(Operation op) {
  final attributes = op.attributes;
  if (attributes == null) return false;
  return attributes.keys.any(kAppearanceAttributeKeys.contains);
}

Map<String, dynamic>? _withoutAppearance(Map<String, dynamic>? attributes) {
  if (attributes == null || attributes.isEmpty) return null;
  final kept = <String, dynamic>{
    for (final entry in attributes.entries)
      if (!kAppearanceAttributeKeys.contains(entry.key)) entry.key: entry.value,
  };
  return kept.isEmpty ? null : kept;
}

/// The text carried by [delta], with every attribute and embed dropped.
///
/// Used when a source offers rich text but no plain text at all, so the plain
/// text has to be recovered from the converted delta.
String deltaToPlainText(Delta delta) {
  final buffer = StringBuffer();
  for (final op in delta.toList()) {
    final data = op.data;
    if (op.isInsert && data is String) buffer.write(data);
  }
  return buffer.toString();
}

/// Insert [text] at the caret as unstyled text, replacing any selection.
///
/// The text still takes on the styling of the character it is inserted after —
/// quill's `PreserveInlineStylesRule` — which is what "paste as plain text"
/// means everywhere else: the clipboard's formatting is dropped, the
/// destination's is kept.
void insertPlainText(QuillController controller, String text) {
  final selection = controller.selection;
  final start = selection.start;
  controller.replaceText(
    start,
    selection.end - start,
    text,
    TextSelection.collapsed(offset: start + text.length),
  );
}

/// The change that sets the text of [content] between [start] and [end] in
/// [family], as retains to compose onto it.
///
/// Code keeps its own font: inline code and code-block lines are drawn in the
/// editor's fixed-width one, and a proportional family would undo that.
/// Embeds and line ends carry no font. Empty when there is nothing to set.
Delta fontChange(Delta content, String family, {int start = 0, int? end}) {
  final change = Delta();
  // The runs of the line being read, held back until its newline says whether
  // it is a code block.
  final line = <({int length, bool apply})>[];

  void flush({required bool isCode}) {
    for (final run in line) {
      change.retain(
          run.length, run.apply && !isCode ? {Attribute.font.key: family} : null);
    }
    line.clear();
  }

  var offset = 0;
  for (final op in content.toList()) {
    final data = op.data;
    if (data is! String) {
      line.add((length: 1, apply: false));
      offset++;
      continue;
    }
    final inlineCode =
        op.attributes?.containsKey(Attribute.inlineCode.key) ?? false;

    void addRun(int from, int to) {
      // Cut at the range's edges, so a run reaching past one is split.
      final a = start.clamp(from, to);
      final b = (end ?? to).clamp(a, to);
      if (a > from) line.add((length: a - from, apply: false));
      if (b > a) line.add((length: b - a, apply: !inlineCode));
      if (to > b) line.add((length: to - b, apply: false));
    }

    var from = 0;
    while (from < data.length) {
      final newline = data.indexOf('\n', from);
      final to = newline < 0 ? data.length : newline;
      if (to > from) addRun(offset + from, offset + to);
      if (newline < 0) break;
      line.add((length: 1, apply: false));
      flush(
        isCode: op.attributes?.containsKey(Attribute.codeBlock.key) ?? false,
      );
      from = newline + 1;
    }
    offset += data.length;
    if (end != null && offset >= end && line.isEmpty) break;
  }
  flush(isCode: false);
  return change..trim();
}

/// Set the [length] characters just inserted at [start] in [family].
///
/// Recorded as part of the insertion, so one undo takes back both.
void setPastedFont(
  QuillController controller,
  int start,
  int length,
  String family,
) {
  if (length <= 0) return;
  final document = controller.document;
  final change = fontChange(document.toDelta(), family,
      start: start, end: start + length);
  if (change.isEmpty) return;
  // quill merges a change into the previous undo step only within a few
  // hundred milliseconds of when that step *began*, which may have been
  // typing just before the paste.
  document.history.lastRecorded = DateTime.now().millisecondsSinceEpoch;
  controller.compose(change, controller.selection, ChangeSource.local);
}
