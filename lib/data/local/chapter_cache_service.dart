import 'dart:async';
import 'dart:io';

import 'package:comic_reader/core/utils/image_proxy.dart';
import 'package:comic_reader/core/utils/image_response_decoder.dart';
import 'package:comic_reader/core/utils/image_uri.dart';
import 'package:comic_reader/data/sources/source_image_transform.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';

import 'chapter_scramble_manifest.dart';

export 'chapter_scramble_manifest.dart' show resolveScrambleFromManifest;
export 'download_directory_bookmark.dart';

final _log = Logger('ChapterCacheService');

/// Whitelist of file extensions allowed for cached page images (`''` = none).
///
/// Shared by [ChapterCacheService.getImageFile], resumable skip-existing checks
/// in [ChapterCacheService.downloadChapter], and `file://` extension
/// normalization so cached files are always discoverable offline.
const List<String> _knownImageExtensions = [
  '.jpg',
  '.png',
  '.webp',
  '.gif',
  '.avif',
  '',
];

String _normalizeCacheExtension(String ext) =>
    _knownImageExtensions.contains(ext) ? ext : '';

/// Result of a [ChapterCacheService.downloadChapter] call.
///
/// - [cancelled]: `true` when aborted via [CancelToken] on an HTTP request.
///   Note that non-HTTP URIs seeing an already-cancelled token record into
///   [failedImageIndexes] so partial non-HTTP chapters are never mistaken for
///   completed downloads.
/// - [completedImages]: count of images successfully saved or already cached.
/// - [failedImageIndexes]: sorted indexes of images that exhausted retries,
///   failed non-HTTP persistence, were flagged `decryptFailed`, or were skipped
///   due to cancellation on a non-HTTP URI.
class ChapterDownloadResult {
  final bool cancelled;
  final int completedImages;
  final List<int> failedImageIndexes;

  const ChapterDownloadResult({
    required this.cancelled,
    required this.completedImages,
    required this.failedImageIndexes,
  });
}

/// Manages local caching and downloading of chapter images.
/// On web: all methods are no-ops (web uses online-only browsing).
/// On native: stores images as files under `chapter_cache/` (or
/// [customDownloadDirectory] when set).
class ChapterCacheService {
  static const int _maxConcurrentImagesPerChapter = 4;
  static const int _maxImageRetries = 2;

  final Dio _dio;
  final bool _forceAndroidPathForTest;
  final ChapterScrambleManifestStore _manifestStore =
      ChapterScrambleManifestStore();

  /// Optional runtime override for the base download/cache directory.
  /// Checked fresh on every [_cachePath] access so changes take effect
  /// immediately without being masked by [_resolvedPlatformPath].
  static String? customDownloadDirectory;

  String? _resolvedPlatformPath;

  ChapterCacheService({Dio? dio, bool forceAndroidPathForTest = false})
      : _dio = dio ?? Dio(),
        _forceAndroidPathForTest = forceAndroidPathForTest {
    _dio.options.connectTimeout = const Duration(seconds: 30);
    _dio.options.receiveTimeout = const Duration(seconds: 60);
    _dio.options.responseType = ResponseType.bytes;
  }

  Future<String> get _cachePath async {
    if (kIsWeb) return '';
    if (customDownloadDirectory != null) return customDownloadDirectory!;
    if (_resolvedPlatformPath != null) return _resolvedPlatformPath!;
    if (Platform.isAndroid || _forceAndroidPathForTest) {
      final externalDir = await getExternalStorageDirectory();
      if (externalDir != null) {
        return _resolvedPlatformPath = '${externalDir.path}/chapter_cache';
      }
    }
    final dir = await getApplicationDocumentsDirectory();
    return _resolvedPlatformPath = '${dir.path}/chapter_cache';
  }

  String _chapterDir(
    String basePath,
    String sourceId,
    String mangaId,
    String chapterId,
  ) {
    final safeSource = sourceId.replaceAll(RegExp(r'[^\w\-.]'), '_');
    final safeManga = mangaId.replaceAll(RegExp(r'[^\w\-.]'), '_');
    final safeChapter = chapterId.replaceAll(RegExp(r'[^\w\-.]'), '_');
    return '$basePath/$safeSource/$safeManga/$safeChapter';
  }

  /// Returns the cached image file path for [index] if present, or `null`.
  Future<String?> getImageFile(
    String sourceId,
    String mangaId,
    String chapterId,
    int index,
  ) async {
    if (kIsWeb) return null;
    final base = await _cachePath;
    final dir = _chapterDir(base, sourceId, mangaId, chapterId);
    final baseName = index.toString().padLeft(4, '0');
    for (final ext in _knownImageExtensions) {
      final file = File('$dir/$baseName$ext');
      if (await file.exists()) {
        return file.path;
      }
    }
    return null;
  }

  /// Saves image [bytes] to local cache, optionally recording scramble metadata
  /// in the chapter's `.manifest.json` when [scrambleType] is non-null.
  Future<void> saveImage(
    String sourceId,
    String mangaId,
    String chapterId,
    int index,
    Uint8List bytes, {
    String? contentType,
    ScrambleType? scrambleType,
    int? scrambleId,
  }) async {
    if (kIsWeb) return;
    final base = await _cachePath;
    final dir = _chapterDir(base, sourceId, mangaId, chapterId);
    final directory = Directory(dir);
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    final ext = _extensionFromContentType(contentType);
    final file = File('$dir/${index.toString().padLeft(4, '0')}$ext');
    await file.writeAsBytes(bytes);
    if (scrambleType != null) {
      await _manifestStore.writeEntry(dir, index, scrambleType, scrambleId);
    }
  }

  /// Reads the scramble manifest for this chapter, or `null` if absent/invalid.
  Future<Map<String, dynamic>?> readScrambleManifest(
    String sourceId,
    String mangaId,
    String chapterId,
  ) async {
    if (kIsWeb) return null;
    final base = await _cachePath;
    final dir = _chapterDir(base, sourceId, mangaId, chapterId);
    return _manifestStore.readManifest(dir);
  }

  String _extensionFromContentType(String? contentType) {
    if (contentType == null) return '.jpg';
    if (contentType.contains('png')) return '.png';
    if (contentType.contains('webp')) return '.webp';
    if (contentType.contains('gif')) return '.gif';
    if (contentType.contains('avif')) return '.avif';
    return '.jpg';
  }

  /// Checks if an entire chapter has at least [totalImages] cached page files.
  Future<bool> isChapterCached(
    String sourceId,
    String mangaId,
    String chapterId,
    int totalImages,
  ) async {
    if (kIsWeb) return false;
    final base = await _cachePath;
    final dir = _chapterDir(base, sourceId, mangaId, chapterId);
    final directory = Directory(dir);
    if (!await directory.exists()) return false;
    var count = 0;
    await for (final entity in directory.list()) {
      if (entity is File && !isManifestFileName(entity.path)) count++;
    }
    return count >= totalImages;
  }

  /// Downloads all [images] of a chapter up to [_maxConcurrentImagesPerChapter]
  /// at a time with per-image retry and resumable index skipping.
  Future<ChapterDownloadResult> downloadChapter({
    required String sourceId,
    required String mangaId,
    required String chapterId,
    required List<ChapterImage> images,
    void Function(int completed, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {
    if (kIsWeb) {
      return ChapterDownloadResult(
        cancelled: false,
        completedImages: 0,
        failedImageIndexes: List.generate(images.length, (i) => i),
      );
    }

    final base = await _cachePath;
    final dir = _chapterDir(base, sourceId, mangaId, chapterId);
    await Directory(dir).create(recursive: true);

    int completed = 0;
    final failedIndexes = <int>{};

    Future<void> downloadOne(int i) async {
      final baseName = i.toString().padLeft(4, '0');

      for (final ext in _knownImageExtensions) {
        if (await File('$dir/$baseName$ext').exists()) {
          await _manifestStore.writeEntry(
            dir,
            i,
            images[i].scrambleType,
            images[i].scrambleId,
          );
          completed++;
          onProgress?.call(completed, images.length);
          return;
        }
      }

      final image = images[i];
      if (image.decryptFailed) {
        _log.warning(
          'Skipping image $i of $sourceId/$mangaId/$chapterId: '
          'decryption failed upstream',
        );
        failedIndexes.add(i);
        onProgress?.call(completed, images.length);
        return;
      }

      final kind = classifyImageUri(image.url);
      if (kind != ImageUriKind.http) {
        if (cancelToken?.isCancelled ?? false) {
          failedIndexes.add(i);
          onProgress?.call(completed, images.length);
          return;
        }

        try {
          switch (kind) {
            case ImageUriKind.data:
              final bytes = decodeDataUri(image.url);
              await saveImage(
                sourceId,
                mangaId,
                chapterId,
                i,
                bytes,
                contentType: mimeTypeFromDataUri(image.url),
                scrambleType: image.scrambleType,
                scrambleId: image.scrambleId,
              );
            case ImageUriKind.file:
              final srcPath = filePathFromUri(image.url);
              final srcFile = File(srcPath);
              if (!await srcFile.exists()) {
                throw FileSystemException('Source file missing', srcPath);
              }
              if (!srcPath.startsWith('$dir/')) {
                final dotIdx = srcPath.lastIndexOf('.');
                final slashIdx = srcPath.lastIndexOf('/');
                final rawExt =
                    (dotIdx > slashIdx) ? srcPath.substring(dotIdx) : '';
                final ext = _normalizeCacheExtension(rawExt);
                await srcFile.copy('$dir/$baseName$ext');
              }
              await _manifestStore.writeEntry(
                dir,
                i,
                image.scrambleType,
                image.scrambleId,
              );
            case ImageUriKind.empty:
              throw const FormatException('Empty image url');
            case ImageUriKind.http:
              break;
          }
          completed++;
          onProgress?.call(completed, images.length);
        } catch (e) {
          _log.warning(
            'Failed to persist non-http image $i of '
            '$sourceId/$mangaId/$chapterId: $e',
          );
          failedIndexes.add(i);
          onProgress?.call(completed, images.length);
        }
        return;
      }

      var attempt = 0;
      while (true) {
        try {
          final response = await _dio.get<List<int>>(
            ImageProxy.url(images[i].url),
            options: Options(
              headers: images[i].headers,
              responseType: ResponseType.bytes,
            ),
            cancelToken: cancelToken,
          );
          if (response.data != null) {
            final contentType = response.headers.value('content-type');
            final bytes = applySourceImageTransform(
              decodeImageResponseBytes(
                Uint8List.fromList(response.data as List<int>),
                images[i].responseEncoding,
              ),
              sourceId,
            );
            await saveImage(
              sourceId,
              mangaId,
              chapterId,
              i,
              bytes,
              contentType: contentType,
              scrambleType: images[i].scrambleType,
              scrambleId: images[i].scrambleId,
            );
          }
          completed++;
          onProgress?.call(completed, images.length);
          return;
        } on DioException catch (e) {
          if (e.type == DioExceptionType.cancel) {
            rethrow;
          }
          attempt++;
          if (attempt > _maxImageRetries) {
            failedIndexes.add(i);
            onProgress?.call(completed, images.length);
            return;
          }
        }
      }
    }

    try {
      for (
        var start = 0;
        start < images.length;
        start += _maxConcurrentImagesPerChapter
      ) {
        final end = (start + _maxConcurrentImagesPerChapter).clamp(
          0,
          images.length,
        );
        await Future.wait([for (var i = start; i < end; i++) downloadOne(i)]);
      }
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) {
        return ChapterDownloadResult(
          cancelled: true,
          completedImages: completed,
          failedImageIndexes: failedIndexes.toList()..sort(),
        );
      }
      rethrow;
    }

    return ChapterDownloadResult(
      cancelled: false,
      completedImages: completed,
      failedImageIndexes: failedIndexes.toList()..sort(),
    );
  }

  /// Deletes cached images and manifest state for a specific chapter.
  Future<void> deleteChapter(
    String sourceId,
    String mangaId,
    String chapterId,
  ) async {
    if (kIsWeb) return;
    final base = await _cachePath;
    final dir = _chapterDir(base, sourceId, mangaId, chapterId);
    _manifestStore.evict(dir);
    final directory = Directory(dir);
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }

  /// Gets total cache size in bytes across all chapters.
  Future<int> getCacheSize() async {
    if (kIsWeb) return 0;
    final base = await _cachePath;
    final directory = Directory(base);
    if (!await directory.exists()) return 0;

    int totalSize = 0;
    await for (final entity in directory.list(recursive: true)) {
      if (entity is File) {
        totalSize += await entity.length();
      }
    }
    return totalSize;
  }

  /// Clears all cached chapter images and manifests.
  Future<void> clearCache() async {
    if (kIsWeb) return;
    _manifestStore.clear();
    final base = await _cachePath;
    final directory = Directory(base);
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }
}
