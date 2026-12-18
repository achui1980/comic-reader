import 'package:flutter_test/flutter_test.dart';
import 'package:comic_reader/core/models/source_network_config.dart';
import 'package:comic_reader/data/local/local_storage.dart';
import 'package:comic_reader/data/local/settings_store.dart';

class _InMemoryLocalStorage implements LocalStorage {
  final Map<String, Map<String, dynamic>> _store = {};

  @override
  Future<Map<String, dynamic>?> read(String name) async {
    final value = _store[name];
    if (value == null) return null;
    return Map<String, dynamic>.from(value);
  }

  @override
  Future<void> write(String name, Map<String, dynamic> data) async {
    _store[name] = Map<String, dynamic>.from(data);
  }

  @override
  Future<void> delete(String name) async {
    _store.remove(name);
  }
}

void main() {
  group('AppSettings.discoveryViewMode', () {
    test('defaults to grid', () {
      const settings = AppSettings();
      expect(settings.discoveryViewMode, DiscoveryViewMode.grid);
    });

    test('copyWith updates discoveryViewMode', () {
      const settings = AppSettings();
      final updated = settings.copyWith(
        discoveryViewMode: DiscoveryViewMode.list,
      );
      expect(updated.discoveryViewMode, DiscoveryViewMode.list);
    });

    test('toJson/fromJson round-trip preserves discoveryViewMode', () {
      const settings = AppSettings(discoveryViewMode: DiscoveryViewMode.list);
      final json = settings.toJson();
      final restored = AppSettings.fromJson(json);
      expect(restored.discoveryViewMode, DiscoveryViewMode.list);
    });

    test('fromJson defaults to grid when field is missing', () {
      final restored = AppSettings.fromJson(<String, dynamic>{});
      expect(restored.discoveryViewMode, DiscoveryViewMode.grid);
    });
  });

  group('AppSettings.mangaTranslationEnabled', () {
    test('defaults to false', () {
      const settings = AppSettings();
      expect(settings.mangaTranslationEnabled, isFalse);
    });

    test('copyWith updates mangaTranslationEnabled', () {
      const settings = AppSettings();
      final updated = settings.copyWith(mangaTranslationEnabled: true);
      expect(updated.mangaTranslationEnabled, isTrue);
    });

    test('toJson/fromJson round-trip preserves mangaTranslationEnabled', () {
      const settings = AppSettings(mangaTranslationEnabled: true);
      final restored = AppSettings.fromJson(settings.toJson());
      expect(restored.mangaTranslationEnabled, isTrue);
    });

    test('fromJson defaults to false when field is missing', () {
      final restored = AppSettings.fromJson(<String, dynamic>{});
      expect(restored.mangaTranslationEnabled, isFalse);
    });
  });

  group('AppSettings.downloadDirectory', () {
    test('defaults to null', () {
      const settings = AppSettings();
      expect(settings.downloadDirectory, isNull);
    });

    test('copyWith updates downloadDirectory', () {
      const settings = AppSettings();
      final updated = settings.copyWith(downloadDirectory: '/custom/path');
      expect(updated.downloadDirectory, '/custom/path');
    });

    test('toJson/fromJson round-trip preserves downloadDirectory', () {
      const settings = AppSettings();
      final updated = settings.copyWith(downloadDirectory: '/custom/path');
      final json = updated.toJson();
      expect(json['downloadDirectory'], '/custom/path');

      final restored = AppSettings.fromJson(json);
      expect(restored.downloadDirectory, '/custom/path');
    });

    test('fromJson defaults to null when field is missing (legacy data)',
        () {
      final restored = AppSettings.fromJson(<String, dynamic>{});
      expect(restored.downloadDirectory, isNull);
    });
  });

  group('AppSettings.searchHistory', () {
    test('defaults to empty list', () {
      const settings = AppSettings();
      expect(settings.searchHistory, isEmpty);
    });

    test('copyWith updates searchHistory', () {
      const settings = AppSettings();
      final updated = settings.copyWith(searchHistory: ['海贼王', '火影忍者']);
      expect(updated.searchHistory, ['海贼王', '火影忍者']);
    });

    test('toJson/fromJson round-trip preserves searchHistory', () {
      const settings = AppSettings(searchHistory: ['One Piece', 'Naruto']);
      final json = settings.toJson();
      expect(json['searchHistory'], ['One Piece', 'Naruto']);

      final restored = AppSettings.fromJson(json);
      expect(restored.searchHistory, ['One Piece', 'Naruto']);
    });

    test('fromJson tolerates missing/malformed values and filters blank entries',
        () {
      expect(AppSettings.fromJson(<String, dynamic>{}).searchHistory, isEmpty);
      expect(
        AppSettings.fromJson(<String, dynamic>{'searchHistory': 'not-a-list'})
            .searchHistory,
        isEmpty,
      );
      final restored = AppSettings.fromJson(<String, dynamic>{
        'searchHistory': ['  海贼王  ', '', '   ', 123, null, '迷宫饭'],
      });
      expect(restored.searchHistory, ['海贼王', '迷宫饭']);
    });
  });

  group('SettingsStore searchHistory helpers', () {
    late _InMemoryLocalStorage storage;
    late SettingsStore store;

    setUp(() {
      storage = _InMemoryLocalStorage();
      store = SettingsStore(storage: storage);
    });

    test('addSearchHistory trims, ignores blanks, prepends and persists',
        () async {
      expect(await store.addSearchHistory('   '), isEmpty);

      final afterFirst = await store.addSearchHistory('  海贼王  ');
      expect(afterFirst, ['海贼王']);

      final afterSecond = await store.addSearchHistory('迷宫饭');
      expect(afterSecond, ['迷宫饭', '海贼王']);

      // Reload from fresh store instance to verify persistence under 'settings'
      final reloaded = await SettingsStore(storage: storage).load();
      expect(reloaded.searchHistory, ['迷宫饭', '海贼王']);
    });

    test('addSearchHistory deduplicates case-insensitively and moves to front',
        () async {
      await store.addSearchHistory('One Piece');
      await store.addSearchHistory('Naruto');
      final updated = await store.addSearchHistory('  one piece ');

      expect(updated, ['one piece', 'Naruto']);
    });

    test('addSearchHistory truncates to maxItems (default 20)', () async {
      for (var i = 1; i <= 25; i++) {
        await store.addSearchHistory('keyword_$i');
      }
      final loaded = await store.load();
      expect(loaded.searchHistory.length, 20);
      expect(loaded.searchHistory.first, 'keyword_25');
      expect(loaded.searchHistory.last, 'keyword_6');
    });

    test('removeSearchHistory deletes matching item and persists', () async {
      await store.addSearchHistory('A');
      await store.addSearchHistory('B');
      await store.addSearchHistory('C');

      final remaining = await store.removeSearchHistory('B');
      expect(remaining, ['C', 'A']);

      final reloaded = await SettingsStore(storage: storage).load();
      expect(reloaded.searchHistory, ['C', 'A']);
    });

    test('clearSearchHistory empties history and preserves other settings',
        () async {
      await store.save(const AppSettings(
        proxyEnabled: true,
        searchHistory: ['A', 'B'],
      ));

      await store.clearSearchHistory();

      final reloaded = await SettingsStore(storage: storage).load();
      expect(reloaded.searchHistory, isEmpty);
      expect(reloaded.proxyEnabled, isTrue);
    });
  });

  group('SettingsStore sourceNetworkConfigs persistence', () {
    late _InMemoryLocalStorage storage;
    late SettingsStore store;

    setUp(() {
      storage = _InMemoryLocalStorage();
      store = SettingsStore(storage: storage);
    });

    test('persists non-default sourceNetworkConfigs and drops default/invalid entries',
        () async {
      await store.save(const AppSettings(
        sourceNetworkConfigs: {
          'manwa': SourceNetworkConfig(
            proxyMode: SourceProxyMode.useGlobalProxy,
            customBaseUrl: 'https://www.manwacs.cc',
          ),
          'default_src': SourceNetworkConfig(),
        },
      ));

      final reloaded = await SettingsStore(storage: storage).load();
      expect(reloaded.sourceNetworkConfigs.keys, ['manwa']);
      expect(
        reloaded.sourceNetworkConfigs['manwa'],
        const SourceNetworkConfig(
          proxyMode: SourceProxyMode.useGlobalProxy,
          customBaseUrl: 'https://www.manwacs.cc',
        ),
      );
    });

    test('fromJson ignores non-Map values and default entries inside sourceNetworkConfigs',
        () {
      final restored = AppSettings.fromJson({
        'sourceNetworkConfigs': {
          'valid': {
            'proxyMode': 'direct',
          },
          'default_entry': {
            'proxyMode': 'followGlobal',
          },
          'bad_entry': 'not-a-map',
        },
      });
      expect(restored.sourceNetworkConfigs.keys, ['valid']);
      expect(
        restored.sourceNetworkConfigs['valid']?.proxyMode,
        SourceProxyMode.direct,
      );
    });
  });
}
