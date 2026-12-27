import 'package:flutter/widgets.dart'
    show Rect, TextSelection, TextStyle, VoidCallback;
import 'package:flutter_quill/flutter_quill.dart';

import '../../../core/constants/fonts.dart';
import '../../../core/constants/table_separator.dart';
import '../../../core/utils/text_width.dart';

/// The two editor commands the context menu adds to quill's own Cut/Copy/Paste.
///
/// Both work on whole lines of the selection and are no-ops on a document that
/// has nothing selected.

/// Strips every attribute from the selection — the toolbar's clear-format
/// button, reachable without opening the toolbar.
///
/// Collecting the styles first and clearing them one by one is quill's own
/// implementation (`QuillToolbarClearFormatButton`): `getAllSelectionStyles`
/// reports every attribute present anywhere in the selection, so a selection
/// spanning bold *and* italic text loses both.
void clearFormatting(QuillController controller) {
  final attributes = <Attribute>{
    for (final style in controller.getAllSelectionStyles())
      ...style.attributes.values,
  };
  for (final attribute in attributes) {
    controller.formatSelection(
      // A table's column gap is a key quill does not know, which it loads
      // with a scope its format rule passes over: cleared under the scope it
      // was set with, or it would be the one thing left behind.
      attribute.key == kTableGapKey
          ? tableGapAttribute(null)
          : Attribute.clone(attribute, null),
    );
  }
}

/// The attribute that widens the one space between two columns of a fitted
/// table (see [fitSelectionAsTable]): how much wider than a space it is
/// drawn, in ems of the editor's font size.
///
/// A key quill does not know. It keeps such a key through load, save and
/// sync, hands it to `QuillEditorConfig.customStyleBuilder` — [tableGapStyle]
/// — and, not being one of its inline keys, never copies it onto text typed
/// next to the space, so the gap cannot spread into a cell.
const kTableGapKey = 'noo-gap';

/// [kTableGapKey] set to [em], or cleared with null.
///
/// Inline scope, whatever quill gives the key on load: its format rule
/// applies nothing else.
Attribute<double?> tableGapAttribute(double? em) =>
    Attribute(kTableGapKey, AttributeScope.inline, em);

/// What [attribute] adds to the style of its text: the extra advance of a
/// column gap, [unit] pixels to the em, and nothing for any other attribute.
TextStyle tableGapStyle(Attribute attribute, double unit) {
  if (attribute.key != kTableGapKey) return const TextStyle();
  final em = attribute.value;
  if (em is! num || em <= 0 || !em.isFinite) return const TextStyle();
  return TextStyle(letterSpacing: em * unit);
}

/// What [fitSelectionAsTable] needs from the editor the text is laid out in.
class TableGapMetrics {
  const TableGapMetrics({
    required this.unit,
    required this.caretRect,
    required this.afterLayout,
  });

  /// The pixels one em of gap is drawn at — the editor's font size, scaled as
  /// the text is. Read when the gaps are measured.
  final double Function() unit;

  /// The caret's rectangle at a document offset, in coordinates shared by the
  /// whole document; null when it cannot be measured.
  final Rect? Function(int offset) caretRect;

  /// Runs a callback once the document as it now stands has been laid out.
  final void Function(VoidCallback callback) afterLayout;
}

/// Lines up the columns of the selected lines in whatever font they are in,
/// fixed-width or not: [formatSelectionAsTable]'s rows and separators, but
/// the text keeps one space between columns and that space is *drawn* wider
/// ([kTableGapKey]) by exactly what its row is short of the column's edge.
///
/// So the text stays `Name: Dmytro` — to search, the export, an agent — and
/// the padding is presentation. The widths are not computed but measured, in
/// the editor's own layout: the rows are first written in their plain form,
/// and once that has been laid out ([TableGapMetrics.afterLayout]) the place
/// each column starts at is read off every row, bold cells, heading sizes and
/// list indents included. A row that wraps takes no part.
///
/// A gap is right for the font it was measured in. It is stored in ems, so a
/// change of the font *size* keeps the table; a change of family needs the
/// command run again, which is why runs with no font of their own are set in
/// [font] when one is given — the table then keeps the face it was fitted in
/// on a device whose editor font is another.
void fitSelectionAsTable(
  QuillController controller, {
  required TableGapMetrics metrics,
  String? font,
  TableSeparator separator = TableSeparator.colon,
}) {
  final selection = controller.selection;
  if (!selection.isValid) return;

  final document = controller.document;
  final lines = _selectedLines(document, selection);
  if (lines.isEmpty) return;

  final texts = _plainTexts(document, lines);
  final rows = layoutTableRows(texts, separator: separator);
  final starts = [for (final line in lines) line.documentOffset];

  final fitted = <_FittedRow>[];
  var shift = 0;
  for (var i = 0; i < lines.length; i++) {
    final row = rows[i];
    if (row == null) continue;
    fitted.add(_FittedRow(starts[i] + shift, row));
    shift += row.text.length - texts[i]!.length;
  }

  final fontAttribute =
      font == null ? null : Attribute.fromKeyValue(Attribute.font.key, font);
  // Back to front, as in formatSelectionAsTable.
  for (var i = lines.length - 1; i >= 0; i--) {
    final row = rows[i];
    if (row == null) continue;

    final at = starts[i];
    if (row.text != texts[i]) {
      controller.replaceText(at, texts[i]!.length, row.text, null);
    }
    if (row.text.isEmpty) continue;

    final line = document.queryChild(at).node;
    if (line is! Line) continue;
    // Ranges first: formatting replaces the nodes being walked.
    final stale = <(int, int)>[];
    final unset = <(int, int)>[];
    for (final node in line.children) {
      if (node is! QuillText) continue;
      final range = (node.documentOffset, node.length);
      final attributes = node.style.attributes;
      // The gaps of an earlier run were measured for the rows as they were.
      if (attributes.containsKey(kTableGapKey)) stale.add(range);
      if (!attributes.containsKey(Attribute.font.key)) unset.add(range);
    }
    for (final (offset, length) in stale) {
      controller.formatText(offset, length, tableGapAttribute(null));
    }
    if (fontAttribute != null) {
      for (final (offset, length) in unset) {
        controller.formatText(offset, length, fontAttribute);
      }
    }
  }

  _selectLines(controller, lines, texts, [for (final row in rows) row?.text]);

  if (fitted.isEmpty) return;
  metrics.afterLayout(() => _fitGaps(controller, fitted, metrics));
}

/// A row [fitSelectionAsTable] wrote, and where.
class _FittedRow {
  const _FittedRow(this.start, this.row);

  final int start;
  final TableRowText row;
}

/// The second half of [fitSelectionAsTable]: measures where each column of
/// [rows] starts and widens every gap to the widest row's.
///
/// Twice. Giving a space an attribute of its own makes it a span of its own,
/// and text is shaped per span — the kerning against its neighbours goes, a
/// quarter of a pixel here and there — so the first fit is measured on text
/// that the fit itself then changes. The second measures the rows with their
/// gaps in place and corrects each by what it is still off.
void _fitGaps(
  QuillController controller,
  List<_FittedRow> rows,
  TableGapMetrics metrics, {
  bool refine = true,
}) {
  final document = controller.document;
  final unit = metrics.unit();
  if (!(unit > 0)) return;

  // widths[r][c]: from where column c starts in row r to where the next one
  // does, without the gap's own widening — for the first column, from the
  // document's own left edge, so rows indented differently still share their
  // column edges.
  final widths = <List<double>?>[];
  final gaps = <List<double>>[];
  for (final fitted in rows) {
    final text = fitted.row.text;
    // The document moved on in the frame between — another note, an edit.
    if (fitted.start + text.length > document.length - 1 ||
        document.getPlainText(fitted.start, text.length) != text) {
      return;
    }
    final first = metrics.caretRect(fitted.start);
    if (first == null) return;

    final row = <double>[];
    final ems = <double>[];
    var wraps = false;
    var from = 0.0;
    for (final gap in fitted.row.gaps) {
      final at = fitted.start + gap;
      final rect = metrics.caretRect(at + 1);
      if (rect == null) return;
      // On another visual line: the row wraps, and has no columns to fit.
      if ((rect.top - first.top).abs() > first.height / 2) {
        wraps = true;
        break;
      }
      final em = document.collectStyle(at, 1).attributes[kTableGapKey]?.value;
      ems.add(em is num && em > 0 ? em.toDouble() : 0);
      row.add(rect.left - from - ems.last * unit);
      from = rect.left;
    }
    widths.add(wraps ? null : row);
    gaps.add(ems);
  }

  final columns = <double>[];
  for (final row in widths) {
    if (row == null) continue;
    for (var c = 0; c < row.length; c++) {
      if (c == columns.length) {
        columns.add(row[c]);
      } else if (row[c] > columns[c]) {
        columns[c] = row[c];
      }
    }
  }

  var changed = false;
  for (var r = 0; r < rows.length; r++) {
    final row = widths[r];
    if (row == null) continue;
    for (var c = 0; c < row.length; c++) {
      var em = ((columns[c] - row[c]) / unit * 1000).round() / 1000;
      if (em < 0) em = 0;
      if (em == gaps[r][c]) continue;
      changed = true;
      controller.formatText(
        rows[r].start + rows[r].row.gaps[c],
        1,
        tableGapAttribute(em > 0 ? em : null),
      );
    }
  }

  if (changed && refine) {
    metrics.afterLayout(
      () => _fitGaps(controller, rows, metrics, refine: false),
    );
  }
}

/// A row of a fitted table: its text with one space between columns, and the
/// offset into it of each of those spaces — the gap after column 0, 1, ….
class TableRowText {
  const TableRowText(this.text, this.gaps);

  final String text;
  final List<int> gaps;
}

/// The rows of a fitted table for [lines], entry for entry, null for every
/// line [alignTableColumns] would leave alone too.
///
/// Each cell is followed by one space that is the column's gap: after the
/// separator where that hugs its cell (`Name: x`), before it where it stands
/// on its own (`Name = x`, `| Name | x |`), in its place for a tab. A
/// Markdown delimiter row is written with the three dashes Markdown asks for.
List<TableRowText?> layoutTableRows(
  List<String?> lines, {
  TableSeparator separator = TableSeparator.colon,
}) {
  TableRowText? layout(_TableRow? row) {
    if (row == null) return null;
    final text = StringBuffer();
    final gaps = <int>[];

    if (row.bordered) {
      text.write('|');
      for (final cell in row.cells) {
        text.write(' ${row.delimiter ? _delimiterCell(cell, 3) : cell}');
        gaps.add(text.length);
        text.write(' |');
      }
      return TableRowText(text.toString(), gaps);
    }

    for (var c = 0; c < row.cells.length - 1; c++) {
      text.write(row.cells[c]);
      if (separator.style == TableSeparatorStyle.attached) {
        text.write(separator.char);
      }
      gaps.add(text.length);
      text.write(' ');
      if (separator.style == TableSeparatorStyle.spaced) {
        text.write('${separator.char} ');
      }
    }
    text.write(row.cells.last);
    return TableRowText(text.toString(), gaps);
  }

  return [for (final line in lines) layout(_tableRow(line, separator))];
}

/// Lines up the columns of the selected lines and sets them in a fixed-width
/// font, so that
///
///     Name: Dmytro
///     Occupation: developer
///
/// becomes
///
///     Name:       Dmytro
///     Occupation: developer
///
/// Columns are split on [separator] (Preferences → Editor → Table columns,
/// a colon unless the user picked another). Every separator on a line starts
/// a new column, so a line may hold more than the two above; the columns of
/// all the selected lines share their widths. A separator inside a URL or a
/// quoted string is not a column break (see [splitTableCells]). Lines that are
/// not rows — a blank line between two groups, a heading with no separator or
/// one that ends in it, like "Addresses:" — are left exactly as they are and
/// take no part in the widths.
///
/// The padding is spaces, which only line up in a fixed-width font, so the
/// lines it rewrites are set in [font] — one of the bundled families, because
/// a generic name is not dependably fixed-width (see `tool/font_probe.dart`).
/// That is also why the rewritten lines lose their inline formatting: the
/// text is replaced wholesale. Lines
/// holding an image (or any other embed) are left alone for the same reason —
/// replacing their text would take the image with it.
void formatSelectionAsTable(
  QuillController controller, {
  String? font,
  TableSeparator separator = TableSeparator.colon,
}) {
  final selection = controller.selection;
  if (!selection.isValid) return;

  final lines = _selectedLines(controller.document, selection);
  if (lines.isEmpty) return;

  final texts = _plainTexts(controller.document, lines);
  final aligned = alignTableColumns(texts, separator: separator);

  final monospace = Attribute.fromKeyValue(
    Attribute.font.key,
    font ?? kMonospaceFont,
  );
  // Back to front: replacing a line moves everything after it, so working
  // upwards keeps the offsets of the lines still to come correct.
  for (var i = lines.length - 1; i >= 0; i--) {
    final text = aligned[i];
    if (text == null) continue;

    final at = lines[i].documentOffset;
    if (text != texts[i]) {
      controller.replaceText(at, texts[i]!.length, text, null);
    }
    // Every row of the table is set in the fixed-width font, including the
    // widest one, whose own spacing the alignment had nothing to change.
    if (text.isNotEmpty) {
      controller.formatText(at, text.length, monospace);
    }
  }

  _selectLines(controller, lines, texts, aligned);
}

/// The text of each of [lines], without its newline — null for a line holding
/// an image (or any other embed), which is no row: replacing its text would
/// take the image with it.
List<String?> _plainTexts(Document document, List<Line> lines) => [
  for (final line in lines)
    line.children.any((node) => node is Embed)
        ? null
        : document.getPlainText(line.documentOffset, line.length - 1),
];

/// Leaves the table selected: [lines] as they were before [texts] became
/// [rewritten] (null where a line was left alone). Rewriting can also shorten
/// a line — a column the user had over-spaced — so the old selection is not
/// necessarily a range the document still has.
void _selectLines(
  QuillController controller,
  List<Line> lines,
  List<String?> texts,
  List<String?> aligned,
) {
  final start = lines.first.documentOffset;
  var length = 0;
  for (var i = 0; i < lines.length; i++) {
    // A line left alone keeps the length it had, newline included.
    final text = aligned[i] ?? texts[i];
    length += text == null ? lines[i].length : text.length + 1;
  }
  controller.updateSelection(
    TextSelection(baseOffset: start, extentOffset: start + length - 1),
    ChangeSource.local,
  );
}

/// The aligned form of [lines], entry for entry, with null for every line that
/// is not a row of the table — one that came in as null, one with no
/// separator on it, or a heading — and so is to be left exactly as it is.
///
/// With the vertical bar, a line that starts *and* ends with one is a
/// Markdown table row: `| Name | City |`. Its borders are kept, its last cell
/// is padded like the others so the closing bars line up, and a delimiter row
/// (`|---|:---:|`) is redrawn in dashes to the column widths, keeping its
/// alignment colons. A bar-separated row without borders in the same
/// selection shares the widths but not the leading `| `.
///
/// Public for the tests: this is the whole of the layout decision, and it is
/// worth checking without an editor around it.
List<String?> alignTableColumns(
  List<String?> lines, {
  TableSeparator separator = TableSeparator.colon,
}) {
  // A row is its line split on the separators, each cell trimmed of the
  // spacing a previous run of this command (or the user) left around it. A
  // line with nothing after its last separator — "Addresses:", a heading over
  // the rows that follow — is not a row: padding the rows out to its width
  // would leave a gap the width of the heading. A bordered Markdown row ends
  // in its separator too, but on purpose, and starts with one as well.
  final rows = <_TableRow?>[
    for (final line in lines) _tableRow(line, separator),
  ];

  // The width of a column is its widest cell (plus the separator, where that
  // hugs the cell). Only columns that something follows need one: the last
  // cell of a row ends the line and is never padded — except in a bordered
  // row, where the closing border follows it. A delimiter cell counts as the
  // three dashes Markdown asks for at least, not its current length, so that
  // a column whose text got shorter narrows on the next run.
  final attached = separator.style == TableSeparatorStyle.attached;
  final widths = <int>[];
  for (final row in rows) {
    if (row == null) continue;
    final padded = row.bordered ? row.cells.length : row.cells.length - 1;
    for (var i = 0; i < padded; i++) {
      final width = row.delimiter
          ? 3
          : displayWidth(row.cells[i]) + (attached ? 1 : 0);
      if (i == widths.length) {
        widths.add(width);
      } else if (width > widths[i]) {
        widths[i] = width;
      }
    }
  }

  String cell(String text, int width) => switch (separator.style) {
    TableSeparatorStyle.attached => padToWidth(
      '$text${separator.char}',
      width + 1,
    ),
    TableSeparatorStyle.spaced => '${padToWidth(text, width)} ${separator.char} ',
    TableSeparatorStyle.replaced => padToWidth(text, width + 2),
  };

  String bordered(_TableRow row) {
    final cells = [
      for (var c = 0; c < row.cells.length; c++)
        row.delimiter
            ? _delimiterCell(row.cells[c], widths[c])
            : padToWidth(row.cells[c], widths[c]),
    ];
    return '| ${cells.join(' | ')} |';
  }

  return <String?>[
    for (var i = 0; i < lines.length; i++)
      if (rows[i] case final row?)
        row.bordered
            ? bordered(row)
            : [
                for (var c = 0; c < row.cells.length - 1; c++)
                  cell(row.cells[c], widths[c]),
                row.cells.last,
              ].join().trimRight()
      else
        null,
  ];
}

/// One row of a table: its cells, trimmed, and — for a Markdown row — whether
/// it had borders and whether it is the delimiter row under the header.
class _TableRow {
  const _TableRow(this.cells, {this.bordered = false, this.delimiter = false});

  /// For a bordered row, the cells between the borders.
  final List<String> cells;
  final bool bordered;
  final bool delimiter;
}

/// A Markdown delimiter cell: dashes, with a colon at either end for the
/// column's alignment.
final _delimiterPattern = RegExp(r'^:?-+:?$');

_TableRow? _tableRow(String? line, TableSeparator separator) {
  if (line == null) return null;
  final cells = splitTableCells(line, separator.char);
  if (cells == null) return null;

  if (separator == TableSeparator.pipe &&
      cells.length >= 3 &&
      cells.first.isEmpty &&
      cells.last.isEmpty) {
    final inner = cells.sublist(1, cells.length - 1);
    return _TableRow(
      inner,
      bordered: true,
      delimiter: inner.every(_delimiterPattern.hasMatch),
    );
  }
  if (cells.last.isEmpty) return null;
  return _TableRow(cells);
}

/// [cell] (`---`, `:--`, `--:`, `:-:`) redrawn [width] wide.
String _delimiterCell(String cell, int width) {
  final left = cell.startsWith(':');
  final right = cell.length > 1 && cell.endsWith(':');
  final dashes = width - (left ? 1 : 0) - (right ? 1 : 0);
  return '${left ? ':' : ''}${'-' * dashes}${right ? ':' : ''}';
}

/// A URL: a scheme followed by `://` (`https://host:8080/a?b=c`), or one of
/// the schemes written without it, running to the next whitespace. The
/// lookbehind keeps "Site:https://…" from being read as a scheme "Site".
final _urlPattern = RegExp(
  r'(?<![A-Za-z0-9+.\-])(?:[A-Za-z][A-Za-z0-9+.\-]*://|(?:mailto|tel|urn):)\S+',
);

final _wordChar = RegExp(r'[\p{L}\p{N}]', unicode: true);

bool _isWordChar(String char) => _wordChar.hasMatch(char);

/// [line] split on [separator], each cell trimmed — or null when no
/// separator on it counts, and so the line is not a row at all.
///
/// A separator does not count inside
/// - a URL: `Site: https://example.com:8080/path` is two cells. One at the
///   very end of a URL, before whitespace or the end of the line, does — it
///   reads as punctuation after the link, not as part of it;
/// - a quoted string, `"…"` or `'…'`, quotes kept in the cell. A quote
///   opens a string only when a matching one closes it later on the line, and
///   a single quote only at the start of a word and closed at the end of one,
///   so the apostrophe in "don't" opens nothing.
/// - after a backslash: `a \| b` is one cell, as in a Markdown table.
List<String>? splitTableCells(String line, String separator) {
  final shielded = List<bool>.filled(line.length, false);

  for (final match in _urlPattern.allMatches(line)) {
    var end = match.end;
    // Trailing separators (and only those) are left outside the URL.
    while (end > match.start + 1 && line[end - 1] == separator) {
      end--;
    }
    shielded.fillRange(match.start, end, true);
  }

  for (var i = 0; i < line.length; i++) {
    if (shielded[i]) continue;
    final quote = line[i];
    if (quote != '"' && quote != "'") continue;
    if (quote == "'" && i > 0 && _isWordChar(line[i - 1])) continue;

    var close = -1;
    for (var j = i + 1; j < line.length; j++) {
      if (line[j] != quote) continue;
      if (quote == "'" && j + 1 < line.length && _isWordChar(line[j + 1])) {
        continue;
      }
      close = j;
      break;
    }
    if (close < 0) continue;
    shielded.fillRange(i, close + 1, true);
    i = close;
  }

  final cells = <String>[];
  var from = 0;
  for (var i = 0; i < line.length; i++) {
    if (line[i] == separator &&
        !shielded[i] &&
        (i == 0 || line[i - 1] != '\\')) {
      cells.add(line.substring(from, i).trim());
      from = i + 1;
    }
  }
  if (cells.isEmpty) return null;
  cells.add(line.substring(from).trim());
  return cells;
}

/// The lines [selection] touches, in document order. A selection that ends
/// exactly where a line begins does not reach into that line.
List<Line> _selectedLines(Document document, TextSelection selection) {
  final lines = <Line>[];
  var offset = selection.start;
  while (offset < document.length) {
    final line = document.queryChild(offset).node;
    if (line is! Line) break;
    lines.add(line);

    offset = line.documentOffset + line.length;
    if (offset >= selection.end) break;
  }
  return lines;
}
