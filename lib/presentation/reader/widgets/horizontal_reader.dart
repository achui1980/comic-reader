import 'dart:async' show unawaited;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:extended_image/extended_image.dart';
import 'package:get_it/get_it.dart';
import 'package:comic_reader/data/local/chapter_cache_service.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_bloc.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_event.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_state.dart';
import 'package:comic_reader/presentation/reader/border_crop_detector.dart';
import 'package:comic_reader/presentation/reader/spread_layout_calculator.dart';
import 'package:comic_reader/presentation/reader/webtoon_strip_detector.dart';
import 'manga_image_loader.dart';
import 'spread_zoom_page.dart';

/// Horizontal page-turn manga reader supporting both single-page gesture mode
/// and intelligent dual-page spread rendering (flush center gutter, RTL/LTR
/// ordering, unified spread zoom lock, border cropping, and per-page
/// translation overlays).
class HorizontalReader extends StatefulWidget {
  final List<ChapterImage> images;
  final int initialPage;
  final ReadingDirection direction;

  const HorizontalReader({
    super.key,
    required this.images,
    this.initialPage = 0,
    this.direction = ReadingDirection.ltr,
  });

  @override
  State<HorizontalReader> createState() => _HorizontalReaderState();
}

class _HorizontalReaderState extends State<HorizontalReader> {
  late bool _isJmcContent;

  PageController? _spreadPageController;
  ExtendedPageController? _gesturePageController;
  final List<ChangeNotifier> _retiredControllers = [];
  bool _retireCleanupScheduled = false;

  bool _usingSpreadView = false;
  bool _currentDualActive = false;
  List<SpreadSlot> _currentSpreads = const [];
  bool _spreadRealignScheduled = false;
  bool _suppressPageChangedCallback = false;
  ValueNotifier<bool>? _scrollWaitNotifier;
  VoidCallback? _scrollWaitListener;

  int _anchorPage = 0;
  bool _isSpreadZoomed = false;
  int _zoomResetToken = 0;

  Size? _lastReportedViewport;
  bool _viewportReportScheduled = false;
  Size? _pendingViewportToReport;

  final Map<int, Size> _reportedImageSizes = {};
  final Set<int> _probedSignaturePages = {};
  final Map<int, NormalizedCropRect> _resolvedCrops = {};

  static bool _hasCustomPaintedScramble(List<ChapterImage> images) {
    return images.any(
      (img) =>
          img.scrambleType == ScrambleType.jmc ||
          img.scrambleType == ScrambleType.wu55,
    );
  }

  @override
  void initState() {
    super.initState();
    _isJmcContent = _hasCustomPaintedScramble(widget.images);
    _anchorPage = widget.images.isEmpty
        ? 0
        : widget.initialPage.clamp(0, widget.images.length - 1);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.images.isEmpty) return;
      _precacheAround(_anchorPage);
      final bloc = context.read<ReaderBloc>();
      if (bloc.state.translationEnabled) {
        _requestTranslationsAround(bloc, _anchorPage);
      }
    });
  }

  @override
  void didUpdateWidget(covariant HorizontalReader oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextIsJmc = _hasCustomPaintedScramble(widget.images);
    final isAppendedSameChapter = oldWidget.images.isNotEmpty &&
        widget.images.length > oldWidget.images.length &&
        oldWidget.images.first.url == widget.images.first.url;

    if (!identical(oldWidget.images, widget.images) && !isAppendedSameChapter) {
      final chapterSwitched = oldWidget.images.length != widget.images.length ||
          (oldWidget.images.isNotEmpty &&
              widget.images.isNotEmpty &&
              oldWidget.images.first.url != widget.images.first.url);
      if (chapterSwitched) {
        _reportedImageSizes.clear();
        _probedSignaturePages.clear();
        _resolvedCrops.clear();
        _anchorPage = widget.images.isEmpty
            ? 0
            : widget.initialPage.clamp(0, widget.images.length - 1);
      }
    }

    _anchorPage = widget.images.isEmpty
        ? 0
        : _anchorPage.clamp(0, widget.images.length - 1);

    if (nextIsJmc != _isJmcContent) {
      _isJmcContent = nextIsJmc;
      _isSpreadZoomed = false;
      _zoomResetToken++;
    }
  }

  void _clearScrollWaitListener() {
    final notifier = _scrollWaitNotifier;
    final listener = _scrollWaitListener;
    if (notifier != null && listener != null) {
      notifier.removeListener(listener);
    }
    _scrollWaitNotifier = null;
    _scrollWaitListener = null;
  }

  @override
  void dispose() {
    _clearScrollWaitListener();
    _spreadPageController?.dispose();
    _gesturePageController?.dispose();
    for (final c in _retiredControllers) {
      c.dispose();
    }
    _retiredControllers.clear();
    super.dispose();
  }

  void _retireController(ChangeNotifier? controller) {
    if (controller == null) return;
    if (identical(controller, _spreadPageController)) {
      _clearScrollWaitListener();
    }
    _retiredControllers.add(controller);
    if (_retireCleanupScheduled) return;
    _retireCleanupScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _retireCleanupScheduled = false;
      for (final c in _retiredControllers) {
        c.dispose();
      }
      _retiredControllers.clear();
    });
  }

  void _scheduleViewportReport(Size viewport) {
    if (!viewport.isFinite || viewport.width <= 0 || viewport.height <= 0) {
      return;
    }
    if (_lastReportedViewport == viewport) return;
    _pendingViewportToReport = viewport;
    if (_viewportReportScheduled) return;
    _viewportReportScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _viewportReportScheduled = false;
      if (!mounted) return;
      final target = _pendingViewportToReport;
      if (target == null || _lastReportedViewport == target) return;
      _lastReportedViewport = target;
      context.read<ReaderBloc>().add(ReportViewportSize(target));
    });
  }

  void _syncControllersForLayout({
    required Size viewport,
    required ReaderState state,
  }) {
    final dualActive = SpreadLayoutCalculator.isDualPageActive(
      isHorizontal: true,
      mode: state.dualPageMode,
      viewportSize: viewport,
      isStripChapter: state.isStripChapter,
    );
    final spreads = SpreadLayoutCalculator.computeSpreads(
      totalPages: widget.images.length,
      dualActive: dualActive,
      coverAlone: state.dualPageCoverAlone,
      widePageIndices: state.widePageIndices,
      chapterBoundaries: state.chapterBoundaries,
    );
    final wantSpreadView = dualActive || _isJmcContent;
    final hasInitializedController =
        _spreadPageController != null || _gesturePageController != null;

    final int targetIndex;
    if (widget.images.isEmpty) {
      targetIndex = 0;
    } else if (wantSpreadView) {
      final idx = SpreadLayoutCalculator.spreadIndexForPage(
        spreads,
        _anchorPage,
      );
      targetIndex = spreads.isEmpty ? 0 : idx.clamp(0, spreads.length - 1);
    } else {
      targetIndex = _anchorPage.clamp(0, widget.images.length - 1);
    }

    if (!hasInitializedController || wantSpreadView != _usingSpreadView) {
      _retireController(_spreadPageController);
      _retireController(_gesturePageController);
      _spreadPageController = null;
      _gesturePageController = null;
      _isSpreadZoomed = false;
      _zoomResetToken++;

      if (wantSpreadView) {
        _spreadPageController = PageController(initialPage: targetIndex);
      } else {
        _gesturePageController = ExtendedPageController(
          initialPage: targetIndex,
        );
      }
      _usingSpreadView = wantSpreadView;
      _currentDualActive = dualActive;
      _currentSpreads = spreads;
      return;
    }

    final spreadsChanged = !listEquals(_currentSpreads, spreads);
    _currentDualActive = dualActive;
    _currentSpreads = spreads;

    if (wantSpreadView && spreadsChanged && spreads.isNotEmpty) {
      _scheduleSpreadRealignment();
    }
  }

  void _scheduleSpreadRealignment() {
    if (_spreadRealignScheduled) return;
    _spreadRealignScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _spreadRealignScheduled = false;
      _applyOrDeferSpreadRealignment();
    });
  }

  void _applyOrDeferSpreadRealignment() {
    if (!mounted || !_usingSpreadView || _currentSpreads.isEmpty) return;
    final controller = _spreadPageController;
    if (controller == null || !controller.hasClients) return;
    final notifier = controller.position.isScrollingNotifier;
    if (notifier.value) {
      if (identical(_scrollWaitNotifier, notifier) &&
          _scrollWaitListener != null) {
        return;
      }
      _clearScrollWaitListener();
      void onScrollStateChanged() {
        if (notifier.value) return;
        _clearScrollWaitListener();
        if (!mounted) return;
        _scheduleSpreadRealignment();
      }

      _scrollWaitNotifier = notifier;
      _scrollWaitListener = onScrollStateChanged;
      notifier.addListener(onScrollStateChanged);
      return;
    }

    final targetIdx = SpreadLayoutCalculator.spreadIndexForPage(
      _currentSpreads,
      _anchorPage,
    ).clamp(0, _currentSpreads.length - 1);
    final currentIdx =
        (controller.page ?? controller.initialPage.toDouble()).round();
    if (currentIdx != targetIdx) {
      _jumpControllerSilently(targetIdx);
    }
  }

  bool get _hasClients => _usingSpreadView
      ? (_spreadPageController?.hasClients ?? false)
      : (_gesturePageController?.hasClients ?? false);

  double? get _currentControllerPage => _usingSpreadView
      ? _spreadPageController?.page
      : _gesturePageController?.page;

  void _resetZoomOnPageChange() {
    if (_isSpreadZoomed) {
      setState(() {
        _isSpreadZoomed = false;
        _zoomResetToken++;
      });
    } else {
      _zoomResetToken++;
    }
  }

  void _jumpControllerSilently(int controllerIndex) {
    _resetZoomOnPageChange();
    _suppressPageChangedCallback = true;
    try {
      if (_usingSpreadView) {
        _spreadPageController?.jumpToPage(controllerIndex);
      } else {
        _gesturePageController?.jumpToPage(controllerIndex);
      }
    } finally {
      _suppressPageChangedCallback = false;
    }
  }

  void _jumpToMangaPage(int mangaPage, {bool animate = false}) {
    if (widget.images.isEmpty) return;
    final clampedPage = mangaPage.clamp(0, widget.images.length - 1);
    _anchorPage = clampedPage;

    final int targetControllerIdx;
    if (_usingSpreadView) {
      if (_currentSpreads.isEmpty) return;
      targetControllerIdx = SpreadLayoutCalculator.spreadIndexForPage(
        _currentSpreads,
        clampedPage,
      ).clamp(0, _currentSpreads.length - 1);
    } else {
      targetControllerIdx = clampedPage;
    }

    if (animate) {
      final currentIdx =
          (_currentControllerPage ?? targetControllerIdx.toDouble()).round();
      if ((targetControllerIdx - currentIdx).abs() == 1) {
        _resetZoomOnPageChange();
        _animateToControllerIndex(targetControllerIdx);
        return;
      }
    }
    _jumpControllerSilently(targetControllerIdx);
  }

  void _animateToControllerIndex(int index) {
    if (_usingSpreadView) {
      _spreadPageController?.animateToPage(
        index,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeInOut,
      );
    } else {
      _gesturePageController?.animateToPage(
        index,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeInOut,
      );
    }
  }

  void _requestTranslationsAround(ReaderBloc bloc, int page) {
    if (widget.images.isEmpty) return;
    final clamped = page.clamp(0, widget.images.length - 1);
    if (_currentDualActive && _currentSpreads.isNotEmpty) {
      final spreadIdx = SpreadLayoutCalculator.spreadIndexForPage(
        _currentSpreads,
        clamped,
      );
      if (spreadIdx >= 0 && spreadIdx < _currentSpreads.length) {
        final curSlot = _currentSpreads[spreadIdx];
        bloc.add(TranslatePageRequested(pageIndex: curSlot.leftPage));
        if (curSlot.rightPage != null) {
          bloc.add(TranslatePageRequested(pageIndex: curSlot.rightPage!));
        }
        final nextIdx = spreadIdx + 1;
        if (nextIdx < _currentSpreads.length) {
          final nextSlot = _currentSpreads[nextIdx];
          bloc.add(TranslatePageRequested(pageIndex: nextSlot.leftPage));
          if (nextSlot.rightPage != null) {
            bloc.add(TranslatePageRequested(pageIndex: nextSlot.rightPage!));
          }
        }
        return;
      }
    }

    bloc.add(TranslatePageRequested(pageIndex: clamped));
    if (clamped + 1 < widget.images.length) {
      bloc.add(TranslatePageRequested(pageIndex: clamped + 1));
    }
  }

  void _handleSinglePageChanged(int page) {
    if (_suppressPageChangedCallback) return;
    if (page < 0 || page >= widget.images.length) return;
    _anchorPage = page;
    _resetZoomOnPageChange();
    final bloc = context.read<ReaderBloc>();
    bloc.add(PageChanged(page));
    _precacheAround(page);
    if (bloc.state.translationEnabled) {
      _requestTranslationsAround(bloc, page);
    }
  }

  void _handleSpreadIndexChanged(int spreadIdx) {
    if (_suppressPageChangedCallback) return;
    if (spreadIdx < 0 || spreadIdx >= _currentSpreads.length) return;
    final slot = _currentSpreads[spreadIdx];
    final primaryPage = slot.primaryPage;
    _anchorPage = primaryPage;
    _resetZoomOnPageChange();
    final bloc = context.read<ReaderBloc>();
    bloc.add(PageChanged(primaryPage));
    _precacheAround(slot.lastPage);
    if (bloc.state.translationEnabled) {
      _requestTranslationsAround(bloc, primaryPage);
    }
  }

  void _handleResolvedPageSize(int pageIndex, Size size) {
    if (!mounted) return;
    if (!size.isFinite || size.width <= 0 || size.height <= 0) return;
    if (_reportedImageSizes[pageIndex] == size) return;
    _reportedImageSizes[pageIndex] = size;
    context.read<ReaderBloc>().add(
          ReportPageImageSize(
            pageIndex: pageIndex,
            width: size.width,
            height: size.height,
          ),
        );
  }

  void _handleResolvedEdgeSignature(int pageIndex, PageEdgeSignature sig) {
    if (!mounted) return;
    final size = _reportedImageSizes[pageIndex];
    if (size == null) return;
    _probedSignaturePages.add(pageIndex);
    context.read<ReaderBloc>().add(
          ReportPageImageSize(
            pageIndex: pageIndex,
            width: size.width,
            height: size.height,
            edgeSignature: sig,
          ),
        );
  }

  void _handleResolvedPageCrop(int pageIndex, NormalizedCropRect crop) {
    if (!mounted) return;
    final previous = _resolvedCrops[pageIndex] ?? NormalizedCropRect.full;
    if (previous == crop) return;
    setState(() {
      _resolvedCrops[pageIndex] = crop;
    });
  }

  void _onTap(TapUpDetails details, BuildContext context, double viewportWidth) {
    final width = viewportWidth > 0
        ? viewportWidth
        : MediaQuery.sizeOf(context).width;
    final x = details.localPosition.dx;
    final third = width / 3;
    final invert = context.read<ReaderBloc>().state.tapZonesInvert;

    if (x >= third && x <= third * 2) {
      context.read<ReaderBloc>().add(const ToggleControls());
      return;
    }

    if (_isSpreadZoomed) return;

    if (x < third) {
      var delta = widget.direction == ReadingDirection.ltr ? -1 : 1;
      if (invert) delta = -delta;
      _navigateStep(delta);
    } else if (x > third * 2) {
      var delta = widget.direction == ReadingDirection.ltr ? 1 : -1;
      if (invert) delta = -delta;
      _navigateStep(delta);
    }
  }

  void _navigateStep(int delta) {
    if (widget.images.isEmpty) return;

    if (_usingSpreadView) {
      final slotCount = _currentSpreads.length;
      if (slotCount == 0) return;
      final fallbackIdx = SpreadLayoutCalculator.spreadIndexForPage(
        _currentSpreads,
        _anchorPage,
      ).clamp(0, slotCount - 1);
      final currentSlotIdx = (_currentControllerPage ?? fallbackIdx.toDouble())
          .round()
          .clamp(0, slotCount - 1);
      final nextSlotIdx = currentSlotIdx + delta;
      if (nextSlotIdx >= 0 && nextSlotIdx < slotCount) {
        _animateToControllerIndex(nextSlotIdx);
      } else if (delta > 0) {
        context.read<ReaderBloc>().add(const LoadNextChapter());
      } else if (delta < 0) {
        context.read<ReaderBloc>().add(const LoadPreviousChapter());
      }
      return;
    }

    final current = (_currentControllerPage ?? _anchorPage.toDouble()).round();
    final newPage = current + delta;
    if (newPage >= 0 && newPage < widget.images.length) {
      _animateToControllerIndex(newPage);
    } else if (delta > 0) {
      context.read<ReaderBloc>().add(const LoadNextChapter());
    } else if (delta < 0) {
      context.read<ReaderBloc>().add(const LoadPreviousChapter());
    }
  }

  void _precacheAround(int fromPage) {
    final bloc = context.read<ReaderBloc>();
    final state = bloc.state;
    if (state.sourceId.isEmpty ||
        state.mangaId.isEmpty ||
        state.chapterId.isEmpty ||
        !GetIt.instance.isRegistered<ChapterCacheService>()) {
      return;
    }
    final capturedChapterId = state.chapterId;
    final shouldProbeStripSeam = !state.hasMangaLayoutOverride &&
        !state.isStripChapter &&
        fromPage < WebtoonStripDetector.maxSignaturePageIndex;
    final lookahead = _currentDualActive ? 4 : 2;
    for (int i = 1; i <= lookahead; i++) {
      final nextIdx = fromPage + i;
      if (nextIdx >= widget.images.length) continue;
      final image = widget.images[nextIdx];
      if (image.url.isEmpty) continue;
      final probeThisPage = shouldProbeStripSeam &&
          nextIdx < 3 &&
          !_probedSignaturePages.contains(nextIdx) &&
          image.scrambleType == ScrambleType.none;
      if (probeThisPage) {
        _probedSignaturePages.add(nextIdx);
      }
      unawaited(
        loadAndCacheImageBytes(
          image: image,
          sourceId: state.sourceId,
          mangaId: state.mangaId,
          chapterId: state.chapterId,
          imageIndex: nextIdx,
        ).then((bytes) async {
          if (!probeThisPage || bytes.isEmpty || !mounted) return;
          if (bloc.isClosed || bloc.state.chapterId != capturedChapterId) {
            return;
          }
          ui.Codec? codec;
          ui.Image? decoded;
          try {
            codec = await ui.instantiateImageCodec(bytes);
            final frame = await codec.getNextFrame();
            decoded = frame.image;
            final w = decoded.width.toDouble();
            final h = decoded.height.toDouble();
            final sig = await PageEdgeSignature.extractFromUiImage(decoded);
            if (!mounted ||
                bloc.isClosed ||
                bloc.state.chapterId != capturedChapterId) {
              return;
            }
            _reportedImageSizes[nextIdx] = Size(w, h);
            bloc.add(
              ReportPageImageSize(
                pageIndex: nextIdx,
                width: w,
                height: h,
                edgeSignature: sig,
              ),
            );
          } catch (_) {
            // Best-effort strip probe; ignore malformed bytes.
          } finally {
            decoded?.dispose();
            codec?.dispose();
          }
        }).catchError((Object e) {
          debugPrint('[HorizontalReader] Precache failed for index $nextIdx: $e');
        }),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return MultiBlocListener(
      listeners: [
        BlocListener<ReaderBloc, ReaderState>(
          listenWhen: (prev, curr) => prev.currentPage != curr.currentPage,
          listener: (context, state) {
            if (widget.images.isNotEmpty) {
              _anchorPage = state.currentPage.clamp(
                0,
                widget.images.length - 1,
              );
            }
          },
        ),
        BlocListener<ReaderBloc, ReaderState>(
          listenWhen: (prev, curr) =>
              curr.seekPage != null && curr.seekPage != prev.seekPage,
          listener: (context, state) {
            final target = state.seekPage;
            if (target == null) return;
            final bloc = context.read<ReaderBloc>();
            if (_hasClients && widget.images.isNotEmpty) {
              _jumpToMangaPage(target, animate: state.seekAnimate);
              if (state.translationEnabled) {
                _requestTranslationsAround(bloc, target);
              }
            } else if (widget.images.isNotEmpty) {
              _anchorPage = target.clamp(0, widget.images.length - 1);
            }
            bloc.add(const ClearSeek());
          },
        ),
        BlocListener<ReaderBloc, ReaderState>(
          listenWhen: (prev, curr) =>
              prev.translationEnabled != curr.translationEnabled &&
              curr.translationEnabled,
          listener: (context, state) {
            if (widget.images.isEmpty) return;
            final bloc = context.read<ReaderBloc>();
            _requestTranslationsAround(bloc, _anchorPage);
          },
        ),
      ],
      child: LayoutBuilder(
        builder: (context, constraints) {
          final viewport = constraints.biggest.isFinite &&
                  constraints.biggest.width > 0 &&
                  constraints.biggest.height > 0
              ? constraints.biggest
              : MediaQuery.sizeOf(context);
          _scheduleViewportReport(viewport);

          return BlocBuilder<ReaderBloc, ReaderState>(
            buildWhen: (prev, curr) =>
                prev.dualPageMode != curr.dualPageMode ||
                prev.dualPageCoverAlone != curr.dualPageCoverAlone ||
                prev.widePageIndices != curr.widePageIndices ||
                prev.isStripChapter != curr.isStripChapter ||
                prev.chapterBoundaries != curr.chapterBoundaries ||
                prev.showTapZones != curr.showTapZones ||
                prev.tapZonesInvert != curr.tapZonesInvert,
            builder: (context, layoutState) {
              _syncControllersForLayout(
                viewport: viewport,
                state: layoutState,
              );

              return GestureDetector(
                onTapUp: (details) =>
                    _onTap(details, context, viewport.width),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Positioned.fill(
                      child: _usingSpreadView
                          ? _buildSpreadPageView(spreads: _currentSpreads)
                          : _buildGesturePageView(),
                    ),
                    if (layoutState.showTapZones)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: ReaderTapZonesOverlay(
                            direction: widget.direction,
                            invert: layoutState.tapZonesInvert,
                          ),
                        ),
                      ),
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }

  Widget _buildSpreadPageView({required List<SpreadSlot> spreads}) {
    final isRtl = widget.direction == ReadingDirection.rtl;
    return PageView.builder(
      controller: _spreadPageController!,
      itemCount: spreads.length,
      reverse: isRtl,
      onPageChanged: _handleSpreadIndexChanged,
      physics: _isSpreadZoomed
          ? const NeverScrollableScrollPhysics()
          : const PageScrollPhysics(),
      itemBuilder: (context, spreadIdx) {
        final slot = spreads[spreadIdx];
        return BlocBuilder<ReaderBloc, ReaderState>(
          buildWhen: (prev, curr) =>
              prev.sourceId != curr.sourceId ||
              prev.mangaId != curr.mangaId ||
              prev.chapterId != curr.chapterId ||
              prev.cropBorders != curr.cropBorders ||
              prev.translationEnabled != curr.translationEnabled ||
              prev.pageTranslations[slot.leftPage] !=
                  curr.pageTranslations[slot.leftPage] ||
              (slot.rightPage != null &&
                  prev.pageTranslations[slot.rightPage!] !=
                      curr.pageTranslations[slot.rightPage!]),
          builder: (context, state) {
            final Widget slotBody = SpreadSlotContent(
              slot: slot,
              isRtl: isRtl,
              paneBuilder: (pageIndex, alignment, badgeOnLeft) => _buildPane(
                state: state,
                pageIndex: pageIndex,
                fit: BoxFit.contain,
                imageAlignment: alignment,
                disableGesture: true,
                badgeOnLeft: badgeOnLeft,
              ),
            );

            return SpreadZoomPage(
              resetToken: _zoomResetToken,
              onZoomChanged: (zoomed) {
                if (mounted && _isSpreadZoomed != zoomed) {
                  setState(() => _isSpreadZoomed = zoomed);
                }
              },
              child: slotBody,
            );
          },
        );
      },
    );
  }

  Widget _buildGesturePageView() {
    return ExtendedImageGesturePageView.builder(
      controller: _gesturePageController!,
      itemCount: widget.images.length,
      reverse: widget.direction == ReadingDirection.rtl,
      onPageChanged: _handleSinglePageChanged,
      physics: const BouncingScrollPhysics(),
      itemBuilder: (context, index) {
        return BlocBuilder<ReaderBloc, ReaderState>(
          buildWhen: (prev, curr) =>
              prev.scaleType != curr.scaleType ||
              prev.cropBorders != curr.cropBorders ||
              prev.sourceId != curr.sourceId ||
              prev.mangaId != curr.mangaId ||
              prev.chapterId != curr.chapterId ||
              prev.translationEnabled != curr.translationEnabled ||
              prev.pageTranslations[index] != curr.pageTranslations[index],
          builder: (context, state) {
            return _buildPane(
              state: state,
              pageIndex: index,
              fit: state.scaleBoxFit,
              imageAlignment: Alignment.center,
              disableGesture: false,
              badgeOnLeft: false,
            );
          },
        );
      },
    );
  }

  Widget _buildPane({
    required ReaderState state,
    required int pageIndex,
    required BoxFit fit,
    required Alignment imageAlignment,
    required bool disableGesture,
    required bool badgeOnLeft,
  }) {
    return ReaderPagePane(
      image: widget.images[pageIndex],
      pageIndex: pageIndex,
      state: state,
      fit: fit,
      imageAlignment: imageAlignment,
      disableGesture: disableGesture,
      badgeOnLeft: badgeOnLeft,
      resolvedCrop: _resolvedCrops[pageIndex] ?? NormalizedCropRect.full,
      onResolvedImageSize: (size) => _handleResolvedPageSize(pageIndex, size),
      onCropResolved: (crop) => _handleResolvedPageCrop(pageIndex, crop),
      onEdgeSignatureResolved: (sig) =>
          _handleResolvedEdgeSignature(pageIndex, sig),
    );
  }
}
