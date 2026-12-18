import 'package:equatable/equatable.dart';
import 'package:comic_reader/domain/entities/entities.dart';

enum SearchStatus { initial, loading, loaded, error, loadingMore }

/// Per-source search result slice, used in cross-source (aggregate) mode.
///
/// Each enabled source runs its own search independently; a slice tracks that
/// one source's results, pagination and status so a single source failing or
/// still loading never blocks the others.
class SourceSearchSlice extends Equatable {
  final String sourceId;
  final SearchStatus status;
  final List<MangaSummary> results;
  final int currentPage;
  final bool hasMore;
  final String? errorMessage;

  const SourceSearchSlice({
    required this.sourceId,
    this.status = SearchStatus.initial,
    this.results = const [],
    this.currentPage = 1,
    this.hasMore = true,
    this.errorMessage,
  });

  SourceSearchSlice copyWith({
    SearchStatus? status,
    List<MangaSummary>? results,
    int? currentPage,
    bool? hasMore,
    String? errorMessage,
    bool clearError = false,
  }) {
    return SourceSearchSlice(
      sourceId: sourceId,
      status: status ?? this.status,
      results: results ?? this.results,
      currentPage: currentPage ?? this.currentPage,
      hasMore: hasMore ?? this.hasMore,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }

  @override
  List<Object?> get props => [
        sourceId,
        status,
        results,
        currentPage,
        hasMore,
        errorMessage,
      ];
}

class SearchState extends Equatable {
  // --- Single-source fields (backward compatible) ---
  final SearchStatus status;
  final List<MangaSummary> results;
  final String keyword;
  final String sourceId;
  final int currentPage;
  final bool hasMore;
  final String? errorMessage;
  final Map<String, String> filters;

  // --- Cross-source (aggregate) fields ---
  /// When true, the search fans out over every enabled source and results are
  /// grouped per source in [slices] and cross-source works in [aggregatedGroups].
  final bool aggregateMode;

  /// Per-source slices keyed by sourceId. Only populated in aggregate mode.
  final Map<String, SourceSearchSlice> slices;

  /// 流式增量聚合分组后的跨源同作品列表。
  final List<WorkGroup> aggregatedGroups;

  /// 聚合搜索已完成（成功或失败）的数据源数量。
  final int completedSourcesCount;

  /// 聚合搜索本次调度的数据源总数。
  final int totalSourcesCount;

  /// 聚合搜索超时或失败的数据源数量。
  final int failedSourcesCount;

  /// 当前是否仍有搜索请求在后台进行中（用于展示顶部细进度条）。
  final bool isSearching;

  // --- AI (natural-language search) fields ---
  final bool aiMode;
  final String aiInterpretation;

  // --- Local search history ---
  final List<String> searchHistory;

  const SearchState({
    this.status = SearchStatus.initial,
    this.results = const [],
    this.keyword = '',
    this.sourceId = '',
    this.currentPage = 1,
    this.hasMore = true,
    this.errorMessage,
    this.filters = const {},
    this.aggregateMode = false,
    this.slices = const {},
    this.aggregatedGroups = const [],
    this.completedSourcesCount = 0,
    this.totalSourcesCount = 0,
    this.failedSourcesCount = 0,
    this.isSearching = false,
    this.aiMode = false,
    this.aiInterpretation = '',
    this.searchHistory = const [],
  });

  /// Flattened results across all source slices, ordered by the slice insertion
  /// order (registry.enabled order). Only meaningful in aggregate mode.
  List<MangaSummary> get aggregatedResults {
    final out = <MangaSummary>[];
    for (final slice in slices.values) {
      out.addAll(slice.results);
    }
    return out;
  }

  /// True while any source slice is still loading its first page.
  bool get anySourceLoading =>
      slices.values.any((s) => s.status == SearchStatus.loading);

  SearchState copyWith({
    SearchStatus? status,
    List<MangaSummary>? results,
    String? keyword,
    String? sourceId,
    int? currentPage,
    bool? hasMore,
    String? errorMessage,
    bool clearError = false,
    Map<String, String>? filters,
    bool? aggregateMode,
    Map<String, SourceSearchSlice>? slices,
    List<WorkGroup>? aggregatedGroups,
    int? completedSourcesCount,
    int? totalSourcesCount,
    int? failedSourcesCount,
    bool? isSearching,
    bool? aiMode,
    String? aiInterpretation,
    List<String>? searchHistory,
  }) {
    return SearchState(
      status: status ?? this.status,
      results: results ?? this.results,
      keyword: keyword ?? this.keyword,
      sourceId: sourceId ?? this.sourceId,
      currentPage: currentPage ?? this.currentPage,
      hasMore: hasMore ?? this.hasMore,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      filters: filters ?? this.filters,
      aggregateMode: aggregateMode ?? this.aggregateMode,
      slices: slices ?? this.slices,
      aggregatedGroups: aggregatedGroups ?? this.aggregatedGroups,
      completedSourcesCount:
          completedSourcesCount ?? this.completedSourcesCount,
      totalSourcesCount: totalSourcesCount ?? this.totalSourcesCount,
      failedSourcesCount: failedSourcesCount ?? this.failedSourcesCount,
      isSearching: isSearching ?? this.isSearching,
      aiMode: aiMode ?? this.aiMode,
      aiInterpretation: aiInterpretation ?? this.aiInterpretation,
      searchHistory: searchHistory ?? this.searchHistory,
    );
  }

  @override
  List<Object?> get props => [
        status,
        results,
        keyword,
        sourceId,
        currentPage,
        hasMore,
        errorMessage,
        filters,
        aggregateMode,
        slices,
        aggregatedGroups,
        completedSourcesCount,
        totalSourcesCount,
        failedSourcesCount,
        isSearching,
        aiMode,
        aiInterpretation,
        searchHistory,
      ];
}
