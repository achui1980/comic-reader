import 'package:equatable/equatable.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/data/local/category_store.dart';

enum HomeStatus { initial, loading, loaded, updating }

/// 书架排序模式。
enum ShelfSortMode {
  addedOrder('添加顺序'),
  recentlyRead('最近阅读'),
  recentlyUpdated('最近更新'),
  titleAsc('书名 A-Z'),
  unreadDesc('未读章节数');

  final String label;
  const ShelfSortMode(this.label);

  static ShelfSortMode fromName(String? name) {
    if (name == null) return ShelfSortMode.addedOrder;
    for (final mode in ShelfSortMode.values) {
      if (mode.name == name) return mode;
    }
    return ShelfSortMode.addedOrder;
  }
}

/// Sentinel [selectedCategoryId] values for the virtual tabs.
const String kAllCategoryId = '__all__';
const String kUncategorizedId = '__uncategorized__';

class HomeState extends Equatable {
  final HomeStatus status;
  final List<MangaSummary> favorites;
  final Set<String> updatedKeys; // "${sourceId}_${mangaId}" keys
  final int updateProgress; // 0-based index of current batch item
  final int updateTotal; // total items to check
  final String? errorMessage;
  final bool isSelecting;
  final Set<String> selectedKeys; // "${sourceId}_${mangaId}" format
  final List<Category> categories;
  // null / kAllCategoryId => show all; kUncategorizedId => no/empty ids;
  // otherwise a real Category.id.
  final String? selectedCategoryId;
  final Map<String, List<String>> categoryMap; // mangaKey -> category ids
  final Map<String, int> unreadCounts; // "${sourceId}_${mangaId}" -> unread count
  final Map<String, DateTime> lastReadTimes; // "${sourceId}_${mangaId}" -> last read time
  final ShelfSortMode sortMode;
  final bool filterUnreadOnly;
  final bool filterUpdatedOnly;
  final String searchQuery;

  const HomeState({
    this.status = HomeStatus.initial,
    this.favorites = const [],
    this.updatedKeys = const {},
    this.updateProgress = 0,
    this.updateTotal = 0,
    this.errorMessage,
    this.isSelecting = false,
    this.selectedKeys = const {},
    this.categories = const [],
    this.selectedCategoryId,
    this.categoryMap = const {},
    this.unreadCounts = const {},
    this.lastReadTimes = const {},
    this.sortMode = ShelfSortMode.addedOrder,
    this.filterUnreadOnly = false,
    this.filterUpdatedOnly = false,
    this.searchQuery = '',
  });

  HomeState copyWith({
    HomeStatus? status,
    List<MangaSummary>? favorites,
    Set<String>? updatedKeys,
    int? updateProgress,
    int? updateTotal,
    String? errorMessage,
    bool? isSelecting,
    Set<String>? selectedKeys,
    List<Category>? categories,
    String? selectedCategoryId,
    Map<String, List<String>>? categoryMap,
    Map<String, int>? unreadCounts,
    Map<String, DateTime>? lastReadTimes,
    ShelfSortMode? sortMode,
    bool? filterUnreadOnly,
    bool? filterUpdatedOnly,
    String? searchQuery,
  }) {
    return HomeState(
      status: status ?? this.status,
      favorites: favorites ?? this.favorites,
      updatedKeys: updatedKeys ?? this.updatedKeys,
      updateProgress: updateProgress ?? this.updateProgress,
      updateTotal: updateTotal ?? this.updateTotal,
      errorMessage: errorMessage ?? this.errorMessage,
      isSelecting: isSelecting ?? this.isSelecting,
      selectedKeys: selectedKeys ?? this.selectedKeys,
      categories: categories ?? this.categories,
      selectedCategoryId: selectedCategoryId ?? this.selectedCategoryId,
      categoryMap: categoryMap ?? this.categoryMap,
      unreadCounts: unreadCounts ?? this.unreadCounts,
      lastReadTimes: lastReadTimes ?? this.lastReadTimes,
      sortMode: sortMode ?? this.sortMode,
      filterUnreadOnly: filterUnreadOnly ?? this.filterUnreadOnly,
      filterUpdatedOnly: filterUpdatedOnly ?? this.filterUpdatedOnly,
      searchQuery: searchQuery ?? this.searchQuery,
    );
  }

  bool hasUpdate(String sourceId, String mangaId) =>
      updatedKeys.contains('${sourceId}_$mangaId');

  int? unreadCount(String sourceId, String mangaId) =>
      unreadCounts['${sourceId}_$mangaId'];

  bool get hasActiveShelfFilters =>
      filterUnreadOnly || filterUpdatedOnly || searchQuery.trim().isNotEmpty;

  bool get hasNonDefaultSortOrFilter =>
      sortMode != ShelfSortMode.addedOrder || hasActiveShelfFilters;

  /// Favorites filtered by category tab, quick filters/search, and sorted by [sortMode].
  List<MangaSummary> get filteredFavorites {
    final id = selectedCategoryId;
    Iterable<MangaSummary> working = favorites;
    if (id == kUncategorizedId) {
      working = working.where((m) {
        final ids = categoryMap['${m.sourceId}_${m.id}'];
        return ids == null || ids.isEmpty;
      });
    } else if (id != null && id != kAllCategoryId) {
      working = working.where((m) {
        final ids = categoryMap['${m.sourceId}_${m.id}'];
        return ids != null && ids.contains(id);
      });
    }

    if (filterUnreadOnly) {
      working = working.where((m) {
        final key = '${m.sourceId}_${m.id}';
        return (unreadCounts[key] ?? 0) > 0 || updatedKeys.contains(key);
      });
    }

    if (filterUpdatedOnly) {
      working = working.where(
        (m) => updatedKeys.contains('${m.sourceId}_${m.id}'),
      );
    }

    final query = searchQuery.trim().toLowerCase();
    if (query.isNotEmpty) {
      working = working.where((m) {
        if (m.title.toLowerCase().contains(query)) return true;
        if (m.author.toLowerCase().contains(query)) return true;
        return m.altTitles.any((alt) => alt.toLowerCase().contains(query));
      });
    }

    final list = working.toList();
    if (sortMode == ShelfSortMode.addedOrder || list.length <= 1) {
      return list;
    }

    final indices = List<int>.generate(list.length, (i) => i);
    indices.sort((ia, ib) {
      final a = list[ia];
      final b = list[ib];
      final keyA = '${a.sourceId}_${a.id}';
      final keyB = '${b.sourceId}_${b.id}';
      var cmp = 0;
      switch (sortMode) {
        case ShelfSortMode.addedOrder:
          cmp = 0;
        case ShelfSortMode.recentlyRead:
          final timeA = lastReadTimes[keyA];
          final timeB = lastReadTimes[keyB];
          if (timeA != null && timeB != null) {
            cmp = timeB.compareTo(timeA);
          } else if (timeA != null) {
            cmp = -1;
          } else if (timeB != null) {
            cmp = 1;
          }
        case ShelfSortMode.recentlyUpdated:
          final upA = updatedKeys.contains(keyA);
          final upB = updatedKeys.contains(keyB);
          if (upA != upB) {
            cmp = upA ? -1 : 1;
          } else {
            cmp = _compareUpdateTimeDesc(a.updateTime, b.updateTime);
          }
        case ShelfSortMode.titleAsc:
          cmp = a.title.toLowerCase().compareTo(b.title.toLowerCase());
        case ShelfSortMode.unreadDesc:
          final unreadA = unreadCounts[keyA] ?? 0;
          final unreadB = unreadCounts[keyB] ?? 0;
          cmp = unreadB.compareTo(unreadA);
          if (cmp == 0) {
            final upA = updatedKeys.contains(keyA);
            final upB = updatedKeys.contains(keyB);
            if (upA != upB) cmp = upA ? -1 : 1;
          }
      }
      return cmp != 0 ? cmp : ia.compareTo(ib);
    });

    return [for (final i in indices) list[i]];
  }

  static int _compareUpdateTimeDesc(String? rawA, String? rawB) {
    final a = rawA?.trim() ?? '';
    final b = rawB?.trim() ?? '';
    if (a.isEmpty && b.isEmpty) return 0;
    if (a.isEmpty) return 1;
    if (b.isEmpty) return -1;
    final dtA = DateTime.tryParse(a.replaceAll('/', '-'));
    final dtB = DateTime.tryParse(b.replaceAll('/', '-'));
    if (dtA != null && dtB != null) {
      return dtB.compareTo(dtA);
    }
    return b.compareTo(a);
  }

  @override
  List<Object?> get props => [
        status,
        favorites,
        updatedKeys,
        updateProgress,
        updateTotal,
        errorMessage,
        isSelecting,
        selectedKeys,
        categories,
        selectedCategoryId,
        categoryMap,
        unreadCounts,
        lastReadTimes,
        sortMode,
        filterUnreadOnly,
        filterUpdatedOnly,
        searchQuery,
      ];
}
