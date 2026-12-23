import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:comic_reader/presentation/reader/webtoon_strip_detector.dart';
import 'package:flutter_test/flutter_test.dart';

Future<ui.Image> _buildCanvasImage(
  int width,
  int height,
  void Function(ui.Canvas canvas) paint,
) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  paint(canvas);
  final picture = recorder.endRecording();
  try {
    return await picture.toImage(width, height);
  } finally {
    picture.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('WebtoonStripDetector', () {
    test('信号 A：细长条漫切片（h/w >= 1.85）识别为条漫', () {
      expect(
        WebtoonStripDetector.detect(
          pageSizes: const {
            0: ui.Size(720, 1600),
            1: ui.Size(720, 1800),
          },
          edgeSignatures: const {},
        ),
        isTrue,
      );
    });

    test('信号 B：等宽不等高切块识别为条漫，但单行本（统一单页 + 宽幅跨页）不误判', () {
      // 等宽不等高韩漫切块：宽均为 800，高分别为 920 / 1280 / 1140
      expect(
        WebtoonStripDetector.detect(
          pageSizes: const {
            0: ui.Size(800, 920),
            1: ui.Size(800, 1280),
            2: ui.Size(800, 1140),
          },
          edgeSignatures: const {},
        ),
        isTrue,
      );

      // 日漫单行本：普通单页全部 800x1200，夹杂一张 1600x1200 双页跨页大图 -> 绝不误判为条漫
      expect(
        WebtoonStripDetector.detect(
          pageSizes: const {
            0: ui.Size(800, 1200),
            1: ui.Size(800, 1200),
            2: ui.Size(1600, 1200),
            3: ui.Size(800, 1200),
          },
          edgeSignatures: const {},
        ),
        isFalse,
      );
    });

    test('信号 C：等高等宽横切条漫（h/w ≈ 1.28，如 1293x1658）通过上下切口像素连续性准确识别', () async {
      // 模拟一张 400x1000 的连续条漫原画在 y=500 处被横切成两张 400x500（h/w = 1.25 < 1.85）
      void paintFullStrip(ui.Canvas canvas, double yOffset) {
        canvas.save();
        canvas.translate(0, -yOffset);
        // 白色底
        canvas.drawRect(
          const ui.Rect.fromLTWH(0, 0, 400, 1000),
          ui.Paint()..color = const ui.Color(0xFFFFFFFF),
        );
        // 跨越 y=500 切口的角色手臂（肤色）、手机（蓝灰）与衣袖（深灰）
        canvas.drawRect(
          const ui.Rect.fromLTWH(180, 380, 70, 240),
          ui.Paint()..color = const ui.Color(0xFFDCA890),
        );
        canvas.drawRect(
          const ui.Rect.fromLTWH(250, 420, 48, 160),
          ui.Paint()..color = const ui.Color(0xFF7B93B2),
        );
        canvas.drawRect(
          const ui.Rect.fromLTWH(298, 360, 56, 280),
          ui.Paint()..color = const ui.Color(0xFF4A4E58),
        );
        canvas.restore();
      }

      final slice0 = await _buildCanvasImage(400, 500, (c) => paintFullStrip(c, 0));
      final slice1 = await _buildCanvasImage(400, 500, (c) => paintFullStrip(c, 500));
      addTearDown(slice0.dispose);
      addTearDown(slice1.dispose);

      final sig0 = await PageEdgeSignature.extractFromUiImage(slice0);
      final sig1 = await PageEdgeSignature.extractFromUiImage(slice1);
      expect(sig0, isNotNull);
      expect(sig1, isNotNull);

      expect(
        WebtoonStripDetector.detect(
          pageSizes: const {
            0: ui.Size(400, 500),
            1: ui.Size(400, 500),
          },
          edgeSignatures: {0: sig0!, 1: sig1!},
        ),
        isTrue,
      );
    });

    test('防误判：带左右黑扫描边+白留白的传统页漫、以及画面不连续的出血页漫均返回 false', () async {
      // 场景 1：每页都有 10% 左右黑边 + 中间 80% 白纸留白的扫描页漫
      Future<ui.Image> buildScannedPage() => _buildCanvasImage(400, 580, (canvas) {
            canvas.drawRect(
              const ui.Rect.fromLTWH(0, 0, 400, 580),
              ui.Paint()..color = const ui.Color(0xFF000000),
            );
            canvas.drawRect(
              const ui.Rect.fromLTWH(40, 0, 320, 580),
              ui.Paint()..color = const ui.Color(0xFFFFFFFF),
            );
          });

      final scan0 = await buildScannedPage();
      final scan1 = await buildScannedPage();
      addTearDown(scan0.dispose);
      addTearDown(scan1.dispose);

      final scanSig0 = await PageEdgeSignature.extractFromUiImage(scan0);
      final scanSig1 = await PageEdgeSignature.extractFromUiImage(scan1);

      expect(
        WebtoonStripDetector.detect(
          pageSizes: const {
            0: ui.Size(400, 580),
            1: ui.Size(400, 580),
          },
          edgeSignatures: {0: scanSig0!, 1: scanSig1!},
        ),
        isFalse,
      );

      // 场景 2：两张各自独立出血但上下边缘画面完全对不上的页漫
      final bleed0 = await _buildCanvasImage(400, 580, (canvas) {
        canvas.drawRect(
          const ui.Rect.fromLTWH(0, 0, 200, 580),
          ui.Paint()..color = const ui.Color(0xFF335588),
        );
        canvas.drawRect(
          const ui.Rect.fromLTWH(200, 0, 200, 580),
          ui.Paint()..color = const ui.Color(0xFFEEDDCC),
        );
      });
      final bleed1 = await _buildCanvasImage(400, 580, (canvas) {
        canvas.drawRect(
          const ui.Rect.fromLTWH(0, 0, 200, 580),
          ui.Paint()..color = const ui.Color(0xFFEEDDCC),
        );
        canvas.drawRect(
          const ui.Rect.fromLTWH(200, 0, 200, 580),
          ui.Paint()..color = const ui.Color(0xFF22AA66),
        );
      });
      addTearDown(bleed0.dispose);
      addTearDown(bleed1.dispose);

      final bleedSig0 = await PageEdgeSignature.extractFromUiImage(bleed0);
      final bleedSig1 = await PageEdgeSignature.extractFromUiImage(bleed1);

      expect(
        WebtoonStripDetector.detect(
          pageSizes: const {
            0: ui.Size(400, 580),
            1: ui.Size(400, 580),
          },
          edgeSignatures: {0: bleedSig0!, 1: bleedSig1!},
        ),
        isFalse,
      );

      // 额外边界：非法长度字节不抛异常
      expect(
        PageEdgeSignature(
          topRowRgb: Uint8List(3),
          bottomRowRgb: Uint8List(3),
        ),
        isNotNull,
      );
    });
  });
}
