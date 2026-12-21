import 'package:comic_reader/app/router/routes.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/presentation/common/manga_cover_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';

import '../bloc/search_cubit.dart';
import '../bloc/search_state.dart';
import 'search_controls.dart';

/// Single-source result list.
class SingleSourceResults extends StatefulWidget {
  final ValueChanged<String> onSelectHistory;

  const SingleSourceResults({
    super.key,
    required this.onSelectHistory,
  });

  @override
  State<SingleSourceResults> createState() => _SingleSourceResultsState();
}

class _SingleSourceResultsState extends State<SingleSourceResults> {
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
            return SearchHistoryPanel(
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
                return SearchResultItem(manga: state.results[index]);
              },
            ),
          ),
        );
      },
    );
  }
}

class SearchResultItem extends StatelessWidget {
  final MangaSummary manga;

  const SearchResultItem({
    super.key,
    required this.manga,
  });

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
