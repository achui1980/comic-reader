import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

/// 将水平条带乱序图像（如 JMC / wu55）还原为正常顺序的 PNG 字节。
///
/// [resolveSegments] 接收解码后原图的像素宽高并返回条带切分数：
/// - 当返回值 `<= 1` 时表示无需重排，直接将解码后的原图导出为 PNG 字节；
/// - 当返回值 `> 1` 时采用与渲染层 `JmcUnscramblePainter` 完全一致的倒序条带映射重绘并导出 PNG。
Future<Uint8List> unscrambleImageBytesToPng(
  Uint8List rawBytes, {
  required int Function(int width, int height) resolveSegments,
}) async {
  final codec = await ui.instantiateImageCodec(rawBytes);
  ui.Image? srcImage;
  ui.Picture? picture;
  ui.Image? outImage;
  try {
    final frame = await codec.getNextFrame();
    srcImage = frame.image;
    final w = srcImage.width;
    final h = srcImage.height;
    final segments = resolveSegments(w, h);

    if (segments <= 1) {
      final data = await srcImage.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) {
        throw StateError('Failed to encode image as PNG');
      }
      return data.buffer.asUint8List();
    }

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final remainder = h % segments;
    final baseStripH = h ~/ segments;
    final paint = Paint()..filterQuality = FilterQuality.medium;

    double dstY = 0;
    for (int i = 0; i < segments; i++) {
      final stripH = (i == 0) ? baseStripH + remainder : baseStripH;
      int srcY = h - baseStripH * (i + 1) - remainder;
      if (i == 0) {
        srcY = h - baseStripH - remainder;
      }
      final srcRect = Rect.fromLTWH(
        0,
        srcY.toDouble(),
        w.toDouble(),
        stripH.toDouble(),
      );
      final dstRect = Rect.fromLTWH(
        0,
        dstY,
        w.toDouble(),
        stripH.toDouble(),
      );
      canvas.drawImageRect(srcImage, srcRect, dstRect, paint);
      dstY += stripH;
    }

    picture = recorder.endRecording();
    outImage = await picture.toImage(w, h);
    final byteData = await outImage.toByteData(format: ui.ImageByteFormat.png);
    if (byteData == null) {
      throw StateError('Failed to encode unscrambled image as PNG');
    }
    return byteData.buffer.asUint8List();
  } finally {
    outImage?.dispose();
    picture?.dispose();
    srcImage?.dispose();
    codec.dispose();
  }
}
