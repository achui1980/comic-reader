import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:get_it/get_it.dart';
import 'package:comic_reader/app/router/routes.dart';
import 'package:comic_reader/data/local/settings_store.dart' show DualPageMode;
import 'package:comic_reader/data/sources/source_registry.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_bloc.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_event.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_state.dart';
import 'package:comic_reader/presentation/reader/reader_screen.dart'
    show formatReaderPageLabel, resolveReaderViewportSize;
import 'package:comic_reader/presentation/reader/spread_layout_calculator.dart';

/// Transparent overlay with reader controls.
/// Shows a top bar (back button, title) and bottom bar (page slider, chapter nav).
class ReaderControls extends StatelessWidget {
  const ReaderControls({super.key});

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<ReaderBloc, ReaderState>(
      builder: (context, state) {
        return Column(
          children: [
            // Top bar
            _TopBar(
              title: state.chapterTitle ?? '',
              sourceId: state.sourceId,
              mangaId: state.mangaId,
              chapterId: state.chapterId,
              translationFeatureEnabled: state.translationFeatureEnabled,
              translationEnabled: state.translationEnabled,
              layoutMode: state.layoutMode,
            ),
            const Spacer(),
            // Bottom bar
            _BottomBar(state: state),
          ],
        );
      },
    );
  }
}

class _TopBar extends StatelessWidget {
  final String title;
  final String sourceId;
  final String mangaId;
  final String chapterId;
  final bool translationFeatureEnabled;
  final bool translationEnabled;
  final LayoutMode layoutMode;
  const _TopBar({
    required this.title,
    required this.sourceId,
    required this.mangaId,
    required this.chapterId,
    required this.translationFeatureEnabled,
    required this.translationEnabled,
    required this.layoutMode,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xCC000000), Color(0x00000000)],
        ),
      ),
      padding: EdgeInsets.only(
        top: MediaQuery.of(context).padding.top,
        left: 4,
        right: 16,
        bottom: 12,
      ),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.arrow_back, color: Colors.white),
            onPressed: () => context.pop(),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              title,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.w500,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          // Translation toggle: hidden unless the global feature toggle
          // (settings → 漫画翻译) is on, since the feature needs a ~460MB
          // model download and a user-supplied AI key. Available in both
          // vertical and horizontal reader modes.
          if (translationFeatureEnabled)
            IconButton(
              icon: Icon(
                translationEnabled ? Icons.translate : Icons.translate_outlined,
                color: translationEnabled
                    ? Colors.lightBlueAccent
                    : Colors.white,
              ),
              tooltip: translationEnabled ? '关闭翻译' : '翻译本章',
              onPressed: () => context.read<ReaderBloc>().add(
                TranslateChapterToggled(enabled: !translationEnabled),
              ),
            ),
          // Open in built-in browser button
          IconButton(
            icon: const Icon(Icons.open_in_browser, color: Colors.white),
            onPressed: () {
              final registry = GetIt.instance<SourceRegistry>();
              final source = registry.get(sourceId);
              if (source != null) {
                final url = source.getChapterWebUrl(mangaId, chapterId);
                if (url != null) {
                  context.push(
                    AppRoutes.webviewPath(sourceId),
                    extra: {'url': url},
                  );
                }
              }
            },
            tooltip: '浏览器阅读',
          ),
        ],
      ),
    );
  }
}

class _BottomBar extends StatefulWidget {
  final ReaderState state;

  const _BottomBar({required this.state});

  @override
  State<_BottomBar> createState() => _BottomBarState();
}

class _BottomBarState extends State<_BottomBar> {
  double? _dragValue;
  int? _lastDispatchedSeekPage;

  int get _effectiveTotalPages => widget.state.images.isNotEmpty
      ? widget.state.images.length
      : widget.state.totalPages;

  int _resolveSeekTarget(ReaderState state, Size viewportSize, double rawValue) {
    final total = _effectiveTotalPages;
    if (total <= 0) return 0;
    final rawPage = rawValue.round().clamp(0, total - 1);
    if (!state.isDualPageActiveFor(viewportSize)) {
      return rawPage;
    }
    final spreads = state.spreadsFor(viewportSize);
    if (spreads.isEmpty) return rawPage;
    final idx = SpreadLayoutCalculator.spreadIndexForPage(spreads, rawPage);
    if (idx < 0 || idx >= spreads.length) return rawPage;
    return spreads[idx].primaryPage;
  }

  void _showDisplaySettingsSheet(BuildContext context, ReaderBloc bloc) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF1C1C1E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => BlocProvider<ReaderBloc>.value(
        value: bloc,
        child: const _ReaderDisplaySettingsSheet(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final bloc = context.read<ReaderBloc>();
    final viewportSize = resolveReaderViewportSize(context, state);
    final totalPages = _effectiveTotalPages;
    final maxPageIndex = (totalPages - 1).toDouble();

    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [Color(0xCC000000), Color(0x00000000)],
        ),
      ),
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).padding.bottom + 8,
        left: 16,
        right: 16,
        top: 12,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Page indicator + quick display settings + layout toggle
          Row(
            children: [
              Text(
                formatReaderPageLabel(state, viewportSize: viewportSize),
                style: const TextStyle(color: Colors.white70, fontSize: 13),
              ),
              const Spacer(),
              IconButton(
                icon: const Icon(
                  Icons.tune_rounded,
                  color: Colors.white,
                  size: 20,
                ),
                onPressed: () => _showDisplaySettingsSheet(context, bloc),
                tooltip: '显示与双页设置',
              ),
              // Layout toggle button
              IconButton(
                icon: Icon(
                  state.layoutMode == LayoutMode.horizontal
                      ? Icons.view_day_outlined
                      : Icons.view_carousel_outlined,
                  color: Colors.white,
                  size: 20,
                ),
                onPressed: () {
                  bloc.add(
                    ChangeLayoutMode(
                      state.layoutMode == LayoutMode.horizontal
                          ? LayoutMode.vertical
                          : LayoutMode.horizontal,
                    ),
                  );
                },
                tooltip:
                    state.layoutMode == LayoutMode.horizontal ? '切换竖向' : '切换横向',
              ),
            ],
          ),
          // Page slider
          if (totalPages > 1)
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 2,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
                activeTrackColor: Colors.white,
                inactiveTrackColor: Colors.white24,
                thumbColor: Colors.white,
              ),
              child: Slider(
                value: (_dragValue ?? state.currentPage.toDouble())
                    .clamp(0.0, maxPageIndex),
                min: 0,
                max: maxPageIndex,
                onChangeStart: (value) {
                  setState(() {
                    _dragValue = value;
                    _lastDispatchedSeekPage = state.currentPage;
                  });
                },
                onChanged: (value) {
                  final target =
                      _resolveSeekTarget(state, viewportSize, value);
                  if (_dragValue != null) {
                    setState(() {
                      _dragValue = value;
                    });
                    if (target != _lastDispatchedSeekPage) {
                      _lastDispatchedSeekPage = target;
                      bloc.add(SeekToPage(target));
                    }
                  } else {
                    bloc.add(SeekToPage(target));
                  }
                },
                onChangeEnd: (value) {
                  final target =
                      _resolveSeekTarget(state, viewportSize, value);
                  final shouldDispatch = target != _lastDispatchedSeekPage &&
                      target != state.currentPage;
                  setState(() {
                    _dragValue = null;
                    _lastDispatchedSeekPage = null;
                  });
                  if (shouldDispatch) {
                    bloc.add(SeekToPage(target));
                  }
                },
              ),
            ),
          // Chapter navigation
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              TextButton.icon(
                onPressed: state.hasPreviousChapter
                    ? () => bloc.add(const LoadPreviousChapter())
                    : null,
                icon: const Icon(Icons.skip_previous, size: 18),
                label: const Text('上一话'),
                style: TextButton.styleFrom(foregroundColor: Colors.white),
              ),
              TextButton.icon(
                onPressed: state.hasNextChapter
                    ? () => bloc.add(const LoadNextChapter())
                    : null,
                icon: const Icon(Icons.skip_next, size: 18),
                label: const Text('下一话'),
                style: TextButton.styleFrom(foregroundColor: Colors.white),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ReaderDisplaySettingsSheet extends StatelessWidget {
  const _ReaderDisplaySettingsSheet();

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: ThemeData.dark(useMaterial3: true),
      child: SafeArea(
        child: BlocBuilder<ReaderBloc, ReaderState>(
          builder: (context, state) {
            final bloc = context.read<ReaderBloc>();
            final isHorizontal = state.layoutMode == LayoutMode.horizontal;

            return SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: Colors.white24,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          '显示与双页设置',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (state.hasMangaPrefsOverride)
                        TextButton(
                          onPressed: () =>
                              bloc.add(const ResetMangaReaderPrefs()),
                          child: const Text('恢复全局默认'),
                        ),
                    ],
                  ),
                  Text(
                    state.hasMangaPrefsOverride
                        ? '当前已为本漫画单独保存阅读偏好（不影响其他漫画）'
                        : '在此修改仅对本漫画生效并自动记忆',
                    style: const TextStyle(
                      color: Colors.white54,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    '双页并排',
                    style: TextStyle(
                      color: isHorizontal ? Colors.white : Colors.white54,
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    isHorizontal
                        ? '将左右两半单页拼成完整跨页；「自动宽屏」遇到竖长条漫会自动保持单页'
                        : '仅横向翻页模式生效（当前为竖向条漫模式）',
                    style: const TextStyle(
                      color: Colors.white60,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: SegmentedButton<DualPageMode>(
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment(
                          value: DualPageMode.single,
                          label: Text('单页'),
                        ),
                        ButtonSegment(
                          value: DualPageMode.auto,
                          label: Text('自动宽屏'),
                        ),
                        ButtonSegment(
                          value: DualPageMode.dual,
                          label: Text('双页'),
                        ),
                      ],
                      selected: {state.dualPageMode},
                      onSelectionChanged: isHorizontal
                          ? (selection) => bloc.add(
                                ChangeDualPageMode(selection.first),
                              )
                          : null,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    '翻页与跨页方向',
                    style: TextStyle(
                      color: isHorizontal ? Colors.white : Colors.white54,
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    isHorizontal
                        ? '日漫跨页大图左右顺序相反时，切换为「从右到左 (日漫)」即可正确拼合'
                        : '翻页方向在竖向滚动模式下无需设置',
                    style: const TextStyle(
                      color: Colors.white60,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: SegmentedButton<ReadingDirection>(
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment(
                          value: ReadingDirection.ltr,
                          label: Text('从左到右'),
                        ),
                        ButtonSegment(
                          value: ReadingDirection.rtl,
                          label: Text('从右到左 (日漫)'),
                        ),
                      ],
                      selected: {state.direction},
                      onSelectionChanged: isHorizontal
                          ? (selection) => bloc.add(
                                ChangeDirection(selection.first),
                              )
                          : null,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('首页封面单独显示'),
                    subtitle: const Text(
                      '双页左右错开一页时，开关此项即可一键对齐跨页配对',
                      style: TextStyle(fontSize: 12, color: Colors.white60),
                    ),
                    value: state.dualPageCoverAlone,
                    onChanged: isHorizontal
                        ? (_) => bloc.add(const ToggleDualPageCoverAlone())
                        : null,
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('自动裁切白边/黑边'),
                    subtitle: const Text(
                      '横向四边贴合消除跨页中缝白条，条漫仅裁左右边',
                      style: TextStyle(fontSize: 12, color: Colors.white60),
                    ),
                    value: state.cropBorders,
                    onChanged: (_) => bloc.add(const ToggleCropBorders()),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
