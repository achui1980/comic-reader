import 'dart:async';
import 'dart:ui' show Size;

import 'package:comic_reader/data/local/manga_reader_prefs_store.dart';
import 'package:comic_reader/data/local/reading_history_store.dart';
import 'package:comic_reader/data/local/settings_store.dart' as settings;
import 'package:comic_reader/data/translation/translation_pipeline.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/domain/repositories/manga_repository.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:get_it/get_it.dart';
import 'package:logging/logging.dart';

import '../spread_layout_calculator.dart';
import '../webtoon_strip_detector.dart';
import '../widgets/manga_image_loader.dart';
import 'reader_event.dart';
import 'reader_prefetch_helper.dart';
import 'reader_state.dart';
import 'reader_translation_coordinator.dart';

final _log = Logger('ReaderBloc');

class ReaderBloc extends Bloc<ReaderEvent, ReaderState> {
  static const int maxPrefetchImages =
      ReaderPrefetchHelper.defaultMaxPrefetchImages;
  static const int prefetchConcurrency =
      ReaderPrefetchHelper.defaultPrefetchConcurrency;

  final MangaRepository _repository;
  final settings.SettingsStore _settingsStore;
  final MangaReaderPrefsStore? _mangaReaderPrefsStore;
  final ReaderHistoryTracker _historyTracker;
  final SerialAsyncQueue _settingsWriteQueue = SerialAsyncQueue();
  late final ReaderPrefetchHelper _prefetchHelper;
  late final ReaderTranslationCoordinator _translationCoordinator;
  final Map<int, Size> _pageSizes = <int, Size>{};
  final Map<int, PageEdgeSignature> _edgeSignatures =
      <int, PageEdgeSignature>{};

  Timer? _autoPageTimer;
  StreamSubscription<ChapterResult>? _chapterStreamSubscription;
  int _chapterInitialPage = 0;

  ReaderBloc({
    required MangaRepository repository,
    required ReadingHistoryStore readingHistoryStore,
    required settings.SettingsStore settingsStore,
    MangaReaderPrefsStore? mangaReaderPrefsStore,
    TranslationPipeline? translationPipeline,
    Future<Uint8List> Function({
      required ChapterImage image,
      String? sourceId,
      String? mangaId,
      String? chapterId,
      int? imageIndex,
    }) loadImageBytes = loadAndCacheImageBytes,
  })  : _repository = repository,
        _settingsStore = settingsStore,
        _mangaReaderPrefsStore = mangaReaderPrefsStore,
        _historyTracker = ReaderHistoryTracker(
          historyStore: readingHistoryStore,
          logger: _log,
        ),
        super(const ReaderState()) {
    _prefetchHelper = ReaderPrefetchHelper(
      repository: repository,
      loadImageBytes: loadImageBytes,
    );
    _translationCoordinator = ReaderTranslationCoordinator(
      translationPipeline:
          translationPipeline ?? GetIt.instance<TranslationPipeline>(),
      loadImageBytes: loadImageBytes,
      getState: () => state,
      onPageTranslationUpdated: (pageIndex, info) {
        if (isClosed) return;
        // ignore: invalid_use_of_visible_for_testing_member
        emit(state.copyWith(
          pageTranslations: {...state.pageTranslations, pageIndex: info},
        ));
      },
    );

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
    on<ChangeDualPageMode>(_onChangeDualPageMode);
    on<ToggleDualPageCoverAlone>(_onToggleDualPageCoverAlone);
    on<ToggleCropBorders>(_onToggleCropBorders);
    on<ReportPageImageSize>(_onReportPageImageSize);
    on<ReportViewportSize>(_onReportViewportSize);
    on<ClearStripAutoSwitchNotice>(_onClearStripAutoSwitchNotice);
    on<ResetMangaReaderPrefs>(_onResetMangaReaderPrefs);
    _applySettings();
  }

  bool get _canUseMangaPrefs =>
      _mangaReaderPrefsStore != null &&
      state.sourceId.isNotEmpty &&
      state.mangaId.isNotEmpty;

  static LayoutMode _toReaderLayout(settings.LayoutMode m) =>
      m == settings.LayoutMode.vertical
          ? LayoutMode.vertical
          : LayoutMode.horizontal;

  static settings.LayoutMode _toSettingsLayout(LayoutMode m) =>
      m == LayoutMode.vertical
          ? settings.LayoutMode.vertical
          : settings.LayoutMode.horizontal;

  static ReadingDirection _toReaderDirection(settings.ReadingDirection d) =>
      d == settings.ReadingDirection.rtl
          ? ReadingDirection.rtl
          : ReadingDirection.ltr;

  static settings.ReadingDirection _toSettingsDirection(ReadingDirection d) =>
      d == ReadingDirection.rtl
          ? settings.ReadingDirection.rtl
          : settings.ReadingDirection.ltr;

  void _applySettings() async {
    final s = await _settingsStore.load();
    if (isClosed) return;
    final keepPerManga =
        state.hasMangaPrefsOverride || state.stripAutoSwitchedNotice;
    final layoutMode =
        keepPerManga ? state.layoutMode : _toReaderLayout(s.layoutMode);
    final direction =
        keepPerManga ? state.direction : _toReaderDirection(s.readingDirection);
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
      dualPageMode: keepPerManga ? state.dualPageMode : s.dualPageMode,
      dualPageCoverAlone:
          keepPerManga ? state.dualPageCoverAlone : s.dualPageCoverAlone,
      cropBorders: keepPerManga ? state.cropBorders : s.cropBorders,
      seekPage: state.seekPage,
      seekAnimate: state.seekAnimate,
    ));

    if (s.autoPageTurn && _autoPageTimer == null) {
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
    if (state.status != ReaderStatus.loaded) {
      _autoPageTimer?.cancel();
      _autoPageTimer = null;
      return;
    }

    final int? nextPage = state.isDualPageActive
        ? state.nextSpreadPrimaryPage()
        : (state.currentPage < state.totalPages - 1
            ? state.currentPage + 1
            : null);

    if (nextPage != null) {
      final resolved = resolveChapterForGlobalPage(state, nextPage);
      emit(state.copyWith(
        currentPage: nextPage,
        seekPage: nextPage,
        chapterId: resolved.chapterId,
        chapterTitle: resolved.chapterTitle,
        currentChapterIndex: resolved.chapterIndex,
      ));
      _recordCurrentSpreadProgress(resolved: resolved);
      _enqueueActiveSpreadTranslationsIfNeeded();
    } else {
      _autoPageTimer?.cancel();
      _autoPageTimer = null;
    }
  }

  Future<void> _onLoadChapter(
    LoadChapter event,
    Emitter<ReaderState> emit,
  ) async {
    await _chapterStreamSubscription?.cancel();
    _chapterStreamSubscription = null;

    _translationCoordinator.resetForNewChapter();
    _historyTracker.resetSession();
    _chapterInitialPage = event.initialPage;

    final s = await _settingsStore.load();
    final mangaPrefs = (_mangaReaderPrefsStore != null &&
            event.sourceId.isNotEmpty &&
            event.mangaId.isNotEmpty)
        ? await _mangaReaderPrefsStore.getPrefs(event.sourceId, event.mangaId)
        : null;

    emit(state.copyWith(
      status: ReaderStatus.loading,
      sourceId: event.sourceId,
      mangaId: event.mangaId,
      chapterId: event.chapterId,
      mangaTitle:
          event.mangaTitle.isNotEmpty ? event.mangaTitle : state.mangaTitle,
      coverUrl: event.coverUrl.isNotEmpty ? event.coverUrl : state.coverUrl,
      chapterList: event.chapterList.isNotEmpty ? event.chapterList : null,
      showControls: false,
      isProgressiveLoading: false,
      currentPage: event.initialPage,
      layoutMode: _toReaderLayout(mangaPrefs?.layoutMode ?? s.layoutMode),
      direction:
          _toReaderDirection(mangaPrefs?.readingDirection ?? s.readingDirection),
      scaleType: s.scaleType,
      showPageNumber: s.showPageNumber,
      tapZonesInvert: s.tapZonesInvert,
      showTapZones: s.showTapZones,
      volumeKeyTurn: s.volumeKeyTurn,
      translationFeatureEnabled: s.mangaTranslationEnabled,
      translationEnabled: false,
      pageTranslations: const {},
      dualPageMode: mangaPrefs?.dualPageMode ?? s.dualPageMode,
      dualPageCoverAlone:
          mangaPrefs?.dualPageCoverAlone ?? s.dualPageCoverAlone,
      cropBorders: mangaPrefs?.cropBorders ?? s.cropBorders,
      widePageIndices: const {},
      isStripChapter: false,
      stripAutoSwitchedNotice: false,
      hasMangaPrefsOverride: mangaPrefs != null && !mangaPrefs.isEmpty,
      hasMangaLayoutOverride: mangaPrefs?.layoutMode != null,
    ));
    _pageSizes.clear();
    _edgeSignatures.clear();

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
          debugPrint(
            '[ReaderBloc] Stack: ${stack.toString().split('\n').take(5).join('\n')}',
          );
          add(ImagesUpdated(
            images: const [],
            isComplete: true,
            errorMessage: _cleanErrorMessage(e),
          ));
        },
      );
    } catch (e, stack) {
      debugPrint('[ReaderBloc] ERROR loading chapter: $e');
      debugPrint(
        '[ReaderBloc] Stack: ${stack.toString().split('\n').take(5).join('\n')}',
      );
      emit(state.copyWith(
        status: ReaderStatus.error,
        errorMessage: _cleanErrorMessage(e),
      ));
    }
  }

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

      emit(state.copyWith(isProgressiveLoading: false));
      _markCompletedOnLoadForCurrentSpread(
        initialPage: _chapterInitialPage,
        totalPages: state.images.length,
      );
      _historyTracker.recordHistoryEntry(state);
      return;
    }

    if (state.status == ReaderStatus.loading) {
      int chapterIndex = -1;
      if (state.chapterList.isNotEmpty) {
        chapterIndex =
            state.chapterList.indexWhere((c) => c.id == state.chapterId);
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
      debugPrint(
        '[ReaderBloc] First batch: ${event.images.length} images (progressive)',
      );
    } else {
      emit(state.copyWith(
        images: event.images,
        totalPages: event.images.length,
        isProgressiveLoading: !event.isComplete,
      ));
      debugPrint(
        '[ReaderBloc] Updated: ${event.images.where((img) => img.url.isNotEmpty).length}/${event.images.length} resolved',
      );
    }

    if (event.isComplete) {
      _markCompletedOnLoadForCurrentSpread(
        initialPage: _chapterInitialPage,
        totalPages: event.images.length,
      );
    }
  }

  void _onPageChanged(PageChanged event, Emitter<ReaderState> emit) {
    final resolved = resolveChapterForGlobalPage(state, event.page);

    emit(state.copyWith(
      currentPage: event.page,
      seekPage: state.seekPage,
      chapterId: resolved.chapterId,
      chapterTitle: resolved.chapterTitle,
      currentChapterIndex: resolved.chapterIndex,
    ));

    _recordCurrentSpreadProgress(
      resolved: resolved,
      requireChapterId: false,
    );
    _enqueueActiveSpreadTranslationsIfNeeded();

    final lastVisible = state.isDualPageActive
        ? (state.currentSpread?.lastPage ?? event.page)
        : event.page;

    if (state.images.isNotEmpty &&
        lastVisible >= state.images.length - 2 &&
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
    ChangeLayoutMode event,
    Emitter<ReaderState> emit,
  ) {
    final useManga = _canUseMangaPrefs;
    emit(state.copyWith(
      layoutMode: event.mode,
      stripAutoSwitchedNotice: false,
      hasMangaPrefsOverride: useManga ? true : state.hasMangaPrefsOverride,
      hasMangaLayoutOverride: useManga ? true : state.hasMangaLayoutOverride,
      seekPage: state.seekPage,
    ));
    if (useManga) {
      _persistMangaPrefs(
        (p) => p.copyWith(layoutMode: _toSettingsLayout(event.mode)),
      );
    }
  }

  void _onChangeDirection(
    ChangeDirection event,
    Emitter<ReaderState> emit,
  ) {
    final useManga = _canUseMangaPrefs;
    emit(state.copyWith(
      direction: event.direction,
      hasMangaPrefsOverride: useManga ? true : state.hasMangaPrefsOverride,
      seekPage: state.seekPage,
    ));
    if (useManga) {
      _persistMangaPrefs(
        (p) => p.copyWith(
          readingDirection: _toSettingsDirection(event.direction),
        ),
      );
    }
  }

  Future<void> _onLoadNextChapter(
    LoadNextChapter event,
    Emitter<ReaderState> emit,
  ) async {
    if (!state.hasNextChapter) return;
    final nextChapter = state.chapterList[state.currentChapterIndex + 1];
    add(LoadChapter(
      sourceId: state.sourceId,
      mangaId: state.mangaId,
      chapterId: nextChapter.id,
      initialPage: 0,
    ));
  }

  Future<void> _onLoadPreviousChapter(
    LoadPreviousChapter event,
    Emitter<ReaderState> emit,
  ) async {
    if (!state.hasPreviousChapter) return;
    final prevChapter = state.chapterList[state.currentChapterIndex - 1];
    add(LoadChapter(
      sourceId: state.sourceId,
      mangaId: state.mangaId,
      chapterId: prevChapter.id,
      initialPage: 0,
    ));
  }

  Future<void> _onAppendNextChapter(
    AppendNextChapter event,
    Emitter<ReaderState> emit,
  ) async {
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

      emit(state.copyWith(
        images: newImages,
        totalPages: newImages.length,
        lastLoadedChapterIndex: nextIndex,
        chapterBoundaries: [...state.chapterBoundaries, newBoundary],
        isAppendingNext: false,
      ));
    } catch (e, stack) {
      _log.warning('Failed to append next chapter: $e', e, stack);
      emit(state.copyWith(isAppendingNext: false));
    }
  }

  Future<void> _onPrefetchNextChapter(
    PrefetchNextChapter event,
    Emitter<ReaderState> emit,
  ) async {
    if (!state.canAppendNext) return;
    final triggerChapterId = state.chapterId;
    final nextChapter = state.chapterList[state.lastLoadedChapterIndex + 1];
    await _prefetchHelper.prefetchChapter(
      sourceId: state.sourceId,
      mangaId: state.mangaId,
      nextChapterId: nextChapter.id,
      isCancelled: () => isClosed || state.chapterId != triggerChapterId,
    );
  }

  void _onRefreshChapter(RefreshChapter event, Emitter<ReaderState> emit) {
    _pageSizes.clear();
    _edgeSignatures.clear();
    if (state.widePageIndices.isNotEmpty ||
        state.isStripChapter ||
        state.stripAutoSwitchedNotice) {
      emit(state.copyWith(
        widePageIndices: const {},
        isStripChapter: false,
        stripAutoSwitchedNotice: false,
        seekPage: state.seekPage,
      ));
    }
    if (state.sourceId.isEmpty ||
        state.mangaId.isEmpty ||
        state.chapterId.isEmpty) {
      return;
    }
    add(LoadChapter(
      sourceId: state.sourceId,
      mangaId: state.mangaId,
      chapterId: state.chapterId,
      chapterList: state.chapterList,
      initialPage: state.currentPage,
    ));
  }

  void _onSeekToPage(SeekToPage event, Emitter<ReaderState> emit) {
    final resolved = resolveChapterForGlobalPage(state, event.page);
    emit(state.copyWith(
      currentPage: event.page,
      seekPage: event.page,
      seekAnimate: event.animate,
      chapterId: resolved.chapterId,
      chapterTitle: resolved.chapterTitle,
      currentChapterIndex: resolved.chapterIndex,
    ));
    _recordCurrentSpreadProgress(resolved: resolved);
    _enqueueActiveSpreadTranslationsIfNeeded();
  }

  void _onClearSeek(ClearSeek event, Emitter<ReaderState> emit) {
    if (state.seekPage != null || state.seekAnimate) {
      emit(state.copyWith(seekPage: null, seekAnimate: false));
    }
  }

  Future<void> _onChangeDualPageMode(
    ChangeDualPageMode event,
    Emitter<ReaderState> emit,
  ) async {
    final useManga = _canUseMangaPrefs;
    emit(state.copyWith(
      dualPageMode: event.mode,
      hasMangaPrefsOverride: useManga ? true : state.hasMangaPrefsOverride,
      seekPage: state.seekPage,
    ));
    _enqueueActiveSpreadTranslationsIfNeeded();
    if (useManga) {
      _persistMangaPrefs((p) => p.copyWith(dualPageMode: event.mode));
    } else {
      _persistSettings((s) => s.copyWith(dualPageMode: event.mode));
    }
  }

  Future<void> _onToggleDualPageCoverAlone(
    ToggleDualPageCoverAlone event,
    Emitter<ReaderState> emit,
  ) async {
    final nextValue = !state.dualPageCoverAlone;
    final useManga = _canUseMangaPrefs;
    emit(state.copyWith(
      dualPageCoverAlone: nextValue,
      hasMangaPrefsOverride: useManga ? true : state.hasMangaPrefsOverride,
      seekPage: state.seekPage,
    ));
    _enqueueActiveSpreadTranslationsIfNeeded();
    if (useManga) {
      _persistMangaPrefs((p) => p.copyWith(dualPageCoverAlone: nextValue));
    } else {
      _persistSettings((s) => s.copyWith(dualPageCoverAlone: nextValue));
    }
  }

  Future<void> _onToggleCropBorders(
    ToggleCropBorders event,
    Emitter<ReaderState> emit,
  ) async {
    final nextValue = !state.cropBorders;
    final useManga = _canUseMangaPrefs;
    emit(state.copyWith(
      cropBorders: nextValue,
      hasMangaPrefsOverride: useManga ? true : state.hasMangaPrefsOverride,
      seekPage: state.seekPage,
    ));
    if (useManga) {
      _persistMangaPrefs((p) => p.copyWith(cropBorders: nextValue));
    } else {
      _persistSettings((s) => s.copyWith(cropBorders: nextValue));
    }
  }

  void _onClearStripAutoSwitchNotice(
    ClearStripAutoSwitchNotice event,
    Emitter<ReaderState> emit,
  ) {
    if (state.stripAutoSwitchedNotice) {
      emit(state.copyWith(
        stripAutoSwitchedNotice: false,
        seekPage: state.seekPage,
      ));
    }
  }

  Future<void> _onResetMangaReaderPrefs(
    ResetMangaReaderPrefs event,
    Emitter<ReaderState> emit,
  ) async {
    final sourceId = state.sourceId;
    final mangaId = state.mangaId;
    if (_mangaReaderPrefsStore != null &&
        sourceId.isNotEmpty &&
        mangaId.isNotEmpty) {
      await _settingsWriteQueue.enqueue(
        () => _mangaReaderPrefsStore.clearPrefs(sourceId, mangaId),
        onError: (e, stack) =>
            _log.warning('Failed to clear manga reader prefs: $e', e, stack),
      );
    }
    final s = await _settingsStore.load();
    if (isClosed) return;
    emit(state.copyWith(
      layoutMode: _toReaderLayout(s.layoutMode),
      direction: _toReaderDirection(s.readingDirection),
      dualPageMode: s.dualPageMode,
      dualPageCoverAlone: s.dualPageCoverAlone,
      cropBorders: s.cropBorders,
      hasMangaPrefsOverride: false,
      hasMangaLayoutOverride: false,
      stripAutoSwitchedNotice: false,
      seekPage: state.seekPage,
    ));
    _enqueueActiveSpreadTranslationsIfNeeded();
  }

  void _onReportPageImageSize(
    ReportPageImageSize event,
    Emitter<ReaderState> emit,
  ) {
    if (event.width <= 0 ||
        event.height <= 0 ||
        !event.width.isFinite ||
        !event.height.isFinite) {
      return;
    }
    final maxPages =
        state.images.isNotEmpty ? state.images.length : state.totalPages;
    if (maxPages <= 0 || event.pageIndex < 0 || event.pageIndex >= maxPages) {
      return;
    }

    final isWide =
        SpreadLayoutCalculator.isWideAspectRatio(event.width, event.height);
    _pageSizes[event.pageIndex] = Size(event.width, event.height);
    if (event.edgeSignature != null && event.edgeSignature!.isValid) {
      _edgeSignatures[event.pageIndex] = event.edgeSignature!;
    }
    final nextIsStrip = WebtoonStripDetector.detect(
      pageSizes: _pageSizes,
      edgeSignatures: _edgeSignatures,
    );
    final shouldAutoSwitchVertical = !state.isStripChapter &&
        nextIsStrip &&
        !state.hasMangaLayoutOverride &&
        state.layoutMode == LayoutMode.horizontal;

    final alreadyWide = state.widePageIndices.contains(event.pageIndex);
    if (isWide == alreadyWide &&
        nextIsStrip == state.isStripChapter &&
        !shouldAutoSwitchVertical) {
      return;
    }

    Set<int> nextWide = state.widePageIndices;
    if (isWide != alreadyWide) {
      final updatedWide = Set<int>.of(state.widePageIndices);
      if (isWide) {
        updatedWide.add(event.pageIndex);
      } else {
        updatedWide.remove(event.pageIndex);
      }
      nextWide = Set<int>.unmodifiable(updatedWide);
    }

    emit(state.copyWith(
      widePageIndices: nextWide,
      isStripChapter: nextIsStrip,
      layoutMode:
          shouldAutoSwitchVertical ? LayoutMode.vertical : state.layoutMode,
      stripAutoSwitchedNotice: shouldAutoSwitchVertical
          ? true
          : state.stripAutoSwitchedNotice,
      seekPage: state.seekPage,
    ));
    _enqueueActiveSpreadTranslationsIfNeeded();
  }

  void _onReportViewportSize(
    ReportViewportSize event,
    Emitter<ReaderState> emit,
  ) {
    final size = event.size;
    if (size.width <= 0 ||
        size.height <= 0 ||
        !size.width.isFinite ||
        !size.height.isFinite) {
      return;
    }
    if (size == state.viewportSize) return;
    emit(state.copyWith(
      viewportSize: size,
      seekPage: state.seekPage,
    ));
    _enqueueActiveSpreadTranslationsIfNeeded();
  }

  void _persistSettings(
    settings.AppSettings Function(settings.AppSettings current) update,
  ) {
    unawaited(
      _settingsWriteQueue.enqueue(
        () async {
          final current = await _settingsStore.load();
          await _settingsStore.save(update(current));
        },
        onError: (e, stack) =>
            _log.warning('Failed to persist reader settings: $e', e, stack),
      ),
    );
  }

  void _persistMangaPrefs(
    MangaReaderPrefs Function(MangaReaderPrefs current) update,
  ) {
    final store = _mangaReaderPrefsStore;
    final sourceId = state.sourceId;
    final mangaId = state.mangaId;
    if (store == null || sourceId.isEmpty || mangaId.isEmpty) return;
    unawaited(
      _settingsWriteQueue.enqueue(
        () => store.updatePrefs(sourceId, mangaId, update),
        onError: (e, stack) => _log.warning(
          'Failed to persist per-manga reader prefs: $e',
          e,
          stack,
        ),
      ),
    );
  }

  void _markCompletedOnLoadForCurrentSpread({
    required int initialPage,
    required int totalPages,
  }) {
    if (!state.isDualPageActive) {
      _historyTracker.markReadIfCompletedOnLoad(
        state: state,
        initialPage: initialPage,
        totalPages: totalPages,
      );
      return;
    }
    final spreads = state.spreads;
    final initIdx = SpreadLayoutCalculator.spreadIndexForPage(
      spreads,
      initialPage,
    );
    final initSlot = initIdx >= 0 ? spreads[initIdx] : null;
    final curSlot = state.currentSpread;

    final visiblePageCount = (curSlot?.pageCount ?? 1) > (initSlot?.pageCount ?? 1)
        ? (curSlot?.pageCount ?? 1)
        : (initSlot?.pageCount ?? 1);
    int? lastVisiblePageIndex = curSlot?.lastPage;
    if (initSlot != null &&
        (lastVisiblePageIndex == null ||
            initSlot.lastPage > lastVisiblePageIndex)) {
      lastVisiblePageIndex = initSlot.lastPage;
    }

    _historyTracker.markReadIfCompletedOnLoad(
      state: state,
      initialPage: initialPage,
      totalPages: totalPages,
      visiblePageCount: visiblePageCount,
      lastVisiblePageIndex: lastVisiblePageIndex,
    );
  }

  void _recordCurrentSpreadProgress({
    required ResolvedChapterPage resolved,
    bool requireChapterId = true,
  }) {
    final slot = state.isDualPageActive ? state.currentSpread : null;
    _historyTracker.recordPageProgress(
      state: state,
      resolved: resolved,
      requireChapterId: requireChapterId,
      visiblePageCount: slot?.pageCount ?? 1,
      lastVisiblePageIndex: slot?.lastPage,
    );
  }

  void _enqueuePageIfIdle(int pageIndex) {
    final info = state.pageTranslations[pageIndex] ?? PageTranslationInfo.idle;
    if (info.status != PageTranslationStatus.idle) return;
    _translationCoordinator.enqueuePage(pageIndex);
  }

  void _enqueuePageIfNotDone(int pageIndex) {
    final info = state.pageTranslations[pageIndex];
    if (info?.status == PageTranslationStatus.done) return;
    _translationCoordinator.enqueuePage(pageIndex);
  }

  void _enqueueActiveSpreadTranslationsIfNeeded() {
    if (!state.translationEnabled || !state.isDualPageActive) return;
    final slot = state.currentSpread;
    if (slot == null) return;
    _enqueuePageIfIdle(slot.leftPage);
    if (slot.rightPage != null) {
      _enqueuePageIfIdle(slot.rightPage!);
    }
  }

  Future<void> _onTranslateChapterToggled(
    TranslateChapterToggled event,
    Emitter<ReaderState> emit,
  ) async {
    if (!state.translationFeatureEnabled) return;
    emit(state.copyWith(
      translationEnabled: event.enabled,
      seekPage: state.seekPage,
    ));
    if (event.enabled) {
      if (state.isDualPageActive) {
        final slot = state.currentSpread;
        if (slot != null) {
          _enqueuePageIfNotDone(slot.leftPage);
          if (slot.rightPage != null) {
            _enqueuePageIfNotDone(slot.rightPage!);
          }
          return;
        }
      }
      _translationCoordinator.enqueuePage(state.currentPage);
    } else {
      _translationCoordinator.clearPendingQueue();
    }
  }

  Future<void> _onTranslatePageRequested(
    TranslatePageRequested event,
    Emitter<ReaderState> emit,
  ) async {
    if (!state.translationEnabled) return;
    _enqueuePageIfIdle(event.pageIndex);
    if (state.isDualPageActive) {
      final spreads = state.spreads;
      final idx =
          SpreadLayoutCalculator.spreadIndexForPage(spreads, event.pageIndex);
      if (idx >= 0) {
        final slot = spreads[idx];
        _enqueuePageIfIdle(slot.leftPage);
        if (slot.rightPage != null) {
          _enqueuePageIfIdle(slot.rightPage!);
        }
      }
    }
  }

  Future<void> _onTranslatePageRetried(
    TranslatePageRetried event,
    Emitter<ReaderState> emit,
  ) async {
    _translationCoordinator.enqueuePage(event.pageIndex);
  }

  @override
  Future<void> close() async {
    _autoPageTimer?.cancel();
    _prefetchHelper.dispose();
    _translationCoordinator.dispose();
    await _chapterStreamSubscription?.cancel();
    await _settingsWriteQueue.drain();
    await _historyTracker.flush();
    return super.close();
  }
}
