import 'package:flutter_test/flutter_test.dart';
import 'package:noo/platform/share_intake.dart';

void main() {
  group('SharedPayload.fromMap', () {
    test('reads text, subject and items as MainActivity sends them', () {
      final payload = SharedPayload.fromMap({
        'text': 'https://example.com',
        'subject': 'Example',
        'items': [
          {
            'uri': 'content://media/1',
            'name': 'IMG_0412',
            'mimeType': 'image/jpeg',
            'size': 1234,
          },
          {'uri': 'content://docs/2', 'name': 'report.pdf', 'mimeType': null},
          {'name': 'no uri, dropped'},
        ],
      });
      expect(payload.text, 'https://example.com');
      expect(payload.subject, 'Example');
      expect(payload.items, hasLength(2));
      expect(payload.items[0].name, 'IMG_0412.jpg');
      expect(payload.items[0].size, 1234);
      expect(payload.items[0].isInlineImage, isTrue);
      expect(payload.items[1].isInlineImage, isFalse);
      expect(payload.items[1].size, isNull);
    });

    test('blank text counts as none', () {
      final payload = SharedPayload.fromMap({'text': '  \n', 'items': []});
      expect(payload.text, isNull);
      expect(payload.isEmpty, isTrue);
    });
  });

  group('SharedItem', () {
    test('only formats the editor draws everywhere go inline', () {
      SharedItem item(String name, String? mime) =>
          SharedItem.fromMap({'uri': 'content://x', 'name': name, 'mimeType': mime});
      expect(item('a.png', 'image/png').isInlineImage, isTrue);
      expect(item('a.webp', 'image/webp').isInlineImage, isTrue);
      expect(item('a.heic', 'image/heic').isInlineImage, isFalse);
      expect(item('a.svg', 'image/svg+xml').isInlineImage, isFalse);
      // No type from the provider: the extension decides.
      expect(item('a.JPG', null).isInlineImage, isTrue);
      expect(item('a.txt', null).isInlineImage, isFalse);
    });

    test('names get an extension from the type, and never stay empty', () {
      expect(SharedItem.nameWithExtension('notes', 'text/plain'), 'notes.txt');
      expect(SharedItem.nameWithExtension('a.tar.gz', 'application/gzip'), 'a.tar.gz');
      expect(SharedItem.nameWithExtension(null, 'application/pdf'), 'shared.pdf');
      expect(SharedItem.nameWithExtension('  ', null), 'shared');
      expect(SharedItem.nameWithExtension('blob', 'application/x-unknown'), 'blob');
    });
  });
}
