import 'dart:async';

import 'package:comic_reader/core/ai/ai_service.dart';
import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/local/local_storage.dart';
import 'package:comic_reader/data/local/settings_store.dart';
import 'package:comic_reader/data/local/work_group_store.dart';
import 'package:comic_reader/data/sources/manga_source.dart';
import 'package:comic_reader/data/sources/source_registry.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/domain/repositories/manga_repository.dart';
import 'package:comic_reader/presentation/search/search_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:mocktail/mocktail.dart';

class _MockRepo extends Mock implements MangaRepository {}

class _MockAiService extends Mock implements AiService {}

class _InMemoryStorage implements LocalStorage {
  final Map<String, Map<String, dynamic>> _map = {};

  @override
  Future<Map<String, dynamic>?> read(String name) async {
    final v = _map[name];
    return v == null ? null : Map<String, dynamic>.from(v);
  }

  @override
  Future<void> write(String name, Map<String, dynamic> data) async {
    _map[name] = Map<String, dynamic>.from(data);
  }

  @override
  Future<void> delete(String name) async {
    _map.remove(name);
  }
}

class _FakeSource extends MangaSource {
  @override
  final String id;

  @override
  final String name;

  _FakeSource(this.id, this.name);

  @override
  String get shortName => name;

  @override
  String? get description => null;

  @override
  double get score => 5;

  @override
  String? get href => null;

  @override
  FetchConfig prepareDiscoveryFetch(int page, Map<String, String> filters) =>
      throw UnimplementedError();

  @override
  List<MangaSummary> parseDiscovery(dynamic data) => throw UnimplementedError();

  @override
  FetchConfig prepareSearchFetch(
    String keyword,
    int page,
    Map<String, String> filters,
  ) =>
      throw UnimplementedError();

  @override
  List<MangaSummary> parseSearch(dynamic data) => throw UnimplementedError();

  @override
  FetchConfig prepareMangaInfoFetch(String mangaId) =>
      throw UnimplementedError();

  @override
  MangaDetail parseMangaInfo(dynamic data, String mangaId) =>
      throw UnimplementedError();

  @override
  FetchConfig? prepareChapterListFetch(String mangaId, int page) => null;

  @override
  ChapterListResult parseChapterList(dynamic data, String mangaId) =>
      throw UnimplementedError();

  @override
  FetchConfig prepareChapterFetch(
    String mangaId,
    String chapterId,
    int page, {
    dynamic extra,
  }) =>
      throw UnimplementedError();

  @override
  ChapterResult parseChapter(
    dynamic data,
    String mangaId,
    String chapterId,
    int page,
  ) =>
      throw UnimplementedError();
}

MangaSummary _manga(String sourceId, String id, String title) => MangaSummary(
      id: id,
      sourceId: sourceId,
      title: title,
      coverUrl: '',
      author: '作者',
    );

void main() {
  late _MockRepo repo;
  late _MockAiService aiService;
  late SourceRegistry registry;
  late _InMemoryStorage storage;
  late SettingsStore settingsStore;
  late WorkGroupStore workGroupStore;

  setUp(() async {
    await GetIt.instance.reset();
    repo = _MockRepo();
    aiService = _MockAiService();

    registry = SourceRegistry();
    storage = _InMemoryStorage();
    settingsStore = SettingsStore(storage: storage);
    workGroupStore = WorkGroupStore(storage: storage);

    GetIt.instance.registerSingleton<MangaRepository>(repo);
    GetIt.instance.registerSingleton<SourceRegistry>(registry);
    GetIt.instance.registerSingleton<AiService>(aiService);
    GetIt.instance.registerSingleton<SettingsStore>(settingsStore);
    GetIt.instance.registerSingleton<WorkGroupStore>(workGroupStore);
  });

  tearDown(() async {
    await GetIt.instance.reset();
  });

  Widget buildApp() => const MaterialApp(home: SearchScreen());

  testWidgets('初始未搜索状态展示搜索历史，点击词条填入搜索框并立即触发搜索', (tester) async {
    registry.register(_FakeSource('s1', 'CopyManga'));
    await settingsStore.addSearchHistory('火影忍者');
    await settingsStore.addSearchHistory('海贼王');

    when(
      () => repo.searchManga('s1', '海贼王', 1, any()),
    ).thenAnswer((_) async => [_manga('s1', 'm1', '海贼王')]);
    when(
      () => repo.searchManga('s1', '海贼王', 2, any()),
    ).thenAnswer((_) async => const []);

    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();

    expect(find.text('最近搜索'), findsOneWidget);
    expect(find.text('清空'), findsOneWidget);
    expect(find.text('海贼王'), findsOneWidget);
    expect(find.text('火影忍者'), findsOneWidget);

    await tester.tap(find.widgetWithText(InputChip, '海贼王'));
    await tester.pumpAndSettle();

    final textField = tester.widget<TextField>(find.byType(TextField));
    expect(textField.controller?.text, '海贼王');
    verify(
      () => repo.searchManga('s1', '海贼王', 1, any()),
    ).called(1);
    expect(find.text('最近搜索'), findsNothing);
  });

  testWidgets('支持删除单条搜索历史与清空全部搜索历史', (tester) async {
    registry.register(_FakeSource('s1', 'CopyManga'));
    await settingsStore.addSearchHistory('火影忍者');
    await settingsStore.addSearchHistory('海贼王');

    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();

    // Tap the delete button inside the '海贼王' InputChip
    final chipFinder = find.widgetWithText(InputChip, '海贼王');
    final deleteIcon = find.descendant(
      of: chipFinder,
      matching: find.byIcon(Icons.close),
    );
    await tester.tap(deleteIcon);
    await tester.pumpAndSettle();

    expect(find.widgetWithText(InputChip, '海贼王'), findsNothing);
    expect(find.widgetWithText(InputChip, '火影忍者'), findsOneWidget);

    await tester.tap(find.text('清空'));
    await tester.pumpAndSettle();

    expect(find.text('最近搜索'), findsNothing);
    expect(find.text('输入关键词搜索'), findsOneWidget);
  });

  testWidgets('点击搜索框清除按钮清空输入、回到历史面板并取消进行中的旧搜索', (tester) async {
    registry.register(_FakeSource('s1', 'CopyManga'));
    final slowCompleter = Completer<List<MangaSummary>>();
    when(
      () => repo.searchManga('s1', '电锯人', 1, any()),
    ).thenAnswer((_) => slowCompleter.future);

    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), '电锯人');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    await tester.pump();

    expect(find.byIcon(Icons.clear), findsOneWidget);

    await tester.tap(find.byIcon(Icons.clear));
    await tester.pumpAndSettle();

    final textField = tester.widget<TextField>(find.byType(TextField));
    expect(textField.controller?.text, '');
    expect(find.text('最近搜索'), findsOneWidget);
    expect(find.widgetWithText(InputChip, '电锯人'), findsOneWidget);

    // Late completion from cancelled request must not overwrite history view
    slowCompleter.complete([_manga('s1', 'm_csm', '电锯人 第1部')]);
    await tester.pumpAndSettle();

    expect(find.text('最近搜索'), findsOneWidget);
    expect(find.text('电锯人 第1部'), findsNothing);
  });

  testWidgets('跨源聚合搜索流式展示：空源推进加载进度、首源返回立即展示结果与细进度条、全部完成后收起进度条并展示汇总',
      (tester) async {
    registry.register(_FakeSource('s1', '源一'));
    registry.register(_FakeSource('s2', '源二'));
    registry.register(_FakeSource('s3', '源三'));

    final c1 = Completer<List<MangaSummary>>();
    final c2 = Completer<List<MangaSummary>>();
    final c3 = Completer<List<MangaSummary>>();

    when(() => repo.searchManga('s1', '芙莉莲', 1, any()))
        .thenAnswer((_) => c1.future);
    when(() => repo.searchManga('s2', '芙莉莲', 1, any()))
        .thenAnswer((_) => c2.future);
    when(() => repo.searchManga('s3', '芙莉莲', 1, any()))
        .thenAnswer((_) => c3.future);

    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();

    // Switch to aggregate mode
    await tester.tap(find.text('聚合'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), '芙莉莲');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    await tester.pump();

    // All 3 running, 0 completed -> full loading with progress text
    expect(find.text('正在搜索各数据源 (0/3)...'), findsOneWidget);

    // s1 returns empty -> still loading with updated count (1/3)
    c1.complete(const []);
    await tester.pump();
    await tester.pump();
    expect(find.text('正在搜索各数据源 (1/3)...'), findsOneWidget);

    // s2 returns non-empty -> immediately renders result + top linear progress bar!
    c2.complete([_manga('s2', 'm_frieren', '葬送的芙莉莲')]);
    await tester.pump();
    await tester.pump();

    expect(find.text('葬送的芙莉莲'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text('已完成 2 / 3 个源...'), findsOneWidget);

    // s3 fails -> progress bar collapses, summary shows 3 searched & 1 failed
    c3.completeError(Exception('timeout'));
    await tester.pumpAndSettle();

    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text('已完成 2 / 3 个源...'), findsNothing);
    expect(find.text('已搜索 3 个源（1 个超时/失败）'), findsOneWidget);
    expect(find.text('葬送的芙莉莲'), findsOneWidget);
  });

  testWidgets('跨源同作品增量聚合展示多源标签并支持切换按源查看', (tester) async {
    registry.register(_FakeSource('s1', '拷贝漫画'));
    registry.register(_FakeSource('s2', '动漫之家'));

    when(() => repo.searchManga('s1', '海贼王', 1, any()))
        .thenAnswer((_) async => [_manga('s1', 'm1', '海贼王')]);
    when(() => repo.searchManga('s2', '海贼王', 1, any()))
        .thenAnswer((_) async => [_manga('s2', 'm2', '海贼王')]);

    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();

    await tester.tap(find.text('聚合'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), '海贼王');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    expect(find.text('已搜索 2 个源'), findsOneWidget);
    expect(find.text('2 个源'), findsOneWidget);
    expect(find.text('拷贝漫画'), findsOneWidget);
    expect(find.text('动漫之家'), findsOneWidget);

    await tester.tap(find.text('按源查看'));
    await tester.pumpAndSettle();

    expect(find.text('按作品聚合'), findsOneWidget);
    expect(find.text('1 条'), findsNWidgets(2));
  });

  testWidgets('单源搜索模式下再次打开漫画源选择器时直接定位到当前选中的漫画源', (tester) async {
    for (var i = 0; i < 30; i++) {
      registry.register(_FakeSource('s$i', '搜索源 $i'));
    }

    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();

    // 首次打开选择器并滚到底部选择「搜索源 22」
    await tester.tap(find.text('搜索源 0'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('搜索源 22'),
      300,
      scrollable: find.descendant(
        of: find.byType(BottomSheet),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.tap(find.text('搜索源 22'));
    await tester.pumpAndSettle();

    // 再次点击当前漫画源，弹窗应直接定位到「搜索源 22」，无需从头滚动
    await tester.tap(find.text('搜索源 22'));
    await tester.pumpAndSettle();

    expect(find.text('搜索源 0'), findsNothing);
    expect(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text('搜索源 22'),
      ),
      findsOneWidget,
    );
  });
}
