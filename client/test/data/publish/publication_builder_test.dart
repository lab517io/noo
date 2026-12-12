import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noo/data/database/database.dart';
import 'package:noo/data/services/publish/publication_builder.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late NooDatabase db;
  late PublicationBuilder builder;
  const labels = PublicationLabels(contents: 'Contents', footer: 'Published with Noo');
  final now = DateTime(2026, 12, 6);

  final png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3]);

  String delta(List<Map<String, dynamic>> ops) => jsonEncode(ops);

  setUp(() {
    db = NooDatabase.memory();
    builder = PublicationBuilder(db);
  });
  tearDown(() => db.close());

  test('a note with sub-notes: contents, anchors, note links, images', () async {
    final root = await db.createTask(
      worldId: 'w-root',
      title: 'Root',
      content: delta([
        {'insert': 'see '},
        {'insert': 'child', 'attributes': {'link': 'noo-task://w-child'}},
        {'insert': ' and '},
        {'insert': 'skipped', 'attributes': {'link': 'noo-task://w-skip'}},
        {'insert': {'image': 'noo-attachment://f-1'}},
        {'insert': {'image': 'noo-attachment://f-missing'}},
        {'insert': '\n'},
      ]),
    );
    final child = await db.createTask(
        parentId: root, worldId: 'w-child', title: 'Child', orderId: 1,
        content: delta([{'insert': 'child text\n'}]));
    await db.createTask(parentId: child, worldId: 'w-grand', title: 'Grandchild',
        content: delta([{'insert': 'deep\n'}]));
    final skip = await db.createTask(parentId: root, worldId: 'w-skip', title: 'Skipped', orderId: 2);
    await db.createTask(parentId: skip, worldId: 'w-skip-kid', title: 'Under skipped');
    await db.createAttachment(taskId: root, worldId: 'f-1', filename: 'p.png', content: png);

    final outline = (await builder.outline(root))!;
    expect(outline.count, 5);

    final bundle = await builder.buildNotes(
      root: outline,
      includeChildren: true,
      excludedIds: {skip},
      title: 'My page',
      labels: labels,
      now: now,
    );
    final html = bundle.html;
    expect(bundle.noteCount, 3);
    expect(html, contains('<title>My page</title>'));
    expect(html, contains('<h1 id="n1">My page</h1>'));
    expect(html, contains('<nav class="toc"'));
    expect(html, contains('<ul><li><a href="#n2">Child</a><ul><li><a href="#n3">Grandchild</a></li></ul></li></ul>'));
    expect(html, contains('<h2 id="n2">Child</h2>'));
    expect(html, contains('<h3 id="n3">Grandchild</h3>'));
    expect(html, contains('<a href="#n2">child</a>'));
    expect(html, isNot(contains('Under skipped')));
    expect(html, isNot(contains('w-skip')));
    expect(html, contains('2026-12-06'));

    final id = sha256.convert(png).toString();
    expect(bundle.assets.single.id, id);
    expect(bundle.assets.single.mime, 'image/png');
    expect(html, contains('src="a/$id"'));
    expect(bundle.missingImages, 1);
  });

  test('a note alone has no contents', () async {
    final root = await db.createTask(worldId: 'w', title: 'Solo',
        content: delta([{'insert': 'hi\n'}]));
    await db.createTask(parentId: root, worldId: 'w2', title: 'Kid');
    final bundle = await builder.buildNotes(
      root: (await builder.outline(root))!,
      includeChildren: false,
      title: 'Solo',
      labels: labels,
      now: now,
    );
    expect(bundle.noteCount, 1);
    expect(bundle.html, isNot(contains('<nav class="toc"')));
    expect(bundle.html, isNot(contains('Kid')));
    expect(bundle.html, contains('<meta name="description" content="hi">'));
  });

  test('a selection, with a data-URI image and an SVG left out', () async {
    final bundle = await builder.buildFragment(
      ops: [
        {'insert': 'part '},
        {'insert': {'image': 'data:image/png;base64,${base64Encode(png)}'}},
        {'insert': {'image': 'data:image/svg+xml;base64,${base64Encode(utf8.encode('<svg/>'))}'}},
      ],
      title: 'Excerpt',
      labels: labels,
      now: now,
    );
    expect(bundle.assets, hasLength(1));
    expect(bundle.missingImages, 1);
    expect(bundle.html, contains('<p>part <img'));
  });

  test('sniffImageMime', () {
    expect(sniffImageMime(png), 'image/png');
    expect(sniffImageMime(Uint8List.fromList([0xFF, 0xD8, 0xFF, 0])), 'image/jpeg');
    expect(sniffImageMime(Uint8List.fromList(utf8.encode('<svg/>'))), isNull);
  });
}
