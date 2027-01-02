import 'dart:convert';

import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noo/core/utils/content_append.dart';

List<dynamic> ops(String json) => jsonDecode(json) as List<dynamic>;

void main() {
  group('appendToContent', () {
    test('an empty note becomes just the shared text', () {
      for (final empty in [null, '', '[{"insert":"\\n"}]', '  ']) {
        expect(ops(appendToContent(empty, text: 'Hello')), [
          {'insert': 'Hello\n'},
        ]);
      }
    });

    test('keeps the existing formatting and adds a blank line first', () {
      const existing =
          '[{"insert":"Title"},{"insert":"\\n","attributes":{"header":1}},'
          '{"insert":"bold","attributes":{"bold":true}},{"insert":"\\n"}]';
      final result = ops(appendToContent(existing, text: 'More'));
      expect(result.first, {'insert': 'Title'});
      expect(result[1], {
        'insert': '\n',
        'attributes': {'header': 1},
      });
      expect(result[2], {
        'insert': 'bold',
        'attributes': {'bold': true},
      });
      expect(result.last, {'insert': '\n\nMore\n'});
    });

    test('a bare web address becomes a link', () {
      final result = ops(appendToContent(null, text: ' https://example.com/a?b=1 '));
      expect(result, [
        {
          'insert': 'https://example.com/a?b=1',
          'attributes': {'link': 'https://example.com/a?b=1'},
        },
        {'insert': '\n'},
      ]);
    });

    test('text around an address stays plain text', () {
      final result = ops(appendToContent(null, text: 'See https://example.com'));
      expect(result, [
        {'insert': 'See https://example.com\n'},
      ]);
    });

    test('a font is set on the added text only, never on line ends', () {
      const existing = '[{"insert":"Old\\n"}]';
      final result = ops(appendToContent(
        existing,
        text: 'a\n\nb',
        imageSources: ['noo-attachment://x'],
        fontFamily: 'Inconsolata',
      ));
      const font = {'font': 'Inconsolata'};
      expect(result, [
        {'insert': 'Old\n\n'},
        {'insert': 'a', 'attributes': font},
        {'insert': '\n\n'},
        {'insert': 'b', 'attributes': font},
        {'insert': '\n'},
        {
          'insert': {'image': 'noo-attachment://x'},
        },
        {'insert': '\n'},
      ]);
    });

    test('a bare web address takes the font and stays a link', () {
      final result = ops(appendToContent(
        null,
        text: 'https://example.com',
        fontFamily: 'Inconsolata',
      ));
      expect(result.first, {
        'insert': 'https://example.com',
        'attributes': {'link': 'https://example.com', 'font': 'Inconsolata'},
      });
    });

    test('normalises Windows and old Mac line ends', () {
      final result = ops(appendToContent(null, text: 'a\r\nb\rc'));
      expect(result, [
        {'insert': 'a\nb\nc\n'},
      ]);
    });

    test('appends each image as its own paragraph after the text', () {
      final result = ops(appendToContent(
        null,
        text: 'Caption',
        imageSources: ['noo-attachment://one', 'noo-attachment://two'],
      ));
      expect(result, [
        {'insert': 'Caption\n'},
        {
          'insert': {'image': 'noo-attachment://one'},
        },
        {'insert': '\n'},
        {
          'insert': {'image': 'noo-attachment://two'},
        },
        {'insert': '\n'},
      ]);
    });

    test('a note holding only an image is not treated as empty', () {
      const existing = '[{"insert":{"image":"noo-attachment://x"}},{"insert":"\\n"}]';
      final result = ops(appendToContent(existing, text: 'Next'));
      expect(result.first, {
        'insert': {'image': 'noo-attachment://x'},
      });
      expect(result.last, {'insert': '\n\nNext\n'});
    });

    test('converts legacy HTML instead of discarding it', () {
      final result = appendToContent('<p>Old <b>text</b></p>', text: 'New');
      final plain = ops(result)
          .map((op) => op['insert'])
          .whereType<String>()
          .join();
      expect(plain, contains('Old text'));
      expect(plain, endsWith('New\n'));
    });

    test('always produces a document the editor can open', () {
      for (final result in [
        appendToContent(null),
        appendToContent('[{"insert":"no newline"}]', text: 'x'),
        appendToContent('not json, not html', imageSources: ['noo-attachment://a']),
      ]) {
        expect(
          () => Document.fromJson(ops(result)),
          returnsNormally,
          reason: result,
        );
      }
    });
  });

  group('titleForShare', () {
    test('prefers the subject, then the first line of text, then the file', () {
      expect(titleForShare(subject: 'Page', text: 'https://x'), 'Page');
      expect(titleForShare(text: '\n  First line \nsecond'), 'First line');
      expect(titleForShare(text: '   ', fallback: 'photo.jpg'), 'photo.jpg');
      expect(titleForShare(), '');
    });

    test('keeps a long title to one reasonable line', () {
      final title = titleForShare(text: 'x' * 200);
      expect(title.length, 80);
      expect(title, endsWith('…'));
    });
  });
}
