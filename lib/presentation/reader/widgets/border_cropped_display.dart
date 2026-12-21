import 'package:equatable/equatable.dart';
import 'package:flutter/widgets.dart';

import '../border_crop_detector.dart';

/// Pure geometric layout result computed by [computeCroppedLayout].
///
/// Shared between [BorderCroppedDisplay] and reader overlays (such as speech
/// bubble translation layers) so both map the original image coordinate space
/// onto the exact same destination rectangle.
class CroppedLayoutGeometry extends Equatable {
  const CroppedLayoutGeometry({
    required this.isCropped,
    required this.layoutSize,
    required this.destRect,
    required this.clipRect,
    required this.childRect,
  });

  /// Whether a non-identity border crop is active.
  final bool isCropped;

  /// Size occupied by [BorderCroppedDisplay] itself inside its parent.
  final Size layoutSize;

  /// Target rectangle where the cropped content sub-region lands.
  final Rect destRect;

  /// Clip rectangle in [layoutSize] coordinates hiding the cropped margins.
  final Rect clipRect;

  /// Placement and size of the full, uncropped [originalSize] child so that its
  /// `[left..right, top..bottom]` sub-rect aligns pixel-for-pixel with [destRect].
  final Rect childRect;

  @override
  List<Object?> get props => [
    isCropped,
    layoutSize,
    destRect,
    clipRect,
    childRect,
  ];
}

/// Computes how a full image of [originalSize] should be sized, shifted, and
/// clipped inside [viewportSize] so that the post-crop sub-region defined by
/// `cropRect.applyAxes(axes)` fills the [fit] + [alignment] destination box.
///
/// When `viewportSize.height` is infinite (vertical webtoon scroll mode), width
/// is scaled by `1 / widthFactor` and height scales by the exact same factor to
/// preserve the original aspect ratio without stretching.
CroppedLayoutGeometry computeCroppedLayout({
  required Size? originalSize,
  required Size viewportSize,
  required NormalizedCropRect cropRect,
  required BorderCropAxes axes,
  BoxFit fit = BoxFit.contain,
  Alignment alignment = Alignment.center,
}) {
  final effectiveCrop = cropRect.applyAxes(axes);
  final wFactor = effectiveCrop.widthFactor;
  final hFactor = effectiveCrop.heightFactor;
  final hasValidOrig =
      originalSize != null &&
      originalSize.width > 0 &&
      originalSize.height > 0;
  final isBoundedHeight = viewportSize.height.isFinite;

  if (effectiveCrop.isIdentity ||
      wFactor <= 0.0 ||
      hFactor <= 0.0 ||
      !hasValidOrig) {
    if (isBoundedHeight) {
      if (hasValidOrig) {
        final fitted = applyBoxFit(fit, originalSize, viewportSize);
        final rect = alignment.inscribe(
          fitted.destination,
          Offset.zero & viewportSize,
        );
        final clipped = rect.intersect(Offset.zero & viewportSize);
        return CroppedLayoutGeometry(
          isCropped: false,
          layoutSize: viewportSize,
          destRect: rect,
          clipRect: clipped,
          childRect: rect,
        );
      }
      final full = Offset.zero & viewportSize;
      return CroppedLayoutGeometry(
        isCropped: false,
        layoutSize: viewportSize,
        destRect: full,
        clipRect: full,
        childRect: full,
      );
    }

    final vw = viewportSize.width;
    final vh = hasValidOrig
        ? vw * (originalSize.height / originalSize.width)
        : 0.0;
    final lSize = Size(vw, vh);
    final rect = Offset.zero & lSize;
    return CroppedLayoutGeometry(
      isCropped: false,
      layoutSize: lSize,
      destRect: rect,
      clipRect: rect,
      childRect: rect,
    );
  }

  if (!isBoundedHeight) {
    final vw = viewportSize.width;
    final fullChildW = vw / wFactor;
    final fullChildH = fullChildW * (originalSize.height / originalSize.width);
    final visibleH = fullChildH * hFactor;
    final lSize = Size(vw, visibleH);
    final destRect = Offset.zero & lSize;
    final childLeft = -effectiveCrop.left * fullChildW;
    final childTop = -effectiveCrop.top * fullChildH;

    return CroppedLayoutGeometry(
      isCropped: true,
      layoutSize: lSize,
      destRect: destRect,
      clipRect: destRect,
      childRect: Rect.fromLTWH(childLeft, childTop, fullChildW, fullChildH),
    );
  }

  final croppedSourceSize = Size(
    originalSize.width * wFactor,
    originalSize.height * hFactor,
  );
  final fitted = applyBoxFit(fit, croppedSourceSize, viewportSize);
  final destRect = alignment.inscribe(
    fitted.destination,
    Offset.zero & viewportSize,
  );
  final viewportRect = Offset.zero & viewportSize;
  final rawClip = destRect.intersect(viewportRect);
  final clipRect = rawClip.width <= 0 || rawClip.height <= 0
      ? Rect.zero
      : rawClip;

  final fullW = destRect.width / wFactor;
  final fullH = destRect.height / hFactor;
  final fullLeft = destRect.left - effectiveCrop.left * fullW;
  final fullTop = destRect.top - effectiveCrop.top * fullH;

  return CroppedLayoutGeometry(
    isCropped: true,
    layoutSize: viewportSize,
    destRect: destRect,
    clipRect: clipRect,
    childRect: Rect.fromLTWH(fullLeft, fullTop, fullW, fullH),
  );
}

/// Zero-re-encode viewport crop wrapper.
///
/// Short-circuits directly to [child] when `cropRect.applyAxes(axes)` is
/// identity or [originalSize] is not yet resolved, incurring zero extra render
/// object overhead when border cropping is off or unnecessary.
class BorderCroppedDisplay extends StatelessWidget {
  const BorderCroppedDisplay({
    super.key,
    required this.child,
    required this.originalSize,
    this.cropRect = NormalizedCropRect.full,
    this.axes = BorderCropAxes.none,
    this.fit = BoxFit.contain,
    this.alignment = Alignment.center,
  });

  final Widget child;
  final Size? originalSize;
  final NormalizedCropRect cropRect;
  final BorderCropAxes axes;
  final BoxFit fit;
  final Alignment alignment;

  @override
  Widget build(BuildContext context) {
    final effectiveCrop = cropRect.applyAxes(axes);
    final orig = originalSize;
    if (effectiveCrop.isIdentity ||
        orig == null ||
        orig.width <= 0 ||
        orig.height <= 0) {
      return child;
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final vw = constraints.maxWidth;
        final vh = constraints.maxHeight;
        if (!vw.isFinite || vw <= 0 || (vh.isFinite && vh <= 0)) {
          return child;
        }

        final geometry = computeCroppedLayout(
          originalSize: orig,
          viewportSize: Size(vw, vh),
          cropRect: cropRect,
          axes: axes,
          fit: fit,
          alignment: alignment,
        );
        if (!geometry.isCropped) {
          return child;
        }

        return ClipRect(
          clipper: _FixedRectClipper(geometry.clipRect),
          child: CustomSingleChildLayout(
            delegate: _CroppedChildLayoutDelegate(geometry),
            child: child,
          ),
        );
      },
    );
  }
}

class _CroppedChildLayoutDelegate extends SingleChildLayoutDelegate {
  const _CroppedChildLayoutDelegate(this.geometry);

  final CroppedLayoutGeometry geometry;

  @override
  Size getSize(BoxConstraints constraints) =>
      constraints.constrain(geometry.layoutSize);

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.tight(geometry.childRect.size);

  @override
  Offset getPositionForChild(Size size, Size childSize) =>
      geometry.childRect.topLeft;

  @override
  bool shouldRelayout(_CroppedChildLayoutDelegate oldDelegate) =>
      oldDelegate.geometry != geometry;
}

class _FixedRectClipper extends CustomClipper<Rect> {
  const _FixedRectClipper(this.rect);

  final Rect rect;

  @override
  Rect getClip(Size size) => rect;

  @override
  bool shouldReclip(_FixedRectClipper oldClipper) => oldClipper.rect != rect;
}
