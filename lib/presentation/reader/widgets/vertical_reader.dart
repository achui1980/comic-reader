import 'dart:async';
import 'dart:typed_data' show Uint8List;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:get_it/get_it.dart';
import 'package:comic_reader/data/local/chapter_cache_service.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_bloc.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_event.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_state.dart';
import 'package:comic_reader/presentation/reader/border_crop_detector.dart';
import 'border_cropped_display.dart';
import 'manga_image.dart';
import 'manga_image_loader.dart';
import 'translation_badge.dart';
import 'reader_translation_overlay_painter.dart';

/// Vertical scrolling (webtoon-style) manga reader.
/// Images are stacked vertically in a scrollable list.
/// Tap center to toggle controls, scroll to bottom to auto-load next chapter.
class VerticalReader extends StatefulWidget {
  /// Maximum reading column width on wide desktop/tablet viewports so webtoon
  /// strips stay centered at a comfortable scale instead of hugging the left
  /// edge or over-stretching across ultra-wide monitors.
  static const double maxColumnWidth = 840.0;

  static double effectiveColumnWidth(double screenWidth) {
    final width = screenWidth > 0 ? screenWidth : 400.0;
    return width > maxColumnWidth ? maxColumnWidth : width;
  }

  final List<ChapterImage> images;
  final int initialPage;

  const VerticalReader({super.key, required this.images, this.initialPage = 0});

  @override
  State<VerticalReader> createState() => _VerticalReaderState();
}

class _VerticalReaderState extends State<VerticalReader> {
  late final ScrollController _scrollController;

  /// Real rendered height (in logical pixels) for each page index.
  final Map<int, double> _itemHeights = {};

  /// Effective crop rect resolved per page index so translation overlays match
  /// cropped manga images pixel-for-pixel.
  final Map<int, NormalizedCropRect> _pageCrops = {};

  /// Tracks which page indices have already been prefetched this session,
  /// to avoid re-issuing the same download on every scroll tick.
  final Set<int> _prefetchedIndices = {};

  /// Tracks the last page index dispatched via [PageChanged]/translation
  /// requests, to avoid re-issuing the same events on every scroll tick.
  int? _lastKnownPage;

  /// Suppresses intermediate [_onScroll] page calculations while a
  /// programmatic jump is repositioning the scroll view.
  bool _isProgrammaticJump = false;

  /// Incremented on every new programmatic jump or user drag start to cancel
  /// stale post-frame height-refinement callbacks.
  int _jumpGeneration = 0;

  /// Whether the initial [widget.initialPage] positioning still needs to run
  /// (e.g. if the widget first mounted with an empty image list).
  bool _pendingInitialPosition = true;

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController();
    _scrollController.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _applyInitialPositionIfNeeded();
    });
  }

  @override
  void didUpdateWidget(covariant VerticalReader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.images, widget.images)) return;

    if (oldWidget.images.isEmpty && widget.images.isNotEmpty) {
      _pendingInitialPosition = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _applyInitialPositionIfNeeded();
      });
      return;
    }

    final isSameChapterPrefix = oldWidget.images.isNotEmpty &&
        widget.images.length >= oldWidget.images.length &&
        (oldWidget.images.first.url.isEmpty ||
            oldWidget.images.first.url == widget.images.first.url);

    if (!isSameChapterPrefix) {
      // Chapter switched: clear old chapter height cache & prefetch marks.
      _jumpGeneration++;
      _itemHeights.clear();
      _pageCrops.clear();
      _prefetchedIndices.clear();
      _lastKnownPage = null;
      _pendingInitialPosition = true;
      if (widget.images.isNotEmpty && widget.initialPage <= 0) {
        if (_scrollController.hasClients) {
          _isProgrammaticJump = true;
          try {
            _scrollController.jumpTo(0);
          } finally {
            _isProgrammaticJump = false;
          }
        }
        _lastKnownPage = 0;
        _pendingInitialPosition = false;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || widget.images.isEmpty) return;
          _prefetchWindow(0);
          final bloc = context.read<ReaderBloc>();
          if (bloc.state.translationEnabled) {
            bloc.add(const TranslatePageRequested(pageIndex: 0));
          }
        });
      } else {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _applyInitialPositionIfNeeded();
        });
      }
    }
  }

  @override
  void dispose() {
    _jumpGeneration++;
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _applyInitialPositionIfNeeded() {
    if (!mounted || !_pendingInitialPosition || widget.images.isEmpty) return;
    if (!_scrollController.hasClients) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _applyInitialPositionIfNeeded();
      });
      return;
    }
    _pendingInitialPosition = false;
    final target = widget.initialPage.clamp(0, widget.images.length - 1);
    _lastKnownPage = target;
    _prefetchWindow(target);
    final bloc = context.read<ReaderBloc>();
    if (bloc.state.translationEnabled) {
      bloc.add(TranslatePageRequested(pageIndex: target));
      if (target + 1 < widget.images.length) {
        bloc.add(TranslatePageRequested(pageIndex: target + 1));
      }
    }
    if (target > 0) {
      _jumpToPage(target);
    }
  }

  double _fallbackItemHeight(double screenWidth) {
    if (_itemHeights.isNotEmpty) {
      var sum = 0.0;
      for (final h in _itemHeights.values) {
        sum += h;
      }
      final avg = sum / _itemHeights.length;
      if (avg > 0) return avg;
    }
    return VerticalReader.effectiveColumnWidth(screenWidth) * 1.4;
  }

  double _heightOfItem(int index, double fallback) {
    final recorded = _itemHeights[index];
    if (recorded != null && recorded > 0) return recorded;
    return fallback;
  }

  /// Cumulative top offset of [page] using recorded [_itemHeights] and
  /// falling back to the average of measured heights (or `screenWidth * 1.4`).
  double _offsetForPage(int page, double screenWidth) {
    if (widget.images.isEmpty) return 0.0;
    final clamped = page.clamp(0, widget.images.length - 1);
    final fallback = _fallbackItemHeight(screenWidth);
    var offset = 0.0;
    for (var i = 0; i < clamped; i++) {
      offset += _heightOfItem(i, fallback);
    }
    return offset;
  }

  /// Resolves the page index at the viewport reading probe (`scrollOffset + 1/3 * viewportHeight`).
  int _pageForScroll({
    required double scrollOffset,
    required double viewportHeight,
    required double maxScrollExtent,
    required double screenWidth,
    required bool isAppendingNext,
  }) {
    final count = widget.images.length;
    if (count <= 1 || scrollOffset <= 1.0) return 0;
    if (!isAppendingNext &&
        maxScrollExtent > 0 &&
        scrollOffset >= maxScrollExtent - 1.0) {
      return count - 1;
    }

    final probe = scrollOffset + viewportHeight / 3.0;
    final fallback = _fallbackItemHeight(screenWidth);
    var cumulative = 0.0;
    for (var i = 0; i < count; i++) {
      cumulative += _heightOfItem(i, fallback);
      if (probe < cumulative) {
        return i;
      }
    }
    return count - 1;
  }

  void _jumpToPage(int page, {int remainingCorrections = 2}) {
    if (!mounted || !_scrollController.hasClients || widget.images.isEmpty) {
      return;
    }
    final target = page.clamp(0, widget.images.length - 1);
    final generation = ++_jumpGeneration;
    _performJumpStep(
      target: target,
      generation: generation,
      remainingCorrections: remainingCorrections,
    );
  }

  void _performJumpStep({
    required int target,
    required int generation,
    required int remainingCorrections,
  }) {
    if (!mounted ||
        generation != _jumpGeneration ||
        !_scrollController.hasClients ||
        widget.images.isEmpty) {
      return;
    }
    final screenWidth = MediaQuery.of(context).size.width;
    final desired = _offsetForPage(target, screenWidth);
    final maxExtent = _scrollController.position.maxScrollExtent;
    final clamped = desired.clamp(0.0, maxExtent > 0 ? maxExtent : desired);

    _isProgrammaticJump = true;
    try {
      if ((_scrollController.offset - clamped).abs() > 0.5) {
        _scrollController.jumpTo(clamped);
      }
    } finally {
      _isProgrammaticJump = false;
    }
    _lastKnownPage = target;

    if (remainingCorrections > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            generation != _jumpGeneration ||
            !_scrollController.hasClients ||
            widget.images.isEmpty) {
          return;
        }
        final widthNow = MediaQuery.of(context).size.width;
        final refined = _offsetForPage(target, widthNow);
        final maxNow = _scrollController.position.maxScrollExtent;
        final clampedNow = refined.clamp(0.0, maxNow > 0 ? maxNow : refined);
        if ((_scrollController.offset - clampedNow).abs() > 1.0) {
          _performJumpStep(
            target: target,
            generation: generation,
            remainingCorrections: remainingCorrections - 1,
          );
        }
      });
    }
  }

  void _onScroll() {
    if (_isProgrammaticJump) return;
    if (_scrollController.hasClients && widget.images.isNotEmpty) {
      final position = _scrollController.position;
      final viewportHeight = position.viewportDimension;
      final scrollOffset = _scrollController.offset;
      final maxScroll = position.maxScrollExtent;
      final screenWidth = MediaQuery.of(context).size.width;
      final bloc = context.read<ReaderBloc>();

      final page = _pageForScroll(
        scrollOffset: scrollOffset,
        viewportHeight: viewportHeight,
        maxScrollExtent: maxScroll,
        screenWidth: screenWidth,
        isAppendingNext: bloc.state.isAppendingNext,
      );
      final pageChanged = page != _lastKnownPage;
      if (pageChanged) {
        bloc.add(PageChanged(page));
        _lastKnownPage = page;
      }
      _prefetchWindow(page);
      if (pageChanged && bloc.state.translationEnabled) {
        bloc.add(TranslatePageRequested(pageIndex: page));
      }

      if (scrollOffset >= maxScroll - viewportHeight * 0.5) {
        if (!bloc.state.isProgressiveLoading &&
            !bloc.state.isAppendingNext &&
            bloc.state.canAppendNext) {
          bloc.add(const AppendNextChapter());
        }
      }
    }
  }

  /// Prefetches the next 2 images' bytes (mirrors horizontal_reader's
  /// `_precacheAdjacent` window size) so they're already in
  /// [ChapterCacheService] by the time the user scrolls to them.
  void _prefetchWindow(int currentPage) {
    final state = context.read<ReaderBloc>().state;
    if (state.sourceId.isEmpty ||
        state.mangaId.isEmpty ||
        state.chapterId.isEmpty ||
        !GetIt.instance.isRegistered<ChapterCacheService>()) {
      return;
    }
    for (int i = 1; i <= 2; i++) {
      final nextIdx = currentPage + i;
      if (nextIdx >= widget.images.length) continue;
      final image = widget.images[nextIdx];
      if (image.url.isEmpty) continue;
      if (!_prefetchedIndices.add(nextIdx)) continue;
      unawaited(
        loadAndCacheImageBytes(
          image: image,
          sourceId: state.sourceId,
          mangaId: state.mangaId,
          chapterId: state.chapterId,
          imageIndex: nextIdx,
        ).catchError((Object e) {
          debugPrint('[VerticalReader] Prefetch failed for index $nextIdx: $e');
          return Uint8List(0);
        }),
      );
    }
  }

  void _showTranslationError(
    BuildContext itemContext,
    int pageIndex,
    String? errorMessage,
  ) {
    ScaffoldMessenger.of(itemContext).showSnackBar(
      SnackBar(
        content: Text(errorMessage ?? '翻译失败'),
        action: SnackBarAction(
          label: '重试',
          onPressed: () => itemContext.read<ReaderBloc>().add(
            TranslatePageRetried(pageIndex: pageIndex),
          ),
        ),
      ),
    );
  }

  void _onTap(TapUpDetails details) {
    final screenWidth = MediaQuery.of(context).size.width;
    final x = details.globalPosition.dx;
    final third = screenWidth / 3;

    if (x > third && x < third * 2) {
      context.read<ReaderBloc>().add(const ToggleControls());
    }
  }

  Future<void> _onRefresh() {
    final completer = Completer<void>();
    final bloc = context.read<ReaderBloc>();
    bloc.add(const RefreshChapter());
    late final StreamSubscription sub;
    sub = bloc.stream.listen((state) {
      if (state.status == ReaderStatus.loaded) {
        completer.complete();
        sub.cancel();
      }
    });
    Future.delayed(const Duration(seconds: 10), () {
      if (!completer.isCompleted) {
        completer.complete();
        sub.cancel();
      }
    });
    return completer.future;
  }

  @override
  Widget build(BuildContext context) {
    final cacheExtent = MediaQuery.of(context).size.height * 2.5;
    return MultiBlocListener(
      listeners: [
        BlocListener<ReaderBloc, ReaderState>(
          listenWhen: (prev, curr) =>
              curr.seekPage != null && prev.seekPage != curr.seekPage,
          listener: (context, state) {
            final seekTarget = state.seekPage;
            if (seekTarget == null) return;
            final bloc = context.read<ReaderBloc>();
            if (widget.images.isNotEmpty && _scrollController.hasClients) {
              final clamped = seekTarget.clamp(0, widget.images.length - 1);
              _jumpToPage(clamped);
              _prefetchWindow(clamped);
              if (state.translationEnabled) {
                bloc.add(TranslatePageRequested(pageIndex: clamped));
              }
            }
            bloc.add(const ClearSeek());
          },
        ),
        BlocListener<ReaderBloc, ReaderState>(
          listenWhen: (prev, curr) =>
              prev.translationEnabled != curr.translationEnabled &&
              curr.translationEnabled,
          listener: (context, state) {
            if (widget.images.isEmpty) return;
            final page = state.currentPage.clamp(0, widget.images.length - 1);
            final bloc = context.read<ReaderBloc>();
            bloc.add(TranslatePageRequested(pageIndex: page));
            if (page + 1 < widget.images.length) {
              bloc.add(TranslatePageRequested(pageIndex: page + 1));
            }
          },
        ),
      ],
      child: NotificationListener<ScrollStartNotification>(
        onNotification: (notification) {
          if (notification.dragDetails != null) {
            // User initiated manual drag: cancel any pending programmatic
            // jump refinements so we never fight user scrolling.
            _jumpGeneration++;
          }
          return false;
        },
        child: GestureDetector(
          onTapUp: _onTap,
          child: BlocBuilder<ReaderBloc, ReaderState>(
            buildWhen: (prev, curr) =>
                prev.isAppendingNext != curr.isAppendingNext ||
                prev.images != curr.images ||
                prev.cropBorders != curr.cropBorders ||
                prev.translationEnabled != curr.translationEnabled ||
                prev.pageTranslations != curr.pageTranslations,
            builder: (context, state) {
              final cropAxes = state.cropBorders
                  ? BorderCropAxes.horizontalOnly
                  : BorderCropAxes.none;
              return RefreshIndicator(
                onRefresh: _onRefresh,
                child: ListView.builder(
                  controller: _scrollController,
                  cacheExtent: cacheExtent,
                  itemCount:
                      widget.images.length + (state.isAppendingNext ? 1 : 0),
                  padding: EdgeInsets.zero,
                  itemBuilder: (context, index) {
                    if (index >= widget.images.length) {
                      return const Padding(
                        padding: EdgeInsets.all(32.0),
                        child: Center(child: CircularProgressIndicator()),
                      );
                    }
                    final info = state.pageTranslations[index] ??
                        PageTranslationInfo.idle;
                    final showTranslation = state.translationEnabled;
                    final pageCrop =
                        _pageCrops[index] ?? NormalizedCropRect.full;
                    return _HeightReporter(
                      onHeightChanged: (height) {
                        _itemHeights[index] = height;
                      },
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            maxWidth: VerticalReader.maxColumnWidth,
                          ),
                          child: SizedBox(
                            width: double.infinity,
                            child: Stack(
                              alignment: Alignment.topCenter,
                              children: [
                                SizedBox(
                                  width: double.infinity,
                                  child: MangaImage(
                                    image: widget.images[index],
                                    fit: BoxFit.fitWidth,
                                    disableGesture: true,
                                    borderCropAxes: cropAxes,
                                    sourceId: state.sourceId,
                                    mangaId: state.mangaId,
                                    chapterId: state.chapterId,
                                    imageIndex: index,
                                    onCropResolved: (rect) {
                                      if (_pageCrops[index] != rect &&
                                          mounted) {
                                        setState(() {
                                          _pageCrops[index] = rect;
                                        });
                                      }
                                    },
                                  ),
                                ),
                                if (showTranslation &&
                                    info.status == PageTranslationStatus.done &&
                                    info.translation != null &&
                                    info.imageSize != null)
                                  Positioned.fill(
                                    child: IgnorePointer(
                                      child: BorderCroppedDisplay(
                                        originalSize: info.imageSize!,
                                        cropRect: pageCrop,
                                        axes: cropAxes,
                                        fit: BoxFit.fitWidth,
                                        child: CustomPaint(
                                          painter:
                                              ReaderTranslationOverlayPainter(
                                            imageSize: info.imageSize!,
                                            regions: info.translation!.regions,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                if (showTranslation &&
                                    info.status ==
                                        PageTranslationStatus.loading)
                                  const Positioned(
                                    top: 8,
                                    right: 8,
                                    child: TranslationBadge.loading(),
                                  ),
                                if (showTranslation &&
                                    info.status == PageTranslationStatus.error)
                                  Positioned(
                                    top: 8,
                                    right: 8,
                                    child: TranslationBadge.error(
                                      onTap: () => _showTranslationError(
                                        context,
                                        index,
                                        info.errorMessage,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Reports its child's laid-out height whenever layout produces a new non-zero
/// height, without triggering extra widget rebuilds.
class _HeightReporter extends SingleChildRenderObjectWidget {
  final ValueChanged<double> onHeightChanged;

  const _HeightReporter({
    required this.onHeightChanged,
    required super.child,
  });

  @override
  RenderObject createRenderObject(BuildContext context) {
    return _RenderHeightReporter(onHeightChanged);
  }

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderHeightReporter renderObject,
  ) {
    renderObject.onHeightChanged = onHeightChanged;
  }
}

class _RenderHeightReporter extends RenderProxyBox {
  ValueChanged<double> onHeightChanged;
  double? _lastHeight;

  _RenderHeightReporter(this.onHeightChanged);

  @override
  void performLayout() {
    super.performLayout();
    final newHeight = size.height;
    if (newHeight > 0 && _lastHeight != newHeight) {
      _lastHeight = newHeight;
      onHeightChanged(newHeight);
    }
  }
}
