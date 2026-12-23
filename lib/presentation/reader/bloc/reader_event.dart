import 'dart:ui' show Size;

import 'package:equatable/equatable.dart';
import 'package:comic_reader/data/local/settings_store.dart' show DualPageMode;
import 'package:comic_reader/domain/entities/entities.dart';
import '../webtoon_strip_detector.dart';
import 'reader_state.dart';

abstract class ReaderEvent extends Equatable {
  const ReaderEvent();

  @override
  List<Object?> get props => [];
}

/// Load a chapter by source/manga/chapter IDs
class LoadChapter extends ReaderEvent {
  final String sourceId;
  final String mangaId;
  final String chapterId;
  final List<ChapterItem> chapterList;
  final int initialPage;
  final String mangaTitle;
  final String coverUrl;

  const LoadChapter({
    required this.sourceId,
    required this.mangaId,
    required this.chapterId,
    this.chapterList = const [],
    this.initialPage = 0,
    this.mangaTitle = '',
    this.coverUrl = '',
  });

  @override
  List<Object?> get props =>
      [sourceId, mangaId, chapterId, chapterList, initialPage, mangaTitle, coverUrl];
}

/// User changed the current page
class PageChanged extends ReaderEvent {
  final int page;

  const PageChanged(this.page);

  @override
  List<Object?> get props => [page];
}

/// Toggle controls overlay visibility
class ToggleControls extends ReaderEvent {
  const ToggleControls();
}

/// Hide controls (used by auto-hide timer)
class HideControls extends ReaderEvent {
  const HideControls();
}

/// Change layout mode (horizontal/vertical)
class ChangeLayoutMode extends ReaderEvent {
  final LayoutMode mode;

  const ChangeLayoutMode(this.mode);

  @override
  List<Object?> get props => [mode];
}

/// Change reading direction (LTR/RTL)
class ChangeDirection extends ReaderEvent {
  final ReadingDirection direction;

  const ChangeDirection(this.direction);

  @override
  List<Object?> get props => [direction];
}

/// Load next chapter
class LoadNextChapter extends ReaderEvent {
  const LoadNextChapter();
}

/// Load previous chapter
class LoadPreviousChapter extends ReaderEvent {
  const LoadPreviousChapter();
}

/// Seek to a specific page (from slider or keyboard/volume step)
class SeekToPage extends ReaderEvent {
  final int page;
  final bool animate;
  const SeekToPage(this.page, {this.animate = false});

  @override
  List<Object?> get props => [page, animate];
}

/// Clears a pending [ReaderState.seekPage] once the active reader widget has
/// jumped/animated to that page.
class ClearSeek extends ReaderEvent {
  const ClearSeek();
}

/// Start auto page-turn at a given interval
class StartAutoPageTurn extends ReaderEvent {
  final int intervalSeconds;
  const StartAutoPageTurn({required this.intervalSeconds});

  @override
  List<Object?> get props => [intervalSeconds];
}

/// Stop auto page-turn
class StopAutoPageTurn extends ReaderEvent {
  const StopAutoPageTurn();
}

/// Internal tick event for auto page-turn
class AutoPageTick extends ReaderEvent {
  const AutoPageTick();
}

/// Append next chapter images to current list (for infinite vertical scroll)
class AppendNextChapter extends ReaderEvent {
  const AppendNextChapter();
}

/// Silently downloads the next chapter's images into
/// [ChapterCacheService] without touching `state.images` — unlike
/// [AppendNextChapter], this does not change what's currently displayed.
/// Dispatched by the reader UI when the user is close to the end of the
/// current chapter, so the next chapter's images are already cached by
/// the time the user actually navigates there.
class PrefetchNextChapter extends ReaderEvent {
  const PrefetchNextChapter();
}

/// Refresh current chapter images (pull-to-refresh)
class RefreshChapter extends ReaderEvent {
  const RefreshChapter();
}

/// Internal event: stream delivered new image data
class ImagesUpdated extends ReaderEvent {
  final List<ChapterImage> images;
  final bool isComplete;
  final String? chapterTitle;
  final String? errorMessage;

  const ImagesUpdated({
    required this.images,
    required this.isComplete,
    this.chapterTitle,
    this.errorMessage,
  });

  @override
  List<Object?> get props => [images, isComplete, chapterTitle, errorMessage];
}

/// User toggled the reader's translation switch on/off. When enabled, the
/// currently visible page is immediately queued for translation.
class TranslateChapterToggled extends ReaderEvent {
  final bool enabled;
  const TranslateChapterToggled({required this.enabled});

  @override
  List<Object?> get props => [enabled];
}

/// Dispatched (e.g. from scroll callbacks) when a page becomes visible and
/// may need translating. Idempotent: only queues the page when translation
/// is enabled and the page's current status is `idle`; ignored if
/// translation is disabled or the page is already loading/done/error.
class TranslatePageRequested extends ReaderEvent {
  final int pageIndex;
  const TranslatePageRequested({required this.pageIndex});

  @override
  List<Object?> get props => [pageIndex];
}

/// User tapped the error badge's retry action. Unlike
/// [TranslatePageRequested], this unconditionally re-queues the page even if
/// it's currently in an `error` state.
class TranslatePageRetried extends ReaderEvent {
  final int pageIndex;
  const TranslatePageRetried({required this.pageIndex});

  @override
  List<Object?> get props => [pageIndex];
}

/// Change dual-page spread mode (`single` / `auto` / `dual`) and persist it.
class ChangeDualPageMode extends ReaderEvent {
  final DualPageMode mode;
  const ChangeDualPageMode(this.mode);

  @override
  List<Object?> get props => [mode];
}

/// Toggle whether page 0 of each chapter stands alone in dual-page mode.
class ToggleDualPageCoverAlone extends ReaderEvent {
  const ToggleDualPageCoverAlone();
}

/// Toggle automatic white/black border cropping and persist it.
class ToggleCropBorders extends ReaderEvent {
  const ToggleCropBorders();
}

/// Reports the decoded pixel dimensions (and optional top/bottom seam
/// [edgeSignature]) of [pageIndex] so [ReaderBloc] can classify wide pages and
/// horizontally sliced webtoon strip chapters.
class ReportPageImageSize extends ReaderEvent {
  final int pageIndex;
  final double width;
  final double height;
  final PageEdgeSignature? edgeSignature;

  const ReportPageImageSize({
    required this.pageIndex,
    required this.width,
    required this.height,
    this.edgeSignature,
  });

  @override
  List<Object?> get props => [pageIndex, width, height, edgeSignature];
}

/// Clears the one-shot [ReaderState.stripAutoSwitchedNotice] banner flag.
class ClearStripAutoSwitchNotice extends ReaderEvent {
  const ClearStripAutoSwitchNotice();
}

/// Clears per-manga reader overrides for the current manga and restores global
/// defaults from `SettingsStore`.
class ResetMangaReaderPrefs extends ReaderEvent {
  const ResetMangaReaderPrefs();
}

/// Reports the current reader viewport size so [ReaderBloc] can evaluate
/// `DualPageMode.auto` and spread boundaries accurately.
class ReportViewportSize extends ReaderEvent {
  final Size size;
  const ReportViewportSize(this.size);

  @override
  List<Object?> get props => [size];
}
