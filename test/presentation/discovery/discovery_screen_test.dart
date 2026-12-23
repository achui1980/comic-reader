import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/local/local_storage.dart';
import 'package:comic_reader/data/local/settings_store.dart';
import 'package:comic_reader/data/sources/manga_source.dart';
import 'package:comic_reader/data/sources/source_registry.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/domain/repositories/manga_repository.dart';
import 'package:comic_reader/presentation/discovery/discovery_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:mocktail/mocktail.dart';

class _MockRepo extends Mock implements MangaRepository {}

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
  String? get description => '测试发现源';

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

void main() {
  late _MockRepo repo;
  late SourceRegistry registry;
  late SettingsStore settingsStore;

  setUp(() async {
    await GetIt.instance.reset();
    repo = _MockRepo();
    registry = SourceRegistry();
    settingsStore = SettingsStore(storage: _InMemoryStorage());

    GetIt.instance.registerSingleton<MangaRepository>(repo);
    GetIt.instance.registerSingleton<SourceRegistry>(registry);
    GetIt.instance.registerSingleton<SettingsStore>(settingsStore);
  });

  tearDown(() async {
    await GetIt.instance.reset();
  });

  testWidgets('发现页切换漫画源后再次点击漫画源按钮直接定位到当前选中的漫画源', (tester) async {
    for (var i = 0; i < 30; i++) {
      registry.register(_FakeSource('s$i', '发现源 $i'));
    }
    when(() => repo.getDiscovery(any(), any(), any()))
        .thenAnswer((_) async => const []);

    await tester.pumpWidget(const MaterialApp(home: DiscoveryScreen()));
    await tester.pumpAndSettle();

    // 首次点击 ActionChip 打开选择器并滚到「发现源 22」
    await tester.tap(find.widgetWithText(ActionChip, '发现源 0'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('发现源 22'),
      300,
      scrollable: find.descendant(
        of: find.byType(BottomSheet),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.tap(find.text('发现源 22'));
    await tester.pumpAndSettle();

    // 再次点击顶部的「发现源 22」ActionChip，无需滚动即直接看到当前漫画源
    await tester.tap(find.widgetWithText(ActionChip, '发现源 22'));
    await tester.pumpAndSettle();

    expect(find.text('发现源 0'), findsNothing);
    expect(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text('发现源 22'),
      ),
      findsOneWidget,
    );
  });
}
