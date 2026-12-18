import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:get_it/get_it.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/domain/repositories/manga_repository.dart';
import 'package:comic_reader/data/sources/source_registry.dart';
import 'package:comic_reader/core/ai/ai_service.dart';
import 'package:comic_reader/data/local/settings_store.dart';
import 'package:comic_reader/data/local/work_group_store.dart';
import 'package:comic_reader/presentation/common/manga_cover_image.dart';
import 'package:comic_reader/app/router/routes.dart';
import 'bloc/search_cubit.dart';
import 'bloc/search_state.dart';

class SearchScreen extends StatelessWidget {
  const SearchScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final getIt = GetIt.instance;
    return BlocProvider(
      create: (_) => SearchCubit(
        repository: getIt<MangaRepository>(),
        registry: getIt<SourceRegistry>(),
        aiService: getIt.isRegistered<AiService>() ? getIt<AiService>() : null,
        workGroupStore: getIt.isRegistered<WorkGroupStore>()
            ? getIt<WorkGroupStore>()
            : null,
        settingsStore: getIt.isRegistered<SettingsStore>()
            ? getIt<SettingsStore>()
            : null,
      )..init(),
      child: const _SearchView(),
    );
  }
}

class _SearchView extends StatefulWidget {
  const _SearchView();

  @override
  State<_SearchView> createState() => _SearchViewState();
}

class _SearchViewState extends State<_SearchView> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit(BuildContext context, String value) {
    final cubit = context.read<SearchCubit>();
    cubit.submitQuery(value);
  }

  void _selectHistory(BuildContext context, String query) {
    _controller.value = TextEditingValue(
      text: query,
      selection: TextSelection.collapsed(offset: query.length),
    );
    _submit(context, query);
  }

  void _clearInput(BuildContext context) {
    _controller.clear();
    context.read<SearchCubit>().clearSearch();
  }

  void _showSourcePicker(BuildContext context, SearchCubit cubit) {
    final sources = cubit.registry.enabled;
    showModalBottomSheet(
      context: context,
      builder: (ctx) => ListView.builder(
        shrinkWrap: true,
        itemCount: sources.length,
        itemBuilder: (ctx, i) => ListTile(
          title: Text(sources[i].name),
          subtitle: Text(sources[i].description ?? ''),
          onTap: () {
            Navigator.pop(ctx);
            cubit.changeSource(sources[i].id);
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: ValueListenableBuilder<TextEditingValue>(
          valueListenable: _controller,
          builder: (context, value, _) {
            return TextField(
              controller: _controller,
              autofocus: true,
              decoration: InputDecoration(
                hintText: '搜索漫画...',
                border: InputBorder.none,
                suffixIcon: value.text.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear),
                        tooltip: '清空',
                        onPressed: () => _clearInput(context),
                      )
                    : null,
              ),
              textInputAction: TextInputAction.search,
              onSubmitted: (text) => _submit(context, text),
            );
          },
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.search),
            onPressed: () => _submit(context, _controller.text),
          ),
        ],
      ),
      body: Column(
        children: [
          // Aggregate / single-source toggle & filters
          BlocBuilder<SearchCubit, SearchState>(
            buildWhen: (prev, curr) =>
                prev.aggregateMode != curr.aggregateMode ||
                prev.sourceId != curr.sourceId ||
                prev.filters != curr.filters ||
                prev.aiMode != curr.aiMode ||
                prev.aiInterpretation != curr.aiInterpretation,
            builder: (context, state) {
              final cubit = context.read<SearchCubit>();
              final activeSource = cubit.registry.get(state.sourceId);
              final filters = activeSource?.searchFilters ?? const [];
              return Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        _ModeToggle(
                          aggregateMode: state.aggregateMode,
                          onChanged: (aggregate) =>
                              cubit.setAggregateMode(aggregate),
                        ),
                        const Spacer(),
                        _AiToggle(
                          aiMode: state.aiMode,
                          onChanged: (v) => cubit.setAiMode(v),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    if (!state.aggregateMode) ...[
                      GestureDetector(
                        onTap: () => _showSourcePicker(context, cubit),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.source_outlined,
                                size: 16, color: Colors.grey),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                activeSource?.name ?? '选择源',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontSize: 13, color: Colors.blue),
                              ),
                            ),
                            const Icon(Icons.arrow_drop_down,
                                size: 18, color: Colors.blue),
                          ],
                        ),
                      ),
                      if (filters.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              for (final filter in filters)
                                Padding(
                                  padding: const EdgeInsets.only(right: 8),
                                  child: _SearchFilterChip(
                                    option: filter,
                                    selectedValue: state.filters[filter.name] ??
                                        filter.defaultValue,
                                    onSelected: (val) =>
                                        cubit.updateFilter(filter.name, val),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ] else
                      const Text(
                        '聚合所有已启用源',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13, color: Colors.grey),
                      ),
                    if (state.aiMode && state.aiInterpretation.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(Icons.auto_awesome,
                              size: 14, color: Colors.deepPurple),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              state.aiInterpretation,
                              style: const TextStyle(
                                  fontSize: 12, color: Colors.deepPurple),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
          const Divider(height: 1),
          Expanded(
            child: BlocBuilder<SearchCubit, SearchState>(
              buildWhen: (prev, curr) => prev.aggregateMode != curr.aggregateMode,
              builder: (context, state) {
                if (state.aggregateMode) {
                  return _AggregateResults(
                    onSelectHistory: (q) => _selectHistory(context, q),
                  );
                }
                return _SingleSourceResults(
                  onSelectHistory: (q) => _selectHistory(context, q),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _SearchFilterChip extends StatelessWidget {
  final FilterOption option;
  final String selectedValue;
  final ValueChanged<String> onSelected;

  const _SearchFilterChip({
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
class _SearchHistoryPanel extends StatelessWidget {
  final List<String> history;
  final ValueChanged<String> onSelect;
  final ValueChanged<String> onDelete;
  final VoidCallback onClear;

  const _SearchHistoryPanel({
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

class _ModeToggle extends StatelessWidget {
  final bool aggregateMode;
  final ValueChanged<bool> onChanged;
  const _ModeToggle({required this.aggregateMode, required this.onChanged});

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
class _AiToggle extends StatelessWidget {
  final bool aiMode;
  final ValueChanged<bool> onChanged;
  const _AiToggle({required this.aiMode, required this.onChanged});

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

/// Single-source result list.
class _SingleSourceResults extends StatefulWidget {
  final ValueChanged<String> onSelectHistory;

  const _SingleSourceResults({required this.onSelectHistory});

  @override
  State<_SingleSourceResults> createState() => _SingleSourceResultsState();
}

class _SingleSourceResultsState extends State<_SingleSourceResults> {
  final _scrollController = ScrollController();
  String? _lastAutoProbedKey;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  /// When the first page returns fewer results than fill a screen, the list is
  /// not scrollable, so no ScrollEndNotification will ever fire and the
  /// "loading more" spinner would spin forever. Probe for the next page once
  /// after layout so the cubit can settle `hasMore` to false.
  void _autoLoadIfNotScrollable(SearchState state) {
    if (!state.hasMore || state.status != SearchStatus.loaded) return;
    final probeKey = '${state.sourceId}:${state.keyword}:${state.currentPage}';
    if (_lastAutoProbedKey == probeKey) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      if (_scrollController.position.maxScrollExtent > 0) return;
      _lastAutoProbedKey = probeKey;
      context.read<SearchCubit>().loadMore();
    });
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<SearchCubit, SearchState>(
      builder: (context, state) {
        final cubit = context.read<SearchCubit>();
        if (state.status == SearchStatus.initial ||
            state.keyword.trim().isEmpty) {
          if (state.searchHistory.isNotEmpty) {
            return _SearchHistoryPanel(
              history: state.searchHistory,
              onSelect: widget.onSelectHistory,
              onDelete: cubit.deleteHistoryItem,
              onClear: cubit.clearHistory,
            );
          }
          return const Center(
            child: Text('输入关键词搜索', style: TextStyle(color: Colors.grey)),
          );
        }
        if (state.status == SearchStatus.loading) {
          return const Center(child: CircularProgressIndicator());
        }
        if (state.status == SearchStatus.error) {
          return Center(child: Text(state.errorMessage ?? '搜索失败'));
        }
        if (state.results.isEmpty) {
          return const Center(
            child: Text('没有找到结果', style: TextStyle(color: Colors.grey)),
          );
        }
        _autoLoadIfNotScrollable(state);
        return NotificationListener<ScrollNotification>(
          onNotification: (notification) {
            if (notification is ScrollEndNotification &&
                notification.metrics.extentAfter < 200) {
              context.read<SearchCubit>().loadMore();
            }
            return false;
          },
          child: RefreshIndicator(
            onRefresh: () => context.read<SearchCubit>().refresh(),
            child: ListView.builder(
              controller: _scrollController,
              itemCount: state.results.length + (state.hasMore ? 1 : 0),
              itemBuilder: (context, index) {
                if (index >= state.results.length) {
                  return const Padding(
                    padding: EdgeInsets.all(16),
                    child: Center(
                        child: CircularProgressIndicator(strokeWidth: 2)),
                  );
                }
                return _SearchResultItem(manga: state.results[index]);
              },
            ),
          ),
        );
      },
    );
  }
}

/// 跨源聚合结果列表：支持流式渐进展示、顶部细进度条、同作品聚合与按源切换。
class _AggregateResults extends StatefulWidget {
  final ValueChanged<String> onSelectHistory;

  const _AggregateResults({required this.onSelectHistory});

  @override
  State<_AggregateResults> createState() => _AggregateResultsState();
}

class _AggregateResultsState extends State<_AggregateResults> {
  bool _groupByWork = true;

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<SearchCubit, SearchState>(
      builder: (context, state) {
        final cubit = context.read<SearchCubit>();

        if (state.status == SearchStatus.initial ||
            state.keyword.trim().isEmpty) {
          if (state.searchHistory.isNotEmpty) {
            return _SearchHistoryPanel(
              history: state.searchHistory,
              onSelect: widget.onSelectHistory,
              onDelete: cubit.deleteHistoryItem,
              onClear: cubit.clearHistory,
            );
          }
          return const Center(
            child: Text('输入关键词聚合搜索', style: TextStyle(color: Colors.grey)),
          );
        }

        if (state.status == SearchStatus.error && state.slices.isEmpty) {
          return Center(child: Text(state.errorMessage ?? '搜索失败'));
        }

        // 尚无非空结果返回且仍有数据源在请求中
        if (state.status == SearchStatus.loading) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const CircularProgressIndicator(),
                if (state.totalSourcesCount > 0) ...[
                  const SizedBox(height: 12),
                  Text(
                    '正在搜索各数据源 (${state.completedSourcesCount}/${state.totalSourcesCount})...',
                    style: const TextStyle(fontSize: 13, color: Colors.grey),
                  ),
                ],
              ],
            ),
          );
        }

        final nonEmptySlices = state.slices.values
            .where((s) => s.results.isNotEmpty)
            .toList(growable: false);
        final failedSlices = state.slices.values
            .where((s) => s.status == SearchStatus.error)
            .toList(growable: false);

        return Column(
          children: [
            _AggregateStatusBanner(
              completedSourcesCount: state.completedSourcesCount,
              totalSourcesCount: state.totalSourcesCount,
              failedSourcesCount: state.failedSourcesCount,
              isSearching: state.isSearching,
              groupByWork: _groupByWork,
              onToggleView: () => setState(() => _groupByWork = !_groupByWork),
            ),
            Expanded(
              child: (state.aggregatedGroups.isEmpty && failedSlices.isEmpty)
                  ? const Center(
                      child:
                          Text('没有找到结果', style: TextStyle(color: Colors.grey)),
                    )
                  : RefreshIndicator(
                      onRefresh: () => cubit.refresh(),
                      child: _groupByWork
                          ? ListView.builder(
                              itemCount: state.aggregatedGroups.length +
                                  failedSlices.length,
                              itemBuilder: (context, index) {
                                if (index < state.aggregatedGroups.length) {
                                  return _WorkGroupItem(
                                    group: state.aggregatedGroups[index],
                                    slices: state.slices,
                                  );
                                }
                                final failedSlice = failedSlices[
                                    index - state.aggregatedGroups.length];
                                return _SourceGroup(slice: failedSlice);
                              },
                            )
                          : ListView.builder(
                              itemCount:
                                  nonEmptySlices.length + failedSlices.length,
                              itemBuilder: (context, index) {
                                if (index < nonEmptySlices.length) {
                                  return _SourceGroup(
                                      slice: nonEmptySlices[index]);
                                }
                                final failedSlice = failedSlices[
                                    index - nonEmptySlices.length];
                                return _SourceGroup(slice: failedSlice);
                              },
                            ),
                    ),
            ),
          ],
        );
      },
    );
  }
}

class _AggregateStatusBanner extends StatelessWidget {
  final int completedSourcesCount;
  final int totalSourcesCount;
  final int failedSourcesCount;
  final bool isSearching;
  final bool groupByWork;
  final VoidCallback onToggleView;

  const _AggregateStatusBanner({
    required this.completedSourcesCount,
    required this.totalSourcesCount,
    required this.failedSourcesCount,
    required this.isSearching,
    required this.groupByWork,
    required this.onToggleView,
  });

  @override
  Widget build(BuildContext context) {
    if (totalSourcesCount <= 0) {
      return const SizedBox.shrink();
    }

    final String summaryText;
    if (isSearching) {
      summaryText = '已完成 $completedSourcesCount / $totalSourcesCount 个源...';
    } else if (failedSourcesCount > 0) {
      summaryText = '已搜索 $totalSourcesCount 个源（$failedSourcesCount 个超时/失败）';
    } else {
      summaryText = '已搜索 $totalSourcesCount 个源';
    }

    final progress = totalSourcesCount > 0
        ? (completedSourcesCount / totalSourcesCount).clamp(0.0, 1.0)
        : null;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (isSearching)
          LinearProgressIndicator(
            value: progress,
            minHeight: 2,
          ),
        Container(
          width: double.infinity,
          color: Theme.of(context)
              .colorScheme
              .surfaceContainerHighest
              .withValues(alpha: 0.45),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            children: [
              if (isSearching) ...[
                const SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Text(
                  summaryText,
                  style: const TextStyle(fontSize: 12, color: Colors.grey),
                ),
              ),
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: onToggleView,
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  child: Text(
                    groupByWork ? '按源查看' : '按作品聚合',
                    style: const TextStyle(fontSize: 12, color: Colors.blue),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 跨源同作品聚合卡片：合并多源同名作品并展示来源标签。
class _WorkGroupItem extends StatelessWidget {
  final WorkGroup group;
  final Map<String, SourceSearchSlice> slices;

  const _WorkGroupItem({
    required this.group,
    required this.slices,
  });

  MangaSummary? _findSummary(WorkGroupMember member) {
    final slice = slices[member.sourceId];
    if (slice == null) return null;
    for (final m in slice.results) {
      if (m.id == member.mangaId) return m;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    if (group.members.isEmpty) return const SizedBox.shrink();
    final cubit = context.read<SearchCubit>();
    final primary = group.members.first;
    final primarySummary = _findSummary(primary);

    return ListTile(
      leading: ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: SizedBox(
          width: 48,
          height: 64,
          child: MangaCoverImage(
            imageUrl: primarySummary?.coverUrl ?? primary.coverUrl,
            mangaId: primary.mangaId,
            headers: primarySummary?.headers,
            sourceId: primary.sourceId,
            fit: BoxFit.cover,
          ),
        ),
      ),
      title: Text(
        group.displayTitle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (group.author.isNotEmpty)
            Text(
              group.author,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12),
            ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              for (final member in group.members)
                InkWell(
                  borderRadius: BorderRadius.circular(4),
                  onTap: () => context.push(
                    AppRoutes.detailPath(member.sourceId, member.mangaId),
                  ),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(4),
                      color:
                          Theme.of(context).colorScheme.surfaceContainerHighest,
                    ),
                    child: Text(
                      cubit.registry.get(member.sourceId)?.shortName ??
                          member.sourceId,
                      style: const TextStyle(fontSize: 10),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
      trailing: group.members.length > 1
          ? Text(
              '${group.members.length} 个源',
              style: const TextStyle(fontSize: 11, color: Colors.blue),
            )
          : (primarySummary?.latestChapter != null
              ? Text(
                  primarySummary!.latestChapter!,
                  style: const TextStyle(fontSize: 11, color: Colors.grey),
                )
              : null),
      onTap: () => context.push(
        AppRoutes.detailPath(primary.sourceId, primary.mangaId),
      ),
    );
  }
}

/// A collapsible group showing one source's results/loading/error state.
class _SourceGroup extends StatelessWidget {
  final SourceSearchSlice slice;
  const _SourceGroup({required this.slice});

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<SearchCubit>();
    final source = cubit.registry.get(slice.sourceId);
    final sourceName = source?.name ?? slice.sourceId;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Source header
        Container(
          width: double.infinity,
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              const Icon(Icons.source_outlined, size: 16, color: Colors.grey),
              const SizedBox(width: 6),
              Text(
                sourceName,
                style:
                    const TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
              ),
              const SizedBox(width: 8),
              if (slice.status == SearchStatus.loading ||
                  slice.status == SearchStatus.loadingMore)
                const SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else if (slice.status == SearchStatus.loaded)
                Text(
                  '${slice.results.length} 条',
                  style: const TextStyle(fontSize: 11, color: Colors.grey),
                ),
              const Spacer(),
              if (slice.status == SearchStatus.error)
                TextButton.icon(
                  onPressed: () => cubit.retrySource(slice.sourceId),
                  icon: const Icon(Icons.refresh, size: 14),
                  label: const Text('重试', style: TextStyle(fontSize: 12)),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
            ],
          ),
        ),
        // Source body
        if (slice.status == SearchStatus.error)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              slice.errorMessage ?? '加载失败',
              style: const TextStyle(fontSize: 12, color: Colors.red),
            ),
          )
        else if (slice.status == SearchStatus.loaded && slice.results.isEmpty)
          const Padding(
            padding: EdgeInsets.all(12),
            child: Text('没有结果',
                style: TextStyle(fontSize: 12, color: Colors.grey)),
          )
        else
          ...slice.results.map((m) => _SearchResultItem(manga: m)),
        // Load more for this source
        if (slice.status == SearchStatus.loaded && slice.hasMore)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Center(
              child: TextButton(
                onPressed: () => cubit.loadMoreSource(slice.sourceId),
                child: const Text('加载更多', style: TextStyle(fontSize: 12)),
              ),
            ),
          )
        else if (slice.status == SearchStatus.loadingMore)
          const Padding(
            padding: EdgeInsets.all(8),
            child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
          ),
      ],
    );
  }
}

class _SearchResultItem extends StatelessWidget {
  final MangaSummary manga;
  const _SearchResultItem({required this.manga});

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: SizedBox(
          width: 48,
          height: 64,
          child: MangaCoverImage(
            imageUrl: manga.coverUrl,
            mangaId: manga.id,
            headers: manga.headers,
            sourceId: manga.sourceId,
            fit: BoxFit.cover,
          ),
        ),
      ),
      title: Text(manga.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle:
          Text(manga.author, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: manga.latestChapter != null
          ? Text(manga.latestChapter!,
              style: const TextStyle(fontSize: 11, color: Colors.grey))
          : null,
      onTap: () =>
          context.push(AppRoutes.detailPath(manga.sourceId, manga.id)),
    );
  }
}
