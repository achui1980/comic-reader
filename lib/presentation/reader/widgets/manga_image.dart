import 'dart:async' show unawaited;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:get_it/get_it.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/data/local/chapter_cache_service.dart';
import 'package:comic_reader/core/utils/image_uri.dart';
import 'package:comic_reader/core/utils/save_image.dart';
import 'package:comic_reader/core/utils/scrambled_image_exporter.dart';
import 'package:comic_reader/data/sources/source_registry.dart';
import 'package:comic_reader/data/sources/wu55comic_decoder.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_bloc.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_event.dart';
import 'package:comic_reader/presentation/reader/border_crop_detector.dart';
import 'package:comic_reader/presentation/reader/webtoon_strip_detector.dart';
import 'package:comic_reader/presentation/reader/widgets/manga_image_file.dart'
    if (dart.library.io) 'package:comic_reader/presentation/reader/widgets/manga_image_file_io.dart';
import 'package:comic_reader/presentation/reader/widgets/web_direct_image.dart'
    if (dart.library.html) 'package:comic_reader/presentation/reader/widgets/web_direct_image_web.dart';
import 'border_cropped_display.dart';
import 'jmc_unscramble.dart';
import 'manga_image_loader.dart';
import 'manga_image_network_view.dart';
import 'wu55_memory_image.dart';

/// Displays a single manga page image with loading and error states.
/// Supports JMC image unscrambling via CustomPainter and zero-re-encode border
/// cropping via [BorderCroppedDisplay].
class MangaImage extends StatefulWidget {
  final ChapterImage image;
  final BoxFit fit;
  final String? sourceId;
  final String? mangaId;
  final String? chapterId;
  final int? imageIndex;
  /// When true, disables gesture mode and auto-zoom scaling.
  /// Used in vertical scroll mode where images should simply fit width.
  final bool disableGesture;
  /// Alignment for JMC unscrambled images within FittedBox.
  /// Defaults to topCenter (good for vertical scroll).
  /// Use Alignment.center for horizontal page view mode.
  final Alignment jmcAlignment;
  /// Axes along which white/black page margins should be auto-cropped.
  final BorderCropAxes borderCropAxes;
  /// Alignment for the rendered image inside its box (e.g. `centerRight` /
  /// `centerLeft` to flush dual-page spreads against the center gutter).
  final Alignment imageAlignment;
  /// Invoked post-frame when the underlying pixel dimensions are resolved
  /// (fired only when the resolved [Size] changes for the current page).
  final ValueChanged<Size>? onResolvedImageSize;
  /// Invoked post-frame whenever the effective [NormalizedCropRect] (after
  /// applying [borderCropAxes]) changes so external overlays stay aligned.
  final ValueChanged<NormalizedCropRect>? onCropResolved;
  /// Invoked asynchronously when top/bottom edge RGB signature is sampled for
  /// early webtoon horizontal-slice seam detection.
  final ValueChanged<PageEdgeSignature>? onEdgeSignatureResolved;

  const MangaImage({
    super.key,
    required this.image,
    this.fit = BoxFit.contain,
    this.sourceId,
    this.mangaId,
    this.chapterId,
    this.imageIndex,
    this.disableGesture = false,
    this.jmcAlignment = Alignment.topCenter,
    this.borderCropAxes = BorderCropAxes.none,
    this.imageAlignment = Alignment.center,
    this.onResolvedImageSize,
    this.onCropResolved,
    this.onEdgeSignatureResolved,
  });

  @override
  State<MangaImage> createState() => _MangaImageState();
}

class _MangaImageState extends State<MangaImage> {
  String? _localPath;
  bool _checkedCache = false;
  /// Effective scramble info for [_localPath], resolved from this
  /// chapter's on-disk scramble manifest (see [resolveScrambleFromManifest]
  /// / [ChapterCacheService.readScrambleManifest]) when available. `null`
  /// means "use `widget.image` as-is" (no manifest, or no local file to
  /// look one up for). Only computed for the local-file render path -- the
  /// live-network path (`MangaImageNetworkView`) always has a freshly-
  /// parsed [ChapterImage] and doesn't need this.
  ChapterImage? _manifestImage;

  /// Cache of the bytes decoded from a `data:` URI, plus the exact url
  /// String instance they came from.
  Uint8List? _dataUriBytes;
  String? _dataUriSource;
  MemoryImage? _memoryImageProvider;
  ImageStream? _memoryImageStream;
  ImageStreamListener? _memoryImageListener;
  MemoryImage? _listeningProvider;

  Size? _resolvedSize;
  Size? _lastReportedSize;
  ui.Image? _lastResolvedImage;
  int _lastResolvedSegments = 1;
  NormalizedCropRect _detectedCrop = NormalizedCropRect.full;
  NormalizedCropRect? _lastReportedEffectiveCrop;
  String? _cropInFlightOrDoneKey;
  String? _edgeSignatureKey;
  bool _postFrameScheduled = false;
  bool _pendingRebuild = false;

  NormalizedCropRect get _effectiveCrop =>
      _detectedCrop.applyAxes(widget.borderCropAxes);

  Alignment get _effectiveJmcAlignment =>
      widget.imageAlignment != Alignment.center
      ? widget.imageAlignment
      : widget.jmcAlignment;

  String get _cropCacheKey {
    final sId = widget.sourceId;
    final mId = widget.mangaId;
    final cId = widget.chapterId;
    final idx = widget.imageIndex;
    final url = widget.image.url;
    if (sId != null &&
        sId.isNotEmpty &&
        mId != null &&
        mId.isNotEmpty &&
        cId != null &&
        cId.isNotEmpty &&
        idx != null) {
      return '$sId|$mId|$cId|$idx|${url.length}';
    }
    if (url.length <= 256) {
      return url;
    }
    final mid = url.length ~/ 2;
    return 'data:${url.length}:${url.substring(0, 64)}:${url.substring(mid, mid + 64)}:${url.substring(url.length - 64)}';
  }

  bool get _canCache =>
      !kIsWeb &&
      widget.sourceId != null &&
      widget.sourceId!.isNotEmpty &&
      widget.mangaId != null &&
      widget.mangaId!.isNotEmpty &&
      widget.chapterId != null &&
      widget.chapterId!.isNotEmpty &&
      widget.imageIndex != null &&
      GetIt.instance.isRegistered<ChapterCacheService>();

  @override
  void initState() {
    super.initState();
    _syncCachedCropForCurrentKey();
    if (_canCache) {
      _checkCache();
    } else {
      _checkedCache = true;
    }
  }

  @override
  void didUpdateWidget(covariant MangaImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final sameUrl = identical(oldWidget.image.url, widget.image.url) ||
        oldWidget.image.url == widget.image.url;
    if (sameUrl &&
        oldWidget.image.responseEncoding == widget.image.responseEncoding) {
      if (oldWidget.borderCropAxes != widget.borderCropAxes) {
        _ensureCropDetection(inDidUpdate: true);
        _schedulePostFrameSync(needsRebuild: false);
      }
      return;
    }
    _detachMemoryImageStream();
    _lastResolvedImage?.dispose();
    _lastResolvedImage = null;
    _lastResolvedSegments = 1;
    _resolvedSize = null;
    _lastReportedSize = null;
    _detectedCrop = NormalizedCropRect.full;
    _lastReportedEffectiveCrop = null;
    _cropInFlightOrDoneKey = null;
    _edgeSignatureKey = null;
    _localPath = null;
    _manifestImage = null;
    _dataUriBytes = null;
    _dataUriSource = null;
    _memoryImageProvider = null;
    _syncCachedCropForCurrentKey();
    if (_canCache) {
      _checkedCache = false;
      _checkCache();
    } else {
      _checkedCache = true;
    }
  }

  @override
  void dispose() {
    _detachMemoryImageStream();
    _lastResolvedImage?.dispose();
    _lastResolvedImage = null;
    super.dispose();
  }

  void _syncCachedCropForCurrentKey() {
    if (widget.borderCropAxes == BorderCropAxes.none ||
        widget.image.url.isEmpty) {
      return;
    }
    final key = _cropCacheKey;
    final cached = BorderCropDetector.instance.getCached(key);
    if (cached != null) {
      _detectedCrop = cached;
      _cropInFlightOrDoneKey = key;
    }
  }

  void _attachMemoryImageStream(MemoryImage provider) {
    if (identical(_listeningProvider, provider)) return;
    _detachMemoryImageStream();
    final stream = provider.resolve(ImageConfiguration.empty);
    final listener = ImageStreamListener((info, _) {
      _handleResolvedUiImage(info.image, segments: 1);
    });
    _memoryImageStream = stream;
    _memoryImageListener = listener;
    _listeningProvider = provider;
    stream.addListener(listener);
  }

  void _detachMemoryImageStream() {
    if (_memoryImageStream != null && _memoryImageListener != null) {
      _memoryImageStream!.removeListener(_memoryImageListener!);
    }
    _memoryImageStream = null;
    _memoryImageListener = null;
    _listeningProvider = null;
  }

  void _handleResolvedUiImage(ui.Image image, {required int segments}) {
    final size = Size(image.width.toDouble(), image.height.toDouble());
    if (size.width <= 0 || size.height <= 0) return;

    final sizeChanged = _resolvedSize != size;
    if (_lastResolvedImage == null ||
        sizeChanged ||
        _lastResolvedSegments != segments) {
      _lastResolvedImage?.dispose();
      _lastResolvedImage = image.clone();
      _lastResolvedSegments = segments;
    }
    _resolvedSize = size;

    final idx = widget.imageIndex;
    if (widget.onEdgeSignatureResolved != null &&
        idx != null &&
        idx >= 0 &&
        idx < WebtoonStripDetector.maxSignaturePageIndex &&
        segments <= 1) {
      final sigKey = _cropCacheKey;
      if (_edgeSignatureKey != sigKey) {
        _edgeSignatureKey = sigKey;
        final cloned = image.clone();
        unawaited(() async {
          try {
            final sig = await PageEdgeSignature.extractFromUiImage(
              cloned,
              segments: segments,
            );
            if (!mounted || _edgeSignatureKey != sigKey || sig == null) return;
            widget.onEdgeSignatureResolved?.call(sig);
          } finally {
            cloned.dispose();
          }
        }());
      }
    }

    final cropChangedSynchronously = _ensureCropDetection(inDidUpdate: false);
    final needsRebuild =
        cropChangedSynchronously || (sizeChanged && !_effectiveCrop.isIdentity);
    if (needsRebuild ||
        _lastReportedSize != _resolvedSize ||
        _lastReportedEffectiveCrop != _effectiveCrop) {
      _schedulePostFrameSync(needsRebuild: needsRebuild);
    }
  }

  /// Returns true when [_detectedCrop] changed synchronously via cache hit and
  /// the caller is NOT already inside `didUpdateWidget` (so a post-frame
  /// `setState` is needed).
  bool _ensureCropDetection({required bool inDidUpdate}) {
    if (widget.borderCropAxes == BorderCropAxes.none ||
        _usesWebDirectImage ||
        widget.image.url.isEmpty) {
      return false;
    }
    final key = _cropCacheKey;
    final cached = BorderCropDetector.instance.getCached(key);
    if (cached != null) {
      _cropInFlightOrDoneKey = key;
      if (_detectedCrop != cached) {
        _detectedCrop = cached;
        return !inDidUpdate;
      }
      return false;
    }

    if (_cropInFlightOrDoneKey == key || _lastResolvedImage == null) {
      return false;
    }
    _cropInFlightOrDoneKey = key;
    final imgClone = _lastResolvedImage!.clone();
    final segs = _lastResolvedSegments;
    unawaited(_detectCropFromImage(key, imgClone, segs));
    return false;
  }

  Future<void> _detectCropFromImage(
    String key,
    ui.Image imgClone,
    int segs,
  ) async {
    ui.Image? unscrambled;
    try {
      final target = segs > 1
          ? (unscrambled = await renderUnscrambledStripImage(
              imgClone,
              segments: segs,
            ))
          : imgClone;
      final rect = await BorderCropDetector.instance.detectFromUiImage(
        key,
        target,
      );
      if (!mounted || _cropCacheKey != key) return;
      if (_detectedCrop != rect) {
        setState(() {
          _detectedCrop = rect;
        });
      }
      _schedulePostFrameSync(needsRebuild: false);
    } catch (e) {
      debugPrint('[MangaImage] Border crop detection failed: $e');
    } finally {
      unscrambled?.dispose();
      imgClone.dispose();
    }
  }

  void _schedulePostFrameSync({required bool needsRebuild}) {
    if (needsRebuild) {
      _pendingRebuild = true;
    }
    if (_postFrameScheduled) return;
    _postFrameScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _postFrameScheduled = false;
      if (!mounted) return;
      final doRebuild = _pendingRebuild;
      _pendingRebuild = false;
      if (doRebuild) {
        setState(() {});
      }
      if (_resolvedSize != null && _lastReportedSize != _resolvedSize) {
        _lastReportedSize = _resolvedSize;
        widget.onResolvedImageSize?.call(_resolvedSize!);
      }
      final eff = _effectiveCrop;
      if (_lastReportedEffectiveCrop != eff) {
        _lastReportedEffectiveCrop = eff;
        widget.onCropResolved?.call(eff);
      }
    });
  }

  Future<void> _checkCache() async {
    final cacheService = GetIt.instance<ChapterCacheService>();
    final path = await cacheService.getImageFile(
      widget.sourceId!,
      widget.mangaId!,
      widget.chapterId!,
      widget.imageIndex!,
    );
    ChapterImage? manifestImage;
    if (path != null) {
      final manifest = await cacheService.readScrambleManifest(
        widget.sourceId!,
        widget.mangaId!,
        widget.chapterId!,
      );
      manifestImage = resolveScrambleFromManifest(
        widget.image,
        manifest,
        widget.imageIndex!,
      );
    }
    if (mounted) {
      setState(() {
        _localPath = path;
        _manifestImage = manifestImage;
        _checkedCache = true;
      });
    }
  }

  /// Whether this image must be rendered via a raw `<img>` element on web
  /// (bypassing Dio/the CORS proxy) so the browser attaches its own
  /// Cloudflare cookies. Only applies on web, and only for sources that
  /// opt in via [MangaSource.webDirectImage]. Such images manage their own
  /// loading and must never be double-fetched through [MangaImageNetworkView].
  bool get _usesWebDirectImage {
    if (!kIsWeb || widget.sourceId == null) return false;
    final source = GetIt.instance<SourceRegistry>().get(widget.sourceId!);
    return source != null && source.webDirectImage;
  }

  /// Calculate segment count for JMC unscrambling. Delegates to the pure
  /// [calculateJmcSegments] function (jmc_unscramble.dart), supplying the
  /// State-bound inputs it needs.
  int _calculateSegments(int width, int height) {
    final effectiveImage = _manifestImage ?? widget.image;
    return calculateJmcSegments(
      width,
      height,
      chapterId: widget.chapterId,
      url: effectiveImage.url,
      scrambleId: effectiveImage.scrambleId,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.image.decryptFailed) {
      return _buildDecryptFailedPlaceholder(context);
    }

    if (!_checkedCache) {
      const indicator = Center(
        child: CircularProgressIndicator(strokeWidth: 2),
      );
      if (widget.disableGesture) {
        return SizedBox(
          height: MediaQuery.of(context).size.width * 1.4,
          child: indicator,
        );
      }
      return indicator;
    }

    return GestureDetector(
      onLongPress: kIsWeb ? null : () => _showSaveDialog(context),
      child: BorderCroppedDisplay(
        originalSize: _resolvedSize,
        cropRect: _detectedCrop,
        axes: widget.borderCropAxes,
        fit: widget.fit,
        alignment: widget.imageAlignment,
        child: _buildImageContent(context),
      ),
    );
  }

  Widget _buildDecryptFailedPlaceholder(BuildContext context) {
    final minHeight = widget.disableGesture
        ? MediaQuery.of(context).size.width * 1.1
        : 280.0;
    return Container(
      width: double.infinity,
      constraints: BoxConstraints(minHeight: minHeight),
      color: const Color(0xFF1A1A1A),
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
      alignment: Alignment.center,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.lock_reset_outlined,
            size: 48,
            color: Colors.white54,
          ),
          const SizedBox(height: 12),
          const Text(
            '图片解密失败',
            style: TextStyle(
              color: Colors.white70,
              fontSize: 15,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: () => _retryReloadChapter(context),
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.white,
              side: const BorderSide(color: Colors.white38),
            ),
            icon: const Icon(Icons.refresh, size: 18),
            label: const Text('重新加载本章'),
          ),
        ],
      ),
    );
  }

  void _retryReloadChapter(BuildContext context) {
    ReaderBloc? bloc;
    try {
      bloc = BlocProvider.of<ReaderBloc>(context, listen: false);
    } catch (_) {
      bloc = null;
    }
    if (bloc == null) return;
    final state = bloc.state;
    final sourceId =
        state.sourceId.isNotEmpty ? state.sourceId : (widget.sourceId ?? '');
    final mangaId =
        state.mangaId.isNotEmpty ? state.mangaId : (widget.mangaId ?? '');
    final chapterId =
        state.chapterId.isNotEmpty ? state.chapterId : (widget.chapterId ?? '');
    if (sourceId.isEmpty || mangaId.isEmpty || chapterId.isEmpty) return;

    bloc.add(LoadChapter(
      sourceId: sourceId,
      mangaId: mangaId,
      chapterId: chapterId,
      chapterList: state.chapterList,
      initialPage: state.currentPage,
      mangaTitle: state.mangaTitle,
      coverUrl: state.coverUrl,
    ));
  }

  Future<void> _showSaveDialog(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('保存图片'),
        content: const Text('是否保存此图片到相册？'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('保存')),
        ],
      ),
    );
    if (confirmed == true && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('正在保存...')),
      );
      final success = await _saveCurrentImage();
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(success ? '已保存到相册' : '保存失败')),
        );
      }
    }
  }

  Future<bool> _saveCurrentImage() async {
    final effectiveImage = _manifestImage ?? widget.image;
    final scramble = effectiveImage.scrambleType;
    if (scramble == ScrambleType.jmc || scramble == ScrambleType.wu55) {
      try {
        Uint8List rawBytes;
        if (_dataUriBytes != null &&
            identical(_dataUriSource, widget.image.url)) {
          rawBytes = _dataUriBytes!;
        } else {
          final loadTarget = _localPath != null
              ? effectiveImage.copyWith(url: Uri.file(_localPath!).toString())
              : effectiveImage;
          rawBytes = await loadAndCacheImageBytes(
            image: loadTarget,
            sourceId: widget.sourceId,
            mangaId: widget.mangaId,
            chapterId: widget.chapterId,
            imageIndex: widget.imageIndex,
          );
        }
        final pngBytes = await unscrambleImageBytesToPng(
          rawBytes,
          resolveSegments: (width, height) {
            if (scramble == ScrambleType.jmc) {
              return calculateJmcSegments(
                width,
                height,
                chapterId: widget.chapterId,
                url: effectiveImage.url,
                scrambleId: effectiveImage.scrambleId,
              );
            }
            return Wu55ComicDecoder.getSliceCount(
              effectiveImage.wu55BookId ?? 0,
              effectiveImage.wu55PageNumber ?? 0,
            );
          },
        );
        return saveImageBytesToGallery(pngBytes, ext: 'png');
      } catch (e) {
        debugPrint('[MangaImage] Failed to unscramble image for save: $e');
        return false;
      }
    }

    // 本地缓存命中时直接读盘，省一次网络；离线状态下也能保存。
    // 包成 file:// URI 而不是传裸路径，是为了落到 saveImageToGallery
    // 的 file 分支（ImageUriKind 没有「裸路径」这一类）。
    final saveUrl = _localPath != null
        ? Uri.file(_localPath!).toString()
        : widget.image.url;
    return saveImageToGallery(
      saveUrl,
      headers: widget.image.headers,
      responseEncoding: widget.image.responseEncoding,
      sourceId: widget.sourceId,
    );
  }

  /// Build image from data: URI (for pre-decoded images like wu55comic)
  Widget _buildMemoryImage() {
    try {
      final uri = widget.image.url;
      // Reuse the previously-decoded bytes when this build is for the same
      // url instance (see [_dataUriBytes] for why this matters so much).
      var bytes = _dataUriBytes;
      if (bytes == null || !identical(_dataUriSource, uri)) {
        // 这处逗号预检必须留着：decodeDataUri 对无逗号输入抛 FormatException，
        // 会被本方法末尾的 catch 渲染成「数据错误: ...」，与下面这条专用提示
        // 文案不同。保留预检才能做到零行为变化。
        if (!uri.contains(',')) {
          return const Center(child: Text('Invalid data URI'));
        }
        bytes = decodeDataUri(uri);
        _dataUriBytes = bytes;
        _dataUriSource = uri;
        _memoryImageProvider = null;
      }

      // If wu55 scrambled, use custom unscramble painter
      if (widget.image.scrambleType == ScrambleType.wu55) {
        return Wu55MemoryImage(
          imageBytes: bytes,
          fit: widget.fit,
          alignment: _effectiveJmcAlignment,
          bookId: widget.image.wu55BookId ?? 0,
          pageNumber: widget.image.wu55PageNumber ?? 0,
          onImageDecoded: (img, sliceCount) {
            _handleResolvedUiImage(img, segments: sliceCount);
          },
        );
      }

      // Not scrambled, render directly. Reusing [_memoryImageProvider] keeps
      // Flutter's ImageCache warm across rebuilds and lets our ImageStreamListener
      // observe decoded pixel dimensions without re-decoding.
      final provider = _memoryImageProvider ??= MemoryImage(bytes);
      _attachMemoryImageStream(provider);
      return Image(
        image: provider,
        fit: widget.fit,
        alignment: widget.imageAlignment,
        width: _fitWidthFill,
        frameBuilder: widget.disableGesture
            ? (context, child, frame, wasSynchronouslyLoaded) {
                if (wasSynchronouslyLoaded || frame != null) return child;
                return _buildVerticalPlaceholder(
                  context,
                  const Center(
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                );
              }
            : null,
        errorBuilder: (_, error, __) => const Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.broken_image_outlined, size: 48, color: Colors.white54),
              SizedBox(height: 8),
              Text('图片解码失败', style: TextStyle(color: Colors.white54)),
            ],
          ),
        ),
      );
    } catch (e) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.error_outline, size: 48, color: Colors.white54),
            const SizedBox(height: 8),
            Text('数据错误: $e', style: const TextStyle(color: Colors.white54, fontSize: 12)),
          ],
        ),
      );
    }
  }

  double? get _fitWidthFill =>
      widget.disableGesture && widget.fit == BoxFit.fitWidth
          ? double.infinity
          : null;

  Widget _buildVerticalPlaceholder(BuildContext context, Widget child) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final baseWidth =
            constraints.hasBoundedWidth && constraints.maxWidth > 0
                ? constraints.maxWidth
                : MediaQuery.of(context).size.width;
        return SizedBox(
          width: double.infinity,
          height: baseWidth * 1.4,
          child: child,
        );
      },
    );
  }
  Widget _buildImageContent(BuildContext context) {
    // Placeholder for images not yet resolved (progressive loading)
    if (widget.image.url.isEmpty) {
      const placeholder = Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            CircularProgressIndicator(strokeWidth: 2),
            SizedBox(height: 8),
            Text(
              '加载中...',
              style: TextStyle(color: Colors.grey, fontSize: 12),
            ),
          ],
        ),
      );
      if (widget.disableGesture) {
        return _buildVerticalPlaceholder(context, placeholder);
      }
      return placeholder;
    }

    // If we have a local file, load from disk (native only)
    if (_localPath != null) {
      // Prefer the manifest-resolved scramble info (accurate as of
      // download time) over `widget.image`'s, which for a previously-
      // downloaded/cached chapter may reflect a stale live re-derivation
      // (see `resolveScrambleFromManifest` doc for why).
      final effectiveImage = _manifestImage ?? widget.image;
      final isJmc = effectiveImage.scrambleType == ScrambleType.jmc;
      return buildFileImage(
        path: _localPath!,
        width: _fitWidthFill,
        fit: widget.fit,
        alignment: widget.imageAlignment,
        onImageLoaded: (img) {
          final segs = isJmc ? _calculateSegments(img.width, img.height) : 1;
          _handleResolvedUiImage(img, segments: segs);
        },
        onFailed: () {
          WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) {
                setState(() {
                  _localPath = null;
                });
              }
          });
        },
        onCompleted: isJmc
            ? (state) {
                final imageInfo = state.extendedImageInfo;
                if (imageInfo != null) {
                  return JmcUnscrambledImage(
                    image: imageInfo.image,
                    fit: widget.fit,
                    alignment: _effectiveJmcAlignment,
                    calculateSegments: _calculateSegments,
                  );
                }
                return state.completedWidget;
              }
            : null,
      );
    }

    // Load from network
    // Already-decrypted page written to the on-disk chapter cache (hanabi).
    // Normally `_localPath` above already covers this, but that path depends
    // on `_canCache` (i.e. the widget being given a full cache identity);
    // render the file directly so a `file://` URL never reaches the network
    // stack.
    if (widget.image.url.startsWith('file://')) {
      return buildFileImage(
        path: filePathFromUri(widget.image.url),
        width: _fitWidthFill,
        fit: widget.fit,
        alignment: widget.imageAlignment,
        onImageLoaded: (img) {
          _handleResolvedUiImage(img, segments: 1);
        },
        // Nothing to retry with: the decrypted page only exists on disk (the
        // original CDN bytes are still scrambled and the wasm ticket is
        // single-use), so let buildFileImage show its own error state.
        onFailed: () {},
      );
    }

    // Handle data: URIs (pre-decoded binary, e.g. wu55comic)
    if (widget.image.url.startsWith('data:')) {
      return _buildMemoryImage();
    }

    // Web direct image: bypass CORS proxy for sources with CF-protected CDN.
    // Uses a raw HTML <img> element so the browser sends its own CF cookies.
    if (_usesWebDirectImage) {
      final viewId = '${widget.sourceId}_${widget.image.url.hashCode}';
      final directWidget = buildWebDirectImage(
        imageUrl: widget.image.url,
        fit: widget.fit,
        viewId: viewId,
      );
      if (directWidget != null) {
        return directWidget;
      }
    }

    // All other images -- both `binary` and `base64OrBinary` responses --
    // are downloaded as raw bytes through the shared HttpClient (with
    // retries + integrity checks) and rendered locally via
    // ExtendedImage.memory. This unifies native/web behavior instead of
    // relying on extended_image's built-in network loader, whose
    // retry/timeLimit options are dead code on web (network_image_web.dart
    // never reads them) and which has no way to detect a truncated-but-200
    // response from a misbehaving CDN/proxy.
    final isJmc = widget.image.scrambleType == ScrambleType.jmc;
    return MangaImageNetworkView(
      image: widget.image,
      fit: widget.fit,
      disableGesture: widget.disableGesture,
      sourceId: widget.sourceId,
      mangaId: widget.mangaId,
      chapterId: widget.chapterId,
      imageIndex: widget.imageIndex,
      alignment: widget.imageAlignment,
      jmcAlignment: _effectiveJmcAlignment,
      onImageLoaded: (img) {
        final segs = isJmc ? _calculateSegments(img.width, img.height) : 1;
        _handleResolvedUiImage(img, segments: segs);
      },
    );
  }
}
