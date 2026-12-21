import 'package:comic_reader/app/router/routes.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/presentation/common/manga_cover_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';

import '../bloc/search_cubit.dart';
import '../bloc/search_state.dart';
import 'search_controls.dart';
import 'single_source_results.dart';

/// 跨源聚合结果列表：支持流式渐进展示、顶部细进度条、同作品聚合与按源切换。
class AggregateResults extends StatefulWidget {
  final ValueChanged<String> onSelectHistory;

  const AggregateResults({
    super.key,
    required this.onSelectHistory,
  });

  @override
  State<AggregateResults> createState() => _AggregateResultsState();
}

class _AggregateResultsState extends State<AggregateResults> {
  bool _groupByWork = true;

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<SearchCubit, SearchState>(
      builder: (context, state) {
        final cubit = context.read<SearchCubit>();

        if (state.status == SearchStatus.initial ||
            state.keyword.trim().isEmpty) {
          if (state.searchHistory.isNotEmpty) {
            return SearchHistoryPanel(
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
            AggregateStatusBanner(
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
                                  return WorkGroupItem(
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

class AggregateStatusBanner extends StatelessWidget {
  final int completedSourcesCount;
  final int totalSourcesCount;
  final int failedSourcesCount;
  final bool isSearching;
  final bool groupByWork;
  final VoidCallback onToggleView;

  const AggregateStatusBanner({
    super.key,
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
class WorkGroupItem extends StatelessWidget {
  final WorkGroup group;
  final Map<String, SourceSearchSlice> slices;

  const WorkGroupItem({
    super.key,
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
          ...slice.results.map((m) => SearchResultItem(manga: m)),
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
