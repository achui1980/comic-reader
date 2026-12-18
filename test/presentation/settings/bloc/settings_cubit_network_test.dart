import 'dart:convert';

import 'package:comic_reader/core/models/source_network_config.dart';
import 'package:comic_reader/data/local/auth_store.dart';
import 'package:comic_reader/data/local/favorites_store.dart';
import 'package:comic_reader/data/local/local_storage.dart';
import 'package:comic_reader/data/local/settings_store.dart';
import 'package:comic_reader/data/remote/source_network_router.dart';
import 'package:comic_reader/data/sources/manwaye.dart';
import 'package:comic_reader/data/sources/pica_comic.dart';
import 'package:comic_reader/data/sources/source_registry.dart';
import 'package:comic_reader/main.dart';
import 'package:comic_reader/presentation/settings/bloc/settings_cubit.dart';
import 'package:comic_reader/presentation/settings/sections/proxy_section.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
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

    test(
      'syncWebUpstreamProxy normalizes upstream URL, persists settings, updates SourceNetworkRouter, and re-syncs hostRules',
      () async {
        final syncedHostRules = <Map<String, String>>[];
        final webRouter = SourceNetworkRouter();
        final webRegistry = SourceRegistry()..register(Manwaye());
        final webCubit = SettingsCubit(
          settingsStore: settingsStore,
          localStorage: storage,
          sourceRegistry: webRegistry,
          favoritesStore: _MockFavoritesStore(),
          networkRouter: webRouter,
          webHostRulesSyncer: (rules) async {
            syncedHostRules.add(Map<String, String>.from(rules));
          },
        );
        addTearDown(webCubit.close);
        await webCubit.init();

        await webCubit.setSourceNetworkConfig(
          'manwaye',
          const SourceNetworkConfig(proxyMode: SourceProxyMode.useGlobalProxy),
        );
        syncedHostRules.clear();

        // 1. Non-empty proxy URL -> normalized to host:port, proxyEnabled: true, hostRules re-synced
        await webCubit.syncWebUpstreamProxy('http://127.0.0.1:7890/');

        expect(webCubit.state.proxyEnabled, isTrue);
        expect(webCubit.state.proxyAddress, '127.0.0.1:7890');
        final saved = await SettingsStore(storage: storage).load();
        expect(saved.proxyEnabled, isTrue);
        expect(saved.proxyAddress, '127.0.0.1:7890');
        expect(
          webRouter.resolveExplicit(sourceId: 'manwaye')?.toWebPolicyValue(),
          'http://127.0.0.1:7890',
        );
        expect(syncedHostRules, hasLength(1));
        expect(
          syncedHostRules.single['www.manwacs.cc'],
          'http://127.0.0.1:7890',
        );

        // 2. Empty proxy URL (cleared) -> proxyEnabled: false, hostRules re-synced
        syncedHostRules.clear();
        await webCubit.syncWebUpstreamProxy('');

        expect(webCubit.state.proxyEnabled, isFalse);
        final savedAfterClear = await SettingsStore(storage: storage).load();
        expect(savedAfterClear.proxyEnabled, isFalse);
        expect(webRouter.globalProxyEnabled, isFalse);
        expect(syncedHostRules, hasLength(1));
      },
    );

    testWidgets(
      'WebProxySection syncs loaded, saved, and cleared upstream proxy into SettingsCubit',
      (tester) async {
        var backendProxy = 'http://127.0.0.1:7890';
        final dio = Dio();
        dio.interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              if (options.method == 'GET') {
                handler.resolve(
                  Response(
                    requestOptions: options,
                    statusCode: 200,
                    data: {'proxy': backendProxy, 'hostRules': <String, String>{}},
                  ),
                );
                return;
              }
              if (options.method == 'POST') {
                final body = options.data as Map<String, dynamic>;
                if (body.containsKey('proxy')) {
                  backendProxy = body['proxy'] as String? ?? '';
                }
                handler.resolve(
                  Response(
                    requestOptions: options,
                    statusCode: 200,
                    data: {
                      'status': 'ok',
                      'proxy': backendProxy,
                      'hostRules': <String, String>{},
                    },
                  ),
                );
                return;
              }
              handler.next(options);
            },
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: BlocProvider<SettingsCubit>.value(
                value: cubit,
                child: WebProxySection(dio: dio),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Loaded on init -> synced to SettingsCubit
        expect(cubit.state.proxyEnabled, isTrue);
        expect(cubit.state.proxyAddress, '127.0.0.1:7890');

        // Save new proxy -> synced to SettingsCubit
        await tester.enterText(find.byType(TextField), 'http://127.0.0.1:8899');
        await tester.tap(find.text('保存'));
        await tester.pumpAndSettle();
        expect(cubit.state.proxyEnabled, isTrue);
        expect(cubit.state.proxyAddress, '127.0.0.1:8899');

        // Clear proxy -> synced to SettingsCubit
        await tester.tap(find.text('清除'));
        await tester.pumpAndSettle();
        expect(cubit.state.proxyEnabled, isFalse);
      },
    );

    test(
      'initializeStartupNetworkAndAuth applies persisted proxy and customBaseUrl BEFORE invoking tryAutoLogin',
      () async {
        final startupStorage = _InMemoryLocalStorage();
        final startupSettingsStore = SettingsStore(storage: startupStorage);
        await startupSettingsStore.save(
          const AppSettings(
            proxyEnabled: true,
            proxyAddress: '127.0.0.1:7890',
            sourceNetworkConfigs: {
              'pica': SourceNetworkConfig(
                proxyMode: SourceProxyMode.customProxy,
                customProxy: '127.0.0.1:9999',
                customBaseUrl: 'https://pica-mirror.example.org/',
              ),
            },
          ),
        );

        final pica = PicaComic();
        final startupRegistry = SourceRegistry()..register(pica);
        final startupRouter = SourceNetworkRouter();
        final startupOverrides = MyHttpOverrides(
          router: startupRouter,
          isAndroid: false,
        );
        final authStore = AuthStore(storage: startupStorage);

        String? capturedSignInUrl;
        String? capturedProxyAtAutoLogin;
        await initializeStartupNetworkAndAuth(
          authStore: authStore,
          settingsStore: startupSettingsStore,
          registry: startupRegistry,
          networkRouter: startupRouter,
          httpOverrides: startupOverrides,
          autoLogin: (source) async {
            final req = source.buildSignInRequest('u', 'p');
            capturedSignInUrl = req.url;
            capturedProxyAtAutoLogin = startupOverrides.findProxy(
              Uri.parse(req.url),
            );
            return true;
          },
        );

        expect(capturedSignInUrl, 'https://pica-mirror.example.org/auth/sign-in');
        expect(capturedProxyAtAutoLogin, 'PROXY 127.0.0.1:9999');
      },
    );
  });
}
