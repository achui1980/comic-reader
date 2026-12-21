import 'package:comic_reader/data/local/favorites_store.dart';
import 'package:comic_reader/data/local/local_storage.dart';
import 'package:comic_reader/data/local/settings_store.dart';
import 'package:comic_reader/data/sources/source_registry.dart';
import 'package:comic_reader/presentation/settings/bloc/settings_cubit.dart';
import 'package:comic_reader/presentation/settings/bloc/settings_state.dart';
import 'package:comic_reader/presentation/settings/sections/reader_enhancements_section.dart';
import 'package:comic_reader/presentation/settings/sections/reading_section.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _MockSettingsStore extends Mock implements SettingsStore {}

class _MockLocalStorage extends Mock implements LocalStorage {}

class _MockFavoritesStore extends Mock implements FavoritesStore {}

void main() {
  setUpAll(() {
    registerFallbackValue(const AppSettings());
  });

  late _MockSettingsStore store;
  late AppSettings persisted;
  late SettingsCubit cubit;

  setUp(() async {
    store = _MockSettingsStore();
    persisted = const AppSettings();
    when(() => store.load()).thenAnswer((_) async => persisted);
    when(() => store.save(any())).thenAnswer((invocation) async {
      persisted = invocation.positionalArguments.first as AppSettings;
    });

    cubit = SettingsCubit(
      settingsStore: store,
      localStorage: _MockLocalStorage(),
      sourceRegistry: SourceRegistry(),
      favoritesStore: _MockFavoritesStore(),
    );
    await cubit.init();
  });

  tearDown(() async {
    await cubit.close();
  });

  Widget buildHarness() {
    return MaterialApp(
      home: Scaffold(
        body: BlocProvider<SettingsCubit>.value(
          value: cubit,
          child: BlocBuilder<SettingsCubit, SettingsState>(
            builder: (context, state) => SingleChildScrollView(
              child: Column(
                children: [
                  ReadingSection(state: state),
                  ReaderEnhancementsSection(state: state),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('ReadingSection 支持三档双页模式切换与封面单独显示子开关', (tester) async {
    await tester.pumpWidget(buildHarness());

    expect(find.text('双页模式'), findsOneWidget);
    expect(find.text('关闭'), findsOneWidget);
    expect(find.text('自动（宽屏）'), findsOneWidget);
    expect(find.text('强制开启'), findsOneWidget);
    // 默认 single 模式下隐藏子开关
    expect(find.text('首页封面单独显示'), findsNothing);

    // 切换到「自动（宽屏）」后显示「首页封面单独显示」子开关
    await tester.tap(find.text('自动（宽屏）'));
    await tester.pumpAndSettle();

    expect(cubit.state.settings.dualPageMode, DualPageMode.auto);
    expect(persisted.dualPageMode, DualPageMode.auto);
    expect(find.text('首页封面单独显示'), findsOneWidget);
    expect(cubit.state.settings.dualPageCoverAlone, isTrue);

    // 点击关闭「首页封面单独显示」
    await tester.tap(find.text('首页封面单独显示'));
    await tester.pumpAndSettle();

    expect(cubit.state.settings.dualPageCoverAlone, isFalse);
    expect(persisted.dualPageCoverAlone, isFalse);

    // 切换到「强制开启」
    await tester.tap(find.text('强制开启'));
    await tester.pumpAndSettle();

    expect(cubit.state.settings.dualPageMode, DualPageMode.dual);
    expect(persisted.dualPageMode, DualPageMode.dual);
    expect(find.text('首页封面单独显示'), findsOneWidget);

    // 切回「关闭」后隐藏子开关
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();

    expect(cubit.state.settings.dualPageMode, DualPageMode.single);
    expect(find.text('首页封面单独显示'), findsNothing);
  });

  testWidgets('ReaderEnhancementsSection 支持自动裁切白边/黑边开关及说明文案', (tester) async {
    await tester.pumpWidget(buildHarness());

    expect(find.text('自动裁切白边/黑边'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is Text &&
            (w.data?.contains('横向') ?? false) &&
            (w.data?.contains('条漫') ?? false),
      ),
      findsOneWidget,
    );
    expect(cubit.state.settings.cropBorders, isFalse);

    await tester.scrollUntilVisible(find.text('自动裁切白边/黑边'), 120);
    await tester.tap(find.text('自动裁切白边/黑边'));
    await tester.pumpAndSettle();

    expect(cubit.state.settings.cropBorders, isTrue);
    expect(persisted.cropBorders, isTrue);
  });

  testWidgets('窄屏视口（360x800）渲染双页与裁边设置无布局溢出', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await cubit.setDualPageMode(DualPageMode.auto);
    await tester.pumpWidget(buildHarness());
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('双页模式'), findsOneWidget);
    expect(find.text('首页封面单独显示'), findsOneWidget);
    expect(find.text('自动裁切白边/黑边'), findsOneWidget);
  });
}
