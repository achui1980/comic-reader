import 'package:comic_reader/core/models/source_network_config.dart';
import 'package:comic_reader/data/local/favorites_store.dart';
import 'package:comic_reader/data/local/local_storage.dart';
import 'package:comic_reader/data/local/settings_store.dart';
import 'package:comic_reader/data/sources/manwaye.dart';
import 'package:comic_reader/data/sources/source_registry.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/presentation/settings/bloc/settings_cubit.dart';
import 'package:comic_reader/presentation/settings/bloc/settings_state.dart';
import 'package:comic_reader/presentation/settings/sections/plugin_section.dart';
import 'package:comic_reader/presentation/settings/sections/source_network_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _MockSettingsStore extends Mock implements SettingsStore {}

class _MockLocalStorage extends Mock implements LocalStorage {}

class _MockFavoritesStore extends Mock implements FavoritesStore {}

void main() {
  const samplePlugin = PluginInfo(
    id: 'manwaye',
    name: '漫蛙漫画',
    shortName: 'MW',
    description: 'MANWA 漫蛙',
    href: 'https://www.manwacs.cc',
    needsProxy: true,
    defaultBaseUrl: 'https://www.manwacs.cc',
    fallbackBaseUrls: ['https://manwauu.cc', 'https://manwari.cc'],
    effectiveBaseUrl: 'https://www.manwacs.cc',
  );

  setUpAll(() {
    registerFallbackValue(const AppSettings());
  });

  group('SourceNetworkDialog', () {
    testWidgets('renders plugin domains and all four proxy mode radio options',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SourceNetworkDialog(
              plugin: samplePlugin,
              initialConfig: SourceNetworkConfig(),
              globalProxyAddress: '127.0.0.1:2222',
            ),
          ),
        ),
      );

      expect(find.textContaining('漫蛙漫画'), findsWidgets);
      expect(find.textContaining('https://www.manwacs.cc'), findsWidgets);
      expect(find.textContaining('https://manwauu.cc'), findsOneWidget);
      expect(find.text('跟随全局代理'), findsOneWidget);
      expect(find.text('强制直连'), findsOneWidget);
      expect(find.text('强制使用全局代理'), findsOneWidget);
      expect(find.text('自定义代理'), findsOneWidget);
    });

    testWidgets(
      'validates empty custom proxy and invalid base URL, then returns normalized config on valid save',
      (tester) async {
        SourceNetworkConfig? savedResult;

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () async {
                      savedResult = await showSourceNetworkDialog(
                        context,
                        plugin: samplePlugin,
                        initialConfig: const SourceNetworkConfig(),
                        globalProxyAddress: '127.0.0.1:2222',
                      );
                    },
                    child: const Text('打开弹窗'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('打开弹窗'));
        await tester.pumpAndSettle();

        // Select customProxy mode
        await tester.tap(find.text('自定义代理'));
        await tester.pumpAndSettle();

        // Save with empty custom proxy -> validation error, dialog remains open
        await tester.tap(find.text('保存'));
        await tester.pumpAndSettle();
        expect(find.textContaining('代理地址'), findsWidgets);
        expect(find.text('请输入自定义代理地址'), findsOneWidget);
        expect(savedResult, isNull);

        // Enter valid proxy and invalid base URL 'not-a-url' -> URL validation error
        final textFields = find.byType(TextField);
        expect(textFields, findsNWidgets(2));
        await tester.enterText(textFields.at(0), 'http://127.0.0.1:7890/');
        await tester.enterText(textFields.at(1), 'not-a-url');
        await tester.tap(find.text('保存'));
        await tester.pumpAndSettle();

        expect(find.textContaining('URL'), findsOneWidget);
        expect(savedResult, isNull);

        // Enter valid base URL with trailing slash -> returns normalized config
        await tester.enterText(textFields.at(1), 'https://mirror.example.com/');
        await tester.tap(find.text('保存'));
        await tester.pumpAndSettle();

        expect(
          savedResult,
          const SourceNetworkConfig(
            proxyMode: SourceProxyMode.customProxy,
            customProxy: '127.0.0.1:7890',
            customBaseUrl: 'https://mirror.example.com',
          ),
        );
      },
    );

    testWidgets('clicking 恢复默认 returns default SourceNetworkConfig',
        (tester) async {
      SourceNetworkConfig? result;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () async {
                    result = await showSourceNetworkDialog(
                      context,
                      plugin: samplePlugin,
                      initialConfig: const SourceNetworkConfig(
                        proxyMode: SourceProxyMode.direct,
                        customBaseUrl: 'https://mirror.example.com',
                      ),
                      globalProxyAddress: '127.0.0.1:2222',
                    );
                  },
                  child: const Text('打开弹窗'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开弹窗'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('恢复默认'));
      await tester.pumpAndSettle();

      expect(result, const SourceNetworkConfig());
    });

    testWidgets(
      'hides customBaseUrl TextField and shows read-only multi-endpoint note when !supportsCustomBaseUrl',
      (tester) async {
        const multiEndpointPlugin = PluginInfo(
          id: 'hitomi',
          name: 'Hitomi',
          shortName: 'HT',
          href: 'https://hitomi.la',
          defaultBaseUrl: 'https://hitomi.la',
          supportsCustomBaseUrl: false,
        );

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: SourceNetworkDialog(
                plugin: multiEndpointPlugin,
                initialConfig: SourceNetworkConfig(),
                globalProxyAddress: '127.0.0.1:2222',
              ),
            ),
          ),
        );

        expect(find.byType(TextField), findsNothing);
        expect(
          find.text('该数据源采用多端点架构，不支持自定义单一主域名'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'rejects custom proxy addresses containing path, query, fragment, or userInfo',
      (tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: SourceNetworkDialog(
                plugin: samplePlugin,
                initialConfig: SourceNetworkConfig(
                  proxyMode: SourceProxyMode.customProxy,
                ),
                globalProxyAddress: '127.0.0.1:2222',
              ),
            ),
          ),
        );

        final proxyField = find.byType(TextField).first;
        for (final badProxy in const [
          '127.0.0.1:7890/foo',
          '127.0.0.1:7890?x=1',
          '127.0.0.1:7890#frag',
          'user:pass@127.0.0.1:7890',
        ]) {
          await tester.enterText(proxyField, badProxy);
          await tester.tap(find.text('保存'));
          await tester.pumpAndSettle();
          expect(
            find.textContaining('代理地址格式无效'),
            findsOneWidget,
            reason: 'badProxy=$badProxy should be rejected',
          );
        }
      },
    );
  });

  group('PluginSection network badges and tune button', () {
    testWidgets(
      'displays compact status badges and opens network dialog via tune button',
      (tester) async {
        final settingsStore = _MockSettingsStore();
        when(() => settingsStore.load()).thenAnswer(
          (_) async => const AppSettings(
            adultUnlocked: true,
            sourceNetworkConfigs: {
              'manwaye': SourceNetworkConfig(
                proxyMode: SourceProxyMode.customProxy,
                customProxy: '127.0.0.1:7890',
                customBaseUrl: 'https://mirror.manwa.org',
              ),
            },
          ),
        );
        when(() => settingsStore.save(any())).thenAnswer((_) async {});

        final registry = SourceRegistry()..register(Manwaye());
        final cubit = SettingsCubit(
          settingsStore: settingsStore,
          localStorage: _MockLocalStorage(),
          sourceRegistry: registry,
          favoritesStore: _MockFavoritesStore(),
        );
        addTearDown(cubit.close);
        await cubit.init();

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: BlocProvider<SettingsCubit>.value(
                value: cubit,
                child: BlocBuilder<SettingsCubit, SettingsState>(
                  builder: (context, state) => SingleChildScrollView(
                    child: PluginSection(state: state),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('代理 127.0.0.1:7890'), findsOneWidget);
        expect(find.text('自定义域名'), findsOneWidget);

        // Tap tune button to open dialog and switch to 强制直连 + clear customBaseUrl
        await tester.tap(find.byTooltip('网络与域名设置'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('强制直连'));
        await tester.pumpAndSettle();

        final baseUrlField = find.byType(TextField).last;
        await tester.enterText(baseUrlField, '');
        await tester.tap(find.text('保存'));
        await tester.pumpAndSettle();

        expect(find.text('直连'), findsOneWidget);
        expect(find.text('自定义域名'), findsNothing);
      },
    );
  });
}
