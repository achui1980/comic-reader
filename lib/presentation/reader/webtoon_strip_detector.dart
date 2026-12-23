import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart' show Canvas, FilterQuality, Paint, Rect;
import 'package:flutter/widgets.dart' show Size;

import 'spread_layout_calculator.dart';

/// 单张漫画页顶边与底边的 64 点水平 RGB 采样签名（每行 `sampleWidth * 3 = 192` 字节）。
class PageEdgeSignature {
  static const int sampleWidth = 64;

  final Uint8List topRowRgb;
  final Uint8List bottomRowRgb;

  const PageEdgeSignature({
    required this.topRowRgb,
    required this.bottomRowRgb,
  });

  bool get isValid =>
      topRowRgb.length >= sampleWidth * 3 &&
      bottomRowRgb.length >= sampleWidth * 3;

  /// 从已解码的 [ui.Image] 顶边与底边提取 `64×2`（仅 512B RGBA）RGB 签名。
  ///
  /// 若 `segments > 1`（JMC 条带倒序混淆原图），顶底物理行与视觉行不一致，返回 `null`。
  static Future<PageEdgeSignature?> extractFromUiImage(
    ui.Image image, {
    int segments = 0,
  }) async {
    if (segments > 1) return null;
    final w = image.width;
    final h = image.height;
    if (w < 32 || h < 16) return null;

    final bandH = math.max(1.0, math.min(6.0, h * 0.008));
    ui.Image? tiny;
    try {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      final paint = Paint()..filterQuality = FilterQuality.low;

      // 第 0 行：顶边条带；第 1 行：底边条带
      canvas.drawImageRect(
        image,
        Rect.fromLTWH(0, 0, w.toDouble(), bandH),
        Rect.fromLTWH(0, 0, sampleWidth.toDouble(), 1),
        paint,
      );
      canvas.drawImageRect(
        image,
        Rect.fromLTWH(0, h - bandH, w.toDouble(), bandH),
        Rect.fromLTWH(0, 1, sampleWidth.toDouble(), 1),
        paint,
      );

      final picture = recorder.endRecording();
      try {
        tiny = await picture.toImage(sampleWidth, 2);
      } finally {
        picture.dispose();
      }

      final byteData =
          await tiny.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (byteData == null || byteData.lengthInBytes < sampleWidth * 2 * 4) {
        return null;
      }
      final rgba = byteData.buffer.asUint8List(
        byteData.offsetInBytes,
        sampleWidth * 2 * 4,
      );

      final topRgb = Uint8List(sampleWidth * 3);
      final bottomRgb = Uint8List(sampleWidth * 3);
      for (var x = 0; x < sampleWidth; x++) {
        final topSrc = x * 4;
        final dst = x * 3;
        topRgb[dst] = rgba[topSrc];
        topRgb[dst + 1] = rgba[topSrc + 1];
        topRgb[dst + 2] = rgba[topSrc + 2];

        final bottomSrc = (sampleWidth + x) * 4;
        bottomRgb[dst] = rgba[bottomSrc];
        bottomRgb[dst + 1] = rgba[bottomSrc + 1];
        bottomRgb[dst + 2] = rgba[bottomSrc + 2];
      }
      return PageEdgeSignature(topRowRgb: topRgb, bottomRowRgb: bottomRgb);
    } catch (_) {
      return null;
    } finally {
      tiny?.dispose();
    }
  }
}

/// 识别当前章节是否为「上下拼接阅读的竖长条漫（含被服务器按固定高度横切的切片）」。
///
/// 满足以下任一信号即判定为条漫：
/// 1. **超长条比例**：已测量页 `>= 2` 且至少半数页 `height / width >= 1.85`；
/// 2. **等宽不等高切块**：排除宽幅跨页（`width / height > 1.15`）后，已测量页 `>= 3`
///    且 `max(height/width) - min(height/width) >= 0.25`；
/// 3. **上下切口像素连续性**：相邻页 `(i, i+1)` 在内部核心水平区间（跳过左右 12.5%
///    扫描黑边/白边区）顶底边缘均非纯色留白（亮度标准差 `>= 10.0` 且中间调占比 `>= 20%`），
///    且 RGB 三通道切口平均绝对差 `MAD <= 18.0`。
class WebtoonStripDetector {
  const WebtoonStripDetector._();

  static const double tallAspectThreshold =
      SpreadLayoutCalculator.tallStripAspectThreshold;
  static const double unevenAspectSpreadThreshold = 0.25;
  static const double minInteriorStdDev = 10.0;
  static const double maxSeamRgbMad = 18.0;
  static const double minMidToneFraction = 0.20;

  /// 只检查前若干张图片即可准确判定，避免整话无谓采样。
  static const int maxSignaturePageIndex = 6;

  static bool detect({
    required Map<int, Size> pageSizes,
    Map<int, PageEdgeSignature> edgeSignatures =
        const <int, PageEdgeSignature>{},
  }) {
    if (pageSizes.length >= 2) {
      var validCount = 0;
      var tallCount = 0;
      final nonWideRatios = <double>[];

      for (final size in pageSizes.values) {
        if (size.width <= 0 || size.height <= 0) continue;
        validCount++;
        if (SpreadLayoutCalculator.isTallStripAspectRatio(
          size.width,
          size.height,
        )) {
          tallCount++;
        }
        if (!SpreadLayoutCalculator.isWideAspectRatio(
          size.width,
          size.height,
        )) {
          nonWideRatios.add(size.height / size.width);
        }
      }

      // 信号 A：典型竖长条切片
      if (SpreadLayoutCalculator.isStripChapter(
        measuredPageCount: validCount,
        tallPageCount: tallCount,
      )) {
        return true;
      }

      // 信号 B：等宽不等高动态分镜切刀
      if (nonWideRatios.length >= 3) {
        var minR = nonWideRatios.first;
        var maxR = nonWideRatios.first;
        for (final r in nonWideRatios.skip(1)) {
          if (r < minR) minR = r;
          if (r > maxR) maxR = r;
        }
        if (maxR - minR >= unevenAspectSpreadThreshold) {
          return true;
        }
      }
    }

    // 信号 C：固定高度横切条漫——相邻页底边与顶边切口 RGB 画面连续
    if (edgeSignatures.length >= 2) {
      final sortedKeys = edgeSignatures.keys.toList()..sort();
      for (final pageIndex in sortedKeys) {
        final upper = edgeSignatures[pageIndex];
        final lower = edgeSignatures[pageIndex + 1];
        if (upper != null &&
            lower != null &&
            isContinuousVerticalSeam(upper, lower)) {
          return true;
        }
      }
    }

    return false;
  }

  /// 判断上一张切片的底边与下一张切片的顶边是否为连续被切断的画面。
  static bool isContinuousVerticalSeam(
    PageEdgeSignature upper,
    PageEdgeSignature lower,
  ) {
    if (!upper.isValid || !lower.isValid) return false;
    const width = PageEdgeSignature.sampleWidth;

    // 跳过左右各 12.5%（64 点中的 0..7 与 56..63），避免扫描本左右黑边干扰白边页判定。
    const start = width ~/ 8;
    const end = width - start;
    const count = end - start;

    if (!_hasActiveArtworkOnEdge(upper.bottomRowRgb, start, end) ||
        !_hasActiveArtworkOnEdge(lower.topRowRgb, start, end)) {
      return false;
    }

    var rgbDiffSum = 0.0;
    for (var x = start; x < end; x++) {
      final o = x * 3;
      rgbDiffSum += ((upper.bottomRowRgb[o] - lower.topRowRgb[o]).abs() +
              (upper.bottomRowRgb[o + 1] - lower.topRowRgb[o + 1]).abs() +
              (upper.bottomRowRgb[o + 2] - lower.topRowRgb[o + 2]).abs()) /
          3.0;
    }
    return (rgbDiffSum / count) <= maxSeamRgbMad;
  }

  static bool _hasActiveArtworkOnEdge(Uint8List rgb, int start, int end) {
    final count = end - start;
    final lumas = List<double>.filled(count, 0.0);
    var sum = 0.0;
    var midToneCount = 0;

    for (var x = start; x < end; x++) {
      final o = x * 3;
      final luma = 0.299 * rgb[o] + 0.587 * rgb[o + 1] + 0.114 * rgb[o + 2];
      lumas[x - start] = luma;
      sum += luma;
      if (luma > 20.0 && luma < 238.0) {
        midToneCount++;
      }
    }
    if (midToneCount / count < minMidToneFraction) {
      return false;
    }

    final mean = sum / count;
    var varianceSum = 0.0;
    for (var i = 0; i < count; i++) {
      final d = lumas[i] - mean;
      varianceSum += d * d;
    }
    final stdDev = math.sqrt(varianceSum / count);
    return stdDev >= minInteriorStdDev;
  }
}
