import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/domain/repositories/manga_repository.dart';
import 'package:comic_reader/data/local/favorites_store.dart';
import 'package:comic_reader/data/local/reading_history_store.dart';
import 'detail_state.dart';

class DetailCubit extends Cubit<DetailState> {
  final MangaRepository _repository;
  final FavoritesStore _favoritesStore;
  final ReadingHistoryStore _historyStore;
  final String sourceId;
  final String mangaId;

  DetailCubit({
    required MangaRepository repository,
    required FavoritesStore favoritesStore,
    required ReadingHistoryStore historyStore,
    required this.sourceId,
    required this.mangaId,
  })  : _repository = repository,
        _favoritesStore = favoritesStore,
        _historyStore = historyStore,
        super(const DetailState());

  Future<void> loadDetail() async {
    emit(state.copyWith(status: DetailStatus.loading));
    try {
      final manga = await _repository.getMangaInfo(sourceId, mangaId);
      final isFav = await _favoritesStore.isFavorite(sourceId, mangaId);
      emit(state.copyWith(status: DetailStatus.loaded, manga: manga, isFavorite: isFav));
      await loadChapters();
      final readChapters = await _historyStore.getReadChapters(sourceId, mangaId);
      emit(state.copyWith(readChapterIds: readChapters));
    } catch (e) {
      emit(state.copyWith(status: DetailStatus.error, errorMessage: e.toString()));
    }
  }

  Future<void> refresh() async {
    try {
      final manga = await _repository.getMangaInfo(sourceId, mangaId);
      final isFav = await _favoritesStore.isFavorite(sourceId, mangaId);
      emit(state.copyWith(status: DetailStatus.loaded, manga: manga, isFavorite: isFav));
      await loadChapters();
      final readChapters = await _historyStore.getReadChapters(sourceId, mangaId);
      emit(state.copyWith(readChapterIds: readChapters));
    } catch (e) {
      // Silently fail on refresh - don't show error state since we already have data
    }
  }

  static const int _maxChapterPages = 200;

  Future<void> loadChapters() async {
    emit(state.copyWith(chaptersLoading: true, clearChaptersError: true));
    // Some sources embed chapters directly in manga info (e.g., ManhuaGui)
    if (state.manga != null && state.manga!.chapters.isNotEmpty) {
      final embeddedChapters = state.manga!.chapters;
      emit(state.copyWith(
        chapters: embeddedChapters,
        chaptersLoading: false,
        canLoadMoreChapters: false,
        chapterPage: 1,
      ));
      await _syncFavoriteChapterMetadata(embeddedChapters.length);
      return;
    }

    await _drainRemainingChapterPages(
      startPage: 0,
      initialChapters: const [],
      resetToPageZeroOnFirstFailure: true,
    );
  }

  /// Retries/continues fetching remaining pages of chapters from where
  /// pagination stopped. Serves as the manual "retry" action surfaced in the
  /// UI when [DetailState.chaptersError] is set, eagerly draining all remaining
  /// pages and syncing favorite metadata upon completion just like [loadChapters].
  Future<void> loadMoreChapters() async {
    if (state.chaptersLoading || !state.canLoadMoreChapters) return;
    emit(state.copyWith(chaptersLoading: true, clearChaptersError: true));
    await _drainRemainingChapterPages(
      startPage: state.chapterPage,
      initialChapters: state.chapters,
      resetToPageZeroOnFirstFailure: false,
    );
  }

  Future<void> _drainRemainingChapterPages({
    required int startPage,
    required List<ChapterItem> initialChapters,
    required bool resetToPageZeroOnFirstFailure,
  }) async {
    var allChapters = List<ChapterItem>.from(initialChapters);
    final seen = allChapters.map((c) => c.id).toSet();
    var page = startPage;
    var canLoadMore = true;
    var anyPageSucceeded = false;

    try {
      // The detail UI has no scroll-triggered lazy loading, so eagerly
      // fetch every remaining page here until the source reports no more.
      while (canLoadMore && page < _maxChapterPages) {
        final targetPage = page + 1;
        final next =
            await _repository.getChapterList(sourceId, mangaId, targetPage);
        anyPageSucceeded = true;
        page = targetPage;
        final newChapters =
            next.chapters.where((c) => seen.add(c.id)).toList();
        // A page can legitimately yield no new chapters even while the source
        // still has more pages — e.g. MangaDex filters out non-Chinese chapters
        // per page, so an all-foreign page collapses to empty. Keep paging as
        // long as the source reports more; only the source's own canLoadMore
        // (plus the maxPages cap) decides when to stop.
        canLoadMore = next.canLoadMore;
        if (newChapters.isNotEmpty) {
          allChapters = [...allChapters, ...newChapters];
          emit(state.copyWith(
            chapters: allChapters,
            chaptersLoading: canLoadMore,
            canLoadMoreChapters: canLoadMore,
            chapterPage: page,
          ));
        } else if (canLoadMore) {
          emit(state.copyWith(
            chapters: allChapters,
            chaptersLoading: true,
            canLoadMoreChapters: true,
            chapterPage: page,
          ));
        }
      }

      emit(state.copyWith(
        chapters: allChapters,
        chaptersLoading: false,
        canLoadMoreChapters: false,
        chapterPage: page,
      ));
      if (!canLoadMore && allChapters.isNotEmpty) {
        await _syncFavoriteChapterMetadata(allChapters.length);
      }
    } catch (e) {
      if (!anyPageSucceeded && resetToPageZeroOnFirstFailure) {
        // Not even page 1 succeeded. Force canLoadMoreChapters back to
        // true and chapterPage to 0 so loadMoreChapters() retries page 1
        // (chapterPage + 1), regardless of stale pagination state left over
        // from a previous successful load.
        emit(state.copyWith(
          chaptersLoading: false,
          chaptersError: e.toString(),
          canLoadMoreChapters: true,
          chapterPage: 0,
        ));
      } else {
        // A later page failed mid-pagination; state already holds the latest
        // chapters, canLoadMoreChapters, and chapterPage from the last
        // successful page emit above.
        emit(state.copyWith(
          chaptersLoading: false,
          chaptersError: e.toString(),
        ));
      }
    }
  }

  void toggleSortOrder() {
    emit(state.copyWith(chaptersReversed: !state.chaptersReversed));
  }

  Future<void> toggleFavorite() async {
    final manga = state.manga;
    if (manga == null) return;

    final willBeFavorite = !state.isFavorite;
    emit(state.copyWith(isFavorite: willBeFavorite));

    if (willBeFavorite) {
      final resolvedChapterCount = state.chapters.isNotEmpty
          ? state.chapters.length
          : (manga.chapters.isNotEmpty ? manga.chapters.length : null);
      await _favoritesStore.add(
        MangaSummary(
          id: manga.id,
          sourceId: manga.sourceId,
          title: manga.title,
          coverUrl: manga.coverUrl,
          author: manga.author,
          altTitles: manga.altTitles,
          latestChapter: manga.latestChapter,
          updateTime: manga.updateTime,
          headers: manga.headers,
          chapterCount: resolvedChapterCount,
          description: manga.description,
        ),
        isCompleted: manga.status == MangaStatus.completed,
      );
    } else {
      await _favoritesStore.remove(sourceId, mangaId);
    }
  }

  /// 当详情页已拿到完整章节列表且漫画处于收藏状态时，回写章节总数与完结标记。
  Future<void> _syncFavoriteChapterMetadata(int chapterCount) async {
    if (!state.isFavorite || chapterCount <= 0) return;
    final status = state.manga?.status;
    final bool? isCompleted = status == MangaStatus.completed
        ? true
        : (status == MangaStatus.ongoing ? false : null);
    await _favoritesStore.updateLatestChapter(
      sourceId,
      mangaId,
      null,
      chapterCount: chapterCount,
      isCompleted: isCompleted,
    );
  }
}
