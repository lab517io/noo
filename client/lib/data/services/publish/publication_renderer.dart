import 'dart:convert';

import 'package:dart_quill_delta/dart_quill_delta.dart';
import 'package:flutter_quill_delta_from_html/flutter_quill_delta_from_html.dart';

import '../../../core/utils/task_link.dart';

/// Turns note content into the HTML of a published page.
///
/// Pure: no database, no I/O. Everything that needs either — where an image
/// is served from, whether a linked note is part of the page — is answered by
/// the callbacks the caller passes, so the whole of the formatting is testable
/// on its own.
///
/// Every piece of text is escaped, and only formatting this renderer knows is
/// carried over, as markup it writes itself. Legacy HTML content is parsed
/// into a Delta first rather than passed through, so nothing the user (or a
/// pasted page) put in a note reaches the published page as raw markup.

/// Where the image with [source] — `noo-attachment://…`, `data:…`, `https://…`
/// — is to be loaded from on the page, or null to leave it out.
typedef ImageUrlResolver = String? Function(String source);

/// The in-page anchor (without `#`) of the note with [worldId], or null when
/// that note is not on the page — its link is then dropped, keeping the text.
typedef NoteAnchorResolver = String? Function(String worldId);

/// Parse stored note content — Delta JSON, or the HTML older notes still
/// hold — into Delta ops. Empty or unreadable content is an empty list.
List<Map<String, dynamic>> contentToOps(String? content) {
  if (content == null) return const [];
  final trimmed = content.trim();
  if (trimmed.isEmpty) return const [];
  if (trimmed.startsWith('[') && trimmed.endsWith(']')) {
    try {
      final decoded = jsonDecode(trimmed) as List<dynamic>;
      return [
        for (final op in decoded)
          if (op is Map) op.cast<String, dynamic>(),
      ];
    } catch (_) {
      // Not Delta after all: try it as HTML.
    }
  }
  try {
    final Delta delta = HtmlToDelta().convert(trimmed);
    return [for (final op in delta.toJson()) (op as Map).cast<String, dynamic>()];
  } catch (_) {
    return [
      {'insert': '$trimmed\n'},
    ];
  }
}

/// Every image source the [ops] embed, in order, duplicates included.
Iterable<String> imageSourcesInOps(List<Map<String, dynamic>> ops) sync* {
  for (final op in ops) {
    final insert = op['insert'];
    if (insert is Map) {
      final image = insert['image'];
      if (image is String && image.isNotEmpty) yield image;
    }
  }
}

/// Escape [text] for HTML text and attribute values alike.
String escapeHtml(String text) {
  final out = StringBuffer();
  for (final rune in text.runes) {
    switch (rune) {
      case 0x26:
        out.write('&amp;');
      case 0x3C:
        out.write('&lt;');
      case 0x3E:
        out.write('&gt;');
      case 0x22:
        out.write('&quot;');
      case 0x27:
        out.write('&#39;');
      default:
        out.writeCharCode(rune);
    }
  }
  return out.toString();
}

/// Converts Delta ops to an HTML fragment.
class DeltaHtmlRenderer {
  DeltaHtmlRenderer({
    required this.imageUrl,
    required this.noteAnchor,
    this.headingShift = 0,
  });

  final ImageUrlResolver imageUrl;
  final NoteAnchorResolver noteAnchor;

  /// Added to the level of every heading in the content, so a note's own
  /// headings sit below the heading the page gives the note itself.
  final int headingShift;

  /// Render [ops] — a whole document, or a slice of one.
  String render(List<Map<String, dynamic>> ops) {
    final out = _Writer();
    var runs = <_Run>[];

    for (final op in ops) {
      final insert = op['insert'];
      final attrs = (op['attributes'] as Map?)?.cast<String, dynamic>();
      if (insert is Map) {
        final image = insert['image'];
        if (image is String && image.isNotEmpty) {
          runs.add(_Run.image(image, attrs));
        }
        // Other embeds (video, formula, …) have nothing to show on a page.
        continue;
      }
      if (insert is! String) continue;
      final segments = insert.split('\n');
      for (var i = 0; i < segments.length; i++) {
        if (segments[i].isNotEmpty) runs.add(_Run.text(segments[i], attrs));
        if (i < segments.length - 1) {
          out.line(runs, attrs, this);
          runs = <_Run>[];
        }
      }
    }
    // A slice may end without its newline: the open line is still a line.
    if (runs.isNotEmpty) out.line(runs, null, this);
    out.finish();
    return out.toString();
  }

  String _inline(List<_Run> runs) {
    final buffer = StringBuffer();
    for (final run in runs) {
      buffer.write(run.image != null ? _image(run) : _text(run.text!, run.attrs));
    }
    return buffer.toString();
  }

  String _image(_Run run) {
    final url = imageUrl(run.image!);
    if (url == null) return '';
    final width = _imageWidth(run.attrs);
    final style = width == null ? '' : ' style="width: ${width}px"';
    return '<img src="${escapeHtml(url)}" alt="" loading="lazy"$style>';
  }

  String _codeText(List<_Run> runs) => runs
      .where((r) => r.text != null)
      .map((r) => escapeHtml(r.text!))
      .join();

  String _text(String text, Map<String, dynamic>? attrs) {
    var out = escapeHtml(text);
    if (attrs == null) return out;
    if (attrs['code'] == true) out = '<code>$out</code>';
    if (attrs['bold'] == true) out = '<strong>$out</strong>';
    if (attrs['italic'] == true) out = '<em>$out</em>';
    if (attrs['underline'] == true) out = '<u>$out</u>';
    if (attrs['strike'] == true) out = '<s>$out</s>';
    switch (attrs['script']) {
      case 'sub':
        out = '<sub>$out</sub>';
      case 'super':
        out = '<sup>$out</sup>';
    }
    final style = _inlineStyle(attrs);
    if (style.isNotEmpty) out = '<span style="${escapeHtml(style)}">$out</span>';

    final link = attrs['link'];
    if (link is String && link.isNotEmpty) {
      final href = _href(link);
      if (href != null) {
        final external = !href.startsWith('#');
        out = '<a href="${escapeHtml(href)}"'
            '${external ? ' rel="noopener noreferrer"' : ''}>$out</a>';
      }
    }
    return out;
  }

  /// Where a link leads on the page. Links between notes go to the note's
  /// section when it is published along, and nowhere otherwise — the note's
  /// own id means nothing to a reader. Anything but the web and mail is
  /// dropped too: a `javascript:` or `file:` link has no business on a page.
  String? _href(String link) {
    final worldId = taskLinkWorldIdOf(link);
    if (worldId != null) {
      final anchor = noteAnchor(worldId);
      return anchor == null ? null : '#$anchor';
    }
    final uri = Uri.tryParse(link.trim());
    if (uri == null) return null;
    if (!uri.hasScheme) {
      // Quill stores a bare host the user typed; it is a web address.
      return RegExp(r'^[\w-]+(\.[\w-]+)+').hasMatch(link.trim())
          ? 'https://${link.trim()}'
          : null;
    }
    return const {'http', 'https', 'mailto'}.contains(uri.scheme.toLowerCase())
        ? uri.toString()
        : null;
  }

  String _inlineStyle(Map<String, dynamic> attrs) {
    final declarations = <String>[];
    final color = _cssColor(attrs['color']);
    if (color != null) declarations.add('color: $color');
    final background = _cssColor(attrs['background']);
    if (background != null) declarations.add('background-color: $background');
    final font = _cssFontFamily(attrs['font']);
    if (font != null) declarations.add('font-family: $font');
    final size = _cssFontSize(attrs['size']);
    if (size != null) declarations.add('font-size: $size');
    return declarations.join('; ');
  }

  String _blockStyle(Map<String, dynamic>? attrs, {bool indent = true}) {
    if (attrs == null) return '';
    final declarations = <String>[];
    final align = attrs['align'];
    if (align is String && const {'center', 'right', 'justify'}.contains(align)) {
      declarations.add('text-align: $align');
    }
    final level = attrs['indent'];
    if (indent && level is int && level > 0 && level <= 8) {
      declarations.add('margin-left: ${level * 2}em');
    }
    return declarations.isEmpty ? '' : ' style="${declarations.join('; ')}"';
  }

  static String _dirAttr(Map<String, dynamic>? attrs) =>
      attrs?['direction'] == 'rtl' ? ' dir="rtl"' : '';
}

class _Run {
  _Run.text(String this.text, this.attrs) : image = null;
  _Run.image(String this.image, this.attrs) : text = null;

  final String? text;
  final String? image;
  final Map<String, dynamic>? attrs;
}

class _ListLevel {
  _ListLevel(this.kind);
  final String kind; // 'ol', 'ul', 'check'
  bool itemOpen = false;
}

/// Accumulates block-level output. Quill keeps a line's block format on the
/// newline that ends it, so lines arrive whole, with their attributes, and
/// adjacent lines of the same kind — a list, a code block, a quote — are
/// grouped into one element here.
class _Writer {
  final _out = StringBuffer();
  final _lists = <_ListLevel>[];
  final _code = <String>[];
  var _inQuote = false;

  void line(List<_Run> runs, Map<String, dynamic>? attrs, DeltaHtmlRenderer r) {
    if (attrs?['code-block'] != null) {
      _closeLists();
      _closeQuote();
      _code.add(r._codeText(runs));
      return;
    }
    _closeCode();

    final list = attrs?['list'];
    if (list is String) {
      _closeQuote();
      final kind = switch (list) {
        'ordered' => 'ol',
        'checked' || 'unchecked' => 'check',
        _ => 'ul',
      };
      final level = attrs?['indent'];
      _listItem(kind, level is int && level > 0 ? level.clamp(0, 8) : 0);
      final box = kind == 'check'
          ? '<input type="checkbox" disabled${list == 'checked' ? ' checked' : ''}> '
          : '';
      _out.write('<li${r._blockStyle(attrs, indent: false)}'
          '${list == 'checked' ? ' class="done"' : ''}>$box${r._inline(runs)}');
      return;
    }
    _closeLists();

    final quote = attrs?['blockquote'] != null;
    if (quote && !_inQuote) {
      _out.write('<blockquote>');
      _inQuote = true;
    } else if (!quote) {
      _closeQuote();
    }

    final body = r._inline(runs);
    final header = attrs?['header'];
    final style = r._blockStyle(attrs);
    final dir = DeltaHtmlRenderer._dirAttr(attrs);
    if (header is int && header >= 1 && header <= 6) {
      final level = (header + r.headingShift).clamp(1, 6);
      _out.write('<h$level$style$dir>$body</h$level>\n');
    } else {
      // An empty line is kept: blank lines are how notes space themselves.
      _out.write('<p$style$dir>${body.isEmpty ? '<br>' : body}</p>\n');
    }
  }

  void _listItem(String kind, int indent) {
    final depth = indent + 1;
    while (_lists.length > depth) {
      _closeLevel();
    }
    if (_lists.length == depth && _lists.last.kind != kind) _closeLevel();
    while (_lists.length < depth) {
      // A list nested deeper than the item above it still needs an item to
      // live in; HTML has no list directly inside a list.
      if (_lists.isNotEmpty && !_lists.last.itemOpen) {
        _out.write('<li class="nested">');
        _lists.last.itemOpen = true;
      }
      _out.write(switch (kind) {
        'ol' => '<ol>',
        'check' => '<ul class="checklist">',
        _ => '<ul>',
      });
      _lists.add(_ListLevel(kind));
    }
    if (_lists.last.itemOpen) _out.write('</li>\n');
    _lists.last.itemOpen = true;
  }

  void _closeLevel() {
    final level = _lists.removeLast();
    if (level.itemOpen) _out.write('</li>');
    _out.write(level.kind == 'ol' ? '</ol>\n' : '</ul>\n');
  }

  void _closeLists() {
    while (_lists.isNotEmpty) {
      _closeLevel();
    }
  }

  void _closeCode() {
    if (_code.isEmpty) return;
    _out.write('<pre><code>${_code.join('\n')}</code></pre>\n');
    _code.clear();
  }

  void _closeQuote() {
    if (!_inQuote) return;
    _out.write('</blockquote>\n');
    _inQuote = false;
  }

  void finish() {
    _closeCode();
    _closeLists();
    _closeQuote();
  }

  @override
  String toString() => _out.toString();
}

/// A Quill colour as CSS, or null for anything else. The colour button stores
/// `#AARRGGBB`; `#RGB` and `#RRGGBB` come from pasted HTML.
String? _cssColor(Object? value) {
  if (value is! String) return null;
  final hex = value.trim();
  if (!RegExp(r'^#([0-9a-fA-F]{3}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$').hasMatch(hex)) {
    return null;
  }
  if (hex.length != 9) return hex.toLowerCase();
  final a = int.parse(hex.substring(1, 3), radix: 16);
  final rgb = hex.substring(3).toLowerCase();
  if (a == 0xFF) return '#$rgb';
  final r = int.parse(rgb.substring(0, 2), radix: 16);
  final g = int.parse(rgb.substring(2, 4), radix: 16);
  final b = int.parse(rgb.substring(4, 6), radix: 16);
  return 'rgba($r, $g, $b, ${(a / 255).toStringAsFixed(2)})';
}

/// Families the app bundles as fixed-width; on the page they fall back to
/// whatever fixed-width face the reader has, so text padded into columns
/// still lines up.
const _monospaceFamilies = {
  'JetBrains Mono',
  'Cascadia Mono',
  'Inconsolata',
  'Source Code Pro',
  'IBM Plex Mono',
};

String? _cssFontFamily(Object? value) {
  if (value is! String) return null;
  final name = value.trim();
  if (name.isEmpty || name == 'Clear') return null;
  switch (name) {
    case 'monospace':
      return 'ui-monospace, Menlo, Consolas, monospace';
    case 'serif':
      return 'Georgia, serif';
    case 'sans-serif':
      return 'system-ui, sans-serif';
  }
  if (!RegExp(r'^[A-Za-z0-9 _-]{1,64}$').hasMatch(name)) return null;
  return _monospaceFamilies.contains(name)
      ? "'$name', ui-monospace, Menlo, Consolas, monospace"
      : "'$name'";
}

String? _cssFontSize(Object? value) {
  switch (value) {
    case 'small':
      return '0.75em';
    case 'large':
      return '1.5em';
    case 'huge':
      return '2.5em';
  }
  final n = value is num ? value.toDouble() : double.tryParse('$value');
  if (n == null || n <= 0 || n > 200) return null;
  return '${n % 1 == 0 ? n.toInt() : n}px';
}

/// The display width the editor stored on an image, in pixels.
int? _imageWidth(Map<String, dynamic>? attrs) {
  if (attrs == null) return null;
  String? raw;
  final style = attrs['style'];
  if (style is String) {
    for (final declaration in style.split(';')) {
      final parts = declaration.split(':');
      if (parts.length == 2 && parts[0].trim().toLowerCase() == 'width') {
        raw = parts[1];
      }
    }
  }
  raw ??= attrs['width']?.toString();
  if (raw == null) return null;
  final match = RegExp(r'\d+(\.\d+)?').firstMatch(raw);
  final n = match == null ? null : double.tryParse(match.group(0)!);
  return n == null || n <= 0 ? null : n.round();
}
