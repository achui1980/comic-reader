import 'dart:typed_data';
import 'dart:ui' show Size;

/// 从图片原始字节头部快速解析宽高（O(1)，无需全图解码）。
///
/// 支持常见漫画图片格式：
/// - PNG (IHDR)
/// - JPEG (SOF0 / SOF1 / SOF2 等帧头段)
/// - GIF (GIF87a / GIF89a 逻辑屏幕描述符)
/// - WebP (VP8 / VP8L / VP8X)
///
/// 若字节不足、已损坏或属于未覆盖的罕见格式，返回 `null`，调用方可回退异步解码器。
Size? tryParseImageDimensions(Uint8List bytes) {
  if (bytes.length < 10) return null;

  // 1. PNG: 89 50 4E 47 0D 0A 1A 0A + length(4) + 'IHDR'(4) + width(4) + height(4)
  if (bytes.length >= 24 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47 &&
      bytes[4] == 0x0D &&
      bytes[5] == 0x0A &&
      bytes[6] == 0x1A &&
      bytes[7] == 0x0A &&
      bytes[12] == 0x49 &&
      bytes[13] == 0x48 &&
      bytes[14] == 0x44 &&
      bytes[15] == 0x52) {
    final width = _readUint32BE(bytes, 16);
    final height = _readUint32BE(bytes, 20);
    if (width > 0 && height > 0) {
      return Size(width.toDouble(), height.toDouble());
    }
    return null;
  }

  // 2. GIF: 'GIF87a' or 'GIF89a'
  if (bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x38 &&
      (bytes[4] == 0x37 || bytes[4] == 0x39) &&
      bytes[5] == 0x61) {
    final width = _readUint16LE(bytes, 6);
    final height = _readUint16LE(bytes, 8);
    if (width > 0 && height > 0) {
      return Size(width.toDouble(), height.toDouble());
    }
    return null;
  }

  // 3. WebP: 'RIFF' .... 'WEBP'
  if (bytes.length >= 16 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    return _parseWebpDimensions(bytes);
  }

  // 4. JPEG: FF D8 ...
  if (bytes[0] == 0xFF && bytes[1] == 0xD8) {
    return _parseJpegDimensions(bytes);
  }

  return null;
}

Size? _parseWebpDimensions(Uint8List bytes) {
  var offset = 12;
  while (offset + 8 <= bytes.length) {
    final c0 = bytes[offset];
    final c1 = bytes[offset + 1];
    final c2 = bytes[offset + 2];
    final c3 = bytes[offset + 3];
    final chunkSize = _readUint32LE(bytes, offset + 4);
    final payloadOffset = offset + 8;

    // 'VP8 ' (lossy)
    if (c0 == 0x56 && c1 == 0x50 && c2 == 0x38 && c3 == 0x20) {
      if (chunkSize < 10 || payloadOffset + 10 > bytes.length) return null;
      // Keyframe start code: 9D 01 2A at payload[3..5]
      if (bytes[payloadOffset + 3] != 0x9D ||
          bytes[payloadOffset + 4] != 0x01 ||
          bytes[payloadOffset + 5] != 0x2A) {
        return null;
      }
      final width = _readUint16LE(bytes, payloadOffset + 6) & 0x3FFF;
      final height = _readUint16LE(bytes, payloadOffset + 8) & 0x3FFF;
      if (width > 0 && height > 0) {
        return Size(width.toDouble(), height.toDouble());
      }
      return null;
    }

    // 'VP8L' (lossless)
    if (c0 == 0x56 && c1 == 0x50 && c2 == 0x38 && c3 == 0x4C) {
      if (chunkSize < 5 || payloadOffset + 5 > bytes.length) return null;
      if (bytes[payloadOffset] != 0x2F) return null;
      final b1 = bytes[payloadOffset + 1];
      final b2 = bytes[payloadOffset + 2];
      final b3 = bytes[payloadOffset + 3];
      final b4 = bytes[payloadOffset + 4];
      final bits = b1 | (b2 << 8) | (b3 << 16) | (b4 << 24);
      final width = (bits & 0x3FFF) + 1;
      final height = ((bits >> 14) & 0x3FFF) + 1;
      if (width > 0 && height > 0) {
        return Size(width.toDouble(), height.toDouble());
      }
      return null;
    }

    // 'VP8X' (extended)
    if (c0 == 0x56 && c1 == 0x50 && c2 == 0x38 && c3 == 0x58) {
      if (chunkSize < 10 || payloadOffset + 10 > bytes.length) return null;
      final widthMinusOne = bytes[payloadOffset + 4] |
          (bytes[payloadOffset + 5] << 8) |
          (bytes[payloadOffset + 6] << 16);
      final heightMinusOne = bytes[payloadOffset + 7] |
          (bytes[payloadOffset + 8] << 8) |
          (bytes[payloadOffset + 9] << 16);
      final width = widthMinusOne + 1;
      final height = heightMinusOne + 1;
      if (width > 0 && height > 0) {
        return Size(width.toDouble(), height.toDouble());
      }
      return null;
    }

    // RIFF chunks are padded to even byte boundaries.
    final paddedSize = chunkSize + (chunkSize.isOdd ? 1 : 0);
    if (paddedSize < 0) return null;
    final nextOffset = payloadOffset + paddedSize;
    if (nextOffset <= offset) return null;
    offset = nextOffset;
  }
  return null;
}

Size? _parseJpegDimensions(Uint8List bytes) {
  var offset = 2;
  final length = bytes.length;
  while (offset < length) {
    // Advance to next 0xFF marker prefix.
    while (offset < length && bytes[offset] != 0xFF) {
      offset++;
    }
    // Skip any 0xFF fill bytes.
    while (offset < length && bytes[offset] == 0xFF) {
      offset++;
    }
    if (offset >= length) return null;

    final marker = bytes[offset++];
    // Byte-stuffed 0x00, TEM (0x01), RST0..RST7 (0xD0..0xD7), SOI (0xD8) carry no length.
    if (marker == 0x00 ||
        marker == 0x01 ||
        (marker >= 0xD0 && marker <= 0xD8)) {
      continue;
    }
    // EOI (0xD9) or SOS (0xDA, start of entropy-coded scan): frame header won't follow.
    if (marker == 0xD9 || marker == 0xDA) {
      return null;
    }

    if (offset + 2 > length) return null;
    final segmentLength = _readUint16BE(bytes, offset);
    if (segmentLength < 2) return null;

    if (_isJpegSofMarker(marker)) {
      if (segmentLength < 7 || offset + 7 > length) return null;
      final height = _readUint16BE(bytes, offset + 3);
      final width = _readUint16BE(bytes, offset + 5);
      if (width > 0 && height > 0) {
        return Size(width.toDouble(), height.toDouble());
      }
      return null;
    }

    offset += segmentLength;
  }
  return null;
}

bool _isJpegSofMarker(int marker) {
  // C0..CF except C4 (DHT), C8 (JPG), CC (DAC) are all SOFn markers.
  return marker >= 0xC0 &&
      marker <= 0xCF &&
      marker != 0xC4 &&
      marker != 0xC8 &&
      marker != 0xCC;
}

int _readUint16BE(Uint8List b, int offset) => (b[offset] << 8) | b[offset + 1];

int _readUint16LE(Uint8List b, int offset) => b[offset] | (b[offset + 1] << 8);

int _readUint32BE(Uint8List b, int offset) =>
    ((b[offset] << 24) >>> 0) |
    (b[offset + 1] << 16) |
    (b[offset + 2] << 8) |
    b[offset + 3];

int _readUint32LE(Uint8List b, int offset) =>
    b[offset] |
    (b[offset + 1] << 8) |
    (b[offset + 2] << 16) |
    ((b[offset + 3] << 24) >>> 0);
