import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yunchuang/models/html_text_document.dart';
import 'package:yunchuang/parsers/epub_parser.dart';

final _samplePng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
);

void main() {
  group('EpubParser.stripHtml', () {
    test('strips HTML tags and preserves text', () {
      expect(EpubParser.stripHtml('<p>Hello <b>world</b></p>'), 'Hello world');
    });

    test('strips nested HTML tags', () {
      expect(
        EpubParser.stripHtml('<div><p><em>nested</em> text</p></div>'),
        'nested text',
      );
    });

    test('decodes &amp; entity to &', () {
      expect(EpubParser.stripHtml('a &amp; b'), 'a & b');
    });

    test('decodes decimal and hexadecimal character references', () {
      expect(
        EpubParser.stripHtml('&#26041;&#28304; / &#x65B9;&#x6E90;'),
        '方源 / 方源',
      );
    });

    test('decodes &nbsp; entity to space', () {
      expect(EpubParser.stripHtml('a&nbsp;b'), 'a b');
    });

    test('decodes &lt; and &gt; entities', () {
      expect(EpubParser.stripHtml('1 &lt; 2 &gt; 0'), '1 < 2 > 0');
    });

    // 源码里的换行按 HTML 规则折成一个空格。Gutenberg 一类 EPUB 的 XHTML
    // 按固定宽度硬换行，之前把它当成换行，每一行都成了一段。
    test('source newlines inside a paragraph collapse to one space', () {
      expect(
        EpubParser.stripHtml('<p>said Miss Lucas. “I am going\nto open\n\n'
            'the instrument.”</p>'),
        'said Miss Lucas. “I am going to open the instrument.”',
      );
      expect(EpubParser.stripHtml('a\n\n\nb'), 'a b');
    });

    test('a newline between two CJK characters inserts nothing', () {
      expect(EpubParser.stripHtml('<p>此开卷第一回也。作者\n自云：因曾\n历过</p>'),
          '此开卷第一回也。作者自云：因曾历过');
      // 中英混排时保留空格，不然单词会粘在汉字上。
      expect(EpubParser.stripHtml('<p>Flutter\n框架</p>'), 'Flutter 框架');
      // 真正的空格（不是换行）照旧保留。
      expect(EpubParser.stripHtml('<p>中文 空格</p>'), '中文 空格');
    });

    test('pre keeps its newlines', () {
      expect(EpubParser.stripHtml('<pre>a\nb\n\nc</pre>'), 'a\nb\n\nc');
      expect(EpubParser.stripHtml('<pre>x\ny</pre><p>m\nn</p>'), 'x\ny\n\nm n');
    });

    test('preserves readable block boundaries and line breaks', () {
      expect(
        EpubParser.stripHtml('<p>第一段</p><p>第二段<br>下一行</p>'),
        '第一段\n\n第二段\n下一行',
      );
    });

    test('omits non-visible script style and template content', () {
      expect(
        EpubParser.stripHtml(
          '<style>.hidden{}</style><p>正文</p>'
          '<script>ignore()</script><template>隐藏模板</template>',
        ),
        '正文',
      );
    });

    test('batch stripping preserves order through the isolate path', () async {
      final result = await EpubParser.stripHtmlBatch(
        [
          '<p>&#31532;&#19968;&#31456;</p>',
          '<p>第二章<br>正文</p>',
        ],
        isolateThresholdChars: 0,
      );

      expect(result, ['第一章', '第二章\n正文']);
    });

    test('trims leading and trailing whitespace', () {
      expect(EpubParser.stripHtml('  <p>hello</p>  '), 'hello');
    });

    test('handles empty string', () {
      expect(EpubParser.stripHtml(''), '');
    });

    test('handles string with only tags', () {
      expect(EpubParser.stripHtml('<br/><hr/>'), '');
    });
  });

  group('EpubParser.resolveChapterHref', () {
    const chapterFiles = [
      'OEBPS/Text/chapter-1.xhtml',
      'OEBPS/Text/chapter-2.xhtml',
      'OEBPS/Notes/notes.xhtml',
    ];

    test('resolves same-chapter fragments without a file lookup', () {
      final target = EpubParser.resolveChapterHref(
        chapterFiles,
        1,
        '#section%202',
      );

      expect(target?.chapterIndex, 1);
      expect(target?.anchor, 'section 2');
    });

    test('resolves relative cross-chapter paths and anchors', () {
      final target = EpubParser.resolveChapterHref(
        chapterFiles,
        0,
        '../Notes/notes.xhtml#fn-12',
      );

      expect(target?.chapterIndex, 2);
      expect(target?.anchor, 'fn-12');
    });

    test('rejects external and ambiguous missing targets', () {
      expect(
        EpubParser.resolveChapterHref(
          chapterFiles,
          0,
          'https://example.com/note',
        ),
        isNull,
      );
      expect(
        EpubParser.resolveChapterHref(
          chapterFiles,
          0,
          'missing.xhtml#note',
        ),
        isNull,
      );
    });
  });

  group('EpubParser SubChapters, EPUB 3 nav, and images', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('epub_parser_full_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    ArchiveFile utf8Entry(String name, String text) {
      final encoded = utf8.encode(text);
      return ArchiveFile(name, encoded.length, encoded);
    }

    test(
        'extracts nested SubChapters, deduplicates same-file anchors, and includes spine footnotes',
        () async {
      const container = '''<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>''';
      const opf = '''<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="uid">urn:uuid:subchapters</dc:identifier>
    <dc:title>多卷测试书</dc:title>
    <dc:creator>作者甲</dc:creator>
  </metadata>
  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="cover_page" href="Text/cover.xhtml" media-type="application/xhtml+xml"/>
    <item id="vol1" href="Text/vol1.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch1" href="Text/ch1.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch2" href="Text/ch2.xhtml" media-type="application/xhtml+xml"/>
    <item id="notes" href="Notes/notes.xhtml" media-type="application/xhtml+xml"/>
    <item id="pic1" href="Images/pic1.png" media-type="image/png"/>
  </manifest>
  <spine toc="ncx">
    <itemref idref="cover_page"/>
    <itemref idref="vol1"/>
    <itemref idref="ch1"/>
    <itemref idref="ch2"/>
    <itemref idref="notes"/>
  </spine>
</package>''';
      const ncx = '''<?xml version="1.0" encoding="UTF-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <head><meta name="dtb:uid" content="urn:uuid:subchapters"/></head>
  <docTitle><text>多卷测试书</text></docTitle>
  <navMap>
    <navPoint id="v1" playOrder="1">
      <navLabel><text>第一卷</text></navLabel>
      <content src="Text/vol1.xhtml"/>
      <navPoint id="c1" playOrder="2">
        <navLabel><text>第一章</text></navLabel>
        <content src="Text/ch1.xhtml"/>
        <navPoint id="c1s1" playOrder="3">
          <navLabel><text>第一节</text></navLabel>
          <content src="Text/ch1.xhtml#sec1"/>
        </navPoint>
      </navPoint>
      <navPoint id="c2" playOrder="4">
        <navLabel><text>第二章</text></navLabel>
        <content src="Text/ch2.xhtml"/>
      </navPoint>
    </navPoint>
  </navMap>
</ncx>''';

      final archive = Archive()
        ..addFile(utf8Entry('mimetype', 'application/epub+zip'))
        ..addFile(utf8Entry('META-INF/container.xml', container))
        ..addFile(utf8Entry('OEBPS/content.opf', opf))
        ..addFile(utf8Entry('OEBPS/toc.ncx', ncx))
        ..addFile(utf8Entry(
          'OEBPS/Text/cover.xhtml',
          '<html><body><img src="../Images/pic1.png"/></body></html>',
        ))
        ..addFile(utf8Entry(
          'OEBPS/Text/vol1.xhtml',
          '<html><body><h1>第一卷导言</h1></body></html>',
        ))
        ..addFile(utf8Entry(
          'OEBPS/Text/ch1.xhtml',
          '<html><body><p>第一章正文<img src="../Images/pic1.png"/></p><p id="sec1">第一节内容</p></body></html>',
        ))
        ..addFile(utf8Entry(
          'OEBPS/Text/ch2.xhtml',
          '<html><body><p>第二章正文<a href="../Notes/notes.xhtml#fn1">[1]</a></p></body></html>',
        ))
        ..addFile(utf8Entry(
          'OEBPS/Notes/notes.xhtml',
          '<html><head><title>注释</title></head><body><aside id="fn1">尾注一</aside></body></html>',
        ))
        ..addFile(ArchiveFile(
          'OEBPS/Images/pic1.png',
          _samplePng.length,
          _samplePng,
        ));

      final epubFile = File('${tempDir.path}/multi_vol.epub');
      await epubFile.writeAsBytes(ZipEncoder().encode(archive)!, flush: true);

      final parsed = await EpubParser.parseFile(epubFile.path);
      final fileNames = await EpubParser.readChapterFileNames(epubFile.path);

      expect(parsed.metadata.title, '多卷测试书');
      expect(
        parsed.chapters.map((c) => c.title).toList(),
        ['第一卷', '第一章', '第二章', '注释'],
      );
      expect(fileNames, [
        'Text/vol1.xhtml',
        'Text/ch1.xhtml',
        'Text/ch2.xhtml',
        'Notes/notes.xhtml',
      ]);

      final resolvedNote = EpubParser.resolveChapterHref(
        fileNames,
        2,
        '../Notes/notes.xhtml#fn1',
      );
      expect(resolvedNote?.chapterIndex, 3);
      expect(resolvedNote?.anchor, 'fn1');

      final imageBytes = await EpubParser.loadImageBytes(
        epubFile.path,
        chapterFileName: fileNames[1],
        imageSrc: '../Images/pic1.png',
      );
      expect(imageBytes, _samplePng);
    });

    test(
        'parses pure EPUB 3 without toc.ncx including nested subfolder nav and span volume headers',
        () async {
      const container = '''<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="EPUB/package.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>''';
      const opf = '''<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="uid">urn:uuid:epub3-pure</dc:identifier>
    <dc:title>Pure EPUB 3</dc:title>
    <dc:creator>Author B</dc:creator>
  </metadata>
  <manifest>
    <item id="nav" href="nav/toc.xhtml" media-type="application/xhtml+xml" properties="nav scripted"/>
    <item id="c1" href="xhtml/c1.xhtml" media-type="application/xhtml+xml"/>
    <item id="c2" href="xhtml/c2.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine>
    <itemref idref="nav" linear="no"/>
    <itemref idref="c1"/>
    <itemref idref="c2"/>
  </spine>
</package>''';
      const nav =
          '''<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<head><title>目录</title></head>
<body>
  <nav epub:type="toc">
    <div>
      <ol>
        <li>
          <span>卷一</span>
          <ol>
            <li><a href="../xhtml/c1.xhtml">序章</a></li>
            <li><a href="../xhtml/c2.xhtml">正文第一章</a></li>
          </ol>
        </li>
      </ol>
    </div>
  </nav>
</body>
</html>''';

      final archive = Archive()
        ..addFile(utf8Entry('mimetype', 'application/epub+zip'))
        ..addFile(utf8Entry('META-INF/container.xml', container))
        ..addFile(utf8Entry('EPUB/package.opf', opf))
        ..addFile(utf8Entry('EPUB/nav/toc.xhtml', nav))
        ..addFile(utf8Entry(
            'EPUB/xhtml/c1.xhtml', '<html><body><p>序章内容</p></body></html>'))
        ..addFile(utf8Entry(
            'EPUB/xhtml/c2.xhtml', '<html><body><p>第一章内容</p></body></html>'));

      final epubFile = File('${tempDir.path}/pure_epub3.epub');
      await epubFile.writeAsBytes(ZipEncoder().encode(archive)!, flush: true);

      final parsed = await EpubParser.parseFile(epubFile.path);
      final fileNames = await EpubParser.readChapterFileNames(epubFile.path);

      expect(parsed.metadata.title, 'Pure EPUB 3');
      expect(parsed.metadata.author, 'Author B');
      expect(parsed.chapters.map((c) => c.title).toList(), ['序章', '正文第一章']);
      expect(fileNames, ['xhtml/c1.xhtml', 'xhtml/c2.xhtml']);
    });

    test(
        'img and svg image tags expose imageSrc without changing plainText offsets',
        () {
      const html = '<p>前文<img src="images/a.png" alt="图一"/>中段</p>'
          '<svg xmlns="http://www.w3.org/2000/svg"><image xlink:href="images/b.jpg"/></svg>'
          '<p>后文</p>';
      final doc = parseHtmlTextDocument(html);
      expect(doc.plainText, '前文[图片]中段\n\n[图片]\n\n后文');
      final imageSegments =
          doc.segments.where((s) => s.imageSrc != null).toList();
      expect(imageSegments.map((s) => s.imageSrc), [
        'images/a.png',
        'images/b.jpg',
      ]);
      expect(imageSegments.first.imageAlt, '图一');
    });
  });
}
