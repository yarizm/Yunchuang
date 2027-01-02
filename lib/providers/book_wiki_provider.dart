import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/book_wiki_entry.dart';
import '../providers/ai/agent_models.dart';
import 'preferences_provider.dart';

final bookWikiStoreProvider = Provider<BookWikiStore>((ref) {
  return BookWikiStore(ref.watch(sharedPreferencesProvider));
});

class BookWikiNotifier extends FamilyNotifier<List<BookWikiEntry>, int> {
  @override
  List<BookWikiEntry> build(int arg) {
    try {
      return ref.watch(bookWikiStoreProvider).entriesForBook(arg);
    } on UnimplementedError {
      return const [];
    }
  }

  Future<BookWikiEntry> upsert({
    String? id,
    required String name,
    required BookWikiCategory category,
    required String summary,
    List<String> aliases = const [],
    int? recordedChapterIndex,
    String? recordedChapterTitle,
    List<AiSourceReference> sourceReferences = const [],
    bool createdUnderFullBook = false,
  }) async {
    final store = ref.read(bookWikiStoreProvider);
    final saved = await store.upsertEntry(
      id: id,
      bookId: arg,
      name: name,
      category: category,
      summary: summary,
      aliases: aliases,
      recordedChapterIndex: recordedChapterIndex,
      recordedChapterTitle: recordedChapterTitle,
      sourceReferences: sourceReferences,
      createdUnderFullBook: createdUnderFullBook,
    );
    state = store.entriesForBook(arg);
    return saved;
  }

  Future<void> delete(String entryId) async {
    final store = ref.read(bookWikiStoreProvider);
    await store.deleteEntry(arg, entryId);
    state = store.entriesForBook(arg);
  }
}

final bookWikiEntriesProvider =
    NotifierProvider.family<BookWikiNotifier, List<BookWikiEntry>, int>(
  BookWikiNotifier.new,
);
