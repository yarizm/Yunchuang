import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/silverbullet_service.dart';
import '../services/silverbullet_sync_service.dart';
import 'book_provider.dart';
import 'database_provider.dart';
import 'preferences_provider.dart';

class SilverBulletConfigNotifier extends Notifier<SilverBulletConfig> {
  static const _kBaseUrl = '${SilverBulletConfig.keyPrefix}BaseUrl';
  static const _kToken = '${SilverBulletConfig.keyPrefix}Token';

  @override
  SilverBulletConfig build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    return SilverBulletConfig(
      baseUrl: prefs.getString(_kBaseUrl) ?? '',
      token: prefs.getString(_kToken) ?? '',
    );
  }

  Future<void> save(SilverBulletConfig config) async {
    final prefs = ref.read(sharedPreferencesProvider);
    final cleaned = SilverBulletConfig(
      baseUrl: config.baseUrl.trim(),
      token: config.token.trim(),
    );
    await Future.wait([
      prefs.setString(_kBaseUrl, cleaned.baseUrl),
      prefs.setString(_kToken, cleaned.token),
    ]);
    state = cleaned;
  }

  Future<void> clear() async {
    final prefs = ref.read(sharedPreferencesProvider);
    await Future.wait([
      prefs.remove(_kBaseUrl),
      prefs.remove(_kToken),
    ]);
    state = const SilverBulletConfig(baseUrl: '', token: '');
  }
}

final silverBulletConfigProvider =
    NotifierProvider<SilverBulletConfigNotifier, SilverBulletConfig>(
  SilverBulletConfigNotifier.new,
);

final silverBulletDioProvider = Provider<Dio>((ref) {
  final dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 20),
    sendTimeout: const Duration(seconds: 30),
    receiveTimeout: const Duration(seconds: 60),
  ));
  ref.onDispose(dio.close);
  return dio;
});

final silverBulletServiceProvider = Provider<SilverBulletService>((ref) {
  return SilverBulletService(ref.watch(silverBulletDioProvider));
});

final silverBulletSyncStateStoreProvider =
    Provider<SilverBulletSyncStateStore>((ref) {
  return SilverBulletSyncStateStore(ref.watch(sharedPreferencesProvider));
});

final silverBulletSyncServiceProvider =
    Provider<SilverBulletSyncService>((ref) {
  return SilverBulletSyncService(
    service: ref.watch(silverBulletServiceProvider),
    bookService: ref.watch(bookServiceProvider),
    bookDao: ref.watch(bookDaoProvider),
    store: ref.watch(silverBulletSyncStateStoreProvider),
    activeBookIdProvider: () =>
        ref.read(activeReadingBookTrackerProvider).bookId,
  );
});

final autoSilverBulletSyncServiceProvider =
    Provider<AutoSilverBulletSyncService>((ref) {
  return AutoSilverBulletSyncService(
    store: ref.watch(silverBulletSyncStateStoreProvider),
    syncService: ref.watch(silverBulletSyncServiceProvider),
  );
});
