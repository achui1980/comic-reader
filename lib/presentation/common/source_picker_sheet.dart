import 'dart:math' as math;

import 'package:comic_reader/data/sources/manga_source.dart';
import 'package:flutter/material.dart';

const double _kSourceTileExtent = 68.0;

/// 弹出漫画源选择底部面板，首帧直接滚动定位并高亮当前选中的漫画源。
Future<MangaSource?> showSourcePickerSheet({
  required BuildContext context,
  required List<MangaSource> sources,
  required String selectedSourceId,
}) {
  return showModalBottomSheet<MangaSource>(
    context: context,
    clipBehavior: Clip.antiAlias,
    builder: (ctx) => _SourcePickerSheet(
      sources: sources,
      selectedSourceId: selectedSourceId,
    ),
  );
}

class _SourcePickerSheet extends StatefulWidget {
  final List<MangaSource> sources;
  final String selectedSourceId;

  const _SourcePickerSheet({
    required this.sources,
    required this.selectedSourceId,
  });

  @override
  State<_SourcePickerSheet> createState() => _SourcePickerSheetState();
}

class _SourcePickerSheetState extends State<_SourcePickerSheet> {
  ScrollController? _scrollController;

  @override
  void dispose() {
    _scrollController?.dispose();
    super.dispose();
  }

  ScrollController _ensureController(double viewportHeight) {
    final existing = _scrollController;
    if (existing != null) return existing;

    final totalHeight = widget.sources.length * _kSourceTileExtent;
    final maxScrollExtent = math.max(0.0, totalHeight - viewportHeight);
    final selectedIndex = widget.sources.indexWhere(
      (s) => s.id == widget.selectedSourceId,
    );
    final initialOffset = selectedIndex <= 0
        ? 0.0
        : (selectedIndex * _kSourceTileExtent -
                (viewportHeight - _kSourceTileExtent) / 2)
            .clamp(0.0, maxScrollExtent);

    final controller = ScrollController(initialScrollOffset: initialOffset);
    _scrollController = controller;
    return controller;
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return SafeArea(
      top: false,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final totalHeight = widget.sources.length * _kSourceTileExtent;
          final viewportHeight = math.min(totalHeight, constraints.maxHeight);
          final controller = _ensureController(viewportHeight);

          return SizedBox(
            height: viewportHeight,
            child: ListView.builder(
              controller: controller,
              itemExtent: _kSourceTileExtent,
              itemCount: widget.sources.length,
              itemBuilder: (ctx, i) {
                final source = widget.sources[i];
                final isSelected = source.id == widget.selectedSourceId;
                final description = source.description?.trim() ?? '';

                return ListTile(
                  selected: isSelected,
                  selectedTileColor:
                      colorScheme.primaryContainer.withValues(alpha: 0.35),
                  title: Text(
                    source.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: isSelected
                        ? const TextStyle(fontWeight: FontWeight.w600)
                        : null,
                  ),
                  subtitle: description.isEmpty
                      ? null
                      : Text(
                          description,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (source.needsProxy)
                        const Padding(
                          padding: EdgeInsets.only(right: 4),
                          child: Icon(
                            Icons.vpn_lock,
                            color: Colors.blue,
                            size: 18,
                          ),
                        ),
                      if (source.requiresLogin && !source.isAuthenticated)
                        const Padding(
                          padding: EdgeInsets.only(right: 4),
                          child: Icon(
                            Icons.login,
                            color: Colors.orange,
                            size: 18,
                          ),
                        ),
                      if (isSelected)
                        Icon(
                          Icons.check,
                          color: colorScheme.primary,
                          size: 20,
                        ),
                    ],
                  ),
                  onTap: () => Navigator.pop(ctx, source),
                );
              },
            ),
          );
        },
      ),
    );
  }
}
