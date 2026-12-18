import 'dart:math' as math;

import 'package:collection/collection.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:comic_reader/data/local/favorites_store.dart';
import 'package:comic_reader/data/local/update_store.dart';
import 'package:comic_reader/data/local/category_store.dart';
import 'package:comic_reader/data/local/library_update_service.dart';
import 'package:comic_reader/data/local/download_manager.dart';
import 'package:comic_reader/data/local/reading_history_store.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/domain/repositories/manga_repository.dart';
import 'home_state.dart';

class HomeCubit extends Cubit<HomeState> {
  final FavoritesStore _favoritesStore;
  final UpdateStore _updateStore;
  final CategoryStore _categoryStore;
  final LibraryUpdateService _libraryUpdateService;
  final MangaRepository _repository;
  final ReadingHistoryStore _historyStore;
  final DownloadManager _downloadManager;
  bool _prefsLoaded = false;

  HomeCubit({
    required FavoritesStore favoritesStore,
    required UpdateStore updateStore,
    required CategoryStore categoryStore,
    required LibraryUpdateService libraryUpdateService,
    required MangaRepository repository,
    required ReadingHistoryStore historyStore,
    required DownloadManager downloadManager,
  })  : _favoritesStore = favoritesStore,
        _updateStore = updateStore,
        _categoryStore = categoryStore,
        _libraryUpdateService = libraryUpdateService,
        _repository = repository,
        _historyStore = historyStore,
        _downloadManager = downloadManager,
        super(const HomeState());

  Future<void> loadFavorites() async {
    emit(state.copyWith(status: HomeStatus.loading));
    final favorites = await _favoritesStore.getAll();
    final updatedKeys = await _updateStore.getAllUpdated();
    final categories = await _categoryStore.getAll();
    final categoryMap = await _favoritesStore.getCategoryMap();
    final historyEntries = await _historyStore.getHistory();

    var sortMode = state.sortMode;
    var filterUnreadOnly = state.filterUnreadOnly;
    var filterUpdatedOnly = state.filterUpdatedOnly;
    if (!_prefsLoaded) {
      _prefsLoaded = true;
      final prefs = await _favoritesStore.getShelfPrefs();
      if (prefs != null) {
        sortMode = ShelfSortMode.fromName(prefs['sortMode'] as String?);
        filterUnreadOnly = prefs['filterUnreadOnly'] == true;
        filterUpdatedOnly = prefs['filterUpdatedOnly'] == true;
      }
    }

    final lastReadTimes = <String, DateTime>{};
    for (final entry in historyEntries) {
      final parsed = DateTime.tryParse(entry.timestamp);
      if (parsed == null) continue;
      final existing = lastReadTimes[entry.mangaKey];
      if (existing == null || parsed.isAfter(existing)) {
        lastReadTimes[entry.mangaKey] = parsed;
      }
    }

    final unreadCounts = await _computeUnreadCounts(favorites);

    // Drop a selected category id that no longer exists (e.g. deleted).
    var selectedId = state.selectedCategoryId;
    if (selectedId != null &&
        selectedId != kAllCategoryId &&
        selectedId != kUncategorizedId &&
        !categories.any((c) => c.id == selectedId)) {
      selectedId = kAllCategoryId;
    }
    emit(state.copyWith(
      status: HomeStatus.loaded,
      favorites: favorites,
      updatedKeys: updatedKeys,
      categories: categories,
      selectedCategoryId: selectedId ?? kAllCategoryId,
      categoryMap: categoryMap,
      unreadCounts: unreadCounts,
      lastReadTimes: lastReadTimes,
      sortMode: sortMode,
      filterUnreadOnly: filterUnreadOnly,
      filterUpdatedOnly: filterUpdatedOnly,
    ));
  }

  Future<Map<String, int>> _computeUnreadCounts(
    List<MangaSummary> favorites,
  ) async {
    final counts = <String, int>{};
    for (final manga in favorites) {
      final total = manga.chapterCount;
      if (total != null && total > 0) {
        final readChapters =
            await _historyStore.getReadChapters(manga.sourceId, manga.id);
        counts['${manga.sourceId}_${manga.id}'] =
            math.max(0, total - readChapters.length);
      }
    }
    return counts;
  }

  // ─── Sort & Filters ───────────────────────────────────────────────────

  Future<void> _persistShelfPrefs(HomeState target) async {
    await _favoritesStore.saveShelfPrefs({
      'sortMode': target.sortMode.name,
      'filterUnreadOnly': target.filterUnreadOnly,
      'filterUpdatedOnly': target.filterUpdatedOnly,
    });
  }

  Future<void> setSortMode(ShelfSortMode mode) async {
    final next = state.copyWith(sortMode: mode);
    emit(next);
    await _persistShelfPrefs(next);
  }

  Future<void> setFilterUnreadOnly(bool value) async {
    final next = state.copyWith(filterUnreadOnly: value);
    emit(next);
    await _persistShelfPrefs(next);
  }

  Future<void> setFilterUpdatedOnly(bool value) async {
    final next = state.copyWith(filterUpdatedOnly: value);
    emit(next);
    await _persistShelfPrefs(next);
  }

  void setSearchQuery(String query) {
    emit(state.copyWith(searchQuery: query));
  }

  /// 清除快捷筛选与关键词过滤，保留当前排序模式。
  Future<void> clearFilters() async {
    final next = state.copyWith(
      filterUnreadOnly: false,
      filterUpdatedOnly: false,
      searchQuery: '',
    );
    emit(next);
    await _persistShelfPrefs(next);
  }

  /// 一键重置排序方式与全部筛选条件。
  Future<void> resetSortAndFilters() async {
    final next = state.copyWith(
      sortMode: ShelfSortMode.addedOrder,
      filterUnreadOnly: false,
      filterUpdatedOnly: false,
      searchQuery: '',
    );
    emit(next);
    await _persistShelfPrefs(next);
  }

  // ─── Categories ───────────────────────────────────────────────────────

  void selectCategory(String categoryId) {
    emit(state.copyWith(selectedCategoryId: categoryId));
  }

  Future<void> addCategory(String name) async {
    await _categoryStore.add(name);
    final categories = await _categoryStore.getAll();
    emit(state.copyWith(categories: categories));
  }

  Future<void> renameCategory(String id, String name) async {
    await _categoryStore.rename(id, name);
    final categories = await _categoryStore.getAll();
    emit(state.copyWith(categories: categories));
  }

  Future<void> removeCategory(String id) async {
    await _categoryStore.remove(id);
    final categories = await _categoryStore.getAll();
    var selectedId = state.selectedCategoryId;
    if (selectedId == id) selectedId = kAllCategoryId;
    emit(state.copyWith(
      categories: categories,
      selectedCategoryId: selectedId,
    ));
  }

  /// Set category membership for all currently selected manga, then exit
  /// selection mode and reload.
  Future<void> setCategoriesForSelected(List<String> categoryIds) async {
    for (final key in state.selectedKeys) {
      final parts = key.split('_');
      if (parts.length >= 2) {
        final sourceId = parts[0];
        final mangaId = parts.sublist(1).join('_');
        await _favoritesStore.setCategoryIds(sourceId, mangaId, categoryIds);
      }
    }
    emit(state.copyWith(isSelecting: false, selectedKeys: {}));
    await loadFavorites();
  }

  /// Check all favorites for new chapters.
  ///
  /// Delegates to the shared [LibraryUpdateService] singleton (same one used
  /// by the auto-scan on app start and the Updates tab's pull-to-refresh) so
  /// there is a single source of truth for "latest chapter" comparisons.
  Future<void> batchUpdate() async {
    if (state.favorites.isEmpty) return;
    if (_libraryUpdateService.isRunning) return;

    emit(state.copyWith(
      status: HomeStatus.updating,
      updateProgress: 0,
      updateTotal: state.favorites.length,
    ));

    void onProgress() {
      if (isClosed) return;
      emit(state.copyWith(
        updateProgress: _libraryUpdateService.progress,
        updateTotal: _libraryUpdateService.total,
      ));
    }

    _libraryUpdateService.addListener(onProgress);
    try {
      await _libraryUpdateService.runUpdate();
    } finally {
      _libraryUpdateService.removeListener(onProgress);
    }

    final favorites = await _favoritesStore.getAll();
    final updatedKeys = await _updateStore.getAllUpdated();
    final unreadCounts = await _computeUnreadCounts(favorites);
    emit(state.copyWith(
      status: HomeStatus.loaded,
      favorites: favorites,
      updatedKeys: updatedKeys,
      unreadCounts: unreadCounts,
    ));
  }

  /// Clear update badge for one manga.
  Future<void> clearUpdate(String sourceId, String mangaId) async {
    await _updateStore.clearUpdate(sourceId, mangaId);
    final updatedKeys = await _updateStore.getAllUpdated();
    emit(state.copyWith(updatedKeys: updatedKeys));
  }

  // ─── Selection Mode ───────────────────────────────────────────────────

  void enterSelectionMode(String sourceId, String mangaId) {
    emit(state.copyWith(
      isSelecting: true,
      selectedKeys: {'${sourceId}_$mangaId'},
    ));
  }

  void toggleSelection(String sourceId, String mangaId) {
    final key = '${sourceId}_$mangaId';
    final newSet = Set<String>.from(state.selectedKeys);
    if (newSet.contains(key)) {
      newSet.remove(key);
    } else {
      newSet.add(key);
    }
    if (newSet.isEmpty) {
      emit(state.copyWith(isSelecting: false, selectedKeys: {}));
    } else {
      emit(state.copyWith(selectedKeys: newSet));
    }
  }

  void selectAll() {
    final allKeys =
        state.filteredFavorites.map((m) => '${m.sourceId}_${m.id}').toSet();
    emit(state.copyWith(selectedKeys: allKeys));
  }

  void exitSelectionMode() {
    emit(state.copyWith(isSelecting: false, selectedKeys: {}));
  }

  Future<void> deleteSelected() async {
    for (final key in state.selectedKeys) {
      final parts = key.split('_');
      if (parts.length >= 2) {
        final sourceId = parts[0];
        final mangaId = parts.sublist(1).join('_');
        await _favoritesStore.remove(sourceId, mangaId);
      }
    }
    emit(state.copyWith(isSelecting: false, selectedKeys: {}));
    await loadFavorites();
  }

  // ─── Downloads ────────────────────────────────────────────────────────

  /// Download every chapter of [manga] that has not been read yet.
  Future<int> downloadUnread(MangaSummary manga) async {
    try {
      final info = await _repository.getMangaInfo(manga.sourceId, manga.id);
      var allChapters = info.chapters;

      if (allChapters.isEmpty) {
        var page = 1;
        var result =
            await _repository.getChapterList(manga.sourceId, manga.id, page);
        allChapters = result.chapters;
        var canLoadMore = result.canLoadMore;
        const maxPages = 200; // safety cap to avoid infinite loops
        while (canLoadMore && page < maxPages) {
          page++;
          result = await _repository.getChapterList(
              manga.sourceId, manga.id, page);
          allChapters = [...allChapters, ...result.chapters];
          canLoadMore = result.canLoadMore;
        }
      }

      final readSet =
          await _historyStore.getReadChapters(manga.sourceId, manga.id);
      final unread = allChapters.where((c) => !readSet.contains(c.id));
      var queued = 0;
      for (final chapter in unread) {
        final added = await _downloadManager.addTask(
          sourceId: manga.sourceId,
          mangaId: manga.id,
          chapterId: chapter.id,
          mangaTitle: manga.title,
          chapterTitle: chapter.title,
        );
        if (added) queued++;
      }
      return queued;
    } catch (e) {
      return 0;
    }
  }

  /// Download unread chapters for every currently selected manga.
  Future<int> downloadSelected() async {
    var total = 0;
    for (final key in state.selectedKeys) {
      final parts = key.split('_');
      if (parts.length < 2) continue;
      final sourceId = parts.first;
      final mangaId = parts.sublist(1).join('_');
      final manga = state.favorites.firstWhereOrNull(
        (m) => m.sourceId == sourceId && m.id == mangaId,
      );
      if (manga != null) {
        total += await downloadUnread(manga);
      }
    }
    return total;
  }
}
