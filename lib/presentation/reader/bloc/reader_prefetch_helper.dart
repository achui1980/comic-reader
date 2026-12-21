import 'dart:async';
import 'dart:typed_data';

import 'package:comic_reader/data/local/chapter_cache_service.dart';
import 'package:comic_reader/data/local/reading_history_store.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/domain/repositories/manga_repository.dart';
import 'package:logging/logging.dart';

import '../widgets/manga_image_loader.dart';
import 'reader_state.dart';

final _log = Logger('ReaderPrefetchHelper');

/// Signature for loading (and optionally caching) raw chapter image bytes.
typedef ReaderImageBytesLoader = Future<Uint8List> Function({
  required ChapterImage image,
  String? sourceId,
  String? mangaId,
  String? chapterId,
  int? imageIndex,
});

/// Chapter metadata resolved for a global page index across appended chapters.
typedef ResolvedChapterPage = ({
  String chapterId,
  String? chapterTitle,
  int chapterIndex,
  int pageInChapter,
  int chapterTotalPages,
});

/// Maps a [globalPage] index in [state.images] back to its owning chapter and
/// chapter-local page offset using [state.chapterBoundaries].
ResolvedChapterPage resolveChapterForGlobalPage(
  ReaderState state,
  int globalPage,
) {
  String chapterId = state.chapterId;
  String? chapterTitle = state.chapterTitle;
  int chapterIndex = state.currentChapterIndex;
  int pageInChapter = globalPage;
  int chapterTotalPages = state.images.length;

  for (int i = state.chapterBoundaries.length - 1; i >= 0; i--) {
    final start = state.chapterBoundaries[i].startIndex;
    if (globalPage >= start) {
      chapterId = state.chapterBoundaries[i].chapterId;
      chapterTitle = state.chapterBoundaries[i].chapterTitle;
      pageInChapter = globalPage - start;
      final end = i + 1 < state.chapterBoundaries.length
          ? state.chapterBoundaries[i + 1].startIndex
          : state.images.length;
      chapterTotalPages = end - start;
      final idx = state.chapterList.indexWhere((c) => c.id == chapterId);
      if (idx >= 0) chapterIndex = idx;
      break;
    }
  }

  return (
    chapterId: chapterId,
    chapterTitle: chapterTitle,
    chapterIndex: chapterIndex,
    pageInChapter: pageInChapter,
    chapterTotalPages: chapterTotalPages,
  );
}

/// Serializes fire-and-forget async operations (such as reading-history writes)
/// in FIFO order without letting an individual failure poison later tasks.
class SerialAsyncQueue {
  Future<void> _tail = Future<void>.value();

  Future<void> enqueue(
    Future<void> Function() action, {
    void Function(Object error, StackTrace stackTrace)? onError,
  }) {
    final completer = Completer<void>();
    final previous = _tail;
    _tail = completer.future;
    () async {
      await previous;
      try {
        await action();
        completer.complete();
      } catch (e, stack) {
        if (onError != null) {
          onError(e, stack);
          completer.complete();
        } else {
          completer.completeError(e, stack);
        }
      }
    }();
    if (onError == null) {
      _tail = completer.future.catchError((_) {});
    }
    return completer.future;
  }

  Future<void> drain() => _tail;
}

/// Serializes reading-history writes, deduplicates per-session read-marking,
/// and flushes pending history writes on close.
class ReaderHistoryTracker {
  final ReadingHistoryStore _historyStore;
  final Logger _logger;
  final SerialAsyncQueue _queue = SerialAsyncQueue();
  final Set<String> _markedReadChapters = {};

  ReaderHistoryTracker({
    required ReadingHistoryStore historyStore,
    Logger? logger,
  })  : _historyStore = historyStore,
        _logger = logger ?? _log;

  void resetSession() {
    _markedReadChapters.clear();
  }

  Future<void> _runOp(String description, Future<void> Function() action) =>
      _queue.enqueue(
        action,
        onError: (e, stack) =>
            _logger.warning('Failed to $description: $e', e, stack),
      );

  void maybeMarkChapterRead(
    String sourceId,
    String mangaId,
    String chapterId,
  ) {
    if (sourceId.isEmpty || mangaId.isEmpty || chapterId.isEmpty) return;
    final key = '$sourceId|$mangaId|$chapterId';
    if (!_markedReadChapters.add(key)) return;
    unawaited(
      _runOp(
        'mark chapter read',
        () => _historyStore.markChapterRead(sourceId, mangaId, chapterId),
      ),
    );
  }

  void markReadIfCompletedOnLoad({
    required ReaderState state,
    required int initialPage,
    required int totalPages,
    int visiblePageCount = 1,
    int? lastVisiblePageIndex,
  }) {
    final span = visiblePageCount > 1 ? visiblePageCount - 1 : 0;
    final effectiveInitialLast = lastVisiblePageIndex != null &&
            lastVisiblePageIndex > initialPage + span
        ? lastVisiblePageIndex
        : initialPage + span;
    final effectiveCurrentLast = lastVisiblePageIndex != null &&
            lastVisiblePageIndex > state.currentPage + span
        ? lastVisiblePageIndex
        : state.currentPage + span;
    if (totalPages <= 1 ||
        effectiveInitialLast >= totalPages - 1 ||
        effectiveCurrentLast >= totalPages - 1) {
      maybeMarkChapterRead(state.sourceId, state.mangaId, state.chapterId);
    }
  }

  void recordPageProgress({
    required ReaderState state,
    required ResolvedChapterPage resolved,
    bool requireChapterId = true,
    int visiblePageCount = 1,
    int? lastVisiblePageIndex,
  }) {
    if (state.sourceId.isEmpty || state.mangaId.isEmpty) return;
    if (requireChapterId && resolved.chapterId.isEmpty) return;
    unawaited(
      _runOp(
        'save progress',
        () => _historyStore.saveProgress(
          state.sourceId,
          state.mangaId,
          resolved.chapterId,
          resolved.pageInChapter,
        ),
      ),
    );
    final total = resolved.chapterTotalPages;
    if (total <= 0) return;

    int effectiveLastPage = resolved.pageInChapter;
    if (visiblePageCount > 1) {
      final bySpan = resolved.pageInChapter + visiblePageCount - 1;
      if (bySpan > effectiveLastPage) {
        effectiveLastPage = bySpan;
      }
    }
    if (lastVisiblePageIndex != null) {
      int localLast = lastVisiblePageIndex;
      if (state.chapterBoundaries.isNotEmpty) {
        final resolvedLast =
            resolveChapterForGlobalPage(state, lastVisiblePageIndex);
        if (resolvedLast.chapterId == resolved.chapterId) {
          localLast = resolvedLast.pageInChapter;
        } else {
          localLast = resolved.pageInChapter;
        }
      }
      if (localLast > effectiveLastPage) {
        effectiveLastPage = localLast;
      }
    }
    if (effectiveLastPage >= total) {
      effectiveLastPage = total - 1;
    }

    final isAtEnd = effectiveLastPage >= total - 1;
    final isLastTwoPages = total >= 4 && effectiveLastPage >= total - 2;
    final isPastEightyPercent = (effectiveLastPage + 1) / total >= 0.8;
    if (isAtEnd || isLastTwoPages || isPastEightyPercent) {
      maybeMarkChapterRead(state.sourceId, state.mangaId, resolved.chapterId);
    }
  }

  void recordHistoryEntry(ReaderState state) {
    unawaited(
      _runOp(
        'add reading history',
        () => _historyStore.addHistory(HistoryEntry(
          sourceId: state.sourceId,
          mangaId: state.mangaId,
          mangaTitle: state.mangaTitle,
          coverUrl: state.coverUrl,
          chapterId: state.chapterId,
          chapterTitle: state.chapterTitle ?? '',
          page: state.currentPage,
          timestamp: DateTime.now().toIso8601String(),
        )),
      ),
    );
  }

  Future<void> flush() =>
      _runOp('flush reading history', () => _historyStore.flush());
}

/// Bounded next-chapter image prefetcher for the reader.
///
/// Downloads up to [maxPrefetchImages] images of a target chapter with at most
/// [prefetchConcurrency] workers in flight, deduplicating per `chapterId` while
/// allowing a retry if a prefetch fails, and halting immediately on chapter
/// switch or [dispose].
class ReaderPrefetchHelper {
  static const int defaultMaxPrefetchImages = 5;
  static const int defaultPrefetchConcurrency = 2;

  final MangaRepository _repository;
  final ReaderImageBytesLoader _loadImageBytes;
  final ChapterCacheService? _cacheService;
  final int maxPrefetchImages;
  final int prefetchConcurrency;

  final Set<String> _prefetchedChapterIds = {};
  bool _disposed = false;

  ReaderPrefetchHelper({
    required MangaRepository repository,
    ReaderImageBytesLoader loadImageBytes = loadAndCacheImageBytes,
    ChapterCacheService? cacheService,
    this.maxPrefetchImages = defaultMaxPrefetchImages,
    this.prefetchConcurrency = defaultPrefetchConcurrency,
  })  : _repository = repository,
        _loadImageBytes = loadImageBytes,
        _cacheService = cacheService;

  Future<void> prefetchChapter({
    required String sourceId,
    required String mangaId,
    required String nextChapterId,
    required bool Function() isCancelled,
  }) async {
    if (_disposed || isCancelled()) return;
    if (!_prefetchedChapterIds.add(nextChapterId)) return;

    try {
      final result = await _repository.getChapter(
        sourceId,
        mangaId,
        nextChapterId,
        1,
      );

      if (_disposed || isCancelled()) return;

      final images = result.chapter.images;
      final limit = images.length < maxPrefetchImages
          ? images.length
          : maxPrefetchImages;
      if (limit == 0) return;

      var nextImageIndex = 0;
      Future<void> worker() async {
        while (!_disposed && !isCancelled()) {
          final i = nextImageIndex++;
          if (i >= limit) break;

          final cache = _cacheService;
          if (cache != null) {
            final existing = await cache.getImageFile(
              sourceId,
              mangaId,
              nextChapterId,
              i,
            );
            if (existing != null) continue;
            if (_disposed || isCancelled()) break;
          }

          final bytes = await _loadImageBytes(
            image: images[i],
            sourceId: sourceId,
            mangaId: mangaId,
            chapterId: nextChapterId,
            imageIndex: i,
          );

          if (cache != null && !_disposed) {
            await cache.saveImage(
              sourceId,
              mangaId,
              nextChapterId,
              i,
              bytes,
              scrambleType: images[i].scrambleType,
              scrambleId: images[i].scrambleId,
            );
          }
        }
      }

      final workerCount =
          limit < prefetchConcurrency ? limit : prefetchConcurrency;
      await Future.wait(List.generate(workerCount, (_) => worker()));
    } catch (e, stack) {
      _log.warning('Failed to prefetch next chapter: $e', e, stack);
      _prefetchedChapterIds.remove(nextChapterId);
    }
  }

  void dispose() {
    _disposed = true;
  }
}
