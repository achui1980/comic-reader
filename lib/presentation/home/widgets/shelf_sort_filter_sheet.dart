import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../bloc/home_cubit.dart';
import '../bloc/home_state.dart';

/// Opens the bookshelf sort & filter modal bottom sheet.
Future<void> showShelfSortAndFilterSheet(BuildContext context) async {
  final cubit = context.read<HomeCubit>();
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (ctx) => ShelfSortFilterSheet(cubit: cubit),
  );
}

/// Modal bottom sheet content for bookshelf search, quick filters, and sort modes.
class ShelfSortFilterSheet extends StatefulWidget {
  final HomeCubit cubit;

  const ShelfSortFilterSheet({super.key, required this.cubit});

  @override
  State<ShelfSortFilterSheet> createState() => _ShelfSortFilterSheetState();
}

class _ShelfSortFilterSheetState extends State<ShelfSortFilterSheet> {
  late final TextEditingController _searchController;

  @override
  void initState() {
    super.initState();
    _searchController = TextEditingController(
      text: widget.cubit.state.searchQuery,
    );
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<HomeCubit, HomeState>(
      bloc: widget.cubit,
      builder: (context, state) {
        final theme = Theme.of(context);
        return Padding(
          padding: EdgeInsets.only(
            left: 16,
            right: 16,
            top: 12,
            bottom: MediaQuery.viewInsetsOf(context).bottom + 16,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text('排序与筛选', style: theme.textTheme.titleMedium),
                    const Spacer(),
                    TextButton(
                      onPressed: state.hasNonDefaultSortOrFilter
                          ? () {
                              _searchController.clear();
                              widget.cubit.resetSortAndFilters();
                            }
                          : null,
                      child: const Text('一键重置'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _searchController,
                  decoration: InputDecoration(
                    hintText: '搜索书架漫画...',
                    prefixIcon: const Icon(Icons.search, size: 20),
                    suffixIcon: state.searchQuery.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.clear, size: 18),
                            onPressed: () {
                              _searchController.clear();
                              widget.cubit.setSearchQuery('');
                            },
                          )
                        : null,
                    isDense: true,
                    border: const OutlineInputBorder(),
                  ),
                  onChanged: widget.cubit.setSearchQuery,
                ),
                const SizedBox(height: 16),
                Text('快捷筛选', style: theme.textTheme.labelLarge),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilterChip(
                      label: const Text('仅看未读'),
                      selected: state.filterUnreadOnly,
                      onSelected: widget.cubit.setFilterUnreadOnly,
                    ),
                    FilterChip(
                      label: const Text('仅看有新更新'),
                      selected: state.filterUpdatedOnly,
                      onSelected: widget.cubit.setFilterUpdatedOnly,
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Text('排序方式', style: theme.textTheme.labelLarge),
                const SizedBox(height: 4),
                ...ShelfSortMode.values.map((mode) {
                  final selected = state.sortMode == mode;
                  return ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      selected
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                      color: selected ? theme.colorScheme.primary : null,
                      size: 20,
                    ),
                    title: Text(mode.label),
                    selected: selected,
                    onTap: () => widget.cubit.setSortMode(mode),
                  );
                }),
              ],
            ),
          ),
        );
      },
    );
  }
}
