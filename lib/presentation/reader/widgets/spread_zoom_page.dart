import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_bloc.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_event.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_state.dart';
import 'package:comic_reader/presentation/reader/border_crop_detector.dart';
import 'package:comic_reader/presentation/reader/spread_layout_calculator.dart';
import 'package:comic_reader/presentation/reader/webtoon_strip_detector.dart';
import 'border_cropped_display.dart';
import 'manga_image.dart';
import 'reader_translation_overlay_painter.dart';
import 'translation_badge.dart';

/// Unified zoom/pan container for a horizontal reader [SpreadSlot] (single-page
/// slot, dual-page spread, or JMC/wu55 scrambled page).
///
/// Supports pinch-to-zoom (`1.0x .. 4.0x`) and double-tap smooth toggle between
/// `1.0x` and `2.5x` anchored around the tap focal point. Whenever the active
/// scale exceeds [zoomLockThreshold] (`1.02`), [onZoomChanged] is called with
/// `true` so the outer [PageView] locks scrolling and suppresses edge-tap page
/// turns while inspecting zoomed dialogue bubbles.
class SpreadZoomPage extends StatefulWidget {
  final Widget child;
  final ValueChanged<bool> onZoomChanged;

  /// Incremented when the reader turns pages or resets layout so any leftover
  /// zoom transform returns to `1.0x`.
  final int resetToken;

  static const double zoomLockThreshold = 1.02;
  static const double minScale = 1.0;
  static const double maxScale = 4.0;
  static const double doubleTapScale = 2.5;

  const SpreadZoomPage({
    super.key,
    required this.child,
    required this.onZoomChanged,
    this.resetToken = 0,
  });

  @override
  State<SpreadZoomPage> createState() => _SpreadZoomPageState();
}

class _SpreadZoomPageState extends State<SpreadZoomPage> {
  final TransformationController _controller = TransformationController();
  Offset _doubleTapLocalPosition = Offset.zero;
  bool _reportedZoomed = false;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onTransformChanged);
  }

  @override
  void didUpdateWidget(covariant SpreadZoomPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.resetToken != widget.resetToken &&
        !_controller.value.isIdentity()) {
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
    final zoomed =
        _controller.value.getMaxScaleOnAxis() > SpreadZoomPage.zoomLockThreshold;
    if (zoomed != _reportedZoomed) {
      _reportedZoomed = zoomed;
      widget.onZoomChanged(zoomed);
    }
  }

  void _handleDoubleTap() {
    final currentScale = _controller.value.getMaxScaleOnAxis();
    if (currentScale > SpreadZoomPage.zoomLockThreshold) {
      _controller.value = Matrix4.identity();
      return;
    }

    const targetScale = SpreadZoomPage.doubleTapScale;
    final box = context.findRenderObject() as RenderBox?;
    final size = box?.size ?? Size.zero;
    final focal = _doubleTapLocalPosition;

    var dx = focal.dx * (1 - targetScale);
    var dy = focal.dy * (1 - targetScale);
    if (size.width > 0 && size.height > 0) {
      final minDx = size.width * (1 - targetScale);
      final minDy = size.height * (1 - targetScale);
      dx = dx.clamp(minDx, 0.0);
      dy = dy.clamp(minDy, 0.0);
    }

    _controller.value = Matrix4.identity()
      ..translateByDouble(dx, dy, 0.0, 1.0)
      ..scaleByDouble(targetScale, targetScale, 1.0, 1.0);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onDoubleTapDown: (details) =>
          _doubleTapLocalPosition = details.localPosition,
      onDoubleTap: _handleDoubleTap,
      child: InteractiveViewer(
        transformationController: _controller,
        minScale: SpreadZoomPage.minScale,
        maxScale: SpreadZoomPage.maxScale,
        panEnabled: true,
        scaleEnabled: true,
        child: SizedBox.expand(child: widget.child),
      ),
    );
  }
}

/// Renders a single manga page inside either a full-viewport slot or one half
/// of a dual-page spread, keeping [ReaderTranslationOverlayPainter] aligned to
/// the exact [MangaImage] destination/crop geometry (including flush-gutter
/// `Alignment.centerRight` / `Alignment.centerLeft` half-panes).
class ReaderPagePane extends StatelessWidget {
  final ChapterImage image;
  final int pageIndex;
  final ReaderState state;
  final BoxFit fit;
  final Alignment imageAlignment;
  final bool disableGesture;
  final bool badgeOnLeft;
  final NormalizedCropRect resolvedCrop;
  final ValueChanged<Size> onResolvedImageSize;
  final ValueChanged<NormalizedCropRect> onCropResolved;
  final ValueChanged<PageEdgeSignature>? onEdgeSignatureResolved;

  const ReaderPagePane({
    super.key,
    required this.image,
    required this.pageIndex,
    required this.state,
    required this.fit,
    required this.imageAlignment,
    required this.disableGesture,
    required this.badgeOnLeft,
    required this.resolvedCrop,
    required this.onResolvedImageSize,
    required this.onCropResolved,
    this.onEdgeSignatureResolved,
  });

  void _showTranslationError(BuildContext context, String? errorMessage) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(errorMessage ?? '翻译失败'),
        action: SnackBarAction(
          label: '重试',
          onPressed: () => context.read<ReaderBloc>().add(
                TranslatePageRetried(pageIndex: pageIndex),
              ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cropAxes =
        state.cropBorders ? BorderCropAxes.allFour : BorderCropAxes.none;
    final imageWidget = MangaImage(
      key: ValueKey<int>(pageIndex),
      image: image,
      fit: fit,
      disableGesture: disableGesture,
      jmcAlignment: Alignment.center,
      imageAlignment: imageAlignment,
      borderCropAxes: cropAxes,
      sourceId: state.sourceId,
      mangaId: state.mangaId,
      chapterId: state.chapterId,
      imageIndex: pageIndex,
      onResolvedImageSize: onResolvedImageSize,
      onCropResolved: onCropResolved,
      onEdgeSignatureResolved: onEdgeSignatureResolved,
    );

    final info = state.pageTranslations[pageIndex] ?? PageTranslationInfo.idle;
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
        final paneSize = constraints.biggest;
        final canLayoutOverlay = hasReadyOverlay &&
            paneSize.isFinite &&
            paneSize.width > 0 &&
            paneSize.height > 0;

        CroppedLayoutGeometry? overlayGeometry;
        if (canLayoutOverlay) {
          overlayGeometry = computeCroppedLayout(
            originalSize: info.imageSize!,
            viewportSize: paneSize,
            cropRect: resolvedCrop,
            axes: cropAxes,
            fit: fit,
            alignment: imageAlignment,
          );
        }

        return Stack(
          fit: StackFit.expand,
          children: [
            imageWidget,
            if (overlayGeometry != null && !overlayGeometry.isCropped)
              Positioned.fromRect(
                rect: overlayGeometry.destRect,
                child: IgnorePointer(
                  child: CustomPaint(
                    painter: ReaderTranslationOverlayPainter(
                      imageSize: info.imageSize!,
                      regions: info.translation!.regions,
                    ),
                  ),
                ),
              )
            else if (overlayGeometry != null && overlayGeometry.isCropped)
              Positioned.fromRect(
                rect: overlayGeometry.clipRect,
                child: IgnorePointer(
                  child: ClipRect(
                    key: ValueKey<String>(
                      'translation_overlay_clip_$pageIndex',
                    ),
                    child: Stack(
                      clipBehavior: Clip.hardEdge,
                      children: [
                        Positioned(
                          left: overlayGeometry.childRect.left -
                              overlayGeometry.clipRect.left,
                          top: overlayGeometry.childRect.top -
                              overlayGeometry.clipRect.top,
                          width: overlayGeometry.childRect.width,
                          height: overlayGeometry.childRect.height,
                          child: CustomPaint(
                            painter: ReaderTranslationOverlayPainter(
                              imageSize: info.imageSize!,
                              regions: info.translation!.regions,
                            ),
                          ),
                        ),
                      ],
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
              Positioned(
                top: 12,
                left: badgeOnLeft ? 12 : null,
                right: badgeOnLeft ? null : 12,
                child: const SafeArea(child: TranslationBadge.loading()),
              ),
            if (showError)
              Positioned(
                top: 12,
                left: badgeOnLeft ? 12 : null,
                right: badgeOnLeft ? null : 12,
                child: SafeArea(
                  child: TranslationBadge.error(
                    onTap: () =>
                        _showTranslationError(context, info.errorMessage),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// Builds either a centered single-page slot or a 0px-gutter dual-page [Row]
/// with visual left/right ordering determined by [isRtl] and inner edges
/// anchored flush to the center gutter (`Alignment.centerRight` on left pane,
/// `Alignment.centerLeft` on right pane).
class SpreadSlotContent extends StatelessWidget {
  final SpreadSlot slot;
  final bool isRtl;
  final Widget Function(int pageIndex, Alignment alignment, bool badgeOnLeft)
      paneBuilder;

  const SpreadSlotContent({
    super.key,
    required this.slot,
    required this.isRtl,
    required this.paneBuilder,
  });

  @override
  Widget build(BuildContext context) {
    if (!slot.isSpread) {
      return paneBuilder(slot.leftPage, Alignment.center, false);
    }
    final ordered = SpreadLayoutCalculator.orderedPages(slot, isRtl: isRtl);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          key: ValueKey<String>('spread_left_${ordered[0]}'),
          child: paneBuilder(ordered[0], Alignment.centerRight, true),
        ),
        Expanded(
          key: ValueKey<String>('spread_right_${ordered[1]}'),
          child: paneBuilder(ordered[1], Alignment.centerLeft, false),
        ),
      ],
    );
  }
}

/// Semi-transparent overlay illustrating the tap navigation zones.
class ReaderTapZonesOverlay extends StatelessWidget {
  final ReadingDirection direction;
  final bool invert;

  const ReaderTapZonesOverlay({
    super.key,
    required this.direction,
    required this.invert,
  });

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
