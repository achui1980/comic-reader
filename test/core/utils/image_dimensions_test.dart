import 'dart:typed_data';
import 'dart:ui' show Size;

import 'package:comic_reader/core/utils/image_dimensions.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  group('tryParseImageDimensions', () {
    test('parses PNG IHDR dimensions', () {
      final realPng = Uint8List.fromList(
        img.encodePng(img.Image(width: 720, height: 4096)),
      );
      expect(tryParseImageDimensions(realPng), const Size(720, 4096));
    });

    test('parses JPEG baseline (SOF0) and progressive (SOF2) dimensions', () {
      final realJpg = Uint8List.fromList(
        img.encodeJpg(img.Image(width: 1080, height: 1920)),
      );
      expect(tryParseImageDimensions(realJpg), const Size(1080, 1920));

      // Synthetic progressive JPEG (SOF2 = 0xC2) preceded by APP0, 0xFF padding, and DHT (0xC4)
      final sof2Jpg = Uint8List.fromList([
        0xFF, 0xD8, // SOI
        // APP0 segment (length 6)
        0xFF, 0xE0, 0x00, 0x06, 0x4A, 0x46, 0x49, 0x46,
        // DHT segment (0xC4 must NOT be mistaken for SOF, length 5)
        0xFF, 0xFF, 0xC4, 0x00, 0x05, 0x01, 0x02, 0x03,
        // SOF2 segment (0xC2): length=11, precision=8, height=5600 (0x15E0), width=800 (0x0320)
        0xFF, 0xC2, 0x00, 0x0B, 0x08, 0x15, 0xE0, 0x03, 0x20, 0x01, 0x01, 0x11, 0x00,
      ]);
      expect(tryParseImageDimensions(sof2Jpg), const Size(800, 5600));

      // SOF1 (0xC1): height=1200 (0x04B0), width=900 (0x0384)
      final sof1Jpg = Uint8List.fromList([
        0xFF, 0xD8,
        0xFF, 0xC1, 0x00, 0x09, 0x08, 0x04, 0xB0, 0x03, 0x84, 0x00, 0x00,
      ]);
      expect(tryParseImageDimensions(sof1Jpg), const Size(900, 1200));
    });

    test('parses GIF87a and GIF89a headers', () {
      final realGif = Uint8List.fromList(
        img.encodeGif(img.Image(width: 640, height: 480)),
      );
      expect(tryParseImageDimensions(realGif), const Size(640, 480));

      // GIF87a header: width=320 (0x0140 LE -> 40 01), height=240 (0x00F0 LE -> F0 00)
      final gif87a = Uint8List.fromList([
        0x47, 0x49, 0x46, 0x38, 0x37, 0x61, 0x40, 0x01, 0xF0, 0x00,
      ]);
      expect(tryParseImageDimensions(gif87a), const Size(320, 240));
    });

    test('parses WebP VP8 (lossy) chunk header', () {
      // Width = 1024 (0x0400), Height = 3200 (0x0C80) with upper scale bits set
      final vp8 = Uint8List.fromList([
        // 'RIFF' + size + 'WEBP'
        0x52, 0x49, 0x46, 0x46, 22, 0, 0, 0, 0x57, 0x45, 0x42, 0x50,
        // 'VP8 ' + chunkSize=10
        0x56, 0x50, 0x38, 0x20, 10, 0, 0, 0,
        // frame tag (3 bytes) + start code (9D 01 2A) + width LE + height LE
        0x00, 0x00, 0x00, 0x9D, 0x01, 0x2A, 0x00, 0x44, 0x80, 0x8C,
      ]);
      expect(tryParseImageDimensions(vp8), const Size(1024, 3200));
    });

    test('parses WebP VP8L (lossless) chunk header', () {
      // VP8L: widthMinusOne = 799 (800px), heightMinusOne = 2399 (2400px)
      const wMinus1 = 800 - 1;
      const hMinus1 = 2400 - 1;
      const packed = (wMinus1 & 0x3FFF) | ((hMinus1 & 0x3FFF) << 14);
      final vp8l = Uint8List.fromList([
        0x52, 0x49, 0x46, 0x46, 17, 0, 0, 0, 0x57, 0x45, 0x42, 0x50,
        // 'VP8L' + chunkSize=5
        0x56, 0x50, 0x38, 0x4C, 5, 0, 0, 0,
        // signature 0x2F + 4 packed bytes LE
        0x2F,
        packed & 0xFF,
        (packed >> 8) & 0xFF,
        (packed >> 16) & 0xFF,
        (packed >> 24) & 0xFF,
      ]);
      expect(tryParseImageDimensions(vp8l), const Size(800, 2400));
    });

    test('parses WebP VP8X (extended) chunk header even after odd-sized chunk', () {
      // VP8X: width = 1200 (minus 1 = 1199 = 0x0004AF), height = 8500 (minus 1 = 8499 = 0x002133)
      final vp8x = Uint8List.fromList([
        0x52, 0x49, 0x46, 0x46, 30, 0, 0, 0, 0x57, 0x45, 0x42, 0x50,
        // Preceding odd-sized 'JUNK' chunk of length 3 (+ 1 pad byte)
        0x4A, 0x55, 0x4E, 0x4B, 3, 0, 0, 0, 0xAA, 0xBB, 0xCC, 0x00,
        // 'VP8X' + chunkSize=10
        0x56, 0x50, 0x38, 0x58, 10, 0, 0, 0,
        // flags(1) + reserved(3) + widthMinusOne(3 LE) + heightMinusOne(3 LE)
        0x00, 0x00, 0x00, 0x00,
        0xAF, 0x04, 0x00,
        0x33, 0x21, 0x00,
      ]);
      expect(tryParseImageDimensions(vp8x), const Size(1200, 8500));
    });

    test('returns null for empty, truncated, corrupt, or unknown formats', () {
      expect(tryParseImageDimensions(Uint8List(0)), isNull);
      expect(tryParseImageDimensions(Uint8List.fromList([1, 2, 3])), isNull);
      // Truncated PNG (< 24 bytes)
      expect(
        tryParseImageDimensions(
          Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13]),
        ),
        isNull,
      );
      // JPEG hitting EOI before any SOF
      expect(
        tryParseImageDimensions(
          Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9, 0, 0, 0, 0, 0, 0]),
        ),
        isNull,
      );
      // Unknown format header (e.g. BMP 'BM')
      expect(
        tryParseImageDimensions(
          Uint8List.fromList([0x42, 0x4D, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        ),
        isNull,
      );
    });
  });
}
