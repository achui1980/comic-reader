import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'package:comic_reader/core/ai/ai_service.dart';
import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/local/local_storage.dart';
import 'package:comic_reader/data/local/settings_store.dart';
import 'package:comic_reader/data/sources/manga_source.dart';
import 'package:comic_reader/data/sources/source_registry.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/domain/repositories/manga_repository.dart';
import 'package:comic_reader/presentation/search/bloc/search_cubit.dart';
import 'package:comic_reader/presentation/search/bloc/search_state.dart';

class MockMangaRepository extends Mock implements MangaRepository {}

class MockAiService extends Mock implements AiService {}

class _InMemoryLocalStorage implements LocalStorage {
  final Map<String, Map<String, dynamic>> _data = {};

  @override
  Future<Map<String, dynamic>?> read(String name) async {
    final v = _data[name];
    return v == null ? null : Map<String, dynamic>.from(v);
  }

  @override
  Future<void> write(String name, Map<String, dynamic> data) async {
    _data[name] = Map<String, dynamic>.from(data);
  }

  @override
  Future<void> delete(String name) async {
    _data.remove(name);
  }
}

/// Minimal source used only for its identity metadata in the registry.
/// The cubit never calls prepare*/parse* on it (the repository is mocked),
/// so those throw.
class _FakeSource extends MangaSource {
  _FakeSource({
    required this.fakeId,
    this.fakeIsAdult = false,
    this.fakeFirstPage = 1,
    this.fakeUsesWebViewFetch = false,
  });

  final String fakeId;
  final bool fakeIsAdult;
  final int fakeFirstPage;
  final bool fakeUsesWebViewFetch;

  @override
  String get id => fakeId;
  @override
  String get name => 'Source $fakeId';
  @override
  String get shortName => fakeId;
  @override
  String? get description => 'fake $fakeId';
  @override
  double get score => 1.0;
  @override
  String? get href => 'https://$fakeId.test';
  @override
  bool get isAdult => fakeIsAdult;
  @override
  int get firstPage => fakeFirstPage;
  @override
  bool get usesWebViewFetch => fakeUsesWebViewFetch;

  @override
  FetchConfig prepareSearchFetch(
          String keyword, int page, Map<String, String> filters) =>
      throw UnimplementedError();
  @override
  List<MangaSummary> parseSearch(dynamic response) =>
      throw UnimplementedError();
  @override
  FetchConfig prepareDiscoveryFetch(int page, Map<String, String> filters) =>
      throw UnimplementedError();
  @override
  List<MangaSummary> parseDiscovery(dynamic response) =>
      throw UnimplementedError();
  @override
  FetchConfig prepareMangaInfoFetch(String mangaId) =>
      throw UnimplementedError();
  @override
  MangaDetail parseMangaInfo(dynamic response, String mangaId) =>
      throw UnimplementedError();
  @override
  FetchConfig? prepareChapterListFetch(String mangaId, int page) =>
      throw UnimplementedError();
  @override
  ChapterListResult parseChapterList(dynamic response, String mangaId) =>
      throw UnimplementedError();
  @override
  FetchConfig prepareChapterFetch(String mangaId, String chapterId, int page,
          {dynamic extra}) =>
      throw UnimplementedError();
  @override
  ChapterResult parseChapter(
          dynamic response, String mangaId, String chapterId, int page) =>
      throw UnimplementedError();
}

MangaSummary _summary(
  String id,
  String sourceId,
  String title, {
  String author = '',
}) =>
    MangaSummary(
      id: id,
      sourceId: sourceId,
      title: title,
      coverUrl: 'https://$sourceId.test/$id.jpg',
      author: author,
    );

void main() {
  late MockMangaRepository repo;
  late SourceRegistry registry;
  late _InMemoryLocalStorage storage;
  late SettingsStore settingsStore;

  setUp(() {
    repo = MockMangaRepository();
    registry = SourceRegistry();
    storage = _InMemoryLocalStorage();
    settingsStore = SettingsStore(storage: storage);
  });

  SearchCubit buildCubit() =>
      SearchCubit(repository: repo, registry: registry);

  group('searchAll fan-out', () {
    test('empty keyword is a no-op', () async {
      registry.register(_FakeSource(fakeId: 'a'));
      final cubit = buildCubit();
      await cubit.searchAll('   ');
      expect(cubit.state.status, SearchStatus.initial);
      expect(cubit.state.slices, isEmpty);
      verifyNever(() => repo.searchManga(any(), any(), any(), any()));
      await cubit.close();
    });

    test('errors when there are no enabled sources', () async {
      final cubit = buildCubit();
      await cubit.searchAll('naruto');
      expect(cubit.state.status, SearchStatus.error);
      expect(cubit.state.aggregateMode, isTrue);
      expect(cubit.state.slices, isEmpty);
      await cubit.close();
    });

    test('fans out to every enabled source and populates a slice each',
        () async {
      registry.register(_FakeSource(fakeId: 'a'));
      registry.register(_FakeSource(fakeId: 'b'));
      when(() => repo.searchManga('a', 'q', 1, {}))
          .thenAnswer((_) async => [_summary('a1', 'a', 'Alpha')]);
      when(() => repo.searchManga('b', 'q', 1, {}))
          .thenAnswer((_) async => [_summary('b1', 'b', 'Beta')]);

      final cubit = buildCubit();
      await cubit.searchAll('q');

      expect(cubit.state.aggregateMode, isTrue);
      expect(cubit.state.status, SearchStatus.loaded);
      expect(cubit.state.slices.keys, containsAll(<String>['a', 'b']));
      expect(cubit.state.slices['a']!.status, SearchStatus.loaded);
      expect(cubit.state.slices['a']!.results.single.id, 'a1');
      expect(cubit.state.slices['b']!.results.single.id, 'b1');
      verify(() => repo.searchManga('a', 'q', 1, {})).called(1);
      verify(() => repo.searchManga('b', 'q', 1, {})).called(1);
      await cubit.close();
    });

    test('respects per-source firstPage', () async {
      registry.register(_FakeSource(fakeId: 'a', fakeFirstPage: 0));
      when(() => repo.searchManga('a', 'q', 0, {}))
          .thenAnswer((_) async => [_summary('a1', 'a', 'Alpha')]);

      final cubit = buildCubit();
      await cubit.searchAll('q');

      expect(cubit.state.slices['a']!.currentPage, 0);
      verify(() => repo.searchManga('a', 'q', 0, {})).called(1);
      await cubit.close();
    });
  });

  group('single-source failure does not block others', () {
    test('one source throwing marks only its slice as error', () async {
      registry.register(_FakeSource(fakeId: 'a'));
      registry.register(_FakeSource(fakeId: 'b'));
      when(() => repo.searchManga('a', 'q', 1, {}))
          .thenThrow(Exception('boom'));
      when(() => repo.searchManga('b', 'q', 1, {}))
          .thenAnswer((_) async => [_summary('b1', 'b', 'Beta')]);

      final cubit = buildCubit();
      await cubit.searchAll('q');

      expect(cubit.state.status, SearchStatus.loaded);
      expect(cubit.state.slices['a']!.status, SearchStatus.error);
      expect(cubit.state.slices['a']!.errorMessage, contains('boom'));
      expect(cubit.state.slices['a']!.hasMore, isFalse);
      expect(cubit.state.slices['b']!.status, SearchStatus.loaded);
      expect(cubit.state.slices['b']!.results.single.id, 'b1');
      await cubit.close();
    });

    test('retrySource re-runs a failed slice', () async {
      registry.register(_FakeSource(fakeId: 'a'));
      var call = 0;
      when(() => repo.searchManga('a', 'q', 1, {})).thenAnswer((_) async {
        call++;
        if (call == 1) throw Exception('boom');
        return [_summary('a1', 'a', 'Alpha')];
      });

      final cubit = buildCubit();
      await cubit.searchAll('q');
      expect(cubit.state.slices['a']!.status, SearchStatus.error);

      await cubit.retrySource('a');
      expect(cubit.state.slices['a']!.status, SearchStatus.loaded);
      expect(cubit.state.slices['a']!.results.single.id, 'a1');
      expect(cubit.state.slices['a']!.errorMessage, isNull);
      await cubit.close();
    });
  });

  group('dedupedAggregatedResults', () {
    test('collapses same work surfaced by multiple sources', () async {
      registry.register(_FakeSource(fakeId: 'a'));
      registry.register(_FakeSource(fakeId: 'b'));
      when(() => repo.searchManga('a', 'q', 1, {})).thenAnswer(
          (_) async => [_summary('a1', 'a', 'ＯＮＥ ＰＩＥＣＥ')]);
      when(() => repo.searchManga('b', 'q', 1, {}))
          .thenAnswer((_) async => [_summary('b1', 'b', 'one piece')]);

      final cubit = buildCubit();
      await cubit.searchAll('q');

      final deduped = cubit.dedupedAggregatedResults;
      expect(deduped, hasLength(1));
      expect(deduped.single.sourceId, 'a');
      await cubit.close();
    });

    test('keeps distinct works from different sources', () async {
      registry.register(_FakeSource(fakeId: 'a'));
      registry.register(_FakeSource(fakeId: 'b'));
      when(() => repo.searchManga('a', 'q', 1, {}))
          .thenAnswer((_) async => [_summary('a1', 'a', 'Alpha')]);
      when(() => repo.searchManga('b', 'q', 1, {}))
          .thenAnswer((_) async => [_summary('b1', 'b', 'Beta')]);

      final cubit = buildCubit();
      await cubit.searchAll('q');

      expect(cubit.dedupedAggregatedResults, hasLength(2));
      await cubit.close();
    });

    test('same title but different author are NOT collapsed', () async {
      registry.register(_FakeSource(fakeId: 'a'));
      registry.register(_FakeSource(fakeId: 'b'));
      when(() => repo.searchManga('a', 'q', 1, {})).thenAnswer(
          (_) async => [_summary('a1', 'a', 'Title', author: 'Author X')]);
      when(() => repo.searchManga('b', 'q', 1, {})).thenAnswer(
          (_) async => [_summary('b1', 'b', 'Title', author: 'Author Y')]);

      final cubit = buildCubit();
      await cubit.searchAll('q');

      expect(cubit.dedupedAggregatedResults, hasLength(2));
      await cubit.close();
    });
  });

  group('loadMoreSource', () {
    test('appends next page results for a single slice', () async {
      registry.register(_FakeSource(fakeId: 'a'));
      when(() => repo.searchManga('a', 'q', 1, {}))
          .thenAnswer((_) async => [_summary('a1', 'a', 'One')]);
      when(() => repo.searchManga('a', 'q', 2, {}))
          .thenAnswer((_) async => [_summary('a2', 'a', 'Two')]);

      final cubit = buildCubit();
      await cubit.searchAll('q');
      await cubit.loadMoreSource('a');

      final slice = cubit.state.slices['a']!;
      expect(slice.results.map((m) => m.id), ['a1', 'a2']);
      expect(slice.currentPage, 2);
      expect(slice.hasMore, isTrue);
      await cubit.close();
    });

    test('duplicate next page stops pagination (hasMore=false)', () async {
      registry.register(_FakeSource(fakeId: 'a'));
      when(() => repo.searchManga('a', 'q', 1, {}))
          .thenAnswer((_) async => [_summary('a1', 'a', 'One')]);
      when(() => repo.searchManga('a', 'q', 2, {}))
          .thenAnswer((_) async => [_summary('a1', 'a', 'One')]);

      final cubit = buildCubit();
      await cubit.searchAll('q');
      await cubit.loadMoreSource('a');

      final slice = cubit.state.slices['a']!;
      expect(slice.results, hasLength(1));
      expect(slice.hasMore, isFalse);
      await cubit.close();
    });
  });

  group('adult gating via registry.enabled', () {
    test('adult source is excluded until unlocked', () async {
      registry.register(_FakeSource(fakeId: 'safe'));
      registry.register(_FakeSource(fakeId: 'adult', fakeIsAdult: true));
      when(() => repo.searchManga(any(), any(), any(), any()))
          .thenAnswer((_) async => const []);

      final cubit = buildCubit();
      await cubit.searchAll('q');

      expect(cubit.state.slices.keys, ['safe']);
      verifyNever(() => repo.searchManga('adult', any(), any(), any()));
      await cubit.close();
    });

    test('adult source included once unlocked', () async {
      registry.register(_FakeSource(fakeId: 'safe'));
      registry.register(_FakeSource(fakeId: 'adult', fakeIsAdult: true));
      registry.setAdultUnlocked(true);
      when(() => repo.searchManga(any(), any(), any(), any()))
          .thenAnswer((_) async => const []);

      final cubit = buildCubit();
      await cubit.searchAll('q');

      expect(cubit.state.slices.keys, containsAll(<String>['safe', 'adult']));
      await cubit.close();
    });
  });

  group('有界并发双通道调度 (HTTP<=6, WebView<=1)', () {
    test('普通 HTTP 源并发峰值严格不超过 6，WebView 源严格不超过 1 且不阻塞普通源', () async {
      final httpGate = <String, Completer<List<MangaSummary>>>{};
      final webViewGate = <String, Completer<List<MangaSummary>>>{};

      for (var i = 0; i < 14; i++) {
        final id = 'http_$i';
        registry.register(_FakeSource(fakeId: id));
        httpGate[id] = Completer<List<MangaSummary>>();
      }
      for (var i = 0; i < 3; i++) {
        final id = 'wv_$i';
        registry.register(
          _FakeSource(fakeId: id, fakeUsesWebViewFetch: true),
        );
        webViewGate[id] = Completer<List<MangaSummary>>();
      }

      var inFlightHttp = 0;
      var maxInFlightHttp = 0;
      var inFlightWebView = 0;
      var maxInFlightWebView = 0;
      final startedHttp = <String>[];
      final startedWebView = <String>[];

      when(() => repo.searchManga(any(), '海贼王', 1, {})).thenAnswer((inv) async {
        final id = inv.positionalArguments[0] as String;
        if (id.startsWith('http_')) {
          inFlightHttp++;
          if (inFlightHttp > maxInFlightHttp) {
            maxInFlightHttp = inFlightHttp;
          }
          startedHttp.add(id);
          try {
            return await httpGate[id]!.future;
          } finally {
            inFlightHttp--;
          }
        } else {
          inFlightWebView++;
          if (inFlightWebView > maxInFlightWebView) {
            maxInFlightWebView = inFlightWebView;
          }
          startedWebView.add(id);
          try {
            return await webViewGate[id]!.future;
          } finally {
            inFlightWebView--;
          }
        }
      });

      final cubit = SearchCubit(
        repository: repo,
        registry: registry,
        settingsStore: settingsStore,
      );

      final searchFuture = cubit.searchAll('海贼王');
      await pumpEventQueue();

      expect(inFlightHttp, 6);
      expect(maxInFlightHttp, 6);
      expect(startedHttp, hasLength(6));
      expect(inFlightWebView, 1);
      expect(maxInFlightWebView, 1);
      expect(startedWebView, ['wv_0']);

      while (startedHttp.any((id) => !httpGate[id]!.isCompleted)) {
        final batch = startedHttp
            .where((id) => !httpGate[id]!.isCompleted)
            .toList(growable: false);
        for (final id in batch) {
          httpGate[id]!.complete([_summary('m_$id', id, 'Title $id')]);
          await pumpEventQueue();
          expect(maxInFlightHttp, lessThanOrEqualTo(6));
        }
      }

      expect(startedHttp, hasLength(14));
      expect(inFlightHttp, 0);
      expect(cubit.state.completedSourcesCount, 14);
      expect(cubit.state.totalSourcesCount, 17);
      expect(cubit.state.isSearching, isTrue);
      expect(startedWebView, ['wv_0']);
      expect(maxInFlightWebView, 1);

      for (var i = 0; i < 3; i++) {
        final id = 'wv_$i';
        expect(startedWebView, hasLength(i + 1));
        webViewGate[id]!.complete([_summary('m_$id', id, 'WV $id')]);
        await pumpEventQueue();
        expect(maxInFlightWebView, 1);
      }

      await searchFuture;
      expect(cubit.state.isSearching, isFalse);
      expect(cubit.state.completedSourcesCount, 17);
      expect(cubit.state.failedSourcesCount, 0);
      await cubit.close();
    });

    test('单源超时自动计入失败源，不阻塞整个聚合搜索收尾', () async {
      registry.register(_FakeSource(fakeId: 'fast'));
      registry.register(_FakeSource(fakeId: 'hung'));

      final neverCompletes = Completer<List<MangaSummary>>();
      when(() => repo.searchManga('fast', 'q', 1, {}))
          .thenAnswer((_) async => [_summary('1', 'fast', 'Fast Comic')]);
      when(() => repo.searchManga('hung', 'q', 1, {}))
          .thenAnswer((_) => neverCompletes.future);

      final cubit = SearchCubit(
        repository: repo,
        registry: registry,
        sourceTimeout: const Duration(milliseconds: 40),
      );

      await cubit.searchAll('q');

      expect(cubit.state.status, SearchStatus.loaded);
      expect(cubit.state.isSearching, isFalse);
      expect(cubit.state.completedSourcesCount, 2);
      expect(cubit.state.totalSourcesCount, 2);
      expect(cubit.state.failedSourcesCount, 1);
      expect(cubit.state.slices['hung']!.status, SearchStatus.error);
      expect(cubit.state.slices['fast']!.status, SearchStatus.loaded);
      await cubit.close();
    });
  });

  group('流式渐进展示与实时进度合并', () {
    test('快源返回后立即展示结果并增量合并 WorkGroup，无需等待慢源', () async {
      registry.register(_FakeSource(fakeId: 'empty_fast'));
      registry.register(_FakeSource(fakeId: 'hit_fast'));
      registry.register(_FakeSource(fakeId: 'hit_slow'));

      final emptyGate = Completer<List<MangaSummary>>();
      final fastHitGate = Completer<List<MangaSummary>>();
      final slowHitGate = Completer<List<MangaSummary>>();

      when(() => repo.searchManga('empty_fast', '迷宫饭', 1, {}))
          .thenAnswer((_) => emptyGate.future);
      when(() => repo.searchManga('hit_fast', '迷宫饭', 1, {}))
          .thenAnswer((_) => fastHitGate.future);
      when(() => repo.searchManga('hit_slow', '迷宫饭', 1, {}))
          .thenAnswer((_) => slowHitGate.future);

      final cubit = SearchCubit(repository: repo, registry: registry);
      final emitted = <SearchState>[];
      final sub = cubit.stream.listen(emitted.add);

      final future = cubit.searchAll('迷宫饭');
      await pumpEventQueue();

      expect(cubit.state.status, SearchStatus.loading);
      expect(cubit.state.isSearching, isTrue);
      expect(cubit.state.completedSourcesCount, 0);
      expect(cubit.state.totalSourcesCount, 3);

      emptyGate.complete(const []);
      await pumpEventQueue();
      expect(cubit.state.status, SearchStatus.loading);
      expect(cubit.state.isSearching, isTrue);
      expect(cubit.state.completedSourcesCount, 1);
      expect(cubit.state.aggregatedGroups, isEmpty);

      fastHitGate.complete([
        _summary('f1', 'hit_fast', '迷宫饭', author: '九井谅子'),
      ]);
      await pumpEventQueue();
      expect(cubit.state.status, SearchStatus.loaded);
      expect(cubit.state.isSearching, isTrue);
      expect(cubit.state.completedSourcesCount, 2);
      expect(cubit.state.aggregatedGroups, hasLength(1));
      expect(cubit.state.aggregatedGroups.single.members, hasLength(1));

      slowHitGate.complete([
        _summary('s1', 'hit_slow', '迷宫饭', author: '九井谅子'),
      ]);
      await future;

      expect(cubit.state.status, SearchStatus.loaded);
      expect(cubit.state.isSearching, isFalse);
      expect(cubit.state.completedSourcesCount, 3);
      expect(cubit.state.totalSourcesCount, 3);
      expect(cubit.state.failedSourcesCount, 0);
      expect(cubit.state.aggregatedGroups, hasLength(1));
      expect(cubit.state.aggregatedGroups.single.members, hasLength(2));

      await sub.cancel();
      await cubit.close();
    });
  });

  group('搜索请求代际竞态保护 (Request Generation Guard)', () {
    test('单源搜索：先搜慢请求 A 再改搜快请求 B，慢返回的 A 绝不覆盖 B', () async {
      registry.register(_FakeSource(fakeId: 's1'));
      final slowA = Completer<List<MangaSummary>>();
      final fastB = Completer<List<MangaSummary>>();

      when(() => repo.searchManga('s1', 'QueryA', 1, {}))
          .thenAnswer((_) => slowA.future);
      when(() => repo.searchManga('s1', 'QueryB', 1, {}))
          .thenAnswer((_) => fastB.future);

      final cubit = SearchCubit(repository: repo, registry: registry)
        ..init('s1');

      final futureA = cubit.search('QueryA');
      await pumpEventQueue();

      final futureB = cubit.search('QueryB');
      await pumpEventQueue();

      fastB.complete([_summary('b1', 's1', 'Result B')]);
      await futureB;
      expect(cubit.state.keyword, 'QueryB');
      expect(cubit.state.results.map((e) => e.id), ['b1']);

      slowA.complete([_summary('a1', 's1', 'Result A')]);
      await futureA;

      expect(cubit.state.keyword, 'QueryB');
      expect(cubit.state.results.map((e) => e.id), ['b1']);
      await cubit.close();
    });

    test('跨源聚合搜索：A 在飞时改搜 B，A 晚到的分片不会污染 B 的结果', () async {
      registry.register(_FakeSource(fakeId: 's1'));
      registry.register(_FakeSource(fakeId: 's2'));

      final slowA1 = Completer<List<MangaSummary>>();
      final slowA2 = Completer<List<MangaSummary>>();

      when(() => repo.searchManga('s1', 'A', 1, {}))
          .thenAnswer((_) => slowA1.future);
      when(() => repo.searchManga('s2', 'A', 1, {}))
          .thenAnswer((_) => slowA2.future);
      when(() => repo.searchManga('s1', 'B', 1, {}))
          .thenAnswer((_) async => [_summary('b1', 's1', 'Book B1')]);
      when(() => repo.searchManga('s2', 'B', 1, {}))
          .thenAnswer((_) async => [_summary('b2', 's2', 'Book B2')]);

      final cubit = SearchCubit(repository: repo, registry: registry);

      final futureA = cubit.searchAll('A');
      await pumpEventQueue();

      final futureB = cubit.searchAll('B');
      await futureB;

      expect(cubit.state.keyword, 'B');
      expect(cubit.state.aggregatedResults.map((e) => e.id), ['b1', 'b2']);

      slowA1.complete([_summary('a1', 's1', 'Book A1')]);
      slowA2.complete([_summary('a2', 's2', 'Book A2')]);
      await futureA;

      expect(cubit.state.keyword, 'B');
      expect(cubit.state.aggregatedResults.map((e) => e.id), ['b1', 'b2']);
      await cubit.close();
    });

    test('AI 查询改写阶段竞态：AI 解析慢请求 A 期间用户改搜 B，A 解析结果被丢弃', () async {
      registry.register(_FakeSource(fakeId: 's1'));
      final mockAi = MockAiService();
      final slowIntentA = Completer<SearchIntent?>();

      when(() => mockAi.parseSearchIntent('找一部海盗漫画'))
          .thenAnswer((_) => slowIntentA.future);
      when(() => repo.searchManga('s1', '火影忍者', 1, {}))
          .thenAnswer((_) async => [_summary('n1', 's1', '火影忍者')]);

      final cubit = SearchCubit(
        repository: repo,
        registry: registry,
        aiService: mockAi,
      )..init('s1');

      cubit.setAiMode(true);
      final futureA = cubit.submitQuery('找一部海盗漫画');
      await pumpEventQueue();

      cubit.setAiMode(false);
      await cubit.submitQuery('火影忍者');

      expect(cubit.state.keyword, '火影忍者');
      expect(cubit.state.results.single.id, 'n1');

      slowIntentA.complete(const SearchIntent(keywords: ['海贼王']));
      await futureA;

      expect(cubit.state.keyword, '火影忍者');
      expect(cubit.state.results.single.id, 'n1');
      verifyNever(() => repo.searchManga('s1', '海贼王', any(), any()));
      await cubit.close();
    });

    test('分页 loadMore 竞态：loadMore 在飞时发起新搜索或修改筛选项，旧分页结果被丢弃', () async {
      registry.register(_FakeSource(fakeId: 's1'));
      final page2Gate = Completer<List<MangaSummary>>();

      when(() => repo.searchManga('s1', 'A', 1, {}))
          .thenAnswer((_) async => [_summary('a1', 's1', 'A Page 1')]);
      when(() => repo.searchManga('s1', 'A', 2, {}))
          .thenAnswer((_) => page2Gate.future);
      when(() => repo.searchManga('s1', 'A', 1, {'sort': 'hot'}))
          .thenAnswer((_) async => [_summary('ah1', 's1', 'A Hot 1')]);

      final cubit = SearchCubit(repository: repo, registry: registry)
        ..init('s1');

      await cubit.search('A');
      final loadMoreFuture = cubit.loadMore();
      await pumpEventQueue();

      await cubit.updateFilter('sort', 'hot');
      expect(cubit.state.results.map((m) => m.id), ['ah1']);

      page2Gate.complete([_summary('a2', 's1', 'A Page 2 Stale')]);
      await loadMoreFuture;

      expect(cubit.state.results.map((m) => m.id), ['ah1']);
      expect(cubit.state.currentPage, 1);
      await cubit.close();
    });

    test('Cubit 关闭后在飞请求返回不抛异常', () async {
      registry.register(_FakeSource(fakeId: 's1'));
      final gate = Completer<List<MangaSummary>>();
      when(() => repo.searchManga('s1', 'q', 1, {}))
          .thenAnswer((_) => gate.future);

      final cubit = SearchCubit(repository: repo, registry: registry)
        ..init('s1');

      final future = cubit.search('q');
      await pumpEventQueue();
      await cubit.close();

      gate.complete([_summary('1', 's1', 'One')]);
      await expectLater(future, completes);
    });
  });

  group('搜索历史与清空交互联动', () {
    test('init 加载历史，搜索自动去重置顶，支持单条删除、清空历史与清空当前搜索', () async {
      await settingsStore.addSearchHistory('旧词1');
      await settingsStore.addSearchHistory('旧词2');

      registry.register(_FakeSource(fakeId: 's1'));
      final slowGate = Completer<List<MangaSummary>>();
      when(() => repo.searchManga('s1', '新词', 1, {}))
          .thenAnswer((_) async => [_summary('1', 's1', 'New Comic')]);
      when(() => repo.searchManga('s1', '慢搜索', 1, {}))
          .thenAnswer((_) => slowGate.future);

      final cubit = SearchCubit(
        repository: repo,
        registry: registry,
        settingsStore: settingsStore,
      );
      await cubit.init('s1');

      expect(cubit.state.searchHistory, ['旧词2', '旧词1']);

      await cubit.search('  新词  ');
      expect(cubit.state.searchHistory, ['新词', '旧词2', '旧词1']);
      expect((await settingsStore.load()).searchHistory, ['新词', '旧词2', '旧词1']);

      await cubit.deleteHistoryItem('旧词2');
      expect(cubit.state.searchHistory, ['新词', '旧词1']);
      expect((await settingsStore.load()).searchHistory, ['新词', '旧词1']);

      final pending = cubit.search('慢搜索');
      await pumpEventQueue();
      cubit.clearSearch();

      expect(cubit.state.status, SearchStatus.initial);
      expect(cubit.state.keyword, isEmpty);
      expect(cubit.state.results, isEmpty);
      expect(cubit.state.searchHistory, ['慢搜索', '新词', '旧词1']);

      slowGate.complete([_summary('2', 's1', 'Should Be Ignored')]);
      await pending;
      expect(cubit.state.status, SearchStatus.initial);
      expect(cubit.state.results, isEmpty);

      await cubit.clearHistory();
      expect(cubit.state.searchHistory, isEmpty);
      expect((await settingsStore.load()).searchHistory, isEmpty);

      await cubit.close();
    });
  });
}
