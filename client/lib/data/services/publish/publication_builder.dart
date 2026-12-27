import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../../core/utils/attachment_uri.dart';
import '../../database/database.dart';
import 'publication_renderer.dart';

/// One image a publication carries, served beside the page as `a/<id>`.
class PublicationAsset {
  PublicationAsset({required this.id, required this.mime, required this.bytes});

  /// SHA-256 of [bytes], lowercase hex — the relay checks it.
  final String id;
  final String mime;
  final Uint8List bytes;
}

/// A rendered page, ready to upload.
class PublicationBundle {
  PublicationBundle({
    required this.title,
    required this.html,
    required this.assets,
    required this.noteCount,
    required this.missingImages,
  });

  final String title;
  final String html;
  final List<PublicationAsset> assets;

  /// How many notes the page holds.
  final int noteCount;

  /// Images left out: not downloaded to this device yet, deleted, or of a
  /// kind a page cannot show safely (an SVG, say).
  final int missingImages;

  int get totalBytes =>
      utf8.encode(html).length + assets.fold<int>(0, (n, a) => n + a.bytes.length);
}

/// Words the page itself shows, in the publisher's interface language.
class PublicationLabels {
  const PublicationLabels({
    required this.contents,
    required this.footer,
    this.lang = 'en',
  });

  /// Heading of the table of contents.
  final String contents;

  /// The line at the bottom of the page.
  final String footer;

  /// The page's `lang`.
  final String lang;
}

/// A note in the outline as the publish dialog sees it.
class PublishOutlineNode {
  PublishOutlineNode(this.task, this.children);
  final TaskRow task;
  final List<PublishOutlineNode> children;

  int get count => 1 + children.fold<int>(0, (n, c) => n + c.count);
}

/// Collects what a publication needs from the database — the notes, their
/// images — and renders the page.
class PublicationBuilder {
  PublicationBuilder(this._db);

  final NooDatabase _db;

  /// The note [taskId] and, below it, every sub-note that is not removed.
  Future<PublishOutlineNode?> outline(int taskId) async {
    final task = await _db.getTaskById(taskId);
    if (task == null || task.removed != 0) return null;
    return _outline(task);
  }

  Future<PublishOutlineNode> _outline(TaskRow task) async {
    final children = await _db.getChildTasks(task.id);
    return PublishOutlineNode(task, [for (final c in children) await _outline(c)]);
  }

  /// A page for [root]: the note alone, or with its sub-notes when
  /// [includeChildren] — less any in [excludedIds], which take their own
  /// sub-notes with them.
  Future<PublicationBundle> buildNotes({
    required PublishOutlineNode root,
    required bool includeChildren,
    Set<int> excludedIds = const {},
    required String title,
    required PublicationLabels labels,
    required DateTime now,
  }) async {
    // Flatten in reading order, with depth, numbering anchors as we go.
    final notes = <({TaskRow task, int depth, String anchor})>[];
    void walk(PublishOutlineNode node, int depth) {
      notes.add((task: node.task, depth: depth, anchor: 'n${notes.length + 1}'));
      if (!includeChildren) return;
      for (final child in node.children) {
        if (!excludedIds.contains(child.task.id)) walk(child, depth + 1);
      }
    }

    walk(root, 0);

    final anchors = {for (final n in notes) n.task.worldId: n.anchor};
    final opsByNote = [for (final n in notes) contentToOps(n.task.content)];
    final images = await _resolveImages(opsByNote.expand(imageSourcesInOps));

    final sections = <_Section>[];
    for (var i = 0; i < notes.length; i++) {
      final n = notes[i];
      final renderer = DeltaHtmlRenderer(
        imageUrl: images.urlFor,
        noteAnchor: (worldId) => anchors[worldId],
        // Headings inside a note sit below the note's own heading.
        headingShift: n.depth + 1,
      );
      sections.add(_Section(
        anchor: n.anchor,
        title: i == 0 ? title : n.task.title,
        depth: n.depth,
        body: renderer.render(opsByNote[i]),
      ));
    }

    return PublicationBundle(
      title: title,
      html: _page(title: title, sections: sections, labels: labels, now: now,
          description: _description(opsByNote)),
      assets: images.assets,
      noteCount: notes.length,
      missingImages: images.missing,
    );
  }

  /// A page holding [ops] — a selection out of one note.
  Future<PublicationBundle> buildFragment({
    required List<Map<String, dynamic>> ops,
    required String title,
    required PublicationLabels labels,
    required DateTime now,
  }) async {
    final images = await _resolveImages(imageSourcesInOps(ops));
    final renderer = DeltaHtmlRenderer(
      imageUrl: images.urlFor,
      // A selection is published alone: no other note is on its page.
      noteAnchor: (_) => null,
      headingShift: 1,
    );
    final sections = [
      _Section(anchor: 'n1', title: title, depth: 0, body: renderer.render(ops)),
    ];
    return PublicationBundle(
      title: title,
      html: _page(title: title, sections: sections, labels: labels, now: now,
          description: _description([ops])),
      assets: images.assets,
      noteCount: 1,
      missingImages: images.missing,
    );
  }

  Future<_Images> _resolveImages(Iterable<String> sources) async {
    final images = _Images();
    for (final source in sources) {
      if (images.urls.containsKey(source)) continue;
      if (source.startsWith('https://') || source.startsWith('http://')) {
        // A picture on the web stays where it is.
        images.urls[source] = source;
        continue;
      }
      final bytes = await _imageBytes(source);
      final mime = bytes == null ? null : sniffImageMime(bytes);
      if (bytes == null || mime == null) {
        images.urls[source] = null;
        images.missing++;
        continue;
      }
      final id = sha256.convert(bytes).toString();
      if (!images.assets.any((a) => a.id == id)) {
        images.assets.add(PublicationAsset(id: id, mime: mime, bytes: bytes));
      }
      images.urls[source] = 'a/$id';
    }
    return images;
  }

  Future<Uint8List?> _imageBytes(String source) async {
    final worldId = attachmentWorldIdOf(source);
    if (worldId != null) {
      final file = await _db.getAttachmentByWorldId(worldId);
      if (file == null || file.removed != 0) return null;
      return file.content;
    }
    if (source.startsWith('data:')) {
      final comma = source.indexOf(',');
      if (comma < 0 || !source.substring(0, comma).endsWith(';base64')) return null;
      try {
        return base64Decode(source.substring(comma + 1));
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  /// The first words of the page, for link previews and search results.
  String _description(List<List<Map<String, dynamic>>> opsByNote) {
    final text = StringBuffer();
    for (final ops in opsByNote) {
      for (final op in ops) {
        final insert = op['insert'];
        if (insert is String) text.write(insert);
        if (text.length > 400) break;
      }
      text.write(' ');
      if (text.length > 400) break;
    }
    final flat = text.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
    return flat.length <= 200 ? flat : '${flat.substring(0, 197).trimRight()}…';
  }

  String _page({
    required String title,
    required List<_Section> sections,
    required PublicationLabels labels,
    required DateTime now,
    required String description,
  }) {
    final out = StringBuffer()
      ..writeln('<!DOCTYPE html>')
      ..writeln('<html lang="${escapeHtml(labels.lang)}">')
      ..writeln('<head>')
      ..writeln('<meta charset="utf-8">')
      ..writeln('<meta name="viewport" content="width=device-width, initial-scale=1">')
      ..writeln('<meta name="generator" content="Noo">')
      ..writeln('<title>${escapeHtml(title)}</title>')
      ..writeln('<meta property="og:title" content="${escapeHtml(title)}">');
    if (description.isNotEmpty) {
      out
        ..writeln('<meta name="description" content="${escapeHtml(description)}">')
        ..writeln('<meta property="og:description" content="${escapeHtml(description)}">');
    }
    out
      ..writeln('<style>$_css</style>')
      ..writeln('</head>')
      ..writeln('<body>')
      ..writeln('<main>');

    final root = sections.first;
    out.writeln('<h1 id="${root.anchor}">${escapeHtml(root.title)}</h1>');

    if (sections.length > 1) {
      out
        ..writeln('<nav class="toc" aria-label="${escapeHtml(labels.contents)}">')
        ..writeln('<h2>${escapeHtml(labels.contents)}</h2>');
      // Nested lists following depth, below the root. One entry per open
      // level: whether that level has an item still open.
      final open = <bool>[];
      void closeLevel() {
        if (open.removeLast()) out.write('</li>');
        out.write('</ul>');
      }

      for (final s in sections.skip(1)) {
        while (open.length > s.depth) {
          closeLevel();
        }
        while (open.length < s.depth) {
          if (open.isNotEmpty && !open.last) {
            out.write('<li>');
            open.last = true;
          }
          out.write('<ul>');
          open.add(false);
        }
        if (open.last) out.write('</li>');
        out.write('<li><a href="#${s.anchor}">${escapeHtml(_titleOf(s))}</a>');
        open.last = true;
      }
      while (open.isNotEmpty) {
        closeLevel();
      }
      out.writeln('\n</nav>');
    }

    out.writeln('<section class="note">${root.body}</section>');
    for (final s in sections.skip(1)) {
      final level = (s.depth + 1).clamp(2, 6);
      out
        ..writeln('<section class="note">')
        ..writeln('<h$level id="${s.anchor}">${escapeHtml(_titleOf(s))}</h$level>')
        ..writeln(s.body)
        ..writeln('</section>');
    }

    final date = '${now.year.toString().padLeft(4, '0')}-'
        '${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    out
      ..writeln('</main>')
      ..writeln('<footer>${escapeHtml(labels.footer)} · <time datetime="$date">$date</time></footer>')
      ..writeln('</body>')
      ..writeln('</html>');
    return out.toString();
  }

  static String _titleOf(_Section s) => s.title.trim().isEmpty ? '…' : s.title;
}

/// What kind of image [bytes] hold, by their signature, or null for anything
/// a published page will not carry.
String? sniffImageMime(Uint8List bytes) {
  bool startsWith(List<int> sig, [int offset = 0]) {
    if (bytes.length < offset + sig.length) return false;
    for (var i = 0; i < sig.length; i++) {
      if (bytes[offset + i] != sig[i]) return false;
    }
    return true;
  }

  if (startsWith(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) return 'image/png';
  if (startsWith(const [0xFF, 0xD8, 0xFF])) return 'image/jpeg';
  if (startsWith('GIF87a'.codeUnits) || startsWith('GIF89a'.codeUnits)) return 'image/gif';
  if (startsWith('RIFF'.codeUnits) && startsWith('WEBP'.codeUnits, 8)) return 'image/webp';
  if (startsWith('BM'.codeUnits)) return 'image/bmp';
  if (startsWith('ftyp'.codeUnits, 4) &&
      (startsWith('avif'.codeUnits, 8) || startsWith('avis'.codeUnits, 8))) {
    return 'image/avif';
  }
  return null;
}

class _Images {
  final urls = <String, String?>{};
  final assets = <PublicationAsset>[];
  var missing = 0;

  String? urlFor(String source) => urls[source];
}

class _Section {
  _Section({required this.anchor, required this.title, required this.depth, required this.body});
  final String anchor;
  final String title;
  final int depth;
  final String body;
}

const _css = '''
:root { color-scheme: light dark; --fg: #1d1d1f; --muted: #6e6e73; --bg: #ffffff;
  --rule: #e5e5ea; --code-bg: #f2f2f5; --accent: #4f46e5; }
@media (prefers-color-scheme: dark) { :root { --fg: #e8e8ed; --muted: #98989d;
  --bg: #161618; --rule: #2c2c2e; --code-bg: #232326; --accent: #a5b4fc; } }
* { box-sizing: border-box; }
html { -webkit-text-size-adjust: 100%; }
body { margin: 0; background: var(--bg); color: var(--fg);
  font: 17px/1.6 system-ui, -apple-system, "Segoe UI", Roboto, "Noto Sans", sans-serif; }
main { max-width: 46rem; margin: 0 auto; padding: 2.5rem 1.25rem 3rem; }
h1, h2, h3, h4, h5, h6 { line-height: 1.25; margin: 1.6em 0 0.5em; }
h1 { font-size: 2.1rem; margin-top: 0; }
h2 { font-size: 1.55rem; } h3 { font-size: 1.25rem; } h4, h5, h6 { font-size: 1.05rem; }
p { margin: 0 0 0.35em; white-space: pre-wrap; overflow-wrap: anywhere; }
li { white-space: pre-wrap; overflow-wrap: anywhere; }
a { color: var(--accent); }
img { max-width: 100%; height: auto; border-radius: 4px; vertical-align: middle; }
code { font-family: "Source Code Pro", ui-monospace, Menlo, Consolas, monospace;
  font-size: 0.9em; background: var(--code-bg); padding: 0.1em 0.3em; border-radius: 3px; }
pre { background: var(--code-bg); padding: 0.8em 1em; border-radius: 6px; overflow-x: auto;
  line-height: 1.4; }
pre code { background: none; padding: 0; font-size: 0.88em; white-space: pre; }
blockquote { margin: 0.6em 0; padding: 0.1em 1em; border-left: 3px solid var(--rule);
  color: var(--muted); }
ul, ol { margin: 0.2em 0 0.5em; padding-left: 1.6em; }
ul.checklist { list-style: none; padding-left: 0.3em; }
ul.checklist ul.checklist { padding-left: 1.6em; }
li.done { color: var(--muted); text-decoration: line-through; }
li.nested { list-style: none; }
input[type=checkbox] { margin: 0 0.35em 0 0; vertical-align: -0.1em; }
section.note + section.note { margin-top: 2rem; padding-top: 0.5rem;
  border-top: 1px solid var(--rule); }
nav.toc { margin: 0 0 2rem; padding: 0.8em 1.2em; border: 1px solid var(--rule);
  border-radius: 8px; }
nav.toc h2 { margin: 0 0 0.4em; font-size: 0.85rem; text-transform: uppercase;
  letter-spacing: 0.06em; color: var(--muted); }
nav.toc ul { margin: 0; padding-left: 1.2em; }
nav.toc > ul { padding-left: 0; list-style: none; }
nav.toc a { text-decoration: none; }
nav.toc a:hover { text-decoration: underline; }
footer { max-width: 46rem; margin: 0 auto; padding: 1rem 1.25rem 2.5rem; color: var(--muted);
  font-size: 0.85rem; border-top: 1px solid var(--rule); }
''';
