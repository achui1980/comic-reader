import 'dart:async';
import 'dart:collection' show Queue;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:ui' show Size;

import 'package:comic_reader/core/utils/image_dimensions.dart';
import 'package:comic_reader/data/translation/translation_pipeline.dart';
import 'package:logging/logging.dart';

import 'reader_prefetch_helper.dart';
import 'reader_state.dart';

final _log = Logger('ReaderTranslationCoordinator');

/// Coordinates sequential per-page AI translation for the active chapter.
///
/// Tracks a monotonically increasing chapter epoch so in-flight translations
/// belonging to an earlier chapter neither emit stale `pageTranslations` into
/// the new chapter's state nor clobber the new chapter's active queue marker.
class ReaderTranslationCoordinator {
  final TranslationPipeline _translationPipeline;
  final ReaderImageBytesLoader _loadImageBytes;
  final ReaderState Function() _getState;
  final void Function(int pageIndex, PageTranslationInfo info)
      _onPageTranslationUpdated;

  int? _translatingPage;
  final Queue<int> _queue = Queue<int>();
  int _epoch = 0;
  bool _disposed = false;

  ReaderTranslationCoordinator({
    required TranslationPipeline translationPipeline,
    required ReaderImageBytesLoader loadImageBytes,
    required ReaderState Function() getState,
    required void Function(int pageIndex, PageTranslationInfo info)
        onPageTranslationUpdated,
  })  : _translationPipeline = translationPipeline,
        _loadImageBytes = loadImageBytes,
        _getState = getState,
        _onPageTranslationUpdated = onPageTranslationUpdated;

  /// Enqueues [pageIndex] if valid and not already queued or in-flight.
  void enqueuePage(int pageIndex) {
    if (_disposed) return;
    final currentState = _getState();
    if (pageIndex < 0 || pageIndex >= currentState.images.length) return;
    if (pageIndex == _translatingPage || _queue.contains(pageIndex)) {
      return;
    }
    _queue.add(pageIndex);
    unawaited(_drainQueue());
  }

  /// Clears queued-but-not-started pages while letting any in-flight page
  /// finish under the current chapter epoch.
  void clearPendingQueue() {
    _queue.clear();
  }

  /// Invalidates the current chapter epoch and clears pending/active state when
  /// switching or reloading chapters.
  void resetForNewChapter() {
    _epoch++;
    _queue.clear();
    _translatingPage = null;
  }

  /// Cancels any pending or in-flight updates on bloc close.
  void dispose() {
    _disposed = true;
    _epoch++;
    _queue.clear();
    _translatingPage = null;
  }

  static Future<Size?> resolveImageDimensions(Uint8List bytes) async {
    final parsed = tryParseImageDimensions(bytes);
    if (parsed != null) return parsed;
    if (bytes.isEmpty) return null;
    ui.Codec? codec;
    ui.FrameInfo? frame;
    try {
      codec = await ui.instantiateImageCodec(bytes);
      frame = await codec.getNextFrame();
      return Size(
        frame.image.width.toDouble(),
        frame.image.height.toDouble(),
      );
    } catch (_) {
      return null;
    } finally {
      frame?.image.dispose();
      codec?.dispose();
    }
  }

  Future<void> _drainQueue() async {
    if (_disposed || _translatingPage != null || _queue.isEmpty) return;
    final pageIndex = _queue.removeFirst();
    _translatingPage = pageIndex;

    // Snapshot chapter identity and epoch before any await so chapter switches
    // mid-flight never mix ids or overwrite the new chapter's state.
    final epoch = _epoch;
    final snapshot = _getState();
    final sourceId = snapshot.sourceId;
    final mangaId = snapshot.mangaId;
    final chapterId = snapshot.chapterId;

    _emitStatus(
      epoch,
      pageIndex,
      const PageTranslationInfo(status: PageTranslationStatus.loading),
    );

    try {
      final image = snapshot.images[pageIndex];
      final bytes = await _loadImageBytes(
        image: image,
        sourceId: sourceId,
        mangaId: mangaId,
        chapterId: chapterId,
        imageIndex: pageIndex,
      );
      final imageSize = await resolveImageDimensions(bytes);
      final result = await _translationPipeline.translatePage(
        sourceId,
        mangaId,
        chapterId,
        pageIndex,
        bytes,
      );
      _emitStatus(
        epoch,
        pageIndex,
        PageTranslationInfo(
          status: PageTranslationStatus.done,
          translation: result,
          imageSize: imageSize,
        ),
      );
    } catch (e, stack) {
      _log.warning('Translation failed for page $pageIndex: $e', e, stack);
      _emitStatus(
        epoch,
        pageIndex,
        PageTranslationInfo(
          status: PageTranslationStatus.error,
          errorMessage: e.toString(),
        ),
      );
    } finally {
      if (!_disposed && epoch == _epoch) {
        _translatingPage = null;
        unawaited(_drainQueue());
      }
    }
  }

  void _emitStatus(int epoch, int pageIndex, PageTranslationInfo info) {
    if (_disposed || epoch != _epoch) return;
    _onPageTranslationUpdated(pageIndex, info);
  }
}
