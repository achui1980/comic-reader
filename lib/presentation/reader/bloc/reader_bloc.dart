import 'dart:async';
import 'dart:collection' show Queue;
import 'dart:ui' as ui;
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:get_it/get_it.dart';
import 'package:logging/logging.dart';
import 'package:comic_reader/core/utils/image_dimensions.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/domain/repositories/manga_repository.dart';
import 'package:comic_reader/data/local/reading_history_store.dart';
import 'package:comic_reader/data/local/settings_store.dart' as settings;
import 'package:comic_reader/data/translation/translation_pipeline.dart';
import '../widgets/manga_image_loader.dart';
import 'reader_event.dart';
import 'reader_state.dart';

final _log = Logger('ReaderBloc');

class ReaderBloc extends Bloc<ReaderEvent, ReaderState> {
  static const int maxPrefetchImages = 5;
  static const int prefetchConcurrency = 2;

  final MangaRepository _repository;
  final ReadingHistoryStore _historyStore;
  final settings.SettingsStore _settingsStore;
  Timer? _autoPageTimer;
  StreamSubscription<ChapterResult>? _chapterStreamSubscription;

  /// Chapter ids that have already had a background prefetch triggered, so
  /// we don't kick off redundant `getChapter` calls every time the user
  /// nears the end of the same chapter.
  final Set<String> _prefetchedChapterIds = {};

  /// Deduplicates `markChapterRead` calls within a reading session per
  /// `sourceId|mangaId|chapterId`.
  final Set<String> _markedReadChapters = {};

  /// Initial page requested by the latest [LoadChapter] event.
  int _chapterInitialPage = 0;

  final TranslationPipeline _translationPipeline;

  /// Injectable for testing; defaults to the real network+cache loader.
  final Future<Uint8List> Function({
    required ChapterImage image,
    String? sourceId,
    String? mangaId,
    String? chapterId,
    int? imageIndex,
  }) _loadImageBytes;

  /// Page index currently being translated, or null if the queue is idle.
  int? _translatingPage;
  final Queue<int> _translationQueue = Queue<int>();

  /// Bumped every time a new chapter's content starts loading. Captured by
  /// [_drainTranslationQueue] before it awaits anything, and checked by
  /// [_updatePageStatus] before writing a result into `state.pageTranslations`
  /// — this discards translation results that resolve after the user has
  /// already navigated away from the chapter that kicked them off, instead
  /// of writing a stale (wrong-chapter) result into the current state.
  int _translationEpoch = 0;

  ReaderBloc({
    required MangaRepository repository,
    required ReadingHistoryStore readingHistoryStore,
    required settings.SettingsStore settingsStore,
    TranslationPipeline? translationPipeline,
    Future<Uint8List> Function({
      required ChapterImage image,
      String? sourceId,
      String? mangaId,
      String? chapterId,
      int? imageIndex,
    }) loadImageBytes = loadAndCacheImageBytes,
  })  : _repository = repository,
        _historyStore = readingHistoryStore,
        _settingsStore = settingsStore,
        _translationPipeline =
            translationPipeline ?? GetIt.instance<TranslationPipeline>(),
        _loadImageBytes = loadImageBytes,
        super(const ReaderState()) {
    on<LoadChapter>(_onLoadChapter);
    on<PageChanged>(_onPageChanged);
    on<ToggleControls>(_onToggleControls);
    on<HideControls>(_onHideControls);
    on<ChangeLayoutMode>(_onChangeLayoutMode);
    on<ChangeDirection>(_onChangeDirection);
    on<LoadNextChapter>(_onLoadNextChapter);
    on<LoadPreviousChapter>(_onLoadPreviousChapter);
    on<AppendNextChapter>(_onAppendNextChapter);
    on<PrefetchNextChapter>(_onPrefetchNextChapter);
    on<SeekToPage>(_onSeekToPage);
    on<ClearSeek>(_onClearSeek);
    on<StartAutoPageTurn>(_onStartAutoPageTurn);
    on<StopAutoPageTurn>(_onStopAutoPageTurn);
    on<AutoPageTick>(_onAutoPageTick);
    on<RefreshChapter>(_onRefreshChapter);
    on<ImagesUpdated>(_onImagesUpdated);
    on<TranslateChapterToggled>(_onTranslateChapterToggled);
    on<TranslatePageRequested>(_onTranslatePageRequested);
    on<TranslatePageRetried>(_onTranslatePageRetried);
    _applySettings();
  }

  Future<void> _runHistoryOp(
    String description,
    Future<void> Function() action,
  ) async {
    try {
      await action();
    } catch (e, stack) {
      _log.warning('Failed to $description: $e', e, stack);
    }
  }

  void _maybeMarkChapterRead(
    String sourceId,
    String mangaId,
    String chapterId,
  ) {
    if (sourceId.isEmpty || mangaId.isEmpty || chapterId.isEmpty) return;
    final key = '$sourceId|$mangaId|$chapterId';
    if (!_markedReadChapters.add(key)) return;
    unawaited(
      _runHistoryOp(
        'mark chapter read',
        () => _historyStore.markChapterRead(sourceId, mangaId, chapterId),
      ),
    );
  }

  ({
    String chapterId,
    String? chapterTitle,
    int chapterIndex,
    int pageInChapter,
    int chapterTotalPages,
  }) _resolveChapterForGlobalPage(int globalPage) {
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

  void _checkAndMarkReadForProgress({
    required String chapterId,
    required int pageInChapter,
    required int chapterTotalPages,
  }) {
    if (chapterTotalPages <= 0) return;
    final isLastTwoPages = pageInChapter >= chapterTotalPages - 2;
    final isPastEightyPercent = (pageInChapter + 1) / chapterTotalPages >= 0.8;
    if (isLastTwoPages || isPastEightyPercent) {
      _maybeMarkChapterRead(state.sourceId, state.mangaId, chapterId);
    }
  }

  void _applySettings() async {
    final s = await _settingsStore.load();
    if (isClosed) return;
    final layoutMode = s.layoutMode == settings.LayoutMode.vertical
        ? LayoutMode.vertical
        : LayoutMode.horizontal;
    final direction = s.readingDirection == settings.ReadingDirection.rtl
        ? ReadingDirection.rtl
        : ReadingDirection.ltr;
    // ignore: invalid_use_of_visible_for_testing_member
    emit(state.copyWith(
      layoutMode: layoutMode,
      direction: direction,
      scaleType: s.scaleType,
      showPageNumber: s.showPageNumber,
      tapZonesInvert: s.tapZonesInvert,
      showTapZones: s.showTapZones,
      volumeKeyTurn: s.volumeKeyTurn,
      translationFeatureEnabled: s.mangaTranslationEnabled,
    ));

    if (s.autoPageTurn) {
      add(StartAutoPageTurn(intervalSeconds: s.autoPageTurnInterval));
    }
  }

  void _onStartAutoPageTurn(StartAutoPageTurn event, Emitter<ReaderState> emit) {
    _autoPageTimer?.cancel();
    _autoPageTimer = Timer.periodic(
      Duration(seconds: event.intervalSeconds),
      (_) => add(const AutoPageTick()),
    );
  }

  void _onStopAutoPageTurn(StopAutoPageTurn event, Emitter<ReaderState> emit) {
    _autoPageTimer?.cancel();
    _autoPageTimer = null;
  }

  void _onAutoPageTick(AutoPageTick event, Emitter<ReaderState> emit) {
    if (state.status == ReaderStatus.loaded && state.currentPage < state.totalPages - 1) {
      final nextPage = state.currentPage + 1;
      final resolved = _resolveChapterForGlobalPage(nextPage);
      emit(state.copyWith(
        currentPage: nextPage,
        seekPage: nextPage,
        chapterId: resolved.chapterId,
        chapterTitle: resolved.chapterTitle,
        currentChapterIndex: resolved.chapterIndex,
      ));
      if (state.sourceId.isNotEmpty &&
          state.mangaId.isNotEmpty &&
          resolved.chapterId.isNotEmpty) {
        unawaited(
          _runHistoryOp(
            'save progress',
            () => _historyStore.saveProgress(
              state.sourceId,
              state.mangaId,
              resolved.chapterId,
              resolved.pageInChapter,
            ),
          ),
        );
        _checkAndMarkReadForProgress(
          chapterId: resolved.chapterId,
          pageInChapter: resolved.pageInChapter,
          chapterTotalPages: resolved.chapterTotalPages,
        );
      }
    } else {
      _autoPageTimer?.cancel();
      _autoPageTimer = null;
    }
  }

  Future<void> _onLoadChapter(
      LoadChapter event, Emitter<ReaderState> emit) async {
    // Cancel any existing stream subscription
    await _chapterStreamSubscription?.cancel();
    _chapterStreamSubscription = null;

    // A new chapter load is starting (this is the single entry point for
    // LoadChapter/RefreshChapter/LoadNextChapter/LoadPreviousChapter, which
    // all funnel through `add(LoadChapter(...))`): anything queued/in-flight
    // for the previous chapter is now stale, and translation state must
    // never carry over across chapters (see _drainTranslationQueue /
    // _updatePageStatus for how the epoch bump is enforced on the async
    // side).
    _translationEpoch++;
    _translationQueue.clear();
    _translatingPage = null;
    _markedReadChapters.clear();
    _chapterInitialPage = event.initialPage;

    final s = await _settingsStore.load();

    emit(state.copyWith(
      status: ReaderStatus.loading,
      sourceId: event.sourceId,
      mangaId: event.mangaId,
      chapterId: event.chapterId,
      mangaTitle: event.mangaTitle.isNotEmpty ? event.mangaTitle : state.mangaTitle,
      coverUrl: event.coverUrl.isNotEmpty ? event.coverUrl : state.coverUrl,
      chapterList: event.chapterList.isNotEmpty ? event.chapterList : null,
      showControls: false,
      isProgressiveLoading: false,
      currentPage: event.initialPage,
      volumeKeyTurn: s.volumeKeyTurn,
      translationEnabled: false,
      pageTranslations: const {},
    ));

    try {
      final stream = _repository.getChapterStream(
        event.sourceId,
        event.mangaId,
        event.chapterId,
        1,
      );

      _chapterStreamSubscription = stream.listen(
        (result) {
          add(ImagesUpdated(
            images: result.chapter.images,
            isComplete: false,
            chapterTitle: result.chapter.title,
          ));
        },
        onDone: () {
          add(const ImagesUpdated(images: [], isComplete: true));
        },
        onError: (e, stack) {
          debugPrint('[ReaderBloc] Stream error: $e');
          debugPrint('[ReaderBloc] Stack: ${stack.toString().split('\n').take(5).join('\n')}');
          add(ImagesUpdated(
            images: const [],
            isComplete: true,
            errorMessage: _cleanErrorMessage(e),
          ));
        },
      );
    } catch (e, stack) {
      debugPrint('[ReaderBloc] ERROR loading chapter: $e');
      debugPrint('[ReaderBloc] Stack: ${stack.toString().split('\n').take(5).join('\n')}');
      emit(state.copyWith(
        status: ReaderStatus.error,
        errorMessage: _cleanErrorMessage(e),
      ));
    }
  }

  /// Strips the noisy "Exception: " prefix that Dart's Exception.toString()
  /// prepends, so user-facing error messages read cleanly.
  String _cleanErrorMessage(Object e) {
    var msg = e.toString();
    const prefix = 'Exception: ';
    if (msg.startsWith(prefix)) {
      msg = msg.substring(prefix.length);
    }
    return msg;
  }

  void _onImagesUpdated(ImagesUpdated event, Emitter<ReaderState> emit) {
    if (event.isComplete && event.images.isEmpty) {
      if (state.status == ReaderStatus.loading) {
        emit(state.copyWith(
          status: ReaderStatus.error,
          errorMessage: event.errorMessage ?? '未能加载章节内容',
          isProgressiveLoading: false,
        ));
        return;
      }

      // Stream completed - mark progressive loading as done.
      // Only mark chapter as read immediately when chapter total pages <= 1
      // or initialPage / currentPage is already at the last page.
      emit(state.copyWith(isProgressiveLoading: false));
      final total = state.images.length;
      if (total <= 1 ||
          _chapterInitialPage >= total - 1 ||
          state.currentPage >= total - 1) {
        _maybeMarkChapterRead(state.sourceId, state.mangaId, state.chapterId);
      }
      unawaited(
        _runHistoryOp(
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
      return;
    }

    if (state.status == ReaderStatus.loading) {
      // First batch arrived - transition to loaded
      int chapterIndex = -1;
      if (state.chapterList.isNotEmpty) {
        chapterIndex = state.chapterList.indexWhere((c) => c.id == state.chapterId);
      }
      final initialBoundary = ChapterBoundary(
        startIndex: 0,
        chapterId: state.chapterId,
        chapterTitle: event.chapterTitle ?? '',
      );
      emit(state.copyWith(
        status: ReaderStatus.loaded,
        images: event.images,
        currentPage: state.currentPage,
        totalPages: event.images.length,
        chapterTitle: event.chapterTitle ?? state.chapterTitle,
        currentChapterIndex: chapterIndex,
        lastLoadedChapterIndex: chapterIndex,
        errorMessage: null,
        chapterBoundaries: [initialBoundary],
        isAppendingNext: false,
        isProgressiveLoading: !event.isComplete,
      ));
      debugPrint('[ReaderBloc] First batch: ${event.images.length} images (progressive)');
    } else {
      // Subsequent batches - update images list
      emit(state.copyWith(
        images: event.images,
        totalPages: event.images.length,
        isProgressiveLoading: !event.isComplete,
      ));
      debugPrint('[ReaderBloc] Updated: ${event.images.where((img) => img.url.isNotEmpty).length}/${event.images.length} resolved');
    }

    if (event.isComplete) {
      final total = event.images.length;
      if (total <= 1 ||
          _chapterInitialPage >= total - 1 ||
          state.currentPage >= total - 1) {
        _maybeMarkChapterRead(state.sourceId, state.mangaId, state.chapterId);
      }
    }
  }

  void _onPageChanged(PageChanged event, Emitter<ReaderState> emit) {
    final resolved = _resolveChapterForGlobalPage(event.page);

    emit(state.copyWith(
      currentPage: event.page,
      seekPage: state.seekPage,
      chapterId: resolved.chapterId,
      chapterTitle: resolved.chapterTitle,
      currentChapterIndex: resolved.chapterIndex,
    ));

    // Save reading progress & check deferred read-marking threshold
    if (state.sourceId.isNotEmpty && state.mangaId.isNotEmpty) {
      unawaited(
        _runHistoryOp(
          'save progress',
          () => _historyStore.saveProgress(
            state.sourceId,
            state.mangaId,
            resolved.chapterId,
            resolved.pageInChapter,
          ),
        ),
      );
      _checkAndMarkReadForProgress(
        chapterId: resolved.chapterId,
        pageInChapter: resolved.pageInChapter,
        chapterTotalPages: resolved.chapterTotalPages,
      );
    }

    // Kick off a background prefetch of the next chapter's images once the
    // reader is near the end of the currently loaded images, so they're
    // already cached by the time the user actually gets there.
    if (state.images.isNotEmpty &&
        event.page >= state.images.length - 2 &&
        state.canAppendNext) {
      add(const PrefetchNextChapter());
    }
  }

  void _onToggleControls(ToggleControls event, Emitter<ReaderState> emit) {
    emit(state.copyWith(showControls: !state.showControls));
  }

  void _onHideControls(HideControls event, Emitter<ReaderState> emit) {
    emit(state.copyWith(showControls: false));
  }

  void _onChangeLayoutMode(
      ChangeLayoutMode event, Emitter<ReaderState> emit) {
    emit(state.copyWith(layoutMode: event.mode));
  }

  void _onChangeDirection(
      ChangeDirection event, Emitter<ReaderState> emit) {
    emit(state.copyWith(direction: event.direction));
  }

  Future<void> _onLoadNextChapter(
      LoadNextChapter event, Emitter<ReaderState> emit) async {
    if (!state.hasNextChapter) return;

    final nextIndex = state.currentChapterIndex + 1;
    final nextChapter = state.chapterList[nextIndex];

    add(LoadChapter(
      sourceId: state.sourceId,
      mangaId: state.mangaId,
      chapterId: nextChapter.id,
      initialPage: 0,
    ));
  }

  Future<void> _onLoadPreviousChapter(
      LoadPreviousChapter event, Emitter<ReaderState> emit) async {
    if (!state.hasPreviousChapter) return;

    final prevIndex = state.currentChapterIndex - 1;
    final prevChapter = state.chapterList[prevIndex];

    add(LoadChapter(
      sourceId: state.sourceId,
      mangaId: state.mangaId,
      chapterId: prevChapter.id,
      initialPage: 0,
    ));
  }

  Future<void> _onAppendNextChapter(
      AppendNextChapter event, Emitter<ReaderState> emit) async {
    if (!state.canAppendNext || state.isAppendingNext) return;

    emit(state.copyWith(isAppendingNext: true));

    final nextIndex = state.lastLoadedChapterIndex + 1;
    final nextChapter = state.chapterList[nextIndex];

    try {
      final result = await _repository.getChapter(
        state.sourceId,
        state.mangaId,
        nextChapter.id,
        1,
      );

      final newImages = [...state.images, ...result.chapter.images];
      final newBoundary = ChapterBoundary(
        startIndex: state.images.length,
        chapterId: nextChapter.id,
        chapterTitle: result.chapter.title,
      );
      final newBoundaries = [...state.chapterBoundaries, newBoundary];

      emit(state.copyWith(
        images: newImages,
        totalPages: newImages.length,
        lastLoadedChapterIndex: nextIndex,
        chapterBoundaries: newBoundaries,
        isAppendingNext: false,
      ));
    } catch (e, stack) {
      _log.warning('Failed to append next chapter: $e', e, stack);
      emit(state.copyWith(isAppendingNext: false));
    }
  }

  /// Silently downloads up to [maxPrefetchImages] of the next chapter's images
  /// into [ChapterCacheService] with [prefetchConcurrency]-way bounded
  /// concurrency without touching `state.images`. Stops immediately if the
  /// bloc closes or the active chapter changes.
  Future<void> _onPrefetchNextChapter(
      PrefetchNextChapter event, Emitter<ReaderState> emit) async {
    if (!state.canAppendNext) return;

    final triggerChapterId = state.chapterId;
    final sourceId = state.sourceId;
    final mangaId = state.mangaId;
    final nextIndex = state.lastLoadedChapterIndex + 1;
    final nextChapter = state.chapterList[nextIndex];

    if (!_prefetchedChapterIds.add(nextChapter.id)) return;

    try {
      final result = await _repository.getChapter(
        sourceId,
        mangaId,
        nextChapter.id,
        1,
      );

      if (isClosed || state.chapterId != triggerChapterId) return;

      final images = result.chapter.images;
      final limit = images.length < maxPrefetchImages
          ? images.length
          : maxPrefetchImages;
      if (limit == 0) return;

      var nextImageIndex = 0;
      Future<void> worker() async {
        while (!isClosed && state.chapterId == triggerChapterId) {
          final i = nextImageIndex++;
          if (i >= limit) break;
          await _loadImageBytes(
            image: images[i],
            sourceId: sourceId,
            mangaId: mangaId,
            chapterId: nextChapter.id,
            imageIndex: i,
          );
        }
      }

      final workerCount =
          limit < prefetchConcurrency ? limit : prefetchConcurrency;
      await Future.wait(List.generate(workerCount, (_) => worker()));
    } catch (e, stack) {
      _log.warning('Failed to prefetch next chapter: $e', e, stack);
      // Allow a later PageChanged to retry the prefetch.
      _prefetchedChapterIds.remove(nextChapter.id);
    }
  }

  void _onRefreshChapter(RefreshChapter event, Emitter<ReaderState> emit) {
    if (state.sourceId.isEmpty || state.mangaId.isEmpty || state.chapterId.isEmpty) return;

    add(LoadChapter(
      sourceId: state.sourceId,
      mangaId: state.mangaId,
      chapterId: state.chapterId,
      chapterList: state.chapterList,
      initialPage: state.currentPage,
    ));
  }

  void _onSeekToPage(SeekToPage event, Emitter<ReaderState> emit) {
    final resolved = _resolveChapterForGlobalPage(event.page);
    emit(state.copyWith(
      currentPage: event.page,
      seekPage: event.page,
      chapterId: resolved.chapterId,
      chapterTitle: resolved.chapterTitle,
      currentChapterIndex: resolved.chapterIndex,
    ));
    // Save progress
    if (state.sourceId.isNotEmpty &&
        state.mangaId.isNotEmpty &&
        resolved.chapterId.isNotEmpty) {
      unawaited(
        _runHistoryOp(
          'save progress',
          () => _historyStore.saveProgress(
            state.sourceId,
            state.mangaId,
            resolved.chapterId,
            resolved.pageInChapter,
          ),
        ),
      );
      _checkAndMarkReadForProgress(
        chapterId: resolved.chapterId,
        pageInChapter: resolved.pageInChapter,
        chapterTotalPages: resolved.chapterTotalPages,
      );
    }
  }

  void _onClearSeek(ClearSeek event, Emitter<ReaderState> emit) {
    if (state.seekPage != null) {
      emit(state.copyWith(seekPage: null));
    }
  }

  Future<void> _onTranslateChapterToggled(
      TranslateChapterToggled event, Emitter<ReaderState> emit) async {
    // 总开关关闭时忽略事件（按钮本就不该渲染，这是纵深防御）。
    if (!state.translationFeatureEnabled) return;
    emit(state.copyWith(translationEnabled: event.enabled));
    if (event.enabled) {
      _enqueueTranslate(state.currentPage);
    } else {
      // Drop anything not yet started; let an in-flight translation finish
      // normally (its result still lands via _updatePageStatus).
      _translationQueue.clear();
    }
  }

  Future<void> _onTranslatePageRequested(
      TranslatePageRequested event, Emitter<ReaderState> emit) async {
    if (!state.translationEnabled) return;
    final info =
        state.pageTranslations[event.pageIndex] ?? PageTranslationInfo.idle;
    if (info.status != PageTranslationStatus.idle) return;
    _enqueueTranslate(event.pageIndex);
  }

  Future<void> _onTranslatePageRetried(
      TranslatePageRetried event, Emitter<ReaderState> emit) async {
    // Unconditional: bypasses the idle-only guard so a page stuck in
    // `error` can be retried.
    _enqueueTranslate(event.pageIndex);
  }

  void _enqueueTranslate(int pageIndex) {
    if (pageIndex < 0 || pageIndex >= state.images.length) return;
    if (pageIndex == _translatingPage || _translationQueue.contains(pageIndex)) {
      return;
    }
    _translationQueue.add(pageIndex);
    unawaited(_drainTranslationQueue());
  }

  Future<Size?> _resolveImageDimensions(Uint8List bytes) async {
    final parsed = tryParseImageDimensions(bytes);
    if (parsed != null) return parsed;
    if (bytes.isEmpty) return null;
    ui.Codec? codec;
    ui.FrameInfo? frame;
    try {
      codec = await ui.instantiateImageCodec(bytes);
      frame = await codec.getNextFrame();
      return Size(
        frame.image.width.toDouble(),
        frame.image.height.toDouble(),
      );
    } catch (_) {
      return null;
    } finally {
      frame?.image.dispose();
      codec?.dispose();
    }
  }

  Future<void> _drainTranslationQueue() async {
    if (_translatingPage != null || _translationQueue.isEmpty) return;
    final pageIndex = _translationQueue.removeFirst();
    _translatingPage = pageIndex;
    // Captured once, before any `await`: if the user navigates to a
    // different chapter while this translation is in flight, `state` will
    // have already moved on to the new chapter's sourceId/mangaId/chapterId
    // by the time we get past the awaits below. Using the captured locals
    // (instead of re-reading `state.xxx`) ensures the pipeline is always
    // called with the ids of the chapter the image actually belongs to.
    final epoch = _translationEpoch;
    final sourceId = state.sourceId;
    final mangaId = state.mangaId;
    final chapterId = state.chapterId;
    _updatePageStatus(
      epoch,
      pageIndex,
      const PageTranslationInfo(status: PageTranslationStatus.loading),
    );
    try {
      final image = state.images[pageIndex];
      final bytes = await _loadImageBytes(
        image: image,
        sourceId: sourceId,
        mangaId: mangaId,
        chapterId: chapterId,
        imageIndex: pageIndex,
      );
      final imageSize = await _resolveImageDimensions(bytes);
      final result = await _translationPipeline.translatePage(
        sourceId,
        mangaId,
        chapterId,
        pageIndex,
        bytes,
      );
      _updatePageStatus(
        epoch,
        pageIndex,
        PageTranslationInfo(
          status: PageTranslationStatus.done,
          translation: result,
          imageSize: imageSize,
        ),
      );
    } catch (e, stack) {
      _log.warning('Translation failed for page $pageIndex: $e', e, stack);
      _updatePageStatus(
        epoch,
        pageIndex,
        PageTranslationInfo(
          status: PageTranslationStatus.error,
          errorMessage: e.toString(),
        ),
      );
    } finally {
      // Only touch the shared queue state if this task's chapter epoch is
      // still the live one. If the user has navigated to a different
      // chapter while this task was in flight, `_translatingPage` may
      // already legitimately belong to a newer task started for the new
      // chapter — clearing it here (or draining the queue, which is the new
      // chapter's own responsibility) would clobber that state and cause
      // the new chapter's page to be enqueued/translated a second time.
      if (epoch == _translationEpoch) {
        _translatingPage = null;
        unawaited(_drainTranslationQueue());
      }
    }
  }

  /// Emits directly via the bloc-level `emit` (rather than a handler's
  /// scoped [Emitter]) because this is invoked from a detached async chain
  /// ([_drainTranslationQueue] is fire-and-forget, mirroring the existing
  /// [_applySettings] pattern below).
  ///
  /// [epoch] is the `_translationEpoch` value captured by
  /// [_drainTranslationQueue] when this translation was kicked off. If the
  /// user has since navigated to a different chapter, `_translationEpoch`
  /// will have moved on and this result is discarded (not emitted) instead
  /// of being written into the new chapter's `pageTranslations`.
  void _updatePageStatus(int epoch, int pageIndex, PageTranslationInfo info) {
    if (isClosed) return;
    if (epoch != _translationEpoch) return;
    // ignore: invalid_use_of_visible_for_testing_member
    emit(state.copyWith(
      pageTranslations: {...state.pageTranslations, pageIndex: info},
    ));
  }

  @override
  Future<void> close() async {
    _autoPageTimer?.cancel();
    await _chapterStreamSubscription?.cancel();
    await _runHistoryOp('flush reading history', () => _historyStore.flush());
    return super.close();
  }
}
