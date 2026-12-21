import 'dart:async';

import 'package:comic_reader/data/local/reading_history_store.dart';
import 'package:comic_reader/data/local/settings_store.dart' as settings;
import 'package:comic_reader/data/translation/translation_pipeline.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/domain/repositories/manga_repository.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:get_it/get_it.dart';
import 'package:logging/logging.dart';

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
  final ReaderHistoryTracker _historyTracker;
  late final ReaderPrefetchHelper _prefetchHelper;
  late final ReaderTranslationCoordinator _translationCoordinator;

  Timer? _autoPageTimer;
  StreamSubscription<ChapterResult>? _chapterStreamSubscription;
  int _chapterInitialPage = 0;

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
        _settingsStore = settingsStore,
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
    _applySettings();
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
    if (state.status == ReaderStatus.loaded &&
        state.currentPage < state.totalPages - 1) {
      final nextPage = state.currentPage + 1;
      final resolved = resolveChapterForGlobalPage(state, nextPage);
      emit(state.copyWith(
        currentPage: nextPage,
        seekPage: nextPage,
        chapterId: resolved.chapterId,
        chapterTitle: resolved.chapterTitle,
        currentChapterIndex: resolved.chapterIndex,
      ));
      _historyTracker.recordPageProgress(state: state, resolved: resolved);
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
      _historyTracker.markReadIfCompletedOnLoad(
        state: state,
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
      _historyTracker.markReadIfCompletedOnLoad(
        state: state,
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

    _historyTracker.recordPageProgress(
      state: state,
      resolved: resolved,
      requireChapterId: false,
    );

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
    ChangeLayoutMode event,
    Emitter<ReaderState> emit,
  ) {
    emit(state.copyWith(layoutMode: event.mode));
  }

  void _onChangeDirection(
    ChangeDirection event,
    Emitter<ReaderState> emit,
  ) {
    emit(state.copyWith(direction: event.direction));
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
      chapterId: resolved.chapterId,
      chapterTitle: resolved.chapterTitle,
      currentChapterIndex: resolved.chapterIndex,
    ));
    _historyTracker.recordPageProgress(state: state, resolved: resolved);
  }

  void _onClearSeek(ClearSeek event, Emitter<ReaderState> emit) {
    if (state.seekPage != null) {
      emit(state.copyWith(seekPage: null));
    }
  }

  Future<void> _onTranslateChapterToggled(
    TranslateChapterToggled event,
    Emitter<ReaderState> emit,
  ) async {
    if (!state.translationFeatureEnabled) return;
    emit(state.copyWith(translationEnabled: event.enabled));
    if (event.enabled) {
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
    final info =
        state.pageTranslations[event.pageIndex] ?? PageTranslationInfo.idle;
    if (info.status != PageTranslationStatus.idle) return;
    _translationCoordinator.enqueuePage(event.pageIndex);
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
    await _historyTracker.flush();
    return super.close();
  }
}
