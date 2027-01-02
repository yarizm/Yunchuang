import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../models/book_source.dart';
import '../services/book_source_sync_service.dart';
import '../services/note_writeback_service.dart';
import 'book_provider.dart';
import 'database_provider.dart';
import 'preferences_provider.dart';

final bookSourceStoreProvider = Provider<BookSourceStore>((ref) {
  return BookSourceStore(ref.watch(sharedPreferencesProvider));
});

class BookSourceConfigsNotifier extends Notifier<List<BookSourceConfig>> {
  static const _uuid = Uuid();

  @override
  List<BookSourceConfig> build() {
    return ref.watch(bookSourceStoreProvider).loadConfigs();
  }

  Future<BookSourceConfig> addSource({
    required BookSourceType type,
    required String name,
    required String url,
    String token = '',
    String username = '',
    String branch = '',
    String rootPath = '',
    bool autoSync = true,
    bool autoImportNew = true,
  }) async {
    final config = BookSourceConfig(
      id: _uuid.v4(),
      type: type,
      name: name.trim(),
      url: url.trim(),
      token: token.trim(),
      username: username.trim(),
      branch: branch.trim(),
      rootPath: rootPath.trim(),
      enabled: true,
      autoSync: autoSync,
      autoImportNew: autoImportNew,
    );
    final next = [...state, config];
    state = List.unmodifiable(next);
    await ref.read(bookSourceStoreProvider).saveConfigs(next);
    return config;
  }

  Future<void> updateSource(BookSourceConfig updated) async {
    final next = [
      for (final item in state)
        if (item.id == updated.id) updated else item,
    ];
    state = List.unmodifiable(next);
    await ref.read(bookSourceStoreProvider).saveConfigs(next);
  }

  Future<void> removeSource(String id) async {
    final next = [
      for (final item in state)
        if (item.id != id) item,
    ];
    state = List.unmodifiable(next);
    final store = ref.read(bookSourceStoreProvider);
    await store.saveConfigs(next);
    await store.removeStatesForSource(id);
  }
}

final bookSourceConfigsProvider =
    NotifierProvider<BookSourceConfigsNotifier, List<BookSourceConfig>>(
  BookSourceConfigsNotifier.new,
);

/// 书架上各在线书源书籍的「+N 新章」未读角标状态。
class BookSourceBadgesNotifier extends Notifier<Map<int, int>> {
  @override
  Map<int, int> build() {
    return Map.unmodifiable(
      ref.watch(bookSourceStoreProvider).loadUnreadBadges(),
    );
  }

  void refresh() {
    state = Map.unmodifiable(
      ref.read(bookSourceStoreProvider).loadUnreadBadges(),
    );
  }

  Future<void> clearForBook(int bookId) async {
    if (!state.containsKey(bookId)) return;
    await ref.read(bookSourceStoreProvider).clearUnreadBadge(bookId);
    refresh();
  }
}

final bookSourceNewChapterBadgesProvider =
    NotifierProvider<BookSourceBadgesNotifier, Map<int, int>>(
  BookSourceBadgesNotifier.new,
);

final bookSourceSyncServiceProvider = Provider<BookSourceSyncService>((ref) {
  final activeTracker = ref.watch(activeReadingBookTrackerProvider);
  return BookSourceSyncService(
    bookDao: ref.watch(bookDaoProvider),
    bookService: ref.watch(bookServiceProvider),
    store: ref.watch(bookSourceStoreProvider),
    isBookActive: (bookId) => activeTracker.bookId == bookId,
    onBadgesChanged: () {
      ref.read(bookSourceNewChapterBadgesProvider.notifier).refresh();
    },
  );
});

final autoBookSourceSyncServiceProvider =
    Provider<AutoBookSourceSyncService>((ref) {
  return AutoBookSourceSyncService(
    syncService: ref.watch(bookSourceSyncServiceProvider),
    store: ref.watch(bookSourceStoreProvider),
  );
});

final noteWritebackServiceProvider = Provider<NoteWritebackService>((ref) {
  return NoteWritebackService();
});
