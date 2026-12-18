import 'dart:convert';

import 'package:comic_reader/core/models/source_network_config.dart';
import 'package:comic_reader/data/local/favorites_store.dart';
import 'package:comic_reader/data/local/local_storage.dart';
import 'package:comic_reader/data/local/settings_store.dart';
import 'package:comic_reader/data/remote/source_network_router.dart';
import 'package:comic_reader/data/sources/manwaye.dart';
import 'package:comic_reader/data/sources/source_registry.dart';
import 'package:comic_reader/main.dart';
import 'package:comic_reader/presentation/settings/bloc/settings_cubit.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _InMemoryLocalStorage implements LocalStorage {
  final Map<String, String> _store = {};

  @override
  Future<Map<String, dynamic>?> read(String name) async {
    final raw = _store[name];
    if (raw == null) return null;
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  @override
  Future<void> write(String name, Map<String, dynamic> data) async {
    _store[name] = jsonEncode(data);
  }

  @override
  Future<void> delete(String name) async {
    _store.remove(name);
  }
}

class _MockFavoritesStore extends Mock implements FavoritesStore {}

void main() {
  late _InMemoryLocalStorage storage;
  late SettingsStore settingsStore;
  late SourceRegistry registry;
  late SourceNetworkRouter router;
  late MyHttpOverrides httpOverrides;
  late SettingsCubit cubit;

  setUp(() async {
    storage = _InMemoryLocalStorage();
    settingsStore = SettingsStore(storage: storage);
    registry = SourceRegistry()..register(Manwaye());
    router = SourceNetworkRouter();
    httpOverrides = MyHttpOverrides(router: router, isAndroid: false);

    cubit = SettingsCubit(
      settingsStore: settingsStore,
      localStorage: storage,
      sourceRegistry: registry,
      favoritesStore: _MockFavoritesStore(),
      networkRouter: router,
      httpOverrides: httpOverrides,
    );
    await cubit.init();
  });

  tearDown(() async {
    await cubit.close();
  });

  group('SettingsCubit per-source network config sync', () {
    test(
      'setSourceNetworkConfig persists config, updates effectiveBaseUrl/plugins, '
      'and syncs SourceNetworkRouter + MyHttpOverrides immediately',
      () async {
        await cubit.setSourceNetworkConfig(
          'manwaye',
          const SourceNetworkConfig(
            proxyMode: SourceProxyMode.customProxy,
            customProxy: '127.0.0.1:7890',
            customBaseUrl: 'https://custom.manwa.org/',
          ),
        );

        const expectedConfig = SourceNetworkConfig(
          proxyMode: SourceProxyMode.customProxy,
          customProxy: '127.0.0.1:7890',
          customBaseUrl: 'https://custom.manwa.org',
        );

        expect(
          cubit.state.settings.sourceNetworkConfigs['manwaye'],
          expectedConfig,
        );
        expect(cubit.state.sourceNetworkConfigs['manwaye'], expectedConfig);
        expect(cubit.state.networkConfigFor('manwaye'), expectedConfig);

        // Persisted to SettingsStore / LocalStorage
        final reloaded = await SettingsStore(storage: storage).load();
        expect(reloaded.sourceNetworkConfigs['manwaye'], expectedConfig);

        // SourceRegistry & state.plugins updated immediately
        expect(
          registry.get('manwaye')!.effectiveBaseUrl,
          'https://custom.manwa.org',
        );
        final plugin =
            cubit.state.plugins.firstWhere((p) => p.id == 'manwaye');
        expect(plugin.customBaseUrl, 'https://custom.manwa.org');
        expect(plugin.effectiveBaseUrl, 'https://custom.manwa.org');

        // MyHttpOverrides & SourceNetworkRouter updated immediately for both
        // custom domain and extraProxyHosts (tu.mwzu.cc)
        expect(
          httpOverrides.findProxy(Uri.parse('https://custom.manwa.org/api/cate/')),
          'PROXY 127.0.0.1:7890',
        );
        expect(
          httpOverrides.findProxy(Uri.parse('https://tu.mwzu.cc/img/1.jpg')),
          'PROXY 127.0.0.1:7890',
        );
        expect(
          router
              .resolveForHost('custom.manwa.org')
              .toFindProxyString(isAndroid: false),
          'PROXY 127.0.0.1:7890',
        );
        expect(
          router
              .resolveForHost('tu.mwzu.cc')
              .toFindProxyString(isAndroid: false),
          'PROXY 127.0.0.1:7890',
        );
      },
    );

    test(
      'resetSourceNetworkConfig (and setting default config) removes key and '
      'restores default domain and global proxy policy',
      () async {
        await cubit.setProxyEnabled(true);
        await cubit.setProxyAddress('127.0.0.1:2222');

        await cubit.setSourceNetworkConfig(
          'manwaye',
          const SourceNetworkConfig(
            proxyMode: SourceProxyMode.customProxy,
            customProxy: '127.0.0.1:7890',
            customBaseUrl: 'https://custom.manwa.org/',
          ),
        );
        expect(
          cubit.state.settings.sourceNetworkConfigs.containsKey('manwaye'),
          isTrue,
        );

        await cubit.resetSourceNetworkConfig('manwaye');

        expect(
          cubit.state.settings.sourceNetworkConfigs.containsKey('manwaye'),
          isFalse,
        );
        expect(
          cubit.state.networkConfigFor('manwaye'),
          const SourceNetworkConfig(),
        );

        final reloaded = await SettingsStore(storage: storage).load();
        expect(reloaded.sourceNetworkConfigs.containsKey('manwaye'), isFalse);

        // Domain restored to default
        expect(
          registry.get('manwaye')!.effectiveBaseUrl,
          'https://www.manwacs.cc',
        );
        final plugin =
            cubit.state.plugins.firstWhere((p) => p.id == 'manwaye');
        expect(plugin.customBaseUrl, isNull);
        expect(plugin.effectiveBaseUrl, 'https://www.manwacs.cc');

        // Proxy restored to global proxy policy
        expect(
          httpOverrides.findProxy(Uri.parse('https://www.manwacs.cc/api/cate/')),
          'PROXY 127.0.0.1:2222',
        );
        expect(
          httpOverrides.findProxy(Uri.parse('https://tu.mwzu.cc/img/1.jpg')),
          'PROXY 127.0.0.1:2222',
        );
      },
    );

    test(
      'init applies persisted sourceNetworkConfigs to registry, plugins, and router',
      () async {
        await settingsStore.save(
          const AppSettings(
            sourceNetworkConfigs: {
              'manwaye': SourceNetworkConfig(
                proxyMode: SourceProxyMode.direct,
                customBaseUrl: 'https://mirror.manwa.org',
              ),
            },
            proxyEnabled: true,
            proxyAddress: '127.0.0.1:2222',
          ),
        );

        final freshRegistry = SourceRegistry()..register(Manwaye());
        final freshRouter = SourceNetworkRouter();
        final freshOverrides = MyHttpOverrides(
          router: freshRouter,
          isAndroid: false,
        );
        final freshCubit = SettingsCubit(
          settingsStore: SettingsStore(storage: storage),
          localStorage: storage,
          sourceRegistry: freshRegistry,
          favoritesStore: _MockFavoritesStore(),
          networkRouter: freshRouter,
          httpOverrides: freshOverrides,
        );
        addTearDown(freshCubit.close);

        await freshCubit.init();

        expect(
          freshRegistry.get('manwaye')!.effectiveBaseUrl,
          'https://mirror.manwa.org',
        );
        expect(
          freshCubit.state.plugins
              .firstWhere((p) => p.id == 'manwaye')
              .effectiveBaseUrl,
          'https://mirror.manwa.org',
        );
        expect(
          freshOverrides.findProxy(
            Uri.parse('https://mirror.manwa.org/api/cate/'),
          ),
          'DIRECT',
        );
      },
    );
  });
}
