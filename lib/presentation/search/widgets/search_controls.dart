import 'package:comic_reader/domain/entities/entities.dart';
import 'package:flutter/material.dart';

class SearchFilterChip extends StatelessWidget {
  final FilterOption option;
  final String selectedValue;
  final ValueChanged<String> onSelected;

  const SearchFilterChip({
    super.key,
    required this.option,
    required this.selectedValue,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    final selectedLabel = option.choices
            .where((c) => c.value == selectedValue)
            .map((c) => c.label)
            .firstOrNull ??
        option.label;
    return PopupMenuButton<String>(
      onSelected: onSelected,
      itemBuilder: (ctx) => [
        for (final choice in option.choices)
          PopupMenuItem<String>(
            value: choice.value,
            child: Text(choice.label),
          ),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '${option.label}: $selectedLabel',
              style: const TextStyle(fontSize: 12),
            ),
            const SizedBox(width: 2),
            const Icon(Icons.arrow_drop_down, size: 16),
          ],
        ),
      ),
    );
  }
}

/// 搜索历史面板：展示最近搜索词条，支持点击立即搜索、单条删除与一键清空。
class SearchHistoryPanel extends StatelessWidget {
  final List<String> history;
  final ValueChanged<String> onSelect;
  final ValueChanged<String> onDelete;
  final VoidCallback onClear;

  const SearchHistoryPanel({
    super.key,
    required this.history,
    required this.onSelect,
    required this.onDelete,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topLeft,
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.history, size: 16, color: Colors.grey),
                const SizedBox(width: 6),
                const Text(
                  '最近搜索',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
                const Spacer(),
                TextButton(
                  onPressed: onClear,
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('清空', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final item in history)
                  InputChip(
                    label: Text(item, style: const TextStyle(fontSize: 13)),
                    deleteIcon: const Icon(Icons.close, size: 16),
                    deleteButtonTooltipMessage: '删除',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => onSelect(item),
                    onDeleted: () => onDelete(item),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class SearchModeToggle extends StatelessWidget {
  final bool aggregateMode;
  final ValueChanged<bool> onChanged;

  const SearchModeToggle({
    super.key,
    required this.aggregateMode,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return SegmentedButton<bool>(
      showSelectedIcon: false,
      style: const ButtonStyle(
        visualDensity: VisualDensity.compact,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      segments: const [
        ButtonSegment(
            value: false, label: Text('单源', style: TextStyle(fontSize: 12))),
        ButtonSegment(
            value: true, label: Text('聚合', style: TextStyle(fontSize: 12))),
      ],
      selected: {aggregateMode},
      onSelectionChanged: (set) => onChanged(set.first),
    );
  }
}

/// Small toggle enabling AI natural-language search interpretation.
class SearchAiToggle extends StatelessWidget {
  final bool aiMode;
  final ValueChanged<bool> onChanged;

  const SearchAiToggle({
    super.key,
    required this.aiMode,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: () => onChanged(!aiMode),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.auto_awesome,
              size: 16,
              color: aiMode ? Colors.deepPurple : Colors.grey,
            ),
            const SizedBox(width: 4),
            Text(
              'AI 搜索',
              style: TextStyle(
                fontSize: 12,
                color: aiMode ? Colors.deepPurple : Colors.grey,
                fontWeight: aiMode ? FontWeight.w600 : FontWeight.normal,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
