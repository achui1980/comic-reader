import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dio/dio.dart' show ResponseType;
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';

import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/core/utils/image_uri.dart';
import 'package:comic_reader/data/local/chapter_cache_service.dart';
import 'package:comic_reader/data/remote/http_client.dart';
import 'package:comic_reader/data/repositories/fetch_pipeline.dart';
import 'package:comic_reader/data/repositories/hanabi_wasm_unscrambler.dart';
import 'package:comic_reader/data/sources/hanabi_manga.dart';
import 'package:comic_reader/domain/entities/entities.dart';

/// A decoded RGBA bitmap: `bytes` is tightly packed `width * height * 4` bytes.
typedef _Rgba = ({Uint8List bytes, int width, int height});

typedef _EncodedImage = ({
  Uint8List bytes,
  String mimeType,
  String extension,
});

/// 校验花火解密产物字节是否具备最小合法体积（> 64B）且拥有合法 JPEG (`FF D8 FF`)
/// 或 PNG (`89 50 4E 47`) 魔数。
bool isValidHanabiCachedImageBytes(List<int> bytes) {
  if (bytes.length <= 64) return false;
  final isJpeg =
      bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF;
  final isPng =
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47;
  return isJpeg || isPng;
}

/// 快速检查磁盘上的花火解密缓存文件是否完整有效（存在、大小 > 64B、头 4 字节为合法
/// JPEG 或 PNG 魔数，兼容旧版已缓存的 `.png` 与新版 `.jpg`）。
/// 若发现 0 字节、截断或损坏脏文件（含误落盘的未解扰 WebP），自动删除该脏文件并返回 `false`。
Future<bool> validateOrPurgeHanabiCachedFile(File file) async {
  try {
    if (!await file.exists()) return false;
    final length = await file.length();
    if (length <= 64) {
      await _tryDeleteDirtyFile(file);
      return false;
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in file.openRead(0, 4)) {
      builder.add(chunk);
      if (builder.length >= 4) break;
    }
    final header = builder.takeBytes();
    final isJpeg =
        header.length >= 3 &&
        header[0] == 0xFF &&
        header[1] == 0xD8 &&
        header[2] == 0xFF;
    final isPng =
        header.length >= 4 &&
        header[0] == 0x89 &&
        header[1] == 0x50 &&
        header[2] == 0x4E &&
        header[3] == 0x47;
    if (!isJpeg && !isPng) {
      await _tryDeleteDirtyFile(file);
      return false;
    }
    return true;
  } catch (_) {
    await _tryDeleteDirtyFile(file);
    return false;
  }
}

Future<void> _tryDeleteDirtyFile(File file) async {
  try {
    if (await file.exists()) {
      await file.delete();
    }
  } catch (e) {
    debugPrint('[hanabi-cache] 删除损坏缓存文件失败 (${file.path}): $e');
  }
}

/// Downloads a scrambled hanabimanga.com CDN image, unscrambles it via the
/// bundled `reader.wasm` module (see [HanabiWasmUnscrambler]), and returns
/// an image ready for direct rendering.
///
/// Pure-Dart image decode/encode (`package:image`) runs in a background
/// isolate via [Isolate.run] so the UI isolate stays smooth, while the WASM
/// FFI `unscramble` call runs on the isolate owning [_unscrambler].
/// Opaque comic pages are encoded as high-quality JPEG (`quality: 90`, `.jpg`)
/// to cut cache disk footprint by ~80%; pages containing semi-transparent
/// pixels automatically fall back to lossless PNG (`.png`).
class HanabiChapterDecryptor {
  static const int jpegQuality = 90;
  static const List<String> _siblingExtensions = [
    '.jpg',
    '.png',
    '.webp',
    '.gif',
    '.avif',
    '',
  ];

  final HttpClient _httpClient;
  final FetchPipeline _pipeline;
  final HanabiWasmUnscrambler _unscrambler;
  final ChapterCacheService? _cache;

  HanabiChapterDecryptor(
    this._httpClient,
    this._pipeline, [
    HanabiWasmUnscrambler? unscrambler,
    ChapterCacheService? cache,
  ]) : _unscrambler = unscrambler ?? HanabiWasmUnscrambler(),
       _cache = cache {
    _unscrambler.attachFallbackLoader(_downloadWasmViaHttpClient);
  }

  /// 供 `ChapterImagePipeline` 挂载统一的远程 WASM 回退下载闭包。
  void attachWasmFallbackLoader(Future<Uint8List> Function() loader) {
    _unscrambler.attachFallbackLoader(loader);
  }

  Future<Uint8List> _downloadWasmViaHttpClient() async {
    final response = await _httpClient.execute(
      const FetchConfig(
        url: HanabiWasmUnscrambler.remoteWasmUrl,
        responseType: ResponseType.bytes,
      ),
    );
    final data = response.data;
    if (data is Uint8List) return data;
    if (data is List<int>) return Uint8List.fromList(data);
    throw StateError('Unexpected reader.wasm response type: ${data.runtimeType}');
  }

  /// Decrypts [chapterImage] if it is scrambled (`ScrambleType.hanabi`).
  Future<ChapterImage> decrypt(
    ChapterImage chapterImage,
    HanabiManga source, {
    String? mangaId,
    String? chapterId,
    int? imageIndex,
  }) async {
    if (chapterImage.scrambleType != ScrambleType.hanabi) return chapterImage;

    final ticketB64 = chapterImage.hanabiTicket;
    final nonceB64 = chapterImage.hanabiNonce;
    final cols = chapterImage.hanabiCols;
    final rows = chapterImage.hanabiRows;
    if (ticketB64 == null || nonceB64 == null || cols == null || rows == null) {
      return chapterImage;
    }

    final cache = _cache;
    final cacheable =
        !kIsWeb &&
        cache != null &&
        mangaId != null &&
        chapterId != null &&
        imageIndex != null;

    if (cacheable) {
      // 检查已有磁盘缓存（兼容旧版 `.png` 与新版 `.jpg`）；若遇到 0 字节或损坏脏文件，
      // 自动删除并继续走下载解密流程完成自愈。
      for (var guard = 0; guard < _siblingExtensions.length + 2; guard++) {
        final cached = await cache.getImageFile(
          source.id,
          mangaId,
          chapterId,
          imageIndex,
        );
        if (cached == null) break;
        final valid = await validateOrPurgeHanabiCachedFile(File(cached));
        if (valid) {
          return ChapterImage(
            url: Uri.file(cached).toString(),
            scrambleType: ScrambleType.none,
          );
        }
      }
    }

    try {
      var config = _pipeline.mergeHeaders(
        FetchConfig(url: chapterImage.url, responseType: ResponseType.bytes),
        source,
      );
      // Strip web.hanabimanga.com session cookie before hitting cdn.hanabimanga.top.
      final headers = {...config.headers ?? {}}..remove('Cookie');
      config = config.copyWith(headers: headers);
      final response = await _httpClient.execute(config);
      final rawData = response.data;
      final Uint8List scrambledBytes;
      if (rawData is Uint8List) {
        scrambledBytes = rawData;
      } else if (rawData is List<int>) {
        scrambledBytes = Uint8List.fromList(rawData);
      } else {
        return chapterImage.copyWith(decryptFailed: true);
      }

      final decoded = await _decodeToRgba(scrambledBytes);
      if (decoded == null) return chapterImage.copyWith(decryptFailed: true);

      final ticket = base64Decode(ticketB64);
      final nonce = base64Decode(nonceB64);

      final decryptedRgba = await _unscrambler.unscramble(
        decoded.bytes,
        decoded.width,
        decoded.height,
        ticket,
        nonce,
        cols,
        rows,
      );

      final encoded = await _encodeUnscrambled(
        decryptedRgba,
        decoded.width,
        decoded.height,
      );
      if (encoded == null) return chapterImage.copyWith(decryptFailed: true);

      if (cacheable) {
        final savedPath = await _persistDecryptedAtomically(
          cache: cache,
          sourceId: source.id,
          mangaId: mangaId,
          chapterId: chapterId,
          imageIndex: imageIndex,
          encoded: encoded,
        );
        if (savedPath != null) {
          return ChapterImage(
            url: Uri.file(savedPath).toString(),
            scrambleType: ScrambleType.none,
          );
        }
      }

      return ChapterImage(
        url: encodeDataUri(encoded.bytes, encoded.mimeType),
        scrambleType: ScrambleType.none,
      );
    } catch (e) {
      debugPrint('HanabiChapterDecryptor failed: $e');
      return chapterImage.copyWith(decryptFailed: true);
    }
  }

  /// 先写 `.tmp` 临时文件并校验字节长度与 JPEG/PNG 魔数，再 `rename` 原子落盘。
  Future<String?> _persistDecryptedAtomically({
    required ChapterCacheService cache,
    required String sourceId,
    required String mangaId,
    required String chapterId,
    required int imageIndex,
    required _EncodedImage encoded,
  }) async {
    if (!isValidHanabiCachedImageBytes(encoded.bytes)) return null;

    final chapterDirPath = await _resolveChapterCacheDir(
      sourceId: sourceId,
      mangaId: mangaId,
      chapterId: chapterId,
    );

    if (chapterDirPath != null) {
      final dir = Directory(chapterDirPath);
      await dir.create(recursive: true);

      final baseName = imageIndex.toString().padLeft(4, '0');
      final targetPath = '$chapterDirPath/$baseName${encoded.extension}';
      final tmpFile = File(
        '$targetPath.${DateTime.now().microsecondsSinceEpoch}.tmp',
      );
      try {
        await tmpFile.writeAsBytes(encoded.bytes, flush: true);
        final writtenLen = await tmpFile.length();
        if (writtenLen != encoded.bytes.length || writtenLen <= 64) {
          await _tryDeleteDirtyFile(tmpFile);
          return null;
        }
        await tmpFile.rename(targetPath);
      } catch (e) {
        await _tryDeleteDirtyFile(tmpFile);
        rethrow;
      }

      // 清理同页索引下可能残留的其他扩展名旧文件（避免重下后双文件并存）。
      for (final ext in _siblingExtensions) {
        if (ext == encoded.extension) continue;
        final stale = File('$chapterDirPath/$baseName$ext');
        if (await stale.exists()) {
          await _tryDeleteDirtyFile(stale);
        }
      }

      await _updateManifestIfPresent(chapterDirPath, imageIndex);
    }

    var resolved = await cache.getImageFile(
      sourceId,
      mangaId,
      chapterId,
      imageIndex,
    );
    if (resolved == null) {
      // 兼容自定义内存/假桩 ChapterCacheService 子类。
      await cache.saveImage(
        sourceId,
        mangaId,
        chapterId,
        imageIndex,
        encoded.bytes,
        contentType: encoded.mimeType,
        scrambleType: ScrambleType.none,
      );
      resolved = await cache.getImageFile(
        sourceId,
        mangaId,
        chapterId,
        imageIndex,
      );
    }

    if (resolved != null &&
        await validateOrPurgeHanabiCachedFile(File(resolved))) {
      return resolved;
    }
    return null;
  }

  Future<String?> _resolveChapterCacheDir({
    required String sourceId,
    required String mangaId,
    required String chapterId,
  }) async {
    if (kIsWeb) return null;
    try {
      String? basePath = ChapterCacheService.customDownloadDirectory;
      if (basePath == null || basePath.isEmpty) {
        if (Platform.isAndroid) {
          final externalDir = await getExternalStorageDirectory();
          if (externalDir != null) {
            basePath = '${externalDir.path}/chapter_cache';
          }
        }
        if (basePath == null || basePath.isEmpty) {
          final dir = await getApplicationDocumentsDirectory();
          basePath = '${dir.path}/chapter_cache';
        }
      }
      final safeSource = _sanitizeSegment(sourceId);
      final safeManga = _sanitizeSegment(mangaId);
      final safeChapter = _sanitizeSegment(chapterId);
      return '$basePath/$safeSource/$safeManga/$safeChapter';
    } catch (_) {
      return null;
    }
  }

  static String _sanitizeSegment(String input) =>
      input.replaceAll(RegExp(r'[^\w\-.]'), '_');

  Future<void> _updateManifestIfPresent(String dirPath, int index) async {
    final manifestFile = File('$dirPath/.manifest.json');
    File? tmpManifest;
    try {
      Map<String, dynamic> manifest = {};
      if (await manifestFile.exists()) {
        final raw = await manifestFile.readAsString();
        if (raw.trim().isNotEmpty) {
          manifest = jsonDecode(raw) as Map<String, dynamic>;
        }
      }
      final images = (manifest['images'] as Map<String, dynamic>?) ?? {};
      images[index.toString()] = {'scrambleType': ScrambleType.none.name};
      manifest['images'] = images;
      tmpManifest = File(
        '$dirPath/.manifest.json.${DateTime.now().microsecondsSinceEpoch}.tmp',
      );
      await tmpManifest.writeAsString(jsonEncode(manifest), flush: true);
      await tmpManifest.rename(manifestFile.path);
    } catch (_) {
      if (tmpManifest != null) {
        await _tryDeleteDirtyFile(tmpManifest);
      }
    }
  }

  static Future<_Rgba?> _decodeToRgba(Uint8List encoded) {
    if (kIsWeb) return Future.value(_decodeToRgbaSync(encoded));
    return Isolate.run(() => _decodeToRgbaSync(encoded));
  }

  static _Rgba? _decodeToRgbaSync(Uint8List encoded) {
    final decoded = img.decodeImage(encoded);
    if (decoded == null || decoded.width <= 0 || decoded.height <= 0) {
      return null;
    }
    final rgba = decoded.getBytes(order: img.ChannelOrder.rgba);
    return (bytes: rgba, width: decoded.width, height: decoded.height);
  }

  static Future<_EncodedImage?> _encodeUnscrambled(
    Uint8List rgba,
    int width,
    int height,
  ) {
    if (kIsWeb) {
      return Future.value(_encodeUnscrambledSync(rgba, width, height));
    }
    return Isolate.run(() => _encodeUnscrambledSync(rgba, width, height));
  }

  static _EncodedImage? _encodeUnscrambledSync(
    Uint8List rgba,
    int width,
    int height,
  ) {
    final expectedLen = width * height * 4;
    if (width <= 0 || height <= 0 || rgba.length < expectedLen) {
      return null;
    }

    var hasTransparency = false;
    for (var i = 3; i < expectedLen; i += 4) {
      if (rgba[i] < 255) {
        hasTransparency = true;
        break;
      }
    }

    final image = img.Image.fromBytes(
      width: width,
      height: height,
      bytes: rgba.buffer,
      bytesOffset: rgba.offsetInBytes,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    );

    if (hasTransparency) {
      final png = Uint8List.fromList(img.encodePng(image));
      if (!isValidHanabiCachedImageBytes(png)) return null;
      return (bytes: png, mimeType: 'image/png', extension: '.png');
    }

    final jpg = Uint8List.fromList(img.encodeJpg(image, quality: jpegQuality));
    if (!isValidHanabiCachedImageBytes(jpg)) return null;
    return (bytes: jpg, mimeType: 'image/jpeg', extension: '.jpg');
  }
}
