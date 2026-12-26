import 'dart:io';
import 'dart:isolate';

import 'package:syncfusion_flutter_pdf/pdf.dart';

import 'txt_parser.dart';

/// Parses PDF files into metadata and page-based chapters.
///
/// Uses `syncfusion_flutter_pdf` to extract metadata, native PDF outlines
/// (bookmarks), and per-page text. Heavy PDF parsing/extraction is offloaded
/// to background isolates so the UI thread stays responsive.
class PdfParser {
  /// Parse PDF file and return metadata + page-based chapters.
  static Future<({ParsedMetadata metadata, List<ParsedChapter> chapters})>
      parseFile(String filePath, {bool extractText = true}) async {
    final bytes = await File(filePath).readAsBytes();
    final document = PdfDocument(inputBytes: bytes);

    try {
      var infoTitle = '';
      var infoAuthor = '';
      try {
        infoTitle = _safeTrim(document.documentInformation.title);
        infoAuthor = _safeTrim(document.documentInformation.author);
      } catch (_) {
        // 畸形 Info 字典或损坏 trailer 不阻塞 PDF 导入。
      }
      final title =
          infoTitle.isNotEmpty ? infoTitle : _filenameWithoutExt(filePath);
      final author = infoAuthor;

      final count = document.pages.count;
      final outlineByPage = _extractOutlineTitles(document);
      final chapters = <ParsedChapter>[];
      final extractor = extractText ? PdfTextExtractor(document) : null;

      for (var i = 0; i < count; i++) {
        var content = '';
        try {
          if (extractor != null) {
            content = extractor.extractText(startPageIndex: i, endPageIndex: i);
          }
        } catch (e) {
          content = '提取文本失败: $e';
        }

        final outlineTitle = outlineByPage[i];
        final chapterTitle = outlineTitle != null && outlineTitle.isNotEmpty
            ? '第 ${i + 1} 页 · $outlineTitle'
            : '第 ${i + 1} 页';

        chapters.add(
          ParsedChapter(
            title: chapterTitle,
            content: content,
            sortOrder: i,
          ),
        );
      }

      return (
        metadata: ParsedMetadata(
          title: title,
          author: author,
        ),
        chapters: chapters,
      );
    } finally {
      document.dispose();
    }
  }

  static Future<String> extractPageText(String filePath, int pageIndex) async {
    final pages = await extractPageTexts(filePath, [pageIndex]);
    return pages[pageIndex] ?? '';
  }

  /// Extract text for multiple pages in a background isolate while opening the
  /// PDF only once.
  static Future<Map<int, String>> extractPageTexts(
    String filePath,
    Iterable<int> pageIndices,
  ) async {
    final requested = pageIndices.toSet().toList(growable: false);
    if (requested.isEmpty) return const {};
    return Isolate.run(() => _extractPageTextsSync(filePath, requested));
  }

  static Map<int, String> _extractPageTextsSync(
    String filePath,
    List<int> pageIndices,
  ) {
    final bytes = File(filePath).readAsBytesSync();
    final document = PdfDocument(inputBytes: bytes);
    try {
      final extractor = PdfTextExtractor(document);
      final result = <int, String>{};
      for (final pageIndex in pageIndices) {
        if (pageIndex < 0 || pageIndex >= document.pages.count) {
          result[pageIndex] = '';
          continue;
        }
        result[pageIndex] = extractor.extractText(
          startPageIndex: pageIndex,
          endPageIndex: pageIndex,
        );
      }
      return result;
    } finally {
      document.dispose();
    }
  }

  static const _maxOutlineNodes = 5000;

  /// 遍历 PDF 内置书签树，按 0-based 页码收集每页首个非空大纲标题。
  /// 损坏或非标准大纲不阻塞整本书导入。
  static Map<int, String> _extractOutlineTitles(PdfDocument document) {
    final titlesByPage = <int, String>{};
    try {
      final visited = [0];
      _walkBookmarks(
        document.bookmarks,
        document,
        titlesByPage,
        depth: 0,
        visited: visited,
      );
    } catch (_) {
      // Malformed outline trees must not fail PDF import.
    }
    return titlesByPage;
  }

  static void _walkBookmarks(
    PdfBookmarkBase parent,
    PdfDocument document,
    Map<int, String> titlesByPage, {
    required int depth,
    required List<int> visited,
  }) {
    if (depth > 16 || visited[0] >= _maxOutlineNodes) return;
    final count = parent.count;
    for (var i = 0; i < count; i++) {
      if (visited[0] >= _maxOutlineNodes) return;
      visited[0]++;
      final bookmark = parent[i];
      final title = _safeTrim(bookmark.title);
      if (title.isNotEmpty) {
        final page = bookmark.destination?.page;
        if (page != null) {
          final pageIndex = document.pages.indexOf(page);
          if (pageIndex >= 0) {
            titlesByPage.putIfAbsent(pageIndex, () => title);
          }
        }
      }
      if (bookmark.count > 0) {
        _walkBookmarks(
          bookmark,
          document,
          titlesByPage,
          depth: depth + 1,
          visited: visited,
        );
      }
    }
  }

  static String _safeTrim(String value) =>
      value.replaceAll(RegExp(r'\s+'), ' ').trim();

  static String _filenameWithoutExt(String path) {
    final name = path.split(Platform.pathSeparator).last;
    final dotIndex = name.lastIndexOf('.');
    return dotIndex > 0 ? name.substring(0, dotIndex) : name;
  }
}
