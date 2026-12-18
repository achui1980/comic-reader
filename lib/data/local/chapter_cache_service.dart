import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';
import 'package:dio/dio.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/core/utils/image_proxy.dart';
import 'package:comic_reader/core/utils/image_response_decoder.dart';
import 'package:comic_reader/core/utils/image_uri.dart';
import 'package:comic_reader/data/sources/source_image_transform.dart';

final _log = Logger('ChapterCacheService');

/// Filename used for the per-chapter scramble manifest written alongside
/// the numbered image files (see [ChapterCacheService.saveImage] /
/// [ChapterCacheService.downloadChapter] / [ChapterCacheService.
/// readScrambleManifest]). Dot-prefixed so directory scans that only look
/// for known image extensions (e.g. [ChapterCacheService.getImageFile])
/// never mistake it for a page image; [ChapterCacheService.isChapterCached]
/// explicitly excludes it as well (see [_isManifestFileName]).
const String _scrambleManifestFileName = '.manifest.json';

bool _isManifestFileName(String path) =>
    path.endsWith('/$_scrambleManifestFileName') ||
    path == _scrambleManifestFileName;

/// 缓存页图文件名允许出现的扩展名白名单（`''` = 无扩展名）。
///
/// 这是一份**共享真相源**，被三处使用，三处必须一致：
/// - [ChapterCacheService.getImageFile] 按 `$index$ext` 逐个探测
/// - `downloadChapter` 的 skip-existing 循环（可续传下载的基础）同样探测
/// - `downloadChapter` 的 `file://` 分支拿源文件扩展名时，用它做**校验**：
///   白名单之外的扩展名（`.jpeg` / `.PNG` / 将来某个源产出的别的格式）拷进来
///   之后，上面两处都探测不到 → `getImageFile` 返 null（离线阅读回落网络）、
///   skip-existing 也找不到（重下每次都重拷），而 `isChapterCached` 数的是
///   目录里的文件个数、会返 true，于是 UI 显示「已下载」但离线打不开。
///   因此非白名单扩展名一律回落成 `''`（见 `_normalizeCacheExtension`）。
///
/// 注意 `_extensionFromContentType` 的返回值必须是这个白名单的子集，否则
/// `saveImage` 写出来的文件同样会对 `getImageFile` 隐形。
const List<String> _knownImageExtensions = [
  '.jpg',
  '.png',
  '.webp',
  '.gif',
  '.avif',
  '',
];

/// 把外部来源的扩展名收敛到 [_knownImageExtensions] 内。
///
/// 白名单外的一律返回 `''`（无扩展名）而不是猜一个 `.jpg`：`''` 本身就是
/// 白名单成员（文件依然能被探测到），而且不会在磁盘上对字节内容撒谎。
String _normalizeCacheExtension(String ext) =>
    _knownImageExtensions.contains(ext) ? ext : '';

/// Resolves the effective scramble info for [original] at [index], using
/// [manifest] (as returned by [ChapterCacheService.readScrambleManifest])
/// when it has an entry for that index, falling back to [original]'s own
/// (live-derived) `scrambleType`/`scrambleId` otherwise.
///
/// This is the pure decision function behind the reader's local-cached-
/// file render path: a previously-downloaded chapter's manifest records
/// the scramble threshold that was accurate at *download* time, which may
/// disagree with a fresh (possibly stale) live re-derivation. See
/// `manga_image.dart`'s local-file branch for the caller.
///
/// - `manifest == null` (chapter was never downloaded via a manifest-aware
///   path, or predates this feature): returns [original] unchanged.
/// - No entry for [index] in [manifest]: returns [original] unchanged.
/// - Entry present but its `scrambleType` string doesn't match any
///   [ScrambleType] value (defensive, e.g. manifest written by a future
///   app version with a new scramble type): falls back to [original]
///   .scrambleType rather than throwing.
ChapterImage resolveScrambleFromManifest(
  ChapterImage original,
  Map<String, dynamic>? manifest,
  int index,
) {
  if (manifest == null) return original;
  final key = index.toString().padLeft(4, '0');
  final entry = manifest[key];
  if (entry is! Map) return original;
  final rawType = entry['scrambleType'];
  ScrambleType? parsedType;
  if (rawType is String) {
    for (final t in ScrambleType.values) {
      if (t.name == rawType) {
        parsedType = t;
        break;
      }
    }
  }
  // Unrecognized/missing scrambleType: treat the whole entry as unusable
  // and fall back to the original image entirely (including its own
  // scrambleId), rather than mixing a fallback type with a manifest-
  // sourced scrambleId that was never validated against it.
  if (parsedType == null) return original;
  final rawScrambleId = entry['scrambleId'];
  final scrambleId = rawScrambleId is int ? rawScrambleId : null;
  return ChapterImage(
    url: original.url,
    scrambleType: parsedType,
    responseEncoding: original.responseEncoding,
    headers: original.headers,
    scrambleId: scrambleId,
    wu55BookId: original.wu55BookId,
    wu55PageNumber: original.wu55PageNumber,
  );
}

/// MethodChannel bridging to `macos/Runner/DownloadDirectoryBookmark.swift`.
///
/// Used to persist/resolve a macOS App Sandbox security-scoped bookmark for
/// a user-chosen custom download directory (see [ChapterCacheService.
/// customDownloadDirectory]). Without this, a directory granted via
/// `FilePicker.platform.getDirectoryPath()` is only writable for the
/// current process lifetime; after the app is quit and relaunched, writes
/// to that path fail with a sandbox permission error in a signed Release
/// build.
const MethodChannel _downloadBookmarkChannel = MethodChannel(
  'com.comicreader.comicReader/download_bookmark',
);

/// Test-only override for the platform check used by
/// [saveDownloadDirectoryBookmark] and [resolveDownloadDirectoryBookmark].
/// When non-null, takes priority over the real [Platform.isMacOS], letting
/// tests exercise both the macOS and non-macOS code paths regardless of
/// the OS actually running the test suite. Mirrors the existing
/// [ChapterCacheService.customDownloadDirectory] testing-override pattern
/// in this file. Must be reset to `null` by tests (e.g. in `tearDown`).
@visibleForTesting
bool? debugIsMacOSOverrideForTest;

bool get _isMacOSForBookmark =>
    debugIsMacOSOverrideForTest ?? Platform.isMacOS;

/// Persists a security-scoped bookmark for [path] so it remains writable
/// (via [resolveDownloadDirectoryBookmark]) after the app is relaunched.
///
/// No-op (returns `true` immediately) on any platform other than macOS
/// (App Sandbox / security-scoped bookmarks are a macOS-only concept;
/// other platforms don't need this).
///
/// Returns `true` if the bookmark was saved (or the call was a no-op),
/// `false` if the native side threw (e.g. `url.bookmarkData()` failing on
/// an invalid path or a revoked sandbox extension surfaces as a
/// [PlatformException] on the Dart side). The exception is caught and
/// logged here rather than rethrown, so callers are never forced to
/// handle it, but can still react to the failure via the return value.
Future<bool> saveDownloadDirectoryBookmark(String path) async {
  if (!_isMacOSForBookmark) return true;
  try {
    await _downloadBookmarkChannel.invokeMethod('saveBookmark', {
      'path': path,
    });
    return true;
  } catch (e, stack) {
    _log.warning('Failed to save download directory bookmark: $e', e, stack);
    return false;
  }
}

/// Resolves the previously-saved security-scoped bookmark and starts
/// accessing it, returning the resolved directory path, or `null` if no
/// bookmark has been saved yet or resolution failed.
///
/// No-op (returns `null` immediately) on any platform other than macOS.
Future<String?> resolveDownloadDirectoryBookmark() async {
  if (!_isMacOSForBookmark) return null;
  return _downloadBookmarkChannel.invokeMethod<String>('resolveBookmark');
}

/// Result of a [ChapterCacheService.downloadChapter] call.
///
/// - [cancelled]: `true` if the download was aborted via [CancelToken]
///   cancellation before every image was attempted. When `true`,
///   [completedImages] and [failedImageIndexes] only reflect the images
///   that were already processed or already given up on by the time
///   cancellation took effect; images the scheduler never reached are
///   counted in neither.
///   **`cancelled == true` does NOT imply [failedImageIndexes] is empty.**
///   In a chapter that mixes http and non-http URIs, the http images
///   report cancellation as a `DioException` (which is what sets this
///   flag), while non-http images that saw the already-cancelled token
///   were recorded as failed instead (source 2 below). So the two signals
///   can be true at once, and a consumer that branches on `cancelled`
///   first (as `download_manager.dart` does, mapping it to `paused`) will
///   silently ignore a non-empty [failedImageIndexes] in that case.
/// - [completedImages]: the count of images that were **successfully**
///   downloaded (or already present on disk from a previous run). This
///   does NOT include images given up on for any reason. In the
///   non-cancelled case,
///   `completedImages == images.length - failedImageIndexes.length`.
///   When [cancelled] is `true` that identity does not hold: the sum of
///   the two can be less than `images.length`.
/// - [failedImageIndexes]: sorted indexes of images that were given up on.
///   The list has two sources that callers **cannot** tell apart from it:
///   1. **http URIs that failed every attempt** — 1 initial attempt plus
///      retries, up to [ChapterCacheService]'s internal max retry count.
///   2. **non-http URIs (`data:`, `file://`) and pre-download rejections,
///      given up on after one or zero attempts with no retry** — an image
///      flagged [ChapterImage.decryptFailed] (refused before any write,
///      zero attempts); an empty url; a malformed `data:` payload or a
///      missing `file://` source (one attempt); and any image whose turn
///      came up when the [CancelToken] was already cancelled (zero
///      attempts, and the case that can coexist with [cancelled]).
///   Two consequences for consumers: a non-empty list does **not** imply
///   the network was ever reached, and "N images failed" UI text (e.g.
///   `download_drawer.dart`) may be counting images that were deliberately
///   skipped or cancelled rather than genuinely attempted and failed.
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
/// On native: stores images as files under appDocDir/chapter_cache/.
class ChapterCacheService {
  static const int _maxConcurrentImagesPerChapter = 4;
  static const int _maxImageRetries = 2;
  static const int _maxManifestCacheEntries = 20;

  final Dio _dio;
  final bool _forceAndroidPathForTest;

  /// 章节级 `.manifest.json` 内存缓存（LRU，最多保留最近 [_maxManifestCacheEntries] 个章节），
  /// 避免同一章数十至上百张 [MangaImage] 各自重复读盘与 `jsonDecode`。
  final LinkedHashMap<String, Map<String, dynamic>?> _manifestCache =
      LinkedHashMap<String, Map<String, dynamic>?>();
  final Map<String, Future<Map<String, dynamic>?>> _manifestReadInFlight = {};

  void _putManifestCache(String dir, Map<String, dynamic>? manifest) {
    _manifestCache.remove(dir);
    _manifestCache[dir] =
        manifest == null ? null : Map<String, dynamic>.unmodifiable(manifest);
    while (_manifestCache.length > _maxManifestCacheEntries) {
      _manifestCache.remove(_manifestCache.keys.first);
    }
  }

  /// Optional override for the base cache directory, settable at runtime
  /// (e.g. by a user-facing "change download location" setting). When set,
  /// it takes priority over both the Android external-storage path and the
  /// default application-documents path. Declared here for Task 9's
  /// `_cachePath` ordering; consumed by a later settings feature.
  static String? customDownloadDirectory;

  /// Memoized platform-resolved cache path (Android external-storage-or-
  /// fallback, or the default application-documents path). Safe to cache
  /// for the lifetime of this instance because the OS-level answer to
  /// "what is my documents/external directory" never changes once the app
  /// is running. Deliberately does NOT cache [customDownloadDirectory],
  /// which is re-checked fresh on every `_cachePath` call so a future
  /// runtime change to it takes effect immediately.
  String? _resolvedPlatformPath;

  /// Serializes read-modify-write access to each chapter's scramble
  /// manifest file, keyed by chapter directory path. Needed because
  /// [downloadChapter] downloads up to [_maxConcurrentImagesPerChapter]
  /// images concurrently (each wanting to record its own manifest entry),
  /// and the reader's own prefetch (`manga_image_loader.dart`'s
  /// `loadAndCacheImageBytes`, via [saveImage]) can likewise fire multiple
  /// concurrent saves for the same chapter. Without this, concurrent
  /// read-JSON/modify/write-JSON cycles on the same file would race and
  /// silently drop entries.
  final Map<String, Future<void>> _manifestLocks = {};

  Future<void> _runExclusive(String key, Future<void> Function() action) async {
    final previous = _manifestLocks[key] ?? Future<void>.value();
    final completer = Completer<void>();
    _manifestLocks[key] = completer.future;
    try {
      await previous;
      await action();
    } finally {
      completer.complete();
      if (identical(_manifestLocks[key], completer.future)) {
        _manifestLocks.remove(key);
      }
    }
  }

  ChapterCacheService({Dio? dio, bool forceAndroidPathForTest = false})
    : _dio = dio ?? Dio(),
      _forceAndroidPathForTest = forceAndroidPathForTest {
    _dio.options.connectTimeout = const Duration(seconds: 30);
    _dio.options.receiveTimeout = const Duration(seconds: 60);
    _dio.options.responseType = ResponseType.bytes;
  }

  /// Get the base cache directory path.
  ///
  /// [customDownloadDirectory] is checked fresh on every call (never
  /// cached) so a runtime change takes effect immediately. The platform-
  /// resolved path (everything below) IS memoized in [_resolvedPlatformPath]
  /// since re-resolving it costs a platform-channel round-trip on every
  /// call otherwise (e.g. once per page render via `getImageFile`), and the
  /// underlying OS answer cannot change during the instance's lifetime.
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

  /// Get the directory path for a specific chapter.
  String _chapterDir(String basePath, String sourceId, String mangaId, String chapterId) {
    // Sanitize IDs for filesystem safety
    final safeSource = sourceId.replaceAll(RegExp(r'[^\w\-.]'), '_');
    final safeManga = mangaId.replaceAll(RegExp(r'[^\w\-.]'), '_');
    final safeChapter = chapterId.replaceAll(RegExp(r'[^\w\-.]'), '_');
    return '$basePath/$safeSource/$safeManga/$safeChapter';
  }

  /// Check if a specific image is cached locally.
  /// Returns the file path if cached, null otherwise.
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

  /// Save image bytes to local cache.
  ///
  /// When [scrambleType] is provided, also records (or updates) this
  /// [index]'s entry in the chapter's scramble manifest (see
  /// [readScrambleManifest]) with [scrambleType] and [scrambleId]. Passing
  /// `null` (the default, matching every call site that existed before
  /// this parameter was added) leaves the manifest untouched, preserving
  /// prior behavior exactly.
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
      await _writeManifestEntry(dir, index, scrambleType, scrambleId);
    }
  }

  /// Reads back the scramble manifest previously written by [saveImage] /
  /// [downloadChapter] for this chapter, or `null` if no manifest file
  /// exists (the chapter was never downloaded via a manifest-aware path,
  /// predates this feature, or the file is unreadable/corrupt).
  ///
  /// The returned map's keys are zero-padded image indexes (e.g. `'0000'`)
  /// matching the on-disk image filename convention; each value is a
  /// `{"scrambleType": <ScrambleType.name>, "scrambleId": <int?>}` object
  /// (`scrambleId` omitted when not applicable). See
  /// [resolveScrambleFromManifest] for how a caller should apply this data
  /// to a specific [ChapterImage].
  Future<Map<String, dynamic>?> readScrambleManifest(
    String sourceId,
    String mangaId,
    String chapterId,
  ) async {
    if (kIsWeb) return null;
    final base = await _cachePath;
    final dir = _chapterDir(base, sourceId, mangaId, chapterId);
    final pendingWrite = _manifestLocks[dir];
    if (pendingWrite != null) {
      await pendingWrite;
    }
    if (_manifestCache.containsKey(dir)) {
      final cached = _manifestCache.remove(dir);
      _manifestCache[dir] = cached;
      return cached;
    }
    final existingRead = _manifestReadInFlight[dir];
    if (existingRead != null) {
      return existingRead;
    }
    final readFuture = _readScrambleManifestFromDisk(dir);
    _manifestReadInFlight[dir] = readFuture;
    try {
      return await readFuture;
    } finally {
      if (identical(_manifestReadInFlight[dir], readFuture)) {
        _manifestReadInFlight.remove(dir);
      }
    }
  }

  Future<Map<String, dynamic>?> _readScrambleManifestFromDisk(
    String dir,
  ) async {
    final file = File('$dir/$_scrambleManifestFileName');
    if (!await file.exists()) {
      _putManifestCache(dir, null);
      return null;
    }
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map<String, dynamic>) {
        _putManifestCache(dir, Map<String, dynamic>.from(decoded));
        return _manifestCache[dir];
      }
      _putManifestCache(dir, null);
      return null;
    } catch (e) {
      _log.warning('Failed to parse scramble manifest at $dir: $e');
      _putManifestCache(dir, null);
      return null;
    }
  }

  /// Read-modify-write of a single [index] entry into the scramble
  /// manifest file under [dir], serialized per-directory via
  /// [_runExclusive] to survive concurrent callers (see that field's doc).
  Future<void> _writeManifestEntry(
    String dir,
    int index,
    ScrambleType scrambleType,
    int? scrambleId,
  ) async {
    await _runExclusive(dir, () async {
      final file = File('$dir/$_scrambleManifestFileName');
      Map<String, dynamic> manifest = {};
      if (_manifestCache.containsKey(dir) && _manifestCache[dir] != null) {
        manifest = Map<String, dynamic>.from(_manifestCache[dir]!);
      } else if (await file.exists()) {
        try {
          final decoded = jsonDecode(await file.readAsString());
          if (decoded is Map<String, dynamic>) manifest = decoded;
        } catch (e) {
          _log.warning(
            'Existing scramble manifest at $dir was unreadable, '
            'recreating: $e',
          );
        }
      }
      final entry = <String, dynamic>{'scrambleType': scrambleType.name};
      if (scrambleId != null) entry['scrambleId'] = scrambleId;
      manifest[index.toString().padLeft(4, '0')] = entry;
      await file.writeAsString(jsonEncode(manifest));
      _putManifestCache(dir, Map<String, dynamic>.from(manifest));
      _manifestReadInFlight.remove(dir);
    });
  }

  String _extensionFromContentType(String? contentType) {
    if (contentType == null) return '.jpg';
    if (contentType.contains('png')) return '.png';
    if (contentType.contains('webp')) return '.webp';
    if (contentType.contains('gif')) return '.gif';
    // wu55comic_decoder 会产出 image/avif（`_mimeTypes[4]`）。不认它就会把
    // AVIF 字节写成名叫 .jpg 的文件，之后长按存图把这个撒谎的扩展名一路带进
    // 相册。`.avif` 已在 [_knownImageExtensions] 里，getImageFile 找得到。
    if (contentType.contains('avif')) return '.avif';
    return '.jpg';
  }

  /// Check if an entire chapter is fully cached.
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
    // Count only page-image files. Excludes the scramble manifest file
    // (`.manifest.json`, see `saveImage`/`downloadChapter`), which would
    // otherwise inflate this count by one and could cause a chapter that
    // is actually missing an image to be misreported as fully cached.
    var count = 0;
    await for (final entity in directory.list()) {
      if (entity is File && !_isManifestFileName(entity.path)) count++;
    }
    return count >= totalImages;
  }

  /// Download all images of a chapter to local cache, [_maxConcurrentImagesPerChapter]
  /// images at a time, with per-image retry (up to [_maxImageRetries]).
  /// [onProgress] callback reports (completedCount, totalCount).
  /// Already-downloaded images (by index, any known extension) are skipped,
  /// which is the basis for resumable downloads.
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

      // Preserve the existing "skip if already downloaded" logic (by index),
      // which is the basis for resumable downloads.
      for (final ext in _knownImageExtensions) {
        if (await File('$dir/$baseName$ext').exists()) {
          // The image file may have been saved by a previous run (possibly
          // before this manifest feature existed, or a run that was
          // interrupted after writing the file but before recording the
          // manifest entry). Ensure the manifest entry exists/is correct
          // regardless, using the scramble info we have right now from
          // [images] -- this keeps the manifest complete even across
          // partial-failure resumes.
          await _writeManifestEntry(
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

      // ---- 非 http URI 分支（spec §4）----
      // 必须在 skip-existing 之后：花火 native 场景下 getChapter 的解密副作用
      // 已把 PNG 写到同一路径，skip 分支命中后 completed++ 并补 manifest ——
      // 那是花火下载目前实际能成功的机制，不能被这里抢先。
      final image = images[i];

      // 解密失败的图是乱码，落盘后不可自愈（离线渲染对 hanabi 无恢复手段，
      // 且 skip-existing 会让重下也命中缓存）。必须在任何写盘之前拦住。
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
        // 非 http 分支没有 dio 调用，cancelToken 不会被自动检查，手动查一次。
        //
        // 这里必须计入 failedIndexes（与 http 路径耗尽重试预算时同一模式），
        // 不能静默 return：`cancelled: true` 的唯一来源是下面 http 路径的
        // `DioException(cancel)`，而全是非 http URI 的章节根本不产生它。
        // 若静默 return，downloadChapter 会返回
        // `cancelled: false` + `failedIndexes: []` + `completedImages < total`，
        // 于是 download_manager 的 `else if (failedIndexes.isEmpty)` 分支
        // （它不校验 completedImages == total）会把一个被取消、图片不全的章节
        // 标成 completed/progress 100，随后 `_persist()` 把 completed 任务从
        // 列表里剔除 —— 用户既看不到也无法续传。wu55/花火 + 中途暂停是常态路径。
        if (cancelToken?.isCancelled ?? false) {
          failedIndexes.add(i);
          onProgress?.call(completed, images.length);
          return;
        }

        // 所有异常都必须在分支内 catch：FormatException 与 FileSystemException
        // 都不是 DioException，会穿透 downloadOne 的 `on DioException catch`
        // 与 downloadChapter 的同名 catch，冒泡到 download_manager 让**整章**
        // 标记 failed，而不是逐图 partiallyFailed。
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
                // 原样透传：wu55 的 data URI 内仍是切片乱序图，
                // 硬写 none 会永久污染 manifest 导致离线渲染不重排。
                scrambleType: image.scrambleType,
                scrambleId: image.scrambleId,
              );
            case ImageUriKind.file:
              final srcPath = filePathFromUri(image.url);
              final srcFile = File(srcPath);
              if (!await srcFile.exists()) {
                throw FileSystemException('Source file missing', srcPath);
              }
              // 只比对目录前缀、不比对扩展名：源文件扩展名由它写入时的
              // contentType 决定，不一定等于本次能推导出的值，全路径比对会
              // 把「已在缓存里」误判成「需要拷贝」。
              if (!srcPath.startsWith('$dir/')) {
                final dotIdx = srcPath.lastIndexOf('.');
                final slashIdx = srcPath.lastIndexOf('/');
                // `dotIdx >= 0` 是死条件：dotIdx == -1 时 `dotIdx > slashIdx`
                // （slashIdx >= -1）已经为 false，它永远不是决定项。
                final rawExt =
                    (dotIdx > slashIdx) ? srcPath.substring(dotIdx) : '';
                // 源文件扩展名来自别的写入方，不保证落在白名单内；不收敛的话
                // 拷进来的文件对 getImageFile 与 skip-existing 都是隐形的。
                final ext = _normalizeCacheExtension(rawExt);
                await srcFile.copy('$dir/$baseName$ext');
              }
              await _writeManifestEntry(
                dir,
                i,
                image.scrambleType,
                image.scrambleId,
              );
            case ImageUriKind.empty:
              // 空 url 只在 getChapterStream 的 E-Hentai 占位符里出现，
              // download_manager 走的是 getChapter（静默丢弃语义），
              // 出现即上游 bug，不该静默成功。
              throw const FormatException('Empty image url');
            case ImageUriKind.http:
              // 上面 `kind != http` 已排除，编译器要求穷尽。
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
      // ---- 以下为原有的 http 重试路径 ----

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
            // This download path has its own Dio and never goes through
            // manga_image_loader, so the per-source byte transform has to be
            // applied here as well — otherwise sources that serve encrypted
            // images would write ciphertext to disk permanently (the offline
            // read path renders files as-is and has no byte hook to recover).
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

  /// Delete cached images for a specific chapter.
  Future<void> deleteChapter(
    String sourceId,
    String mangaId,
    String chapterId,
  ) async {
    if (kIsWeb) return;
    final base = await _cachePath;
    final dir = _chapterDir(base, sourceId, mangaId, chapterId);
    _manifestCache.remove(dir);
    _manifestReadInFlight.remove(dir);
    final directory = Directory(dir);
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }

  /// Get total cache size in bytes.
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

  /// Clear all cached chapter images.
  Future<void> clearCache() async {
    if (kIsWeb) return;
    _manifestCache.clear();
    _manifestReadInFlight.clear();
    final base = await _cachePath;
    final directory = Directory(base);
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }
}
