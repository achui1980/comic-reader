import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:equatable/equatable.dart';

/// 漫画页面白边/黑边裁切作用的坐标轴范围。
enum BorderCropAxes {
  /// 不裁切（保持原图完整区域）。
  none,

  /// 仅裁切左右两侧（适用于纵向条漫模式，避免破坏上下分镜间距）。
  horizontalOnly,

  /// 裁切上下左右四条边（适用于横向单页/双页跨页模式）。
  allFour,
}

/// 归一化裁切矩形，坐标范围为 `[0.0, 1.0]`。
class NormalizedCropRect extends Equatable {
  final double left;
  final double top;
  final double right;
  final double bottom;

  const NormalizedCropRect({
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
  }) : assert(left >= 0.0 && left <= 1.0),
       assert(top >= 0.0 && top <= 1.0),
       assert(right >= 0.0 && right <= 1.0),
       assert(bottom >= 0.0 && bottom <= 1.0),
       assert(left <= right),
       assert(top <= bottom);

  /// 不做任何裁切的完整归一化矩形。
  static const NormalizedCropRect full = NormalizedCropRect(
    left: 0.0,
    top: 0.0,
    right: 1.0,
    bottom: 1.0,
  );

  /// 裁切后保留的水平宽度比例。
  double get widthFactor => right - left;

  /// 裁切后保留的垂直高度比例。
  double get heightFactor => bottom - top;

  /// 四条边的裁切偏移均小于 `0.5%` 时视为恒等（无需裁切）。
  bool get isIdentity =>
      left < 0.005 &&
      top < 0.005 &&
      (1.0 - right) < 0.005 &&
      (1.0 - bottom) < 0.005;

  /// 按指定轴向投影裁切矩形。
  NormalizedCropRect applyAxes(BorderCropAxes axes) {
    switch (axes) {
      case BorderCropAxes.none:
        return full;
      case BorderCropAxes.horizontalOnly:
        return NormalizedCropRect(
          left: left,
          top: 0.0,
          right: right,
          bottom: 1.0,
        );
      case BorderCropAxes.allFour:
        return this;
    }
  }

  @override
  List<Object?> get props => [left, top, right, bottom];
}

enum _EdgeTone { none, white, black }

/// 基于 `240×320` 缩略图采样的漫画白边/黑边检测器与进程内 LRU 缓存。
class BorderCropDetector {
  /// 单边最大允许裁切比例（18%）。
  static const double maxEdgeTrim = 0.18;

  /// 单边最小生效裁切阈值（0.5%），低于此值归零防止亚像素抖动。
  static const double minEdgeTrim = 0.005;

  /// 裁切后有效宽高最小保留比例（64%）。
  static const double minRemainingSpan = 0.64;

  /// 缩略采样目标宽度上限。
  static const int sampleWidth = 240;

  /// 缩略采样目标高度上限。
  static const int sampleHeight = 320;

  static const double _nearWhiteLuma = 240.0;
  static const double _nearBlackLuma = 18.0;
  static const int _maxChannelSpread = 20;
  static const double _solidRatioThreshold = 0.96;
  static const double _maxLumaStdDev = 8.0;

  /// 全局共享单例。
  static final BorderCropDetector instance = BorderCropDetector();

  /// LRU 缓存最大条目数。
  final int maxEntries;

  final LinkedHashMap<String, NormalizedCropRect> _cache =
      LinkedHashMap<String, NormalizedCropRect>();
  final Map<String, Future<NormalizedCropRect>> _inFlight =
      <String, Future<NormalizedCropRect>>{};
  int _generation = 0;

  BorderCropDetector({this.maxEntries = 300});

  /// 同步查询缓存并在命中时刷新 LRU 访问顺序。
  NormalizedCropRect? getCached(String cacheKey) {
    final cached = _cache.remove(cacheKey);
    if (cached != null) {
      _cache[cacheKey] = cached;
    }
    return cached;
  }

  /// 清空所有已缓存的裁切结果与进行中的去重映射。
  void clearCache() {
    _generation++;
    _cache.clear();
    _inFlight.clear();
  }

  /// 从压缩图像字节（JPEG/PNG/WebP 等）GPU 降采样至 `240×320` 检测边缘。
  ///
  /// 命中缓存时直接返回缓存值；同一 [cacheKey] 并发请求共享同一 in-flight [Future]；
  /// 任何解码异常均安全回退为 [NormalizedCropRect.full]。
  Future<NormalizedCropRect> detectFromEncodedBytes(
    String cacheKey,
    Uint8List encodedBytes,
  ) {
    final cached = getCached(cacheKey);
    if (cached != null) {
      return Future<NormalizedCropRect>.value(cached);
    }
    if (encodedBytes.isEmpty) {
      return Future<NormalizedCropRect>.value(NormalizedCropRect.full);
    }

    final existing = _inFlight[cacheKey];
    if (existing != null) {
      return existing;
    }

    final startGen = _generation;
    late final Future<NormalizedCropRect> task;
    task = _decodeAndDetectBytes(cacheKey, encodedBytes, startGen).whenComplete(
      () {
        if (identical(_inFlight[cacheKey], task)) {
          _inFlight.remove(cacheKey);
        }
      },
    );
    _inFlight[cacheKey] = task;
    return task;
  }

  /// 从已解码的 [ui.Image]（如 JMC / Wu55 解扰图像）缩放至不超过 `240×320` 检测边缘。
  ///
  /// 仅释放内部创建的临时缩略纹理，绝不释放调用方传入的 [image]。
  Future<NormalizedCropRect> detectFromUiImage(
    String cacheKey,
    ui.Image image,
  ) {
    final cached = getCached(cacheKey);
    if (cached != null) {
      return Future<NormalizedCropRect>.value(cached);
    }

    final existing = _inFlight[cacheKey];
    if (existing != null) {
      return existing;
    }

    final startGen = _generation;
    late final Future<NormalizedCropRect> task;
    task = _sampleAndDetectUiImage(cacheKey, image, startGen).whenComplete(() {
      if (identical(_inFlight[cacheKey], task)) {
        _inFlight.remove(cacheKey);
      }
    });
    _inFlight[cacheKey] = task;
    return task;
  }

  Future<NormalizedCropRect> _decodeAndDetectBytes(
    String cacheKey,
    Uint8List encodedBytes,
    int startGen,
  ) async {
    ui.Codec? codec;
    ui.Image? frameImage;
    try {
      codec = await ui.instantiateImageCodec(
        encodedBytes,
        targetWidth: sampleWidth,
        targetHeight: sampleHeight,
      );
      final frame = await codec.getNextFrame();
      frameImage = frame.image;
      final byteData = await frameImage.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      if (byteData == null) {
        return NormalizedCropRect.full;
      }
      final rgba = byteData.buffer.asUint8List(
        byteData.offsetInBytes,
        byteData.lengthInBytes,
      );
      final rect = detectFromRgba(
        rgbaPixels: rgba,
        width: frameImage.width,
        height: frameImage.height,
      );
      if (_generation == startGen) {
        _putCache(cacheKey, rect);
      }
      return rect;
    } catch (_) {
      return NormalizedCropRect.full;
    } finally {
      frameImage?.dispose();
      codec?.dispose();
    }
  }

  Future<NormalizedCropRect> _sampleAndDetectUiImage(
    String cacheKey,
    ui.Image sourceImage,
    int startGen,
  ) async {
    ui.Picture? picture;
    ui.Image? scaledImage;
    try {
      final srcW = sourceImage.width;
      final srcH = sourceImage.height;
      if (srcW <= 0 || srcH <= 0) {
        return NormalizedCropRect.full;
      }

      final ui.Image targetImage;
      if (srcW <= sampleWidth && srcH <= sampleHeight) {
        targetImage = sourceImage;
      } else {
        final scale = math.min(sampleWidth / srcW, sampleHeight / srcH);
        final dstW = math.max(1, (srcW * scale).round());
        final dstH = math.max(1, (srcH * scale).round());

        final recorder = ui.PictureRecorder();
        final canvas = ui.Canvas(recorder);
        final paint = ui.Paint()
          ..isAntiAlias = false
          ..filterQuality = ui.FilterQuality.low;
        canvas.drawImageRect(
          sourceImage,
          ui.Rect.fromLTWH(0, 0, srcW.toDouble(), srcH.toDouble()),
          ui.Rect.fromLTWH(0, 0, dstW.toDouble(), dstH.toDouble()),
          paint,
        );
        picture = recorder.endRecording();
        scaledImage = await picture.toImage(dstW, dstH);
        targetImage = scaledImage;
      }

      final byteData = await targetImage.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      if (byteData == null) {
        return NormalizedCropRect.full;
      }
      final rgba = byteData.buffer.asUint8List(
        byteData.offsetInBytes,
        byteData.lengthInBytes,
      );
      final rect = detectFromRgba(
        rgbaPixels: rgba,
        width: targetImage.width,
        height: targetImage.height,
      );
      if (_generation == startGen) {
        _putCache(cacheKey, rect);
      }
      return rect;
    } catch (_) {
      return NormalizedCropRect.full;
    } finally {
      scaledImage?.dispose();
      picture?.dispose();
    }
  }

  void _putCache(String cacheKey, NormalizedCropRect rect) {
    if (maxEntries <= 0) return;
    _cache.remove(cacheKey);
    _cache[cacheKey] = rect;
    while (_cache.length > maxEntries) {
      _cache.remove(_cache.keys.first);
    }
  }

  /// 纯同步 RGBA 像素边缘检测核心算法。
  static NormalizedCropRect detectFromRgba({
    required Uint8List rgbaPixels,
    required int width,
    required int height,
  }) {
    if (width <= 0 || height <= 0 || rgbaPixels.length < width * height * 4) {
      return NormalizedCropRect.full;
    }

    if (_isUniformBlankImage(rgbaPixels, width, height)) {
      return NormalizedCropRect.full;
    }

    final maxHorizScan = math.min(width, (width * maxEdgeTrim).ceil());
    final maxVertScan = math.min(height, (height * maxEdgeTrim).ceil());

    final leftCols = _scanColumns(
      rgbaPixels: rgbaPixels,
      width: width,
      height: height,
      startX: 0,
      stepX: 1,
      maxSteps: maxHorizScan,
    );
    final rightCols = _scanColumns(
      rgbaPixels: rgbaPixels,
      width: width,
      height: height,
      startX: width - 1,
      stepX: -1,
      maxSteps: maxHorizScan,
    );
    final topRows = _scanRows(
      rgbaPixels: rgbaPixels,
      width: width,
      height: height,
      startY: 0,
      stepY: 1,
      maxSteps: maxVertScan,
    );
    final bottomRows = _scanRows(
      rgbaPixels: rgbaPixels,
      width: width,
      height: height,
      startY: height - 1,
      stepY: -1,
      maxSteps: maxVertScan,
    );

    final leftTrim = _normalizeTrim(leftCols, width);
    final rightTrim = _normalizeTrim(rightCols, width);
    final topTrim = _normalizeTrim(topRows, height);
    final bottomTrim = _normalizeTrim(bottomRows, height);

    final rect = NormalizedCropRect(
      left: leftTrim,
      top: topTrim,
      right: 1.0 - rightTrim,
      bottom: 1.0 - bottomTrim,
    );

    if (rect.widthFactor + 1e-9 < minRemainingSpan ||
        rect.heightFactor + 1e-9 < minRemainingSpan ||
        rect.isIdentity) {
      return NormalizedCropRect.full;
    }

    return rect;
  }

  static double _normalizeTrim(int count, int dimension) {
    if (count <= 0 || dimension <= 0) return 0.0;
    final clamped = math.min(count / dimension, maxEdgeTrim);
    return clamped < minEdgeTrim ? 0.0 : clamped;
  }

  static int _scanRows({
    required Uint8List rgbaPixels,
    required int width,
    required int height,
    required int startY,
    required int stepY,
    required int maxSteps,
  }) {
    if (maxSteps <= 0) return 0;
    final sampleStep = width <= 640 ? 1 : (width ~/ 320);
    _EdgeTone lockedTone = _EdgeTone.none;
    var count = 0;

    for (var i = 0; i < maxSteps; i++) {
      final y = startY + i * stepY;
      if (y < 0 || y >= height) break;
      final tone = _classifyRow(rgbaPixels, width, y, sampleStep);
      if (tone == _EdgeTone.none) break;
      if (i == 0) {
        lockedTone = tone;
      } else if (tone != lockedTone) {
        break;
      }
      count++;
    }
    return count;
  }

  static int _scanColumns({
    required Uint8List rgbaPixels,
    required int width,
    required int height,
    required int startX,
    required int stepX,
    required int maxSteps,
  }) {
    if (maxSteps <= 0) return 0;
    final sampleStep = height <= 640 ? 1 : (height ~/ 320);
    _EdgeTone lockedTone = _EdgeTone.none;
    var count = 0;

    for (var i = 0; i < maxSteps; i++) {
      final x = startX + i * stepX;
      if (x < 0 || x >= width) break;
      final tone = _classifyColumn(rgbaPixels, width, height, x, sampleStep);
      if (tone == _EdgeTone.none) break;
      if (i == 0) {
        lockedTone = tone;
      } else if (tone != lockedTone) {
        break;
      }
      count++;
    }
    return count;
  }

  static _EdgeTone _classifyRow(
    Uint8List rgba,
    int width,
    int y,
    int sampleStep,
  ) {
    final rowBase = y * width * 4;
    var nearWhite = 0;
    var nearBlack = 0;
    var samples = 0;
    var sumLuma = 0.0;
    var sumLumaSq = 0.0;

    for (var x = 0; x < width; x += sampleStep) {
      final idx = rowBase + x * 4;
      final r = rgba[idx];
      final g = rgba[idx + 1];
      final b = rgba[idx + 2];

      final luma = 0.299 * r + 0.587 * g + 0.114 * b;
      final maxC = r > g ? (r > b ? r : b) : (g > b ? g : b);
      final minC = r < g ? (r < b ? r : b) : (g < b ? g : b);
      final spread = maxC - minC;

      if (spread <= _maxChannelSpread) {
        if (luma >= _nearWhiteLuma) {
          nearWhite++;
        } else if (luma <= _nearBlackLuma) {
          nearBlack++;
        }
      }

      sumLuma += luma;
      sumLumaSq += luma * luma;
      samples++;
    }

    return _resolveTone(nearWhite, nearBlack, samples, sumLuma, sumLumaSq);
  }

  static _EdgeTone _classifyColumn(
    Uint8List rgba,
    int width,
    int height,
    int x,
    int sampleStep,
  ) {
    final rowStride = width * 4;
    final colOffset = x * 4;
    var nearWhite = 0;
    var nearBlack = 0;
    var samples = 0;
    var sumLuma = 0.0;
    var sumLumaSq = 0.0;

    for (var y = 0; y < height; y += sampleStep) {
      final idx = y * rowStride + colOffset;
      final r = rgba[idx];
      final g = rgba[idx + 1];
      final b = rgba[idx + 2];

      final luma = 0.299 * r + 0.587 * g + 0.114 * b;
      final maxC = r > g ? (r > b ? r : b) : (g > b ? g : b);
      final minC = r < g ? (r < b ? r : b) : (g < b ? g : b);
      final spread = maxC - minC;

      if (spread <= _maxChannelSpread) {
        if (luma >= _nearWhiteLuma) {
          nearWhite++;
        } else if (luma <= _nearBlackLuma) {
          nearBlack++;
        }
      }

      sumLuma += luma;
      sumLumaSq += luma * luma;
      samples++;
    }

    return _resolveTone(nearWhite, nearBlack, samples, sumLuma, sumLumaSq);
  }

  static _EdgeTone _resolveTone(
    int nearWhite,
    int nearBlack,
    int samples,
    double sumLuma,
    double sumLumaSq,
  ) {
    if (samples <= 0) return _EdgeTone.none;
    final mean = sumLuma / samples;
    final variance = math.max(0.0, (sumLumaSq / samples) - mean * mean);
    if (math.sqrt(variance) >= _maxLumaStdDev) {
      return _EdgeTone.none;
    }
    if (nearWhite / samples >= _solidRatioThreshold) {
      return _EdgeTone.white;
    }
    if (nearBlack / samples >= _solidRatioThreshold) {
      return _EdgeTone.black;
    }
    return _EdgeTone.none;
  }

  static bool _isUniformBlankImage(
    Uint8List rgbaPixels,
    int width,
    int height,
  ) {
    final stepX = width <= 240 ? 1 : (width ~/ 120);
    final stepY = height <= 320 ? 1 : (height ~/ 160);
    var nearWhite = 0;
    var nearBlack = 0;
    var samples = 0;
    var sumLuma = 0.0;
    var sumLumaSq = 0.0;

    for (var y = 0; y < height; y += stepY) {
      final rowBase = y * width * 4;
      for (var x = 0; x < width; x += stepX) {
        final idx = rowBase + x * 4;
        final r = rgbaPixels[idx];
        final g = rgbaPixels[idx + 1];
        final b = rgbaPixels[idx + 2];

        final luma = 0.299 * r + 0.587 * g + 0.114 * b;
        final maxC = r > g ? (r > b ? r : b) : (g > b ? g : b);
        final minC = r < g ? (r < b ? r : b) : (g < b ? g : b);
        final spread = maxC - minC;

        if (spread <= _maxChannelSpread) {
          if (luma >= _nearWhiteLuma) {
            nearWhite++;
          } else if (luma <= _nearBlackLuma) {
            nearBlack++;
          }
        }

        sumLuma += luma;
        sumLumaSq += luma * luma;
        samples++;
      }
    }

    return _resolveTone(nearWhite, nearBlack, samples, sumLuma, sumLumaSq) !=
        _EdgeTone.none;
  }
}
