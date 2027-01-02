import 'package:flutter/widgets.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noo/presentation/widgets/task_editor/editor_url.dart';

/// Which URL, if any, the editor's Copy URL / Open URL act on.
void main() {
  String? at(List<Map<String, dynamic>> ops, int start, [int? end]) =>
      urlAtSelection(
        Document.fromJson(ops),
        TextSelection(baseOffset: start, extentOffset: end ?? start),
      );

  /// The URL at the first [marker] in [text].
  String? inText(String text, String marker) => at([
        {'insert': '$text\n'},
      ], text.indexOf(marker));

  test('a URL in the text, from its first character to behind its last', () {
    const ops = [
      {'insert': 'first\nsee https://a.io/x now\n'},
    ];
    expect(at(ops, 9), isNull);
    expect(at(ops, 10), 'https://a.io/x');
    expect(at(ops, 24), 'https://a.io/x');
    expect(at(ops, 25), isNull);
  });

  test('a selection has to lie within the URL', () {
    const ops = [
      {'insert': 'see https://a.io/x now\nnext\n'},
    ];
    expect(at(ops, 12, 16), 'https://a.io/x');
    expect(at(ops, 0, 16), isNull);
    expect(at(ops, 12, 25), isNull);
  });

  test('punctuation around the URL is not part of it', () {
    expect(inText('Go to https://a.io/x.', 'a.io'), 'https://a.io/x');
    expect(inText('(see https://a.io/x),', 'a.io'), 'https://a.io/x');
    expect(inText('https://a.io/Dart_(lang)', 'a.io'),
        'https://a.io/Dart_(lang)');
    expect(inText('請看https://a.io/x。謝謝', 'a.io'), 'https://a.io/x');
  });

  test('addresses without ://, and text that only looks like one', () {
    expect(inText('mail mailto:me@a.io', 'me@'), 'mailto:me@a.io');
    expect(inText('at www.a.io today', 'a.io'), 'www.a.io');
    expect(inText('Name: value', 'value'), isNull);
  });

  test('a link gives its target, not its text, across formatting', () {
    const ops = [
      {'insert': 'see '},
      {
        'insert': 'the ',
        'attributes': {'link': 'https://a.io/x'},
      },
      {
        'insert': 'page',
        'attributes': {'link': 'https://a.io/x', 'bold': true},
      },
      {'insert': ' now\n'},
    ];
    expect(at(ops, 2), isNull);
    expect(at(ops, 5), 'https://a.io/x');
    expect(at(ops, 5, 11), 'https://a.io/x');
    expect(at(ops, 14), isNull);
  });

  test('a link to another note is not a URL', () {
    expect(
      at([
        {
          'insert': 'Report',
          'attributes': {'link': 'noo-task://abc'},
        },
        {'insert': '\n'},
      ], 3),
      isNull,
    );
  });

  test('text right behind an image is measured correctly', () {
    expect(
      at([
        {
          'insert': {'image': 'noo-attachment://x'},
        },
        {'insert': 'https://a.io/x\n'},
      ], 15),
      'https://a.io/x',
    );
  });

  test('a host without a scheme opens over https', () {
    expect(launchableUrl('www.a.io'), 'https://www.a.io');
    expect(launchableUrl('localhost:8080'), 'https://localhost:8080');
    expect(launchableUrl('http://a.io'), 'http://a.io');
    expect(launchableUrl('mailto:me@a.io'), 'mailto:me@a.io');
  });
}
