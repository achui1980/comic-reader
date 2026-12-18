import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:comic_reader/core/ai/ai_service.dart';
import 'package:comic_reader/data/local/settings_store.dart';
import 'package:comic_reader/data/local/work_group_store.dart';
import 'package:comic_reader/data/sources/manga_source.dart';
import 'package:comic_reader/data/sources/source_registry.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/domain/repositories/manga_repository.dart';
import 'search_state.dart';

class SearchCubit extends Cubit<SearchState> {
  /// 普通 HTTP 数据源并发上限。
  static const int defaultHttpConcurrency = 6;

  /// WebView Fetch 数据源并发上限（串行排队，避免争抢原生 WebView 实例）。
  static const int defaultWebViewConcurrency = 1;

  /// 聚合搜索模式下单源请求超时时间。
  static const Duration defaultSourceTimeout = Duration(seconds: 15);

  static const int _maxHistoryItems = 20;

  final MangaRepository _repository;
  final SourceRegistry _registry;
  final AiService? _aiService;
  final WorkGroupStore? _workGroupStore;
  final SettingsStore? _settingsStore;
  final int _maxHttpConcurrency;
  final int _maxWebViewConcurrency;
  final Duration _sourceTimeout;

  /// 请求代际计数器，用于取消过期异步回调、防止竞态覆盖。
  int _activeSearchId = 0;

  SearchCubit({
    required MangaRepository repository,
    required SourceRegistry registry,
    AiService? aiService,
    WorkGroupStore? workGroupStore,
    SettingsStore? settingsStore,
    int maxHttpConcurrency = defaultHttpConcurrency,
    int maxWebViewConcurrency = defaultWebViewConcurrency,
    Duration sourceTimeout = defaultSourceTimeout,
  })  : _repository = repository,
        _registry = registry,
        _aiService = aiService,
        _workGroupStore = workGroupStore,
        _settingsStore = settingsStore,
        _maxHttpConcurrency = maxHttpConcurrency,
        _maxWebViewConcurrency = maxWebViewConcurrency,
        _sourceTimeout = sourceTimeout,
        super(const SearchState());

  Future<void> init([String? initialSourceId]) async {
    final id = initialSourceId ?? _registry.defaultSource?.id ?? '';
    if (id.isNotEmpty && !isClosed) {
      emit(state.copyWith(sourceId: id));
    }
    final store = _settingsStore;
    if (store != null) {
      final settings = await store.load();
      if (isClosed) return;
      emit(state.copyWith(searchHistory: settings.searchHistory));
    }
  }

  void changeSource(String sourceId) {
    if (sourceId == state.sourceId) return;
    final source = _registry.get(sourceId);
    if (source == null) return;
    ++_activeSearchId;
    emit(state.copyWith(
      sourceId: sourceId,
      filters: const {},
      results: const [],
      status: SearchStatus.initial,
      isSearching: false,
      clearError: true,
    ));
    if (state.keyword.isNotEmpty) {
      search(state.keyword);
    }
  }

  /// 修改单源筛选项并在已有关键词时自动重新触发搜索。
  Future<void> updateFilter(String key, String value) async {
    final nextFilters = Map<String, String>.from(state.filters);
    if (value.isEmpty) {
      nextFilters.remove(key);
    } else {
      nextFilters[key] = value;
    }
    ++_activeSearchId;
    emit(state.copyWith(filters: Map.unmodifiable(nextFilters)));
    if (state.keyword.isNotEmpty) {
      if (state.aggregateMode) {
        await searchAll(state.keyword);
      } else {
        await search(state.keyword);
      }
    }
  }

  SourceRegistry get registry => _registry;

  /// Whether AI-assisted search is available (service injected & configured).
  Future<bool> get aiAvailable async {
    final svc = _aiService;
    if (svc == null) return false;
    return svc.isUsable;
  }

  /// Toggle AI-assisted natural-language search on/off.
  void setAiMode(bool enabled) {
    if (enabled == state.aiMode) return;
    emit(state.copyWith(aiMode: enabled, aiInterpretation: ''));
  }

  /// 清空当前搜索词并返回初始搜索历史面板，同时递增代际 ID 取消在飞请求。
  void clearSearch() {
    ++_activeSearchId;
    if (isClosed) return;
    emit(state.copyWith(
      status: SearchStatus.initial,
      keyword: '',
      results: const [],
      slices: const {},
      aggregatedGroups: const [],
      completedSourcesCount: 0,
      totalSourcesCount: 0,
      failedSourcesCount: 0,
      isSearching: false,
      aiInterpretation: '',
      clearError: true,
    ));
  }

  /// 删除单条搜索历史记录。
  Future<void> deleteHistoryItem(String query) async {
    final normalized = query.trim().toLowerCase();
    final optimistic = state.searchHistory
        .where((item) => item != query && item.toLowerCase() != normalized)
        .toList(growable: false);
    if (!isClosed) {
      emit(state.copyWith(searchHistory: optimistic));
    }
    final store = _settingsStore;
    if (store != null) {
      final persisted = await store.removeSearchHistory(query);
      if (isClosed) return;
      emit(state.copyWith(searchHistory: persisted));
    }
  }

  /// 清空全部本地搜索历史记录。
  Future<void> clearHistory() async {
    if (!isClosed) {
      emit(state.copyWith(searchHistory: const []));
    }
    final store = _settingsStore;
    if (store != null) {
      await store.clearSearchHistory();
    }
  }

  List<String> _prependHistory(List<String> current, String query) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return current;
    final normalized = trimmed.toLowerCase();
    return <String>[
      trimmed,
      ...current.where((item) => item.toLowerCase() != normalized),
    ].take(_maxHistoryItems).toList(growable: false);
  }

  Future<void> _persistHistory(String query) async {
    final store = _settingsStore;
    if (store == null) return;
    final updated =
        await store.addSearchHistory(query, maxItems: _maxHistoryItems);
    if (!isClosed) {
      emit(state.copyWith(searchHistory: updated));
    }
  }

  /// Entry point used by the UI on submit.
  Future<void> submitQuery(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return;

    if (!state.aiMode || _aiService == null) {
      if (!isClosed) {
        emit(state.copyWith(aiInterpretation: ''));
      }
      await _dispatchSearch(trimmed);
      return;
    }

    final searchId = ++_activeSearchId;
    emit(state.copyWith(
      status: SearchStatus.loading,
      isSearching: true,
      aiInterpretation: '正在理解你的描述…',
      clearError: true,
    ));

    SearchIntent? intent;
    try {
      intent = await _aiService.parseSearchIntent(trimmed);
    } catch (e) {
      debugPrint('[search] AI 解析搜索意图失败，回退为普通搜索: $e');
      intent = null;
    }

    if (isClosed || searchId != _activeSearchId) return;

    final effectiveQuery =
        (intent != null && intent.primaryQuery.isNotEmpty)
            ? intent.primaryQuery
            : trimmed;

    final note = (intent != null && intent.primaryQuery.isNotEmpty)
        ? 'AI 理解：“$trimmed” → 关键词「$effectiveQuery」'
            '${intent.tags.isNotEmpty ? '（标签：${intent.tags.join('、')}）' : ''}'
        : 'AI 未能提炼关键词，已按原文搜索。';

    emit(state.copyWith(aiInterpretation: note));
    await _dispatchSearch(effectiveQuery);
  }

  Future<void> _dispatchSearch(String keyword) async {
    if (state.aggregateMode) {
      await searchAll(keyword);
    } else {
      await search(keyword);
    }
  }

  /// Switch between aggregate (cross-source) and single-source modes.
  void setAggregateMode(bool aggregate) {
    if (aggregate == state.aggregateMode) return;
    ++_activeSearchId;
    emit(state.copyWith(
      aggregateMode: aggregate,
      status: SearchStatus.initial,
      results: const [],
      slices: const {},
      aggregatedGroups: const [],
      completedSourcesCount: 0,
      totalSourcesCount: 0,
      failedSourcesCount: 0,
      isSearching: false,
      clearError: true,
    ));
    if (state.keyword.isNotEmpty) {
      if (aggregate) {
        searchAll(state.keyword);
      } else {
        search(state.keyword);
      }
    }
  }

  // ==========================================================================
  // Single-source path (legacy, backward compatible)
  // ==========================================================================

  Future<void> search(String keyword) async {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty) return;

    final searchId = ++_activeSearchId;
    final nextHistory = _prependHistory(state.searchHistory, trimmed);
    final historyFuture = _persistHistory(trimmed);

    final source = _registry.get(state.sourceId);
    final firstPage = source?.firstPage ?? 1;
    final requestFilters = Map<String, String>.from(state.filters);

    emit(state.copyWith(
      status: SearchStatus.loading,
      keyword: trimmed,
      results: const [],
      currentPage: firstPage,
      hasMore: true,
      completedSourcesCount: 0,
      totalSourcesCount: 0,
      failedSourcesCount: 0,
      isSearching: true,
      searchHistory: nextHistory,
      clearError: true,
    ));

    try {
      final results = await _repository.searchManga(
        state.sourceId,
        trimmed,
        firstPage,
        requestFilters,
      );
      if (isClosed || searchId != _activeSearchId) return;
      emit(state.copyWith(
        status: SearchStatus.loaded,
        results: results,
        hasMore: results.isNotEmpty,
        isSearching: false,
      ));
    } catch (e) {
      if (isClosed || searchId != _activeSearchId) return;
      emit(state.copyWith(
        status: SearchStatus.error,
        errorMessage: e.toString(),
        isSearching: false,
      ));
    } finally {
      await historyFuture;
    }
  }

  Future<void> loadMore() async {
    if (state.status == SearchStatus.loadingMore ||
        !state.hasMore ||
        state.keyword.isEmpty) {
      return;
    }
    final searchId = _activeSearchId;
    final requestFilters = Map<String, String>.from(state.filters);
    emit(state.copyWith(status: SearchStatus.loadingMore));
    try {
      final nextPage = state.currentPage + 1;
      final results = await _repository.searchManga(
        state.sourceId,
        state.keyword,
        nextPage,
        requestFilters,
      );
      if (isClosed || searchId != _activeSearchId) return;

      final existingIds = state.results.map((m) => m.id).toSet();
      final newResults =
          results.where((m) => !existingIds.contains(m.id)).toList();

      if (results.isNotEmpty && newResults.isEmpty) {
        emit(state.copyWith(
          status: SearchStatus.loaded,
          hasMore: false,
        ));
        return;
      }

      emit(state.copyWith(
        status: SearchStatus.loaded,
        results: [...state.results, ...newResults],
        currentPage: nextPage,
        hasMore: newResults.isNotEmpty,
      ));
    } catch (e) {
      if (isClosed || searchId != _activeSearchId) return;
      emit(state.copyWith(status: SearchStatus.loaded));
    }
  }

  Future<void> refresh() async {
    if (state.keyword.isEmpty) return;
    if (state.aggregateMode) {
      await searchAll(state.keyword);
      return;
    }
    final searchId = ++_activeSearchId;
    final source = _registry.get(state.sourceId);
    final firstPage = source?.firstPage ?? 1;
    final requestFilters = Map<String, String>.from(state.filters);
    emit(state.copyWith(
      status: SearchStatus.loading,
      currentPage: firstPage,
      hasMore: true,
      isSearching: true,
      clearError: true,
    ));
    try {
      final results = await _repository.searchManga(
        state.sourceId,
        state.keyword,
        firstPage,
        requestFilters,
      );
      if (isClosed || searchId != _activeSearchId) return;
      emit(state.copyWith(
        status: SearchStatus.loaded,
        results: results,
        hasMore: results.isNotEmpty,
        isSearching: false,
      ));
    } catch (e) {
      if (isClosed || searchId != _activeSearchId) return;
      emit(state.copyWith(
        status: SearchStatus.error,
        errorMessage: e.toString(),
        isSearching: false,
      ));
    }
  }

  // ==========================================================================
  // Cross-source (aggregate) path — 有界双通道并发池 + 流式渐进合并
  // ==========================================================================

  Future<void> searchAll(String keyword) async {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty) return;

    final searchId = ++_activeSearchId;
    final nextHistory = _prependHistory(state.searchHistory, trimmed);
    final historyFuture = _persistHistory(trimmed);

    final sources = _registry.enabled;
    if (sources.isEmpty) {
      emit(state.copyWith(
        aggregateMode: true,
        keyword: trimmed,
        status: SearchStatus.error,
        errorMessage: 'No enabled sources',
        slices: const {},
        aggregatedGroups: const [],
        completedSourcesCount: 0,
        totalSourcesCount: 0,
        failedSourcesCount: 0,
        isSearching: false,
        searchHistory: nextHistory,
      ));
      await historyFuture;
      return;
    }

    final seeded = <String, SourceSearchSlice>{
      for (final s in sources)
        s.id: SourceSearchSlice(
          sourceId: s.id,
          status: SearchStatus.loading,
          currentPage: s.firstPage,
        ),
    };

    emit(state.copyWith(
      aggregateMode: true,
      keyword: trimmed,
      status: SearchStatus.loading,
      results: const [],
      slices: Map.unmodifiable(seeded),
      aggregatedGroups: const [],
      completedSourcesCount: 0,
      totalSourcesCount: sources.length,
      failedSourcesCount: 0,
      isSearching: true,
      searchHistory: nextHistory,
      clearError: true,
    ));

    // 拆分为两路独立有界并发池：普通 HTTP 源 (<=6) 与 WebView Fetch 源 (<=1)
    final httpSources =
        sources.where((s) => !s.usesWebViewFetch).toList(growable: false);
    final webViewSources =
        sources.where((s) => s.usesWebViewFetch).toList(growable: false);

    Future<void> runSingleSource(MangaSource s) async {
      if (isClosed || searchId != _activeSearchId) return;
      try {
        final results = await _repository
            .searchManga(s.id, trimmed, s.firstPage, {})
            .timeout(_sourceTimeout);
        if (isClosed || searchId != _activeSearchId) return;
        _settleSliceAndEmit(
          searchId: searchId,
          sourceId: s.id,
          recomputeGroups: results.isNotEmpty,
          update: (prev) => prev.copyWith(
            status: SearchStatus.loaded,
            results: results,
            hasMore: results.isNotEmpty,
            clearError: true,
          ),
        );
      } catch (e) {
        if (isClosed || searchId != _activeSearchId) return;
        final message = e is TimeoutException
            ? '请求超时 (${_sourceTimeout.inSeconds}s)'
            : e.toString();
        _settleSliceAndEmit(
          searchId: searchId,
          sourceId: s.id,
          recomputeGroups: false,
          update: (prev) => prev.copyWith(
            status: SearchStatus.error,
            errorMessage: message,
            hasMore: false,
          ),
        );
      }
    }

    await Future.wait([
      _runBoundedPool(
        httpSources,
        _maxHttpConcurrency,
        searchId,
        runSingleSource,
      ),
      _runBoundedPool(
        webViewSources,
        _maxWebViewConcurrency,
        searchId,
        runSingleSource,
      ),
    ]);

    await historyFuture;
    if (isClosed || searchId != _activeSearchId) return;

    if (state.isSearching || state.status == SearchStatus.loading) {
      emit(state.copyWith(
        status: SearchStatus.loaded,
        isSearching: false,
      ));
    }

    final wgs = _workGroupStore;
    if (wgs != null) {
      final allResults = state.slices.values
          .where((s) => s.status == SearchStatus.loaded)
          .expand((s) => s.results)
          .toList();
      if (allResults.isNotEmpty) {
        wgs.buildAndSave(allResults, merge: true).ignore();
      }
    }
  }

  Future<void> _runBoundedPool<T>(
    List<T> items,
    int maxConcurrency,
    int searchId,
    Future<void> Function(T item) task,
  ) async {
    if (items.isEmpty || maxConcurrency <= 0) return;
    final workerCount =
        items.length < maxConcurrency ? items.length : maxConcurrency;
    var nextIndex = 0;

    Future<void> worker() async {
      while (!isClosed && searchId == _activeSearchId) {
        final current = nextIndex++;
        if (current >= items.length) break;
        await task(items[current]);
      }
    }

    await Future.wait(List.generate(workerCount, (_) => worker()));
  }

  /// Load the next page for a single source slice in aggregate mode.
  Future<void> loadMoreSource(String sourceId) async {
    final slice = state.slices[sourceId];
    if (slice == null) return;
    if (slice.status == SearchStatus.loadingMore || !slice.hasMore) return;
    if (state.keyword.isEmpty) return;

    final searchId = _activeSearchId;
    _settleSliceAndEmit(
      searchId: searchId,
      sourceId: sourceId,
      recomputeGroups: false,
      update: (prev) => prev.copyWith(status: SearchStatus.loadingMore),
    );

    try {
      final nextPage = slice.currentPage + 1;
      final results =
          await _repository.searchManga(sourceId, state.keyword, nextPage, {});
      if (isClosed || searchId != _activeSearchId) return;

      final currentSlice = state.slices[sourceId];
      if (currentSlice == null) return;
      final existingIds = currentSlice.results.map((m) => m.id).toSet();
      final newResults =
          results.where((m) => !existingIds.contains(m.id)).toList();

      if (results.isNotEmpty && newResults.isEmpty) {
        _settleSliceAndEmit(
          searchId: searchId,
          sourceId: sourceId,
          recomputeGroups: false,
          update: (prev) =>
              prev.copyWith(status: SearchStatus.loaded, hasMore: false),
        );
        return;
      }

      _settleSliceAndEmit(
        searchId: searchId,
        sourceId: sourceId,
        recomputeGroups: newResults.isNotEmpty,
        update: (prev) => prev.copyWith(
          status: SearchStatus.loaded,
          results: [...prev.results, ...newResults],
          currentPage: nextPage,
          hasMore: newResults.isNotEmpty,
        ),
      );
    } catch (e) {
      if (isClosed || searchId != _activeSearchId) return;
      _settleSliceAndEmit(
        searchId: searchId,
        sourceId: sourceId,
        recomputeGroups: false,
        update: (prev) => prev.copyWith(status: SearchStatus.loaded),
      );
    }
  }

  /// Retry a single failed source slice from its first page.
  Future<void> retrySource(String sourceId) async {
    if (state.keyword.isEmpty) return;
    final source = _registry.get(sourceId);
    final firstPage = source?.firstPage ?? 1;
    final searchId = _activeSearchId;

    _settleSliceAndEmit(
      searchId: searchId,
      sourceId: sourceId,
      recomputeGroups: false,
      update: (prev) => prev.copyWith(
        status: SearchStatus.loading,
        currentPage: firstPage,
        hasMore: true,
        clearError: true,
      ),
    );

    try {
      final results = await _repository
          .searchManga(sourceId, state.keyword, firstPage, {})
          .timeout(_sourceTimeout);
      if (isClosed || searchId != _activeSearchId) return;
      _settleSliceAndEmit(
        searchId: searchId,
        sourceId: sourceId,
        recomputeGroups: results.isNotEmpty,
        update: (prev) => prev.copyWith(
          status: SearchStatus.loaded,
          results: results,
          hasMore: results.isNotEmpty,
          clearError: true,
        ),
      );
    } catch (e) {
      if (isClosed || searchId != _activeSearchId) return;
      final message = e is TimeoutException
          ? '请求超时 (${_sourceTimeout.inSeconds}s)'
          : e.toString();
      _settleSliceAndEmit(
        searchId: searchId,
        sourceId: sourceId,
        recomputeGroups: false,
        update: (prev) => prev.copyWith(
          status: SearchStatus.error,
          errorMessage: message,
          hasMore: false,
        ),
      );
    }
  }

  /// 更新单个源分片并流式同步聚合进度与同作品分组。
  void _settleSliceAndEmit({
    required int searchId,
    required String sourceId,
    required bool recomputeGroups,
    required SourceSearchSlice Function(SourceSearchSlice prev) update,
  }) {
    if (isClosed || searchId != _activeSearchId) return;
    final prev = state.slices[sourceId];
    if (prev == null) return;

    final nextSlices = Map<String, SourceSearchSlice>.from(state.slices);
    nextSlices[sourceId] = update(prev);

    final total = nextSlices.length;
    var completed = 0;
    var failed = 0;
    final collected = <MangaSummary>[];
    for (final sl in nextSlices.values) {
      if (sl.status != SearchStatus.loading &&
          sl.status != SearchStatus.initial) {
        completed++;
      }
      if (sl.status == SearchStatus.error) {
        failed++;
      }
      if (sl.results.isNotEmpty) {
        collected.addAll(sl.results);
      }
    }

    final allDone = completed >= total;
    final nextGroups = recomputeGroups
        ? WorkGroupMatcher.group(collected)
        : state.aggregatedGroups;

    // 首个有结果的源返回后立刻脱离全屏 loading 展示结果；
    // 若已完成的源均为空且仍有源在跑，保持 loading 并实时更新进度。
    final nextStatus = (collected.isNotEmpty || allDone)
        ? SearchStatus.loaded
        : SearchStatus.loading;

    emit(state.copyWith(
      slices: Map.unmodifiable(nextSlices),
      aggregatedGroups: nextGroups,
      completedSourcesCount: completed,
      totalSourcesCount: total,
      failedSourcesCount: failed,
      status: nextStatus,
      isSearching: !allDone,
    ));
  }

  /// Flattened cross-source results with near-duplicate titles collapsed.
  List<MangaSummary> get dedupedAggregatedResults {
    final seen = <String>{};
    final out = <MangaSummary>[];
    for (final slice in state.slices.values) {
      for (final m in slice.results) {
        final key = _dedupKey(m);
        if (seen.add(key)) {
          out.add(m);
        }
      }
    }
    return out;
  }

  String _dedupKey(MangaSummary m) {
    final title = _normalizeTitle(m.title);
    final author = _normalizeTitle(m.author);
    return author.isEmpty ? title : '$title\u0000$author';
  }

  static String _normalizeTitle(String input) {
    final buffer = StringBuffer();
    for (final rune in input.runes) {
      if (rune >= 0xFF01 && rune <= 0xFF5E) {
        buffer.writeCharCode(rune - 0xFEE0);
      } else if (rune == 0x3000) {
        buffer.writeCharCode(0x20);
      } else {
        buffer.writeCharCode(rune);
      }
    }
    return buffer
        .toString()
        .toLowerCase()
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }
}
