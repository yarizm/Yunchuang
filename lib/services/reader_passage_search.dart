import '../models/reader_locator.dart';

typedef PassageChapter = ({int id, String title, String text});
typedef PassageMatch = ({String title, String excerpt, ReaderLocator locator});

/// Maintains only the first and three latest hits, even for very long books.
class ReadPassageSearch {
  ReadPassageSearch({required this.bookId, required String query})
    : _pattern = RegExp(RegExp.escape(query), caseSensitive: false);

  final int bookId;
  final RegExp _pattern;
  PassageMatch? first;
  final _recent = <PassageMatch>[];

  List<PassageMatch> get recent => List.unmodifiable(_recent.reversed);

  bool matches(String? text) => text != null && _pattern.hasMatch(text);

  /// Call in chapter order. Trim the final chapter before finding matches,
  /// generating excerpts, or recording adjacent context in a locator.
  void add(PassageChapter chapter, {int? readEnd}) {
    var end = (readEnd ?? chapter.text.length).clamp(0, chapter.text.length);
    end = _withoutSplitSurrogate(chapter.text, end);
    final readText = chapter.text.substring(0, end);
    final latestInChapter = <(int, int)>[];
    for (final m in _pattern.allMatches(readText)) {
      first ??= _match(chapter, readText, m.start, m.end);
      if (latestInChapter.length == 3) latestInChapter.removeAt(0);
      latestInChapter.add((m.start, m.end));
    }
    for (final (start, end) in latestInChapter) {
      if (_recent.length == 3) _recent.removeAt(0);
      _recent.add(_match(chapter, readText, start, end));
    }
  }

  PassageMatch _match(
    PassageChapter chapter,
    String text,
    int start,
    int end,
  ) => (
    title: chapter.title,
    excerpt: passageExcerpt(text, start, end),
    locator: passageLocator(bookId, chapter.id, text, start, end),
  );
}

int _withoutSplitSurrogate(String text, int offset) {
  if (offset > 0 && offset < text.length) {
    final unit = text.codeUnitAt(offset);
    if (unit >= 0xdc00 && unit <= 0xdfff) return offset - 1;
  }
  return offset;
}

String passageExcerpt(String text, int start, int end) {
  final left = _withoutSplitSurrogate(text, (start - 35).clamp(0, start));
  final right = _withoutSplitSurrogate(
    text,
    (end + 55).clamp(end, text.length),
  );
  final body = text.substring(left, right).replaceAll(RegExp(r'\s+'), ' ');
  return '${left > 0 ? '…' : ''}$body${right < text.length ? '…' : ''}';
}

ReaderLocator passageLocator(
  int bookId,
  int chapterId,
  String text,
  int start,
  int end,
) => ReaderLocator.fromJson({
  'bookId': bookId,
  'chapterId': chapterId,
  ...ReaderLocator.textAnchorJson(text, start, end),
});

/// Never picks the first random match for a source from an obsolete chapter.
/// A unique exact anchor can move between chapters. Repeated anchors need
/// uniquely corroborating adjacent context.
class StalePassageSearch {
  StalePassageSearch({
    required this.bookId,
    required this.exactAnchor,
    this.contextBefore,
    this.contextAfter,
    this.contextHash,
  });

  final int bookId;
  final String exactAnchor;
  final String? contextBefore;
  final String? contextAfter;
  final String? contextHash;
  int _count = 0;
  int _bestScore = 0;
  bool _tied = false;
  ReaderLocator? _best;

  ReaderLocator? get result {
    final expectsContext =
        (contextBefore?.trim().length ?? 0) >= 4 ||
        (contextAfter?.trim().length ?? 0) >= 4 ||
        contextHash != null;
    if (_tied) return null;
    if (_bestScore > 0) return _best;
    return _count == 1 && (!expectsContext || exactAnchor.length >= 12)
        ? _best
        : null;
  }

  bool get ambiguous => _count > 1 && result == null;

  void add(PassageChapter chapter) {
    if (exactAnchor.isEmpty) return;
    final pattern = RegExp(RegExp.escape(exactAnchor), caseSensitive: false);
    for (final m in pattern.allMatches(chapter.text)) {
      _count++;
      final score = _score(chapter.text, m.start, m.end);
      if (_best == null || score > _bestScore) {
        _bestScore = score;
        _best = passageLocator(
          bookId,
          chapter.id,
          chapter.text,
          m.start,
          m.end,
        );
        _tied = false;
      } else if (score == _bestScore) {
        _tied = true;
      }
    }
  }

  int _score(String text, int start, int end) {
    if (contextHash != null &&
        ReaderLocator.contextHashFor(text, start, end) == contextHash) {
      return 1000;
    }
    var score = 0;
    final before = contextBefore?.trimRight() ?? '';
    final after = contextAfter?.trimLeft() ?? '';
    if (before.length >= 4 &&
        text
            .substring((start - before.length - 16).clamp(0, start), start)
            .trimRight()
            .endsWith(before)) {
      score += before.length;
    }
    if (after.length >= 4 &&
        text
            .substring(end, (end + after.length + 16).clamp(end, text.length))
            .trimLeft()
            .startsWith(after)) {
      score += after.length;
    }
    return score;
  }
}
