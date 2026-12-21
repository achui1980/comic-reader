import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:get_it/get_it.dart';
import 'package:comic_reader/app/router/routes.dart';
import 'package:comic_reader/core/utils/responsive.dart';
import 'package:comic_reader/data/local/favorites_store.dart';
import 'package:comic_reader/data/local/update_store.dart';
import 'package:comic_reader/data/local/category_store.dart';
import 'package:comic_reader/data/local/download_manager.dart';
import 'package:comic_reader/data/local/library_update_service.dart';
import 'package:comic_reader/data/local/reading_history_store.dart';
import 'package:comic_reader/data/sources/source_registry.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/domain/repositories/manga_repository.dart';
import 'package:comic_reader/presentation/downloads/download_drawer.dart';
import 'bloc/home_cubit.dart';
import 'bloc/home_state.dart';
import 'widgets/shelf_category_dialogs.dart';
import 'widgets/shelf_manga_card.dart';
import 'widgets/shelf_sort_filter_sheet.dart';

/// Home screen showing user's favorite manga bookshelf.
class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (_) => HomeCubit(
        favoritesStore: GetIt.instance<FavoritesStore>(),
        updateStore: GetIt.instance<UpdateStore>(),
        categoryStore: GetIt.instance<CategoryStore>(),
        libraryUpdateService: GetIt.instance<LibraryUpdateService>(),
        repository: GetIt.instance<MangaRepository>(),
        historyStore: GetIt.instance<ReadingHistoryStore>(),
        downloadManager: GetIt.instance<DownloadManager>(),
      )..loadFavorites(),
      child: const _HomeView(),
    );
  }
}

class _HomeView extends StatefulWidget {
  const _HomeView();

  @override
  State<_HomeView> createState() => _HomeViewState();
}

class _HomeViewState extends State<_HomeView> {
  late final FavoritesStore _favoritesStore;

  @override
  void initState() {
    super.initState();
    _favoritesStore = GetIt.instance<FavoritesStore>();
    _favoritesStore.notifier.addListener(_onFavoritesChanged);
  }

  @override
  void dispose() {
    _favoritesStore.notifier.removeListener(_onFavoritesChanged);
    super.dispose();
  }

  void _onFavoritesChanged() {
    context.read<HomeCubit>().loadFavorites();
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<HomeCubit, HomeState>(
      builder: (context, state) {
        return Scaffold(
          appBar: state.isSelecting
              ? _buildSelectionAppBar(context, state)
              : AppBar(
                  title: const Text('漫画阅读器'),
                  actions: [
                    _buildUpdateAction(context, state),
                    ListenableBuilder(
                      listenable: GetIt.instance<DownloadManager>(),
                      builder: (context, _) {
                        final manager = GetIt.instance<DownloadManager>();
                        return IconButton(
                          icon: Badge(
                            isLabelVisible: manager.activeCount > 0,
                            label: Text('${manager.activeCount}'),
                            child: const Icon(Icons.download),
                          ),
                          tooltip: '下载',
                          onPressed: () => DownloadDrawer.show(context),
                        );
                      },
                    ),
                    IconButton(
                      icon: const Icon(Icons.search),
                      tooltip: '搜索',
                      onPressed: () => context.push(AppRoutes.search),
                    ),
                    IconButton(
                      icon: const Icon(Icons.history),
                      tooltip: '最近阅读',
                      onPressed: () => context.push(AppRoutes.history),
                    ),
                    IconButton(
                      icon: Badge(
                        isLabelVisible: state.hasNonDefaultSortOrFilter,
                        child: Icon(
                          Icons.tune,
                          color: state.hasNonDefaultSortOrFilter
                              ? Theme.of(context).colorScheme.primary
                              : null,
                        ),
                      ),
                      tooltip: '排序与筛选',
                      onPressed: () => showShelfSortAndFilterSheet(context),
                    ),
                    IconButton(
                      icon: const Icon(Icons.label_outline),
                      tooltip: '分类管理',
                      onPressed: () => showShelfCategoryManager(context),
                    ),
                  ],
                ),
          body: _buildBody(context, state),
        );
      },
    );
  }

  PreferredSizeWidget _buildSelectionAppBar(
    BuildContext context,
    HomeState state,
  ) {
    return AppBar(
      leading: IconButton(
        icon: const Icon(Icons.close),
        onPressed: () => context.read<HomeCubit>().exitSelectionMode(),
      ),
      title: Text('已选 ${state.selectedKeys.length} 项'),
      actions: [
        IconButton(
          icon: const Icon(Icons.select_all),
          tooltip: '全选',
          onPressed: () => context.read<HomeCubit>().selectAll(),
        ),
        IconButton(
          icon: const Icon(Icons.download),
          tooltip: '下载所选',
          onPressed: state.selectedKeys.isEmpty
              ? null
              : () => _queueUnreadDownload(
                  context,
                  action: (cubit) => cubit.downloadSelected(),
                  emptyMessage: '所选漫画均无未读章节',
                ),
        ),
        IconButton(
          icon: const Icon(Icons.label),
          tooltip: '设置分类',
          onPressed: state.selectedKeys.isEmpty
              ? null
              : () => showSetMangaCategoriesDialog(context, state),
        ),
        IconButton(
          icon: const Icon(Icons.delete),
          tooltip: '删除',
          onPressed: () => _confirmDelete(context, state),
        ),
      ],
    );
  }

  Future<void> _confirmDelete(BuildContext context, HomeState state) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认删除'),
        content: Text('确定要从书架移除 ${state.selectedKeys.length} 部漫画吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('删除', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (confirmed == true && context.mounted) {
      context.read<HomeCubit>().deleteSelected();
    }
  }

  /// Runs an unread-chapter download action and shows a result SnackBar.
  Future<void> _queueUnreadDownload(
    BuildContext context, {
    required Future<int> Function(HomeCubit cubit) action,
    required String emptyMessage,
  }) async {
    final cubit = context.read<HomeCubit>();
    final messenger = ScaffoldMessenger.of(context);
    var count = 0;
    String? errorMessage;
    try {
      count = await action(cubit);
    } catch (e) {
      errorMessage = e.toString();
    }
    if (!context.mounted) return;
    final message = errorMessage != null
        ? '加入下载队列失败：$errorMessage'
        : (count > 0 ? '已加入下载队列 ($count章)' : emptyMessage);
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _onCardTap(
    BuildContext context,
    MangaSummary manga,
    HomeState state,
    bool hasNewUpdate,
  ) async {
    final cubit = context.read<HomeCubit>();
    if (state.isSelecting) {
      cubit.toggleSelection(manga.sourceId, manga.id);
      return;
    }
    if (hasNewUpdate) cubit.clearUpdate(manga.sourceId, manga.id);
    await context.push(
      AppRoutes.detail
          .replaceFirst(':sourceId', manga.sourceId)
          .replaceFirst(':mangaId', manga.id),
    );
    if (mounted) cubit.loadFavorites();
  }

  Widget _buildUpdateAction(BuildContext context, HomeState state) {
    if (state.status == HomeStatus.updating) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 6),
            Text(
              '${state.updateProgress + 1}/${state.updateTotal}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      );
    }
    return IconButton(
      icon: const Icon(Icons.refresh),
      tooltip: '检查更新',
      onPressed: () => context.read<HomeCubit>().batchUpdate(),
    );
  }

  Widget _buildBody(BuildContext context, HomeState state) {
    if (state.status == HomeStatus.loading ||
        state.status == HomeStatus.initial) {
      return const Center(child: CircularProgressIndicator());
    }
    if (state.favorites.isEmpty) {
      return _buildEmptyState(context);
    }
    final filtered = state.filteredFavorites;
    return Column(
      children: [
        _buildCategoryTabs(context, state),
        Expanded(
          child: filtered.isEmpty
              ? (state.hasActiveShelfFilters
                    ? _buildFilteredPlaceholder(
                        context,
                        icon: Icons.filter_alt_off_outlined,
                        message: '当前筛选条件下暂无漫画',
                        action: FilledButton.tonalIcon(
                          onPressed: () =>
                              context.read<HomeCubit>().clearFilters(),
                          icon: const Icon(Icons.filter_alt_off, size: 18),
                          label: const Text('清除筛选'),
                        ),
                      )
                    : _buildFilteredPlaceholder(
                        context,
                        icon: Icons.filter_none,
                        message: '该分类暂无漫画',
                      ))
              : Responsive.constrainedContent(
                  context: context,
                  child: RefreshIndicator(
                    onRefresh: () => context.read<HomeCubit>().loadFavorites(),
                    child: GridView.builder(
                      padding: const EdgeInsets.all(12),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: Responsive.gridColumns(context),
                        childAspectRatio: 0.65,
                        crossAxisSpacing: 10,
                        mainAxisSpacing: 10,
                      ),
                      itemCount: filtered.length,
                      itemBuilder: (context, index) =>
                          _buildGridCard(context, filtered[index], state),
                    ),
                  ),
                ),
        ),
      ],
    );
  }

  Widget _buildGridCard(
    BuildContext context,
    MangaSummary manga,
    HomeState state,
  ) {
    final hasNewUpdate = state.hasUpdate(manga.sourceId, manga.id);
    final isSelected = state.selectedKeys.contains(
      '${manga.sourceId}_${manga.id}',
    );
    final sourceName = GetIt.instance<SourceRegistry>()
        .get(manga.sourceId)
        ?.shortName;
    return ShelfMangaCard(
      manga: manga,
      sourceName: sourceName,
      unreadCount: state.unreadCount(manga.sourceId, manga.id),
      hasNewUpdate: hasNewUpdate,
      isSelecting: state.isSelecting,
      isSelected: isSelected,
      onTap: () => _onCardTap(context, manga, state, hasNewUpdate),
      onLongPress: () {
        if (!state.isSelecting) {
          context.read<HomeCubit>().enterSelectionMode(
            manga.sourceId,
            manga.id,
          );
        }
      },
      onDownloadTap: () => _queueUnreadDownload(
        context,
        action: (cubit) => cubit.downloadUnread(manga),
        emptyMessage: '本漫画暂无未读章节',
      ),
    );
  }

  /// Horizontal category tab bar: All | Uncategorized | `<custom categories...>`
  Widget _buildCategoryTabs(BuildContext context, HomeState state) {
    final tabs = <({String id, String name})>[
      (id: kAllCategoryId, name: '全部'),
      (id: kUncategorizedId, name: '未分类'),
      ...state.categories.map((c) => (id: c.id, name: c.name)),
    ];
    return SizedBox(
      height: 48,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        itemCount: tabs.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final tab = tabs[index];
          final selected =
              state.selectedCategoryId == tab.id ||
              (state.selectedCategoryId == null && tab.id == kAllCategoryId);
          return ChoiceChip(
            label: Text(tab.name),
            selected: selected,
            onSelected: (_) => context.read<HomeCubit>().selectCategory(tab.id),
          );
        },
      ),
    );
  }

  Widget _buildFilteredPlaceholder(
    BuildContext context, {
    required IconData icon,
    required String message,
    Widget? action,
  }) {
    final style = Theme.of(
      context,
    ).textTheme.bodyMedium?.copyWith(color: Colors.grey);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 64, color: Colors.grey.shade400),
          const SizedBox(height: 12),
          Text(message, style: style),
          if (action != null) ...[const SizedBox(height: 16), action],
        ],
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.collections_bookmark_outlined,
            size: 80,
            color: Colors.grey.shade400,
          ),
          const SizedBox(height: 16),
          Text(
            '暂无收藏',
            style: textTheme.titleMedium?.copyWith(color: Colors.grey),
          ),
          const SizedBox(height: 8),
          Text(
            '去发现页面浏览漫画吧',
            style: textTheme.bodySmall?.copyWith(color: Colors.grey),
          ),
          const SizedBox(height: 24),
          FilledButton.icon(
            onPressed: () {
              final shell = StatefulNavigationShell.maybeOf(context);
              shell != null
                  ? shell.goBranch(1)
                  : context.push(AppRoutes.discovery);
            },
            icon: const Icon(Icons.explore),
            label: const Text('去发现'),
          ),
        ],
      ),
    );
  }
}
