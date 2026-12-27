import 'package:flutter_test/flutter_test.dart';
import 'package:noo/data/services/publish/publication_renderer.dart';

String render(List<Map<String, dynamic>> ops,
    {Map<String, String> images = const {}, Map<String, String> anchors = const {}, int shift = 0}) {
  return DeltaHtmlRenderer(
    imageUrl: (s) => images[s],
    noteAnchor: (w) => anchors[w],
    headingShift: shift,
  ).render(ops);
}

Map<String, dynamic> t(String text, [Map<String, dynamic>? attrs]) =>
    {'insert': text, 'attributes': ?attrs};

void main() {
  test('escapes text and keeps blank lines', () {
    final html = render([t('a <b> & "c"\n\nd\n')]);
    expect(html, contains('<p>a &lt;b&gt; &amp; &quot;c&quot;</p>'));
    expect(html, contains('<p><br></p>'));
    expect(html, contains('<p>d</p>'));
  });

  test('inline formatting', () {
    final html = render([
      t('bold', {'bold': true}),
      t(' '),
      t('it', {'italic': true, 'underline': true}),
      t(' '),
      t('x', {'code': true}),
      t('\n'),
    ]);
    expect(html, contains('<strong>bold</strong>'));
    expect(html, contains('<u><em>it</em></u>'));
    expect(html, contains('<code>x</code>'));
  });

  test('colours, fonts and sizes become sanitised styles', () {
    final html = render([
      t('c', {'color': '#FFFF0000', 'background': '#80112233', 'size': '20'}),
      t('m', {'font': 'Source Code Pro'}),
      t('bad', {'color': 'red;background:url(x)', 'font': 'x;y'}),
      t('\n'),
    ]);
    expect(html, contains('color: #ff0000'));
    expect(html, contains('background-color: rgba(17, 34, 51, 0.50)'));
    expect(html, contains('font-size: 20px'));
    expect(html, contains('monospace'));
    expect(html, isNot(contains('url(')));
    expect(html, contains('>bad<'));
  });

  test('links: web kept, scripts dropped, note links to anchors or plain', () {
    final html = render([
      t('web', {'link': 'https://example.com/a?b=1&c=2'}),
      t('js', {'link': 'javascript:alert(1)'}),
      t('in', {'link': 'noo-task://w-in'}),
      t('out', {'link': 'noo-task://w-out'}),
      t('bare', {'link': 'example.org'}),
      t('\n'),
    ], anchors: {'w-in': 'n2'});
    expect(html, contains('href="https://example.com/a?b=1&amp;c=2"'));
    expect(html, isNot(contains('javascript')));
    expect(html, contains('<a href="#n2">in</a>'));
    expect(html, isNot(contains('w-out')));
    expect(html, contains('out'));
    expect(html, contains('href="https://example.org"'));
  });

  test('headers shift below the note heading', () {
    final html = render([t('Title'), t('\n', {'header': 1})], shift: 1);
    expect(html, contains('<h2>Title</h2>'));
  });

  test('lists nest by indent and switch kind', () {
    final html = render([
      t('one'), t('\n', {'list': 'bullet'}),
      t('sub'), t('\n', {'list': 'bullet', 'indent': 1}),
      t('two'), t('\n', {'list': 'bullet'}),
      t('first'), t('\n', {'list': 'ordered'}),
      t('done'), t('\n', {'list': 'checked'}),
      t('after\n'),
    ]);
    expect(html, contains('<ul><li>one<ul><li>sub</li></ul>\n</li>\n<li>two</li></ul>'));
    expect(html, contains('<ol><li>first</li></ol>'));
    expect(html, contains('<ul class="checklist"><li class="done"><input type="checkbox" disabled checked> done'));
    expect(html, contains('<p>after</p>'));
    // Balanced.
    expect('<ul'.allMatches(html).length, '</ul>'.allMatches(html).length);
    expect('<li'.allMatches(html).length, '</li>'.allMatches(html).length);
  });

  test('code block lines group into one pre, unformatted', () {
    final html = render([
      t('a < b', {'bold': true}), t('\n', {'code-block': true}),
      t('  c'), t('\n', {'code-block': true}),
      t('x\n'),
    ]);
    expect(html, contains('<pre><code>a &lt; b\n  c</code></pre>'));
    expect(html, isNot(contains('<strong>')));
  });

  test('quotes group, indent and alignment are styled', () {
    final html = render([
      t('q1'), t('\n', {'blockquote': true}),
      t('q2'), t('\n', {'blockquote': true}),
      t('mid'), t('\n', {'align': 'center', 'indent': 2}),
    ]);
    expect(html, contains('<blockquote><p>q1</p>\n<p>q2</p>\n</blockquote>'));
    expect(html, contains('<p style="text-align: center; margin-left: 4em">mid</p>'));
  });

  test('images resolve, keep their width, or are dropped', () {
    final html = render([
      {'insert': {'image': 'noo-attachment://img'}, 'attributes': {'style': 'width: 120px'}},
      {'insert': {'image': 'noo-attachment://gone'}},
      t('\n'),
    ], images: {'noo-attachment://img': 'a/abc'});
    expect(html, contains('<img src="a/abc" alt="" loading="lazy" style="width: 120px">'));
    expect(html, isNot(contains('gone')));
  });

  test('a slice without its final newline still renders', () {
    expect(render([t('partial')]), '<p>partial</p>\n');
  });

  test('legacy HTML content is parsed, not passed through', () {
    final ops = contentToOps('<p>Hello <b>world</b><script>alert(1)</script></p>');
    final html = render(ops);
    expect(html, contains('<strong>world</strong>'));
    expect(html, isNot(contains('<script')));
  });

  test('contentToOps reads Delta JSON and empty content', () {
    expect(contentToOps(null), isEmpty);
    expect(contentToOps('  '), isEmpty);
    expect(contentToOps('[{"insert":"x\\n"}]'), [
      {'insert': 'x\n'},
    ]);
  });
}
