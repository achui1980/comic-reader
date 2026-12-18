import 'dart:async' show unawaited;
import 'dart:typed_data' show Uint8List;

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:extended_image/extended_image.dart';
import 'package:get_it/get_it.dart';
import 'package:comic_reader/data/local/chapter_cache_service.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_bloc.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_event.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_state.dart';
import 'manga_image.dart';
import 'manga_image_loader.dart';
import 'reader_translation_overlay_painter.dart';
import 'translation_badge.dart';

/// Horizontal page-turn manga reader.
/// Tap left/right thirds to navigate pages, tap center to toggle controls.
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
  /// Whether this chapter uses custom-painted scrambled images (JMC / wu55),
  /// which use [PageView] + [InteractiveViewer] instead of [ExtendedImageGesturePageView].
  late bool _isJmcContent;
  PageController? _simplePageController;
  ExtendedPageController? _gesturePageController;

  /// True when the active JMC page's [InteractiveViewer] scale is `> 1.02`,
  /// locking the outer [PageView] with [NeverScrollableScrollPhysics].
  bool _isJmcZoomed = false;

  /// Incremented on page switches/seeks to reset JMC page zoom transforms.
  int _zoomResetToken = 0;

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
    final safeInitial = widget.images.isEmpty
        ? 0
        : widget.initialPage.clamp(0, widget.images.length - 1);
    _initControllers(
      isJmc: _hasCustomPaintedScramble(widget.images),
      initialPage: safeInitial,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.images.isEmpty) return;
      final initial = widget.initialPage.clamp(0, widget.images.length - 1);
      _precacheAdjacent(initial);
      final bloc = context.read<ReaderBloc>();
      if (bloc.state.translationEnabled) {
        _requestTranslationForPageAndNext(bloc, initial);
      }
    });
  }

  void _initControllers({required bool isJmc, required int initialPage}) {
    _isJmcContent = isJmc;
    if (_isJmcContent) {
      _simplePageController = PageController(initialPage: initialPage);
      _gesturePageController = null;
    } else {
      _simplePageController = null;
      _gesturePageController = ExtendedPageController(initialPage: initialPage);
    }
  }

  @override
  void didUpdateWidget(covariant HorizontalReader oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextIsJmc = _hasCustomPaintedScramble(widget.images);
    if (nextIsJmc != _isJmcContent) {
      final safePage = widget.images.isEmpty
          ? 0
          : widget.initialPage.clamp(0, widget.images.length - 1);
      _simplePageController?.dispose();
      _gesturePageController?.dispose();
      _isJmcZoomed = false;
      _initControllers(isJmc: nextIsJmc, initialPage: safePage);
    }
  }

  @override
  void dispose() {
    _simplePageController?.dispose();
    _gesturePageController?.dispose();
    super.dispose();
  }

  double? get _currentPage => _isJmcContent
      ? _simplePageController?.page
      : _gesturePageController?.page;

  bool get _hasClients => _isJmcContent
      ? (_simplePageController?.hasClients ?? false)
      : (_gesturePageController?.hasClients ?? false);

  void _jumpToPage(int page) {
    if (widget.images.isEmpty) return;
    final clamped = page.clamp(0, widget.images.length - 1);
    if (_isJmcZoomed) {
      setState(() {
        _isJmcZoomed = false;
        _zoomResetToken++;
      });
    } else {
      _zoomResetToken++;
    }
    if (_isJmcContent) {
      _simplePageController?.jumpToPage(clamped);
    } else {
      _gesturePageController?.jumpToPage(clamped);
    }
  }

  void _animateToPage(int page) {
    if (_isJmcContent) {
      _simplePageController?.animateToPage(
        page,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeInOut,
      );
    } else {
      _gesturePageController?.animateToPage(
        page,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeInOut,
      );
    }
  }

  void _requestTranslationForPageAndNext(ReaderBloc bloc, int page) {
    if (widget.images.isEmpty) return;
    final clamped = page.clamp(0, widget.images.length - 1);
    bloc.add(TranslatePageRequested(pageIndex: clamped));
    if (clamped + 1 < widget.images.length) {
      bloc.add(TranslatePageRequested(pageIndex: clamped + 1));
    }
  }

  void _handlePageChanged(int page) {
    final bloc = context.read<ReaderBloc>();
    if (_isJmcZoomed) {
      setState(() {
        _isJmcZoomed = false;
        _zoomResetToken++;
      });
    }
    bloc.add(PageChanged(page));
    _precacheAdjacent(page);
    if (bloc.state.translationEnabled) {
      _requestTranslationForPageAndNext(bloc, page);
    }
  }

  void _showTranslationError(
    BuildContext itemContext,
    int pageIndex,
    String? errorMessage,
  ) {
    ScaffoldMessenger.of(itemContext).showSnackBar(
      SnackBar(
        content: Text(errorMessage ?? '翻译失败'),
        action: SnackBarAction(
          label: '重试',
          onPressed: () => itemContext.read<ReaderBloc>().add(
            TranslatePageRetried(pageIndex: pageIndex),
          ),
        ),
      ),
    );
  }

  void _onTap(TapUpDetails details, BuildContext context) {
    final screenWidth = MediaQuery.of(context).size.width;
    final x = details.globalPosition.dx;
    final third = screenWidth / 3;
    final invert = context.read<ReaderBloc>().state.tapZonesInvert;

    if (x >= third && x <= third * 2) {
      // Center: toggle controls
      context.read<ReaderBloc>().add(const ToggleControls());
      return;
    }

    // While a JMC page is zoomed in, ignore edge tap page-turns so panning/tapping
    // details does not accidentally flip pages.
    if (_isJmcZoomed) return;

    if (x < third) {
      var delta = widget.direction == ReadingDirection.ltr ? -1 : 1;
      if (invert) delta = -delta;
      _navigatePage(delta);
    } else if (x > third * 2) {
      var delta = widget.direction == ReadingDirection.ltr ? 1 : -1;
      if (invert) delta = -delta;
      _navigatePage(delta);
    }
  }

  void _navigatePage(int delta) {
    final current = (_currentPage ?? widget.initialPage.toDouble()).round();
    final newPage = current + delta;
    if (newPage >= 0 && newPage < widget.images.length) {
      _animateToPage(newPage);
    } else if (delta > 0) {
      context.read<ReaderBloc>().add(const LoadNextChapter());
    } else if (delta < 0) {
      context.read<ReaderBloc>().add(const LoadPreviousChapter());
    }
  }

  /// Precache the next 2 images for smoother page turns.
  void _precacheAdjacent(int currentPage) {
    final bloc = context.read<ReaderBloc>();
    final state = bloc.state;
    if (state.sourceId.isEmpty ||
        state.mangaId.isEmpty ||
        state.chapterId.isEmpty ||
        !GetIt.instance.isRegistered<ChapterCacheService>()) {
      return;
    }
    for (int i = 1; i <= 2; i++) {
      final nextIdx = currentPage + i;
      if (nextIdx >= widget.images.length) continue;
      final image = widget.images[nextIdx];
      if (image.url.isEmpty) continue;
      unawaited(
        loadAndCacheImageBytes(
          image: image,
          sourceId: state.sourceId,
          mangaId: state.mangaId,
          chapterId: state.chapterId,
          imageIndex: nextIdx,
        ).catchError((Object e) {
          debugPrint('[HorizontalReader] Precache failed for index $nextIdx: $e');
          return Uint8List(0);
        }),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return MultiBlocListener(
      listeners: [
        BlocListener<ReaderBloc, ReaderState>(
          listenWhen: (prev, curr) =>
              curr.seekPage != null && curr.seekPage != prev.seekPage,
          listener: (context, state) {
            final target = state.seekPage;
            if (target == null) return;
            final bloc = context.read<ReaderBloc>();
            if (_hasClients && widget.images.isNotEmpty) {
              _jumpToPage(target);
              if (state.translationEnabled) {
                _requestTranslationForPageAndNext(bloc, target);
              }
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
            _requestTranslationForPageAndNext(bloc, state.currentPage);
          },
        ),
      ],
      child: GestureDetector(
        onTapUp: (details) => _onTap(details, context),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(
              child: _isJmcContent
                  ? _buildSimplePageView()
                  : _buildGesturePageView(),
            ),
            BlocBuilder<ReaderBloc, ReaderState>(
              buildWhen: (prev, curr) =>
                  prev.showTapZones != curr.showTapZones ||
                  prev.tapZonesInvert != curr.tapZonesInvert,
              builder: (context, state) {
                if (!state.showTapZones) return const SizedBox.shrink();
                return Positioned.fill(
                  child: IgnorePointer(
                    child: _TapZonesOverlay(
                      direction: widget.direction,
                      invert: state.tapZonesInvert,
                    ),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  /// PageView for JMC / wu55 custom-painted images, wrapping each page in an
  /// [InteractiveViewer] that disables outer page scrolling while zoomed (`> 1.02`).
  Widget _buildSimplePageView() {
    return PageView.builder(
      controller: _simplePageController!,
      itemCount: widget.images.length,
      reverse: widget.direction == ReadingDirection.rtl,
      onPageChanged: _handlePageChanged,
      physics: _isJmcZoomed
          ? const NeverScrollableScrollPhysics()
          : const PageScrollPhysics(),
      itemBuilder: (context, index) {
        return BlocBuilder<ReaderBloc, ReaderState>(
          buildWhen: (prev, curr) =>
              prev.sourceId != curr.sourceId ||
              prev.mangaId != curr.mangaId ||
              prev.chapterId != curr.chapterId ||
              prev.translationEnabled != curr.translationEnabled ||
              prev.pageTranslations[index] != curr.pageTranslations[index],
          builder: (context, state) {
            final pageContent = _buildPageStack(
              context: context,
              state: state,
              index: index,
              fit: BoxFit.contain,
              imageWidget: MangaImage(
                image: widget.images[index],
                fit: BoxFit.contain,
                disableGesture: true,
                jmcAlignment: Alignment.center,
                sourceId: state.sourceId,
                mangaId: state.mangaId,
                chapterId: state.chapterId,
                imageIndex: index,
              ),
            );
            return _ZoomableJmcPage(
              resetToken: _zoomResetToken,
              onZoomChanged: (zoomed) {
                if (mounted && _isJmcZoomed != zoomed) {
                  setState(() {
                    _isJmcZoomed = zoomed;
                  });
                }
              },
              child: pageContent,
            );
          },
        );
      },
    );
  }

  /// Gesture-enabled PageView for normal images (supports pinch-to-zoom
  /// with proper page-swipe coordination).
  Widget _buildGesturePageView() {
    return ExtendedImageGesturePageView.builder(
      controller: _gesturePageController!,
      itemCount: widget.images.length,
      reverse: widget.direction == ReadingDirection.rtl,
      onPageChanged: _handlePageChanged,
      physics: const BouncingScrollPhysics(),
      itemBuilder: (context, index) {
        return BlocBuilder<ReaderBloc, ReaderState>(
          buildWhen: (prev, curr) =>
              prev.scaleType != curr.scaleType ||
              prev.sourceId != curr.sourceId ||
              prev.mangaId != curr.mangaId ||
              prev.chapterId != curr.chapterId ||
              prev.translationEnabled != curr.translationEnabled ||
              prev.pageTranslations[index] != curr.pageTranslations[index],
          builder: (context, state) {
            final fit = state.scaleBoxFit;
            return _buildPageStack(
              context: context,
              state: state,
              index: index,
              fit: fit,
              imageWidget: MangaImage(
                image: widget.images[index],
                fit: fit,
                sourceId: state.sourceId,
                mangaId: state.mangaId,
                chapterId: state.chapterId,
                imageIndex: index,
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildPageStack({
    required BuildContext context,
    required ReaderState state,
    required int index,
    required BoxFit fit,
    required Widget imageWidget,
  }) {
    final info = state.pageTranslations[index] ?? PageTranslationInfo.idle;
    final showTranslation = state.translationEnabled;
    final hasReadyOverlay = showTranslation &&
        info.status == PageTranslationStatus.done &&
        info.translation != null &&
        info.imageSize != null &&
        info.imageSize!.width > 0 &&
        info.imageSize!.height > 0;
    final showLoading =
        showTranslation && info.status == PageTranslationStatus.loading;
    final showError =
        showTranslation && info.status == PageTranslationStatus.error;

    if (!hasReadyOverlay && !showLoading && !showError) {
      return SizedBox.expand(child: imageWidget);
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final viewportSize = constraints.biggest;
        Rect? overlayRect;
        if (hasReadyOverlay &&
            viewportSize.isFinite &&
            viewportSize.width > 0 &&
            viewportSize.height > 0) {
          final fitted = applyBoxFit(fit, info.imageSize!, viewportSize);
          overlayRect = Alignment.center.inscribe(
            fitted.destination,
            Offset.zero & viewportSize,
          );
        }

        return Stack(
          fit: StackFit.expand,
          children: [
            imageWidget,
            if (overlayRect != null)
              Positioned.fromRect(
                rect: overlayRect,
                child: IgnorePointer(
                  child: CustomPaint(
                    painter: ReaderTranslationOverlayPainter(
                      imageSize: info.imageSize!,
                      regions: info.translation!.regions,
                    ),
                  ),
                ),
              )
            else if (hasReadyOverlay)
              Positioned.fill(
                child: IgnorePointer(
                  child: CustomPaint(
                    painter: ReaderTranslationOverlayPainter(
                      imageSize: info.imageSize!,
                      regions: info.translation!.regions,
                    ),
                  ),
                ),
              ),
            if (showLoading)
              const Positioned(
                top: 12,
                right: 12,
                child: SafeArea(child: TranslationBadge.loading()),
              ),
            if (showError)
              Positioned(
                top: 12,
                right: 12,
                child: SafeArea(
                  child: TranslationBadge.error(
                    onTap: () => _showTranslationError(
                      context,
                      index,
                      info.errorMessage,
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// InteractiveViewer wrapper for horizontal JMC / wu55 pages supporting
/// pinch-to-zoom (`1.0..4.0`) and double-tap zoom/reset.
class _ZoomableJmcPage extends StatefulWidget {
  final Widget child;
  final int resetToken;
  final ValueChanged<bool> onZoomChanged;

  const _ZoomableJmcPage({
    required this.child,
    required this.resetToken,
    required this.onZoomChanged,
  });

  @override
  State<_ZoomableJmcPage> createState() => _ZoomableJmcPageState();
}

class _ZoomableJmcPageState extends State<_ZoomableJmcPage> {
  static const double _zoomThreshold = 1.02;
  static const double _doubleTapScale = 2.5;

  late final TransformationController _controller;
  bool _isZoomed = false;
  Offset _doubleTapPosition = Offset.zero;

  @override
  void initState() {
    super.initState();
    _controller = TransformationController();
    _controller.addListener(_onTransformChanged);
  }

  @override
  void didUpdateWidget(covariant _ZoomableJmcPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.resetToken != widget.resetToken && _isZoomed) {
      _controller.value = Matrix4.identity();
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_onTransformChanged);
    _controller.dispose();
    super.dispose();
  }

  void _onTransformChanged() {
    final scale = _controller.value.getMaxScaleOnAxis();
    final zoomed = scale > _zoomThreshold;
    if (zoomed != _isZoomed) {
      setState(() {
        _isZoomed = zoomed;
      });
      widget.onZoomChanged(zoomed);
    }
  }

  void _handleDoubleTap() {
    if (_controller.value.getMaxScaleOnAxis() > _zoomThreshold) {
      _controller.value = Matrix4.identity();
      return;
    }
    final pos = _doubleTapPosition;
    final tx = -pos.dx * (_doubleTapScale - 1.0);
    final ty = -pos.dy * (_doubleTapScale - 1.0);
    final matrix = Matrix4.identity()
      ..setEntry(0, 0, _doubleTapScale)
      ..setEntry(1, 1, _doubleTapScale)
      ..setEntry(0, 3, tx)
      ..setEntry(1, 3, ty);
    _controller.value = matrix;
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onDoubleTapDown: (details) {
        _doubleTapPosition = details.localPosition;
      },
      onDoubleTap: _handleDoubleTap,
      child: InteractiveViewer(
        transformationController: _controller,
        minScale: 1.0,
        maxScale: 4.0,
        panEnabled: _isZoomed,
        scaleEnabled: true,
        child: widget.child,
      ),
    );
  }
}

/// Semi-transparent overlay illustrating the tap navigation zones.
/// Left third = previous, center = menu, right third = next (RTL/invert aware).
class _TapZonesOverlay extends StatelessWidget {
  final ReadingDirection direction;
  final bool invert;

  const _TapZonesOverlay({required this.direction, required this.invert});

  @override
  Widget build(BuildContext context) {
    var leftIsPrevious = direction == ReadingDirection.ltr;
    if (invert) leftIsPrevious = !leftIsPrevious;
    final leftLabel = leftIsPrevious ? '上一页' : '下一页';
    final rightLabel = leftIsPrevious ? '下一页' : '上一页';

    Widget zone(String label, Color color) => Expanded(
          child: Container(
            color: color,
            alignment: Alignment.center,
            child: Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        );

    return Row(
      children: [
        zone(leftLabel, Colors.black.withValues(alpha: 0.35)),
        zone('菜单', Colors.black.withValues(alpha: 0.15)),
        zone(rightLabel, Colors.black.withValues(alpha: 0.35)),
      ],
    );
  }
}
