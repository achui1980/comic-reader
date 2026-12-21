import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:comic_reader/presentation/reader/border_crop_detector.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

/// 生成指定尺寸与四边纯色边框的 RGBA 像素缓冲区。
///
/// 内容区填充具有丰富色差与对比度的棋盘图案，模拟真实漫画分镜画面。
Uint8List _buildRgbaWithBorders({
  required int width,
  required int height,
  int leftBorder = 0,
  int topBorder = 0,
  int rightBorder = 0,
  int bottomBorder = 0,
  List<int> borderRgba = const [255, 255, 255, 255],
}) {
  final bytes = Uint8List(width * height * 4);
  for (var y = 0; y < height; y++) {
    final inVerticalBorder = y < topBorder || y >= height - bottomBorder;
    for (var x = 0; x < width; x++) {
      final inHorizontalBorder = x < leftBorder || x >= width - rightBorder;
      final offset = (y * width + x) * 4;
      if (inVerticalBorder || inHorizontalBorder) {
        bytes[offset] = borderRgba[0];
        bytes[offset + 1] = borderRgba[1];
        bytes[offset + 2] = borderRgba[2];
        bytes[offset + 3] = borderRgba[3];
      } else {
        // 内容区：蓝橙交替漫画色块，既有高对比又有明显通道色差
        final evenCell = ((x ~/ 4) + (y ~/ 4)).isEven;
        bytes[offset] = evenCell ? 45 : 220;
        bytes[offset + 1] = evenCell ? 90 : 120;
        bytes[offset + 2] = evenCell ? 195 : 50;
        bytes[offset + 3] = 255;
      }
    }
  }
  return bytes;
}

/// 将 RGBA 缓冲区编码为无损 PNG 字节。
Uint8List _encodeRgbaToPng(Uint8List rgba, int width, int height) {
  final image = img.Image.fromBytes(
    width: width,
    height: height,
    bytes: rgba.buffer,
    numChannels: 4,
    order: img.ChannelOrder.rgba,
  );
  return Uint8List.fromList(img.encodePng(image));
}

/// 从 RGBA 像素创建真实的 `ui.Image`。
Future<ui.Image> _createUiImageFromRgba(Uint8List rgba, int width, int height) {
  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    rgba,
    width,
    height,
    ui.PixelFormat.rgba8888,
    completer.complete,
  );
  return completer.future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('NormalizedCropRect', () {
    test('full 表示无裁切完整矩形且 isIdentity 为 true', () {
      expect(NormalizedCropRect.full.left, 0.0);
      expect(NormalizedCropRect.full.top, 0.0);
      expect(NormalizedCropRect.full.right, 1.0);
      expect(NormalizedCropRect.full.bottom, 1.0);
      expect(NormalizedCropRect.full.widthFactor, 1.0);
      expect(NormalizedCropRect.full.heightFactor, 1.0);
      expect(NormalizedCropRect.full.isIdentity, isTrue);
    });

    test('四边偏移均小于 0.005 时 isIdentity 为 true，任一边达到 0.005 时为 false', () {
      const tiny = NormalizedCropRect(
        left: 0.004,
        top: 0.003,
        right: 0.997,
        bottom: 0.996,
      );
      expect(tiny.isIdentity, isTrue);

      const nonTrivialRight = NormalizedCropRect(
        left: 0.0,
        top: 0.0,
        right: 0.994,
        bottom: 1.0,
      );
      expect(nonTrivialRight.isIdentity, isFalse);

      const nonTrivialBottom = NormalizedCropRect(
        left: 0.0,
        top: 0.0,
        right: 1.0,
        bottom: 0.99,
      );
      expect(nonTrivialBottom.isIdentity, isFalse);
    });

    test('applyAxes(none) 返回 full，applyAxes(horizontalOnly) 保留左右且上下重置为不裁切', () {
      const rect = NormalizedCropRect(
        left: 0.08,
        top: 0.12,
        right: 0.90,
        bottom: 0.86,
      );

      expect(rect.applyAxes(BorderCropAxes.none), NormalizedCropRect.full);

      final horizontal = rect.applyAxes(BorderCropAxes.horizontalOnly);
      expect(horizontal.left, 0.08);
      expect(horizontal.top, 0.0);
      expect(horizontal.right, 0.90);
      expect(horizontal.bottom, 1.0);
      expect(horizontal.widthFactor, closeTo(0.82, 1e-9));
      expect(horizontal.heightFactor, 1.0);

      expect(rect.applyAxes(BorderCropAxes.allFour), rect);
    });
  });

  group('BorderCropDetector.detectFromRgba', () {
    test('全白图安全回退 NormalizedCropRect.full', () {
      final allWhite = _buildRgbaWithBorders(
        width: 100,
        height: 120,
        leftBorder: 100,
        topBorder: 120,
        borderRgba: const [255, 255, 255, 255],
      );

      final result = BorderCropDetector.detectFromRgba(
        rgbaPixels: allWhite,
        width: 100,
        height: 120,
      );

      expect(result, NormalizedCropRect.full);
    });

    test('最外圈含 1px 扫描杂色但全图 >=97% 纯白的空白页仍回退 full', () {
      // 100x100 全白，仅左右第 0 列与第 99 列为彩色扫描边线（占全图 2%），
      // 若仅当四边均扫满 maxScan 才判空白页，上下会被误裁 18%。
      final allWhite = _buildRgbaWithBorders(
        width: 100,
        height: 100,
        leftBorder: 100,
        topBorder: 100,
        borderRgba: const [255, 255, 255, 255],
      );
      for (var y = 0; y < 100; y++) {
        for (final x in [0, 99]) {
          final offset = (y * 100 + x) * 4;
          allWhite[offset] = 240;
          allWhite[offset + 1] = 245;
          allWhite[offset + 2] =
              210; // spread = 35 > 20，左右第 0 列不纯，但亮度 ~239.5，全图 stdDev < 8
          allWhite[offset + 3] = 255;
        }
      }

      final result = BorderCropDetector.detectFromRgba(
        rgbaPixels: allWhite,
        width: 100,
        height: 100,
      );

      expect(result, NormalizedCropRect.full);
    });

    test('外侧 8% 黑边紧邻白色分镜留白时，仅裁除黑边而不吞噬内侧白底', () {
      // 100x100：最外侧四周 8px 纯黑边，向内紧接 12px 纯白背景，中心 60x60 为彩色内容
      final rgba = _buildRgbaWithBorders(
        width: 100,
        height: 100,
        leftBorder: 20,
        topBorder: 20,
        rightBorder: 20,
        bottomBorder: 20,
        borderRgba: const [255, 255, 255, 255],
      );
      for (var y = 0; y < 100; y++) {
        for (var x = 0; x < 100; x++) {
          if (x < 8 || x >= 92 || y < 8 || y >= 92) {
            final offset = (y * 100 + x) * 4;
            rgba[offset] = 0;
            rgba[offset + 1] = 0;
            rgba[offset + 2] = 0;
            rgba[offset + 3] = 255;
          }
        }
      }

      final result = BorderCropDetector.detectFromRgba(
        rgbaPixels: rgba,
        width: 100,
        height: 100,
      );

      expect(result.left, closeTo(0.08, 1e-6));
      expect(result.top, closeTo(0.08, 1e-6));
      expect(result.right, closeTo(0.92, 1e-6));
      expect(result.bottom, closeTo(0.92, 1e-6));
    });

    test('全黑图安全回退 NormalizedCropRect.full', () {
      final allBlack = _buildRgbaWithBorders(
        width: 100,
        height: 120,
        leftBorder: 100,
        topBorder: 120,
        borderRgba: const [5, 5, 5, 255],
      );

      final result = BorderCropDetector.detectFromRgba(
        rgbaPixels: allBlack,
        width: 100,
        height: 120,
      );

      expect(result, NormalizedCropRect.full);
    });

    test('精准检出四周 10% 近白边（兼容轻微暖纸白偏色）', () {
      final rgba = _buildRgbaWithBorders(
        width: 200,
        height: 300,
        leftBorder: 20,
        topBorder: 30,
        rightBorder: 20,
        bottomBorder: 30,
        borderRgba: const [252, 248, 242, 255],
      );

      final result = BorderCropDetector.detectFromRgba(
        rgbaPixels: rgba,
        width: 200,
        height: 300,
      );

      expect(result.left, closeTo(0.10, 1e-6));
      expect(result.top, closeTo(0.10, 1e-6));
      expect(result.right, closeTo(0.90, 1e-6));
      expect(result.bottom, closeTo(0.90, 1e-6));
    });

    test('精准检出四周 10% 近黑边', () {
      final rgba = _buildRgbaWithBorders(
        width: 200,
        height: 300,
        leftBorder: 20,
        topBorder: 30,
        rightBorder: 20,
        bottomBorder: 30,
        borderRgba: const [10, 12, 14, 255],
      );

      final result = BorderCropDetector.detectFromRgba(
        rgbaPixels: rgba,
        width: 200,
        height: 300,
      );

      expect(result.left, closeTo(0.10, 1e-6));
      expect(result.top, closeTo(0.10, 1e-6));
      expect(result.right, closeTo(0.90, 1e-6));
      expect(result.bottom, closeTo(0.90, 1e-6));
    });

    test('四周 25% 大留白被 maxEdgeTrim = 0.18 硬上限截断且不误退回 full', () {
      final rgba = _buildRgbaWithBorders(
        width: 200,
        height: 200,
        leftBorder: 50,
        topBorder: 50,
        rightBorder: 50,
        bottomBorder: 50,
        borderRgba: const [255, 255, 255, 255],
      );

      final result = BorderCropDetector.detectFromRgba(
        rgbaPixels: rgba,
        width: 200,
        height: 200,
      );

      expect(result.left, closeTo(0.18, 1e-6));
      expect(result.top, closeTo(0.18, 1e-6));
      expect(result.right, closeTo(0.82, 1e-6));
      expect(result.bottom, closeTo(0.82, 1e-6));
      expect(result.widthFactor, closeTo(0.64, 1e-6));
      expect(result.heightFactor, closeTo(0.64, 1e-6));
    });

    test('白边内侧若存在占比仅 3% 但高反差的页码墨迹（亮度标准差 >= 8.0），在该行前停止不误裁', () {
      // 100x100，顶部 15 行纯白，但第 8 行中间有 3 个纯黑像素模拟小页码：
      // 虽然近白占比 97% >= 96%，但该行亮度标准差约为 43.5 >= 8.0，必须在第 8 行停止。
      final rgba = _buildRgbaWithBorders(
        width: 100,
        height: 100,
        topBorder: 15,
        borderRgba: const [255, 255, 255, 255],
      );
      for (var x = 48; x <= 50; x++) {
        final offset = (8 * 100 + x) * 4;
        rgba[offset] = 0;
        rgba[offset + 1] = 0;
        rgba[offset + 2] = 0;
        rgba[offset + 3] = 255;
      }

      final result = BorderCropDetector.detectFromRgba(
        rgbaPixels: rgba,
        width: 100,
        height: 100,
      );

      expect(result.top, closeTo(0.08, 1e-6));
      expect(result.left, 0.0);
      expect(result.right, 1.0);
      expect(result.bottom, 1.0);
    });

    test('高亮度但通道色差超过 20 的浅色画面不误判为白边', () {
      // (255, 255, 220) 亮度 ~251 >= 240，但通道差 35 > 20
      final rgba = _buildRgbaWithBorders(
        width: 100,
        height: 100,
        leftBorder: 12,
        rightBorder: 12,
        borderRgba: const [255, 255, 220, 255],
      );

      final result = BorderCropDetector.detectFromRgba(
        rgbaPixels: rgba,
        width: 100,
        height: 100,
      );

      expect(result, NormalizedCropRect.full);
    });

    test('单边边框小于 0.5%（< 0.005）时归零防止亚像素抖动', () {
      // 300px 宽度，左边仅 1px 白边 (1/300 = 0.00333 < 0.005)，右边 30px 白边 (0.10)
      final rgba = _buildRgbaWithBorders(
        width: 300,
        height: 100,
        leftBorder: 1,
        rightBorder: 30,
        borderRgba: const [255, 255, 255, 255],
      );

      final result = BorderCropDetector.detectFromRgba(
        rgbaPixels: rgba,
        width: 300,
        height: 100,
      );

      expect(result.left, 0.0);
      expect(result.right, closeTo(0.90, 1e-6));
    });

    test('尺寸非法或 RGBA 字节长度不足时安全回退 full', () {
      expect(
        BorderCropDetector.detectFromRgba(
          rgbaPixels: Uint8List(0),
          width: 0,
          height: 100,
        ),
        NormalizedCropRect.full,
      );
      expect(
        BorderCropDetector.detectFromRgba(
          rgbaPixels: Uint8List(16),
          width: 10,
          height: 10,
        ),
        NormalizedCropRect.full,
      );
    });
  });

  group('BorderCropDetector 异步解码采样与 LRU 缓存', () {
    test('detectFromEncodedBytes 真实 PNG 降采样检测、命中缓存并支持 clearCache', () async {
      final detector = BorderCropDetector();
      final rgba = _buildRgbaWithBorders(
        width: 480,
        height: 640,
        leftBorder: 48,
        topBorder: 64,
        rightBorder: 48,
        bottomBorder: 64,
        borderRgba: const [255, 255, 255, 255],
      );
      final pngBytes = _encodeRgbaToPng(rgba, 480, 640);

      expect(detector.getCached('page-1'), isNull);

      final detected = await detector.detectFromEncodedBytes(
        'page-1',
        pngBytes,
      );
      expect(detected.left, closeTo(0.10, 0.01));
      expect(detected.top, closeTo(0.10, 0.01));
      expect(detected.right, closeTo(0.90, 0.01));
      expect(detected.bottom, closeTo(0.90, 0.01));

      // 命中缓存：即便后续传入损坏字节，同一 cacheKey 仍直接返回已缓存的检测值
      expect(detector.getCached('page-1'), detected);
      final fromCache = await detector.detectFromEncodedBytes(
        'page-1',
        Uint8List.fromList([1, 2, 3]),
      );
      expect(fromCache, detected);

      detector.clearCache();
      expect(detector.getCached('page-1'), isNull);
    });

    test('detectFromEncodedBytes 遇到损坏字节或空字节时安全回退 full', () async {
      final detector = BorderCropDetector();

      final corrupted = await detector.detectFromEncodedBytes(
        'bad-bytes',
        Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x00, 0xFF]),
      );
      expect(corrupted, NormalizedCropRect.full);

      final empty = await detector.detectFromEncodedBytes(
        'empty-bytes',
        Uint8List(0),
      );
      expect(empty, NormalizedCropRect.full);
    });

    test('detectFromUiImage 从真实 ui.Image 离屏缩放检测且不释放调用方传入的 ui.Image', () async {
      final detector = BorderCropDetector();
      final rgba = _buildRgbaWithBorders(
        width: 480,
        height: 640,
        leftBorder: 48,
        topBorder: 64,
        rightBorder: 48,
        bottomBorder: 64,
        borderRgba: const [0, 0, 0, 255],
      );
      final sourceImage = await _createUiImageFromRgba(rgba, 480, 640);
      addTearDown(sourceImage.dispose);

      final detected = await detector.detectFromUiImage('jmc-1', sourceImage);
      expect(detected.left, closeTo(0.10, 0.01));
      expect(detected.top, closeTo(0.10, 0.01));
      expect(detected.right, closeTo(0.90, 0.01));
      expect(detected.bottom, closeTo(0.90, 0.01));
      expect(detector.getCached('jmc-1'), detected);

      // 调用方持有的 sourceImage 绝不能被检测器释放
      expect(sourceImage.debugDisposed, isFalse);
    });

    test('detectFromUiImage 对不超过 240x320 的小尺寸 ui.Image 直接采样且不释放源图像', () async {
      final detector = BorderCropDetector();
      final rgba = _buildRgbaWithBorders(
        width: 160,
        height: 200,
        leftBorder: 16,
        rightBorder: 16,
        borderRgba: const [255, 255, 255, 255],
      );
      final smallImage = await _createUiImageFromRgba(rgba, 160, 200);
      addTearDown(smallImage.dispose);

      final detected = await detector.detectFromUiImage('small-1', smallImage);
      expect(detected.left, closeTo(0.10, 1e-6));
      expect(detected.right, closeTo(0.90, 1e-6));
      expect(detected.top, 0.0);
      expect(detected.bottom, 1.0);
      expect(smallImage.debugDisposed, isFalse);
    });

    test('同一 cacheKey 并发调用共享 in-flight Future 去重', () async {
      final detector = BorderCropDetector();
      final rgba = _buildRgbaWithBorders(
        width: 480,
        height: 640,
        leftBorder: 48,
        rightBorder: 48,
        borderRgba: const [255, 255, 255, 255],
      );
      final pngBytes = _encodeRgbaToPng(rgba, 480, 640);

      final futureA = detector.detectFromEncodedBytes('inflight-key', pngBytes);
      final futureB = detector.detectFromEncodedBytes('inflight-key', pngBytes);

      expect(identical(futureA, futureB), isTrue);

      final results = await Future.wait([futureA, futureB]);
      expect(results[0], results[1]);
      expect(results[0].left, closeTo(0.10, 0.01));
      expect(results[0].right, closeTo(0.90, 0.01));
    });

    test('LRU 缓存在超出 maxEntries 时淘汰最久未访问项并保留最近访问项', () async {
      final detector = BorderCropDetector(maxEntries: 3);

      Uint8List pngWithLeftPct(int leftPixels) => _encodeRgbaToPng(
        _buildRgbaWithBorders(
          width: 240,
          height: 320,
          leftBorder: leftPixels,
          borderRgba: const [255, 255, 255, 255],
        ),
        240,
        320,
      );

      await detector.detectFromEncodedBytes('k1', pngWithLeftPct(12));
      await detector.detectFromEncodedBytes('k2', pngWithLeftPct(24));
      await detector.detectFromEncodedBytes('k3', pngWithLeftPct(36));

      // 访问 k1 使其刷新为最近使用，k2 成为最久未使用
      expect(detector.getCached('k1'), isNotNull);

      await detector.detectFromEncodedBytes('k4', pngWithLeftPct(18));

      expect(detector.getCached('k2'), isNull);
      expect(detector.getCached('k1'), isNotNull);
      expect(detector.getCached('k3'), isNotNull);
      expect(detector.getCached('k4'), isNotNull);
    });
  });
}
