import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';

import '../database/app_database.dart';
import '../database/daos/book_dao.dart';
import '../database/daos/note_dao.dart';
import '../database/daos/progress_dao.dart';
import 'webdav_service.dart';

DateTime _truncateToUtcSeconds(DateTime value) {
  final utc = value.toUtc();
  return DateTime.fromMillisecondsSinceEpoch(
    (utc.millisecondsSinceEpoch ~/ 1000) * 1000,
    isUtc: true,
  );
}

/// 轻量跨端同步结果摘要。
class ReadingStateSyncResult {
  final int matchedBooks;
  final int totalRemoteBooks;
  final int progressUpdated;
  final int notesImported;
  final int notesUpdated;

  const ReadingStateSyncResult({
    required this.matchedBooks,
    required this.totalRemoteBooks,
    required this.progressUpdated,
    required this.notesImported,
    required this.notesUpdated,
  });

  String get summary {
    if (matchedBooks == 0) {
      return '同步完成：本机暂无可按校验和匹配的书籍';
    }
    final changes = <String>[
      if (progressUpdated > 0) '更新 $progressUpdated 本进度',
      if (notesImported > 0) '导入 $notesImported 条笔记/划线',
      if (notesUpdated > 0) '更新 $notesUpdated 条笔记',
    ];
    if (changes.isEmpty) {
      return '同步完成：已对齐 $matchedBooks 本书的状态';
    }
    return '同步完成（$matchedBooks 本书）：${changes.join('，')}';
  }
}

class SyncedProgress {
  final int? chapterSortOrder;
  final String? chapterTitle;
  final double positionInChapter;
  final double percentage;
  final int totalReadingSeconds;
  final DateTime lastReadAt;

  const SyncedProgress({
    required this.chapterSortOrder,
    required this.chapterTitle,
    required this.positionInChapter,
    required this.percentage,
    required this.totalReadingSeconds,
    required this.lastReadAt,
  });

  Map<String, dynamic> toJson() => {
        if (chapterSortOrder != null) 'chapterSortOrder': chapterSortOrder,
        if (chapterTitle != null) 'chapterTitle': chapterTitle,
        'positionInChapter': positionInChapter,
        'percentage': percentage,
        'totalReadingSeconds': totalReadingSeconds,
        'lastReadAt': lastReadAt.toUtc().toIso8601String(),
      };

  static SyncedProgress? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final lastReadRaw = raw['lastReadAt'];
    final parsedLastReadAt =
        lastReadRaw is String ? DateTime.tryParse(lastReadRaw) : null;
    if (parsedLastReadAt == null) return null;
    final lastReadAt = _truncateToUtcSeconds(parsedLastReadAt);

    double clampUnit(Object? value) {
      if (value is! num || !value.isFinite) return 0.0;
      return value.toDouble().clamp(0.0, 1.0);
    }

    final sortRaw = raw['chapterSortOrder'];
    final secondsRaw = raw['totalReadingSeconds'];
    return SyncedProgress(
      chapterSortOrder: sortRaw is num ? sortRaw.toInt() : null,
      chapterTitle: raw['chapterTitle'] is String
          ? (raw['chapterTitle'] as String).trim()
          : null,
      positionInChapter: clampUnit(raw['positionInChapter']),
      percentage: clampUnit(raw['percentage']),
      totalReadingSeconds:
          secondsRaw is num && secondsRaw > 0 ? secondsRaw.toInt() : 0,
      lastReadAt: lastReadAt,
    );
  }
}

class SyncedNote {
  final String key;
  final String type;
  final int? chapterSortOrder;
  final String? chapterTitle;
  final String? selectedText;
  final String? content;
  final int? pageNumber;
  final int? positionStart;
  final int? positionEnd;
  final DateTime createdAt;
  final DateTime updatedAt;

  const SyncedNote({
    required this.key,
    required this.type,
    required this.chapterSortOrder,
    required this.chapterTitle,
    required this.selectedText,
    required this.content,
    required this.pageNumber,
    required this.positionStart,
    required this.positionEnd,
    required this.createdAt,
    required this.updatedAt,
  });

  Map<String, dynamic> toJson() => {
        'key': key,
        'type': type,
        if (chapterSortOrder != null) 'chapterSortOrder': chapterSortOrder,
        if (chapterTitle != null) 'chapterTitle': chapterTitle,
        if (selectedText != null) 'selectedText': selectedText,
        if (content != null) 'content': content,
        if (pageNumber != null) 'pageNumber': pageNumber,
        if (positionStart != null) 'positionStart': positionStart,
        if (positionEnd != null) 'positionEnd': positionEnd,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'updatedAt': updatedAt.toUtc().toIso8601String(),
      };

  static SyncedNote? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final createdRaw = raw['createdAt'];
    final updatedRaw = raw['updatedAt'];
    final parsedCreatedAt =
        createdRaw is String ? DateTime.tryParse(createdRaw) : null;
    final parsedUpdatedAt =
        updatedRaw is String ? DateTime.tryParse(updatedRaw) : null;
    if (parsedCreatedAt == null || parsedUpdatedAt == null) return null;
    final createdAt = _truncateToUtcSeconds(parsedCreatedAt);
    final updatedAt = _truncateToUtcSeconds(parsedUpdatedAt);

    final typeRaw = raw['type'];
    final type = typeRaw is String &&
            (typeRaw == 'note' ||
                typeRaw == 'highlight' ||
                typeRaw == 'bookmark')
        ? typeRaw
        : 'note';
    final sortRaw = raw['chapterSortOrder'];
    final pageRaw = raw['pageNumber'];
    final startRaw = raw['positionStart'];
    final endRaw = raw['positionEnd'];
    final selectedText =
        raw['selectedText'] is String ? raw['selectedText'] as String : null;
    final content = raw['content'] is String ? raw['content'] as String : null;
    final chapterSortOrder = sortRaw is num ? sortRaw.toInt() : null;
    final positionStart = startRaw is num ? startRaw.toInt() : null;
    final positionEnd = endRaw is num ? endRaw.toInt() : null;
    // 始终按规范字段重新计算指纹键，而非盲信 JSON 中持久化的 key：
    // 这样在指纹规则演进（例如旧版独立笔记升级）或远端文件被外部工具修改时，
    // 仍能与本机数据库推导出的键完全对齐，不会反复重复导入。
    final key = ReadingStateSyncService.noteSyncKey(
      type: type,
      chapterSortOrder: chapterSortOrder,
      positionStart: positionStart,
      positionEnd: positionEnd,
      selectedText: selectedText,
      createdAt: createdAt,
    );
    return SyncedNote(
      key: key,
      type: type,
      chapterSortOrder: chapterSortOrder,
      chapterTitle:
          raw['chapterTitle'] is String ? raw['chapterTitle'] as String : null,
      selectedText: selectedText,
      content: content,
      pageNumber: pageRaw is num ? pageRaw.toInt() : null,
      positionStart: positionStart,
      positionEnd: positionEnd,
      createdAt: createdAt,
      updatedAt: updatedAt,
    );
  }
}

class SyncedBookState {
  final String title;
  final String? readingStatus;
  final SyncedProgress? progress;
  final List<SyncedNote> notes;

  const SyncedBookState({
    required this.title,
    required this.readingStatus,
    required this.progress,
    required this.notes,
  });

  Map<String, dynamic> toJson() => {
        'title': title,
        if (readingStatus != null) 'readingStatus': readingStatus,
        if (progress != null) 'progress': progress!.toJson(),
        'notes': [for (final note in notes) note.toJson()],
      };

  static SyncedBookState? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final title = raw['title'] is String ? raw['title'] as String : '';
    final status =
        raw['readingStatus'] is String ? raw['readingStatus'] as String : null;
    final progress = SyncedProgress.fromJson(raw['progress']);
    final rawNotes = raw['notes'];
    final notes = <SyncedNote>[
      if (rawNotes is List)
        for (final item in rawNotes)
          if (SyncedNote.fromJson(item) case final SyncedNote note) note,
    ];
    return SyncedBookState(
      title: title,
      readingStatus: status,
      progress: progress,
      notes: notes,
    );
  }
}

/// 基于 `books.fileHash` 的轻量跨端同步：只在 WebDAV 读写一份几 KB 的
/// `reading_state.json`，不传输电子书原文件与词典，适合桌面与移动端接力阅读。
class ReadingStateSyncService {
  static const remoteFileName = 'reading_state.json';
  static const formatVersion = 1;

  final WebDavService _webDav;
  final BookDao _bookDao;
  final ProgressDao _progressDao;
  final NoteDao _noteDao;
  final DateTime Function() _now;

  ReadingStateSyncService({
    required WebDavService webDav,
    required BookDao bookDao,
    required ProgressDao progressDao,
    required NoteDao noteDao,
    DateTime Function()? now,
  })  : _webDav = webDav,
        _bookDao = bookDao,
        _progressDao = progressDao,
        _noteDao = noteDao,
        _now = now ?? DateTime.now;

  /// 为笔记/划线/书签生成跨设备稳定的指纹键。
  ///
  /// 划线（highlight）和批注（note）共用同一位置前缀 `an|`：如果一端划线、另一端
  /// 补充了批注使类型升级为 `note`，两端仍能识别为同一条记录并按 `updatedAt` 合并。
  /// 无引用且无起止位置的独立笔记改用 `sn|` + 创建秒级时间戳区分，避免同章或全书多条
  /// 独立笔记相互碰撞覆盖。
  static String noteSyncKey({
    required String type,
    required int? chapterSortOrder,
    required int? positionStart,
    required int? positionEnd,
    required String? selectedText,
    DateTime? createdAt,
  }) {
    if (type == 'bookmark') {
      return 'bm|${chapterSortOrder ?? -1}|${positionStart ?? -1}';
    }
    final normalizedQuote = (selectedText ?? '').trim();
    if (normalizedQuote.isEmpty &&
        positionStart == null &&
        positionEnd == null) {
      final createdSeconds = createdAt == null
          ? 0
          : createdAt.toUtc().millisecondsSinceEpoch ~/ 1000;
      return 'sn|${chapterSortOrder ?? -1}|$createdSeconds';
    }
    final quoteHash = normalizedQuote.isEmpty
        ? '0'
        : sha256
            .convert(utf8.encode(normalizedQuote))
            .toString()
            .substring(0, 16);
    return 'an|${chapterSortOrder ?? -1}|${positionStart ?? -1}|'
        '${positionEnd ?? -1}|$quoteHash';
  }

  Future<ReadingStateSyncResult> sync(WebDavConfig config) async {
    if (!config.isComplete) {
      throw const WebDavException('请先填写服务器地址与用户名');
    }

    final remoteText = await _webDav.readTextFile(config, remoteFileName);
    final remoteBooks = _decodeRemoteBooks(remoteText);
    final mergedBooks = Map<String, SyncedBookState>.from(remoteBooks);

    final localBooks = await _bookDao.getAllBooks();
    var matchedBooks = 0;
    var progressUpdated = 0;
    var notesImported = 0;
    var notesUpdated = 0;

    for (final book in localBooks) {
      final hash = await _ensureBookHash(book);
      if (hash == null || hash.isEmpty) continue;
      matchedBooks++;

      final remoteState = remoteBooks[hash];
      final chapters = await _bookDao.getChapterSummariesForBook(book.id);
      final chapterById = {for (final c in chapters) c.id: c};
      final chapterBySortOrder = {for (final c in chapters) c.sortOrder: c};
      final chapterByTitle = <String, Chapter>{};
      for (final c in chapters) {
        chapterByTitle.putIfAbsent(c.title.trim(), () => c);
      }

      Chapter? resolveLocalChapter(int? sortOrder, String? title) {
        final trimmedTitle = title?.trim();
        if (sortOrder != null) {
          final byOrder = chapterBySortOrder[sortOrder];
          if (byOrder != null) {
            if (trimmedTitle == null ||
                trimmedTitle.isEmpty ||
                byOrder.title.trim() == trimmedTitle) {
              return byOrder;
            }
            final byTitle = chapterByTitle[trimmedTitle];
            return byTitle ?? byOrder;
          }
        }
        if (trimmedTitle != null && trimmedTitle.isNotEmpty) {
          final byTitle = chapterByTitle[trimmedTitle];
          if (byTitle != null) return byTitle;
        }
        if (chapters.isEmpty) return null;
        if (sortOrder != null) {
          final clamped = sortOrder.clamp(0, chapters.length - 1).toInt();
          return chapters[clamped];
        }
        return null;
      }

      // 1. 合并阅读进度：lastReadAt 较新的一方决定章与章内位置；累计阅读秒数取 max。
      final localProgressRow = await _progressDao.getProgress(book.id);
      final localProgress = localProgressRow == null
          ? null
          : SyncedProgress(
              chapterSortOrder: localProgressRow.chapterId == null
                  ? null
                  : chapterById[localProgressRow.chapterId!]?.sortOrder,
              chapterTitle: localProgressRow.chapterId == null
                  ? null
                  : chapterById[localProgressRow.chapterId!]?.title,
              positionInChapter: localProgressRow.positionInChapter,
              percentage: localProgressRow.percentage,
              totalReadingSeconds: localProgressRow.totalReadingSeconds,
              lastReadAt: _truncateToUtcSeconds(localProgressRow.lastReadAt),
            );

      final remoteProgress = remoteState?.progress;
      SyncedProgress? mergedProgress;

      if (localProgress == null && remoteProgress == null) {
        mergedProgress = null;
      } else if (remoteProgress == null) {
        mergedProgress = localProgress;
      } else if (localProgress == null) {
        final targetChapter = resolveLocalChapter(
          remoteProgress.chapterSortOrder,
          remoteProgress.chapterTitle,
        );
        await _progressDao.saveProgress(
          bookId: book.id,
          chapterId: targetChapter?.id,
          positionInChapter: remoteProgress.positionInChapter,
          percentage: remoteProgress.percentage,
          totalReadingSeconds: remoteProgress.totalReadingSeconds,
          lastReadAt: remoteProgress.lastReadAt,
        );
        progressUpdated++;
        mergedProgress = remoteProgress;
      } else {
        final mergedSeconds = math.max(
          localProgress.totalReadingSeconds,
          remoteProgress.totalReadingSeconds,
        );
        final remoteIsNewer =
            remoteProgress.lastReadAt.isAfter(localProgress.lastReadAt);
        if (remoteIsNewer ||
            mergedSeconds > localProgress.totalReadingSeconds) {
          final winner = remoteIsNewer ? remoteProgress : localProgress;
          final targetChapter = remoteIsNewer
              ? resolveLocalChapter(
                  remoteProgress.chapterSortOrder,
                  remoteProgress.chapterTitle,
                )
              : (localProgressRow!.chapterId == null
                  ? null
                  : chapterById[localProgressRow.chapterId!]);
          final effectiveLastRead = remoteIsNewer
              ? remoteProgress.lastReadAt
              : localProgress.lastReadAt;
          await _progressDao.saveProgress(
            bookId: book.id,
            chapterId: targetChapter?.id,
            positionInChapter: winner.positionInChapter,
            percentage: winner.percentage,
            totalReadingSeconds: mergedSeconds,
            lastReadAt: effectiveLastRead,
          );
          progressUpdated++;
          mergedProgress = SyncedProgress(
            chapterSortOrder:
                targetChapter?.sortOrder ?? winner.chapterSortOrder,
            chapterTitle: targetChapter?.title ?? winner.chapterTitle,
            positionInChapter: winner.positionInChapter,
            percentage: winner.percentage,
            totalReadingSeconds: mergedSeconds,
            lastReadAt: effectiveLastRead,
          );
        } else {
          mergedProgress = localProgress;
        }
      }

      // 2. 合并笔记、划线与书签（并集 + 按 updatedAt 取较新版本）。
      final localNoteRows = await _noteDao.getNotesForBook(book.id);
      final localByKey = <String, ({Note row, SyncedNote synced})>{};
      for (final row in localNoteRows) {
        final ch = row.chapterId == null ? null : chapterById[row.chapterId!];
        final createdAt = _truncateToUtcSeconds(row.createdAt);
        final updatedAt = _truncateToUtcSeconds(row.updatedAt);
        final key = noteSyncKey(
          type: row.type,
          chapterSortOrder: ch?.sortOrder,
          positionStart: row.positionStart,
          positionEnd: row.positionEnd,
          selectedText: row.selectedText,
          createdAt: createdAt,
        );
        final synced = SyncedNote(
          key: key,
          type: row.type,
          chapterSortOrder: ch?.sortOrder,
          chapterTitle: ch?.title,
          selectedText: row.selectedText,
          content: row.content,
          pageNumber: row.pageNumber,
          positionStart: row.positionStart,
          positionEnd: row.positionEnd,
          createdAt: createdAt,
          updatedAt: updatedAt,
        );
        final existing = localByKey[key];
        if (existing == null ||
            synced.updatedAt.isAfter(existing.synced.updatedAt)) {
          localByKey[key] = (row: row, synced: synced);
        }
      }

      final mergedNotesByKey = <String, SyncedNote>{
        for (final entry in localByKey.entries) entry.key: entry.value.synced,
      };

      // 先对远端笔记按 key 去重（保留较新 updatedAt），避免远端重复条目导致本机重复入库。
      final remoteNotesByKey = <String, SyncedNote>{};
      for (final note in remoteState?.notes ?? const <SyncedNote>[]) {
        final existing = remoteNotesByKey[note.key];
        if (existing == null || note.updatedAt.isAfter(existing.updatedAt)) {
          remoteNotesByKey[note.key] = note;
        }
      }

      for (final remoteNote in remoteNotesByKey.values) {
        final localEntry = localByKey[remoteNote.key];
        if (localEntry == null) {
          final targetChapter = resolveLocalChapter(
            remoteNote.chapterSortOrder,
            remoteNote.chapterTitle,
          );
          await _noteDao.insertNote(
            NotesCompanion(
              bookId: Value(book.id),
              chapterId: Value(targetChapter?.id),
              type: Value(remoteNote.type),
              selectedText: Value(remoteNote.selectedText),
              content: Value(remoteNote.content),
              pageNumber: Value(remoteNote.pageNumber),
              positionStart: Value(remoteNote.positionStart),
              positionEnd: Value(remoteNote.positionEnd),
              createdAt: Value(remoteNote.createdAt),
              updatedAt: Value(remoteNote.updatedAt),
            ),
          );
          notesImported++;
          mergedNotesByKey[remoteNote.key] = remoteNote;
        } else if (remoteNote.updatedAt.isAfter(localEntry.synced.updatedAt)) {
          final row = localEntry.row;
          if (row.content != remoteNote.content ||
              row.type != remoteNote.type) {
            await _noteDao.updateNote(
              NotesCompanion(
                id: Value(row.id),
                bookId: Value(row.bookId),
                chapterId: Value(row.chapterId),
                type: Value(remoteNote.type),
                selectedText: Value(row.selectedText),
                content: Value(remoteNote.content),
                pageNumber: Value(row.pageNumber),
                positionStart: Value(row.positionStart),
                positionEnd: Value(row.positionEnd),
                createdAt: Value(row.createdAt),
                updatedAt: Value(remoteNote.updatedAt),
              ),
            );
            notesUpdated++;
          }
          mergedNotesByKey[remoteNote.key] = remoteNote;
        }
      }

      final sortedMergedNotes = mergedNotesByKey.values.toList()
        ..sort((a, b) => a.createdAt.compareTo(b.createdAt));

      mergedBooks[hash] = SyncedBookState(
        title: book.title,
        readingStatus: book.readingStatus ?? remoteState?.readingStatus,
        progress: mergedProgress,
        notes: sortedMergedNotes,
      );
    }

    final payload = const JsonEncoder.withIndent('  ').convert({
      'version': formatVersion,
      'updatedAt': _now().toUtc().toIso8601String(),
      'books': {
        for (final entry in mergedBooks.entries)
          entry.key: entry.value.toJson(),
      },
    });
    await _webDav.writeTextFile(config, remoteFileName, payload);

    return ReadingStateSyncResult(
      matchedBooks: matchedBooks,
      totalRemoteBooks: mergedBooks.length,
      progressUpdated: progressUpdated,
      notesImported: notesImported,
      notesUpdated: notesUpdated,
    );
  }

  Future<String?> _ensureBookHash(Book book) async {
    final existing = book.fileHash?.trim();
    if (existing != null && existing.isNotEmpty) return existing;
    final path = book.filePath.trim();
    if (path.isEmpty) return null;
    final file = File(path);
    if (!await file.exists()) return null;
    try {
      final digest = await sha256.bind(file.openRead()).first;
      final hash = digest.toString();
      await _bookDao.updateBookFileHash(book.id, hash);
      return hash;
    } catch (_) {
      return null;
    }
  }

  Map<String, SyncedBookState> _decodeRemoteBooks(String? rawText) {
    if (rawText == null || rawText.trim().isEmpty) return const {};
    final Object? decoded;
    try {
      decoded = jsonDecode(rawText);
    } catch (_) {
      throw const WebDavException('远端进度文件损坏，无法解析 JSON');
    }
    if (decoded is! Map) {
      throw const WebDavException('远端进度文件格式无效');
    }
    final version = decoded['version'];
    if (version is int && version > formatVersion) {
      throw WebDavException('远端进度文件版本过新（v$version），请升级应用后再同步');
    }
    final booksRaw = decoded['books'];
    if (booksRaw is! Map) return const {};
    final result = <String, SyncedBookState>{};
    for (final entry in booksRaw.entries) {
      final hash = entry.key.toString().trim();
      if (hash.isEmpty) continue;
      final state = SyncedBookState.fromJson(entry.value);
      if (state != null) result[hash] = state;
    }
    return result;
  }
}
