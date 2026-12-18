import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:get_it/get_it.dart';
import 'package:comic_reader/app/router/routes.dart';
import 'package:comic_reader/core/utils/responsive.dart';
import 'package:comic_reader/presentation/common/manga_cover_image.dart';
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

/// Builds the SnackBar text for a "queue unread chapters for download"
/// action's outcome. Shared by both the single-manga download button (in
/// [_HomeViewState._buildMangaCard]) and the batch "下载所选" button (in
/// [_HomeViewState._downloadSelected]) so their wording cannot silently
/// drift apart again — they previously disagreed on punctuation style for
/// the success message ('已加入下载队列（共N章）' vs '已加入下载队列 (N章)').
///
/// [emptyMessage] is the only piece that legitimately differs between the
/// two call sites (singular "this manga" vs plural "selected manga"
/// wording), so it stays a parameter rather than being hard-coded here.
String _downloadResultMessage({
  required int count,
  required String? errorMessage,
  required String emptyMessage,
}) {
  if (errorMessage != null) return '加入下载队列失败：$errorMessage';
  if (count > 0) return '已加入下载队列 ($count章)';
  return emptyMessage;
}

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
                      onPressed: () => _showSortAndFilterSheet(context),
                    ),
                    IconButton(
                      icon: const Icon(Icons.label_outline),
                      tooltip: '分类管理',
                      onPressed: () => _showCategoryManager(context, state),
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
              : () => _downloadSelected(context),
        ),
        IconButton(
          icon: const Icon(Icons.label),
          tooltip: '设置分类',
          onPressed: state.selectedKeys.isEmpty
              ? null
              : () => _showSetCategories(context, state),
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
    final count = state.selectedKeys.length;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认删除'),
        content: Text('确定要从书架移除 $count 部漫画吗？'),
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

  /// Download unread chapters for every currently selected manga, then show
  /// a SnackBar reflecting the actual outcome (mirroring the single-manga
  /// download button's honest-result pattern below) rather than a blind
  /// "queued" message — [HomeCubit.downloadSelected] returns the real total
  /// chapter count queued across all selected manga.
  ///
  /// NOTE on the try/catch below: [HomeCubit.downloadSelected] delegates to
  /// [HomeCubit.downloadUnread], whose doc contract states it "never
  /// throws" (all fetch/history-lookup errors are swallowed and counted as
  /// 0 queued). This try/catch is therefore defensive-in-depth against a
  /// future change to that contract, not a currently-reachable path — it is
  /// intentionally not covered by a test targeting the catch branch
  /// specifically, since forcing it to fire would require bypassing
  /// [HomeCubit]'s real implementation (see the identical, equally
  /// untested pattern in the single-manga download button below).
  Future<void> _downloadSelected(BuildContext context) async {
    final cubit = context.read<HomeCubit>();
    final messenger = ScaffoldMessenger.of(context);
    int count;
    String? errorMessage;
    try {
      count = await cubit.downloadSelected();
    } catch (e) {
      count = 0;
      errorMessage = e.toString();
    }
    if (!context.mounted) return;
    final message = _downloadResultMessage(
      count: count,
      errorMessage: errorMessage,
      emptyMessage: '所选漫画均无未读章节',
    );
    messenger.showSnackBar(SnackBar(content: Text(message)));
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
                    ? _buildEmptyFiltered(context)
                    : _buildEmptyCategory(context))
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
                      itemBuilder: (context, index) {
                        final manga = filtered[index];
                        return _buildMangaCard(context, manga, state);
                      },
                    ),
                  ),
                ),
        ),
      ],
    );
  }

  /// Horizontal category tab bar: All | Uncategorized | `<custom categories...>`
  Widget _buildCategoryTabs(BuildContext context, HomeState state) {
    final tabs = <_CategoryTab>[
      const _CategoryTab(id: kAllCategoryId, name: '全部'),
      const _CategoryTab(id: kUncategorizedId, name: '未分类'),
      ...state.categories.map((c) => _CategoryTab(id: c.id, name: c.name)),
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

  Widget _buildEmptyCategory(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.filter_none, size: 64, color: Colors.grey.shade400),
          const SizedBox(height: 12),
          Text(
            '该分类暂无漫画',
            style: Theme.of(
              context,
            ).textTheme.bodyMedium?.copyWith(color: Colors.grey),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyFiltered(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.filter_alt_off_outlined,
            size: 64,
            color: Colors.grey.shade400,
          ),
          const SizedBox(height: 12),
          Text(
            '当前筛选条件下暂无漫画',
            style: Theme.of(
              context,
            ).textTheme.bodyMedium?.copyWith(color: Colors.grey),
          ),
          const SizedBox(height: 16),
          FilledButton.tonalIcon(
            onPressed: () => context.read<HomeCubit>().clearFilters(),
            icon: const Icon(Icons.filter_alt_off, size: 18),
            label: const Text('清除筛选'),
          ),
        ],
      ),
    );
  }

  Widget _buildMangaCard(
    BuildContext context,
    MangaSummary manga,
    HomeState state,
  ) {
    final hasNewUpdate = state.hasUpdate(manga.sourceId, manga.id);
    final key = '${manga.sourceId}_${manga.id}';
    final isSelected = state.selectedKeys.contains(key);
    final sourceName = GetIt.instance<SourceRegistry>()
        .get(manga.sourceId)
        ?.shortName;

    return GestureDetector(
      onTap: () async {
        final cubit = context.read<HomeCubit>();
        if (state.isSelecting) {
          cubit.toggleSelection(manga.sourceId, manga.id);
          return;
        }
        if (hasNewUpdate) {
          cubit.clearUpdate(manga.sourceId, manga.id);
        }
        await context.push(
          AppRoutes.detail
              .replaceFirst(':sourceId', manga.sourceId)
              .replaceFirst(':mangaId', manga.id),
        );
        if (mounted) {
          cubit.loadFavorites();
        }
      },
      onLongPress: () {
        final cubit = context.read<HomeCubit>();
        if (!state.isSelecting) {
          cubit.enterSelectionMode(manga.sourceId, manga.id);
        }
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: MangaCoverImage(
                    imageUrl: manga.coverUrl,
                    mangaId: manga.id,
                    headers: manga.headers,
                    sourceId: manga.sourceId,
                    fit: BoxFit.cover,
                  ),
                ),
                if (_buildCornerBadge(context, manga, state) case final badge?)
                  Positioned(top: 4, right: 4, child: badge),
                if (state.isSelecting)
                  Positioned(
                    top: 4,
                    left: 4,
                    child: Container(
                      width: 24,
                      height: 24,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: isSelected
                            ? Theme.of(context).colorScheme.primary
                            : Colors.black45,
                        border: Border.all(color: Colors.white, width: 2),
                      ),
                      child: isSelected
                          ? const Icon(
                              Icons.check,
                              size: 14,
                              color: Colors.white,
                            )
                          : null,
                    ),
                  ),
                if (!state.isSelecting)
                  Positioned(
                    bottom: 4,
                    right: 4,
                    child: Material(
                      color: Colors.black54,
                      shape: const CircleBorder(),
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: () async {
                          final cubit = context.read<HomeCubit>();
                          final messenger = ScaffoldMessenger.of(context);
                          int count;
                          String? errorMessage;
                          // NOTE: [HomeCubit.downloadUnread]'s doc contract
                          // states it "never throws" (fetch/history-lookup
                          // errors are swallowed and counted as 0 queued).
                          // This try/catch is defensive-in-depth against a
                          // future contract change, not a currently-reachable
                          // path — intentionally not covered by a test
                          // targeting the catch branch specifically, since
                          // forcing it to fire would require bypassing
                          // [HomeCubit]'s real implementation (see the
                          // identical pattern in `_downloadSelected` above).
                          try {
                            count = await cubit.downloadUnread(manga);
                          } catch (e) {
                            count = 0;
                            errorMessage = e.toString();
                          }
                          if (!context.mounted) return;
                          final message = _downloadResultMessage(
                            count: count,
                            errorMessage: errorMessage,
                            emptyMessage: '本漫画暂无未读章节',
                          );
                          messenger.showSnackBar(
                            SnackBar(content: Text(message)),
                          );
                        },
                        child: const Padding(
                          padding: EdgeInsets.all(4),
                          child: Icon(
                            Icons.download,
                            size: 18,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          Text(
            manga.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          if (sourceName != null)
            Text(
              sourceName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: Colors.grey,
                fontSize: 10,
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context) {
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
            style: Theme.of(
              context,
            ).textTheme.titleMedium?.copyWith(color: Colors.grey),
          ),
          const SizedBox(height: 8),
          Text(
            '去发现页面浏览漫画吧',
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: Colors.grey),
          ),
          const SizedBox(height: 24),
          FilledButton.icon(
            onPressed: () {
              // Navigate to discovery tab
              final shell = StatefulNavigationShell.maybeOf(context);
              if (shell != null) {
                shell.goBranch(1);
              } else {
                context.push(AppRoutes.discovery);
              }
            },
            icon: const Icon(Icons.explore),
            label: const Text('去发现'),
          ),
        ],
      ),
    );
  }

  /// Category management dialog: add / rename / delete categories.
  Future<void> _showCategoryManager(
    BuildContext context,
    HomeState state,
  ) async {
    final cubit = context.read<HomeCubit>();
    await showDialog<void>(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          title: const Text('分类管理'),
          content: SizedBox(
            width: double.maxFinite,
            child: BlocBuilder<HomeCubit, HomeState>(
              bloc: cubit,
              builder: (context, s) {
                if (s.categories.isEmpty) {
                  return const Padding(
                    padding: EdgeInsets.symmetric(vertical: 24),
                    child: Text('暂无分类，点击下方按钮添加'),
                  );
                }
                return ListView.builder(
                  shrinkWrap: true,
                  itemCount: s.categories.length,
                  itemBuilder: (context, index) {
                    final category = s.categories[index];
                    return ListTile(
                      dense: true,
                      title: Text(category.name),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            icon: const Icon(Icons.edit, size: 20),
                            tooltip: '重命名',
                            onPressed: () =>
                                _promptRenameCategory(ctx, cubit, category),
                          ),
                          IconButton(
                            icon: const Icon(Icons.delete, size: 20),
                            tooltip: '删除',
                            onPressed: () => cubit.removeCategory(category.id),
                          ),
                        ],
                      ),
                    );
                  },
                );
              },
            ),
          ),
          actions: [
            TextButton.icon(
              onPressed: () => _promptAddCategory(ctx, cubit),
              icon: const Icon(Icons.add),
              label: const Text('添加分类'),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('关闭'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _promptAddCategory(BuildContext context, HomeCubit cubit) async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('添加分类'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: '分类名称'),
          onSubmitted: (v) => Navigator.of(ctx).pop(v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text.trim()),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    if (name != null && name.isNotEmpty) {
      cubit.addCategory(name);
    }
  }

  Future<void> _promptRenameCategory(
    BuildContext context,
    HomeCubit cubit,
    Category category,
  ) async {
    final controller = TextEditingController(text: category.name);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('重命名分类'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: '分类名称'),
          onSubmitted: (v) => Navigator.of(ctx).pop(v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text.trim()),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    if (name != null && name.isNotEmpty && name != category.name) {
      cubit.renameCategory(category.id, name);
    }
  }

  /// Multi-select dialog to assign the selected manga to categories.
  Future<void> _showSetCategories(BuildContext context, HomeState state) async {
    final cubit = context.read<HomeCubit>();
    if (state.categories.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('请先在“分类管理”中添加分类')));
      return;
    }
    final selected = <String>{};
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setState) {
            return AlertDialog(
              title: Text('设置分类（${state.selectedKeys.length} 项）'),
              content: SizedBox(
                width: double.maxFinite,
                child: ListView(
                  shrinkWrap: true,
                  children: state.categories.map((category) {
                    return CheckboxListTile(
                      dense: true,
                      title: Text(category.name),
                      value: selected.contains(category.id),
                      onChanged: (checked) {
                        setState(() {
                          if (checked == true) {
                            selected.add(category.id);
                          } else {
                            selected.remove(category.id);
                          }
                        });
                      },
                    );
                  }).toList(),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(false),
                  child: const Text('取消'),
                ),
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(true),
                  child: const Text('确定'),
                ),
              ],
            );
          },
        );
      },
    );
    if (confirmed == true) {
      cubit.setCategoriesForSelected(selected.toList());
    }
  }

  Widget? _buildCornerBadge(
    BuildContext context,
    MangaSummary manga,
    HomeState state,
  ) {
    final unread = state.unreadCount(manga.sourceId, manga.id);
    final hasNewUpdate = state.hasUpdate(manga.sourceId, manga.id);
    final colorScheme = Theme.of(context).colorScheme;

    if (unread != null && unread > 0) {
      final label = unread > 99 ? '99+' : '$unread';
      final bgColor = hasNewUpdate ? Colors.red : colorScheme.primary;
      final fgColor = hasNewUpdate ? Colors.white : colorScheme.onPrimary;
      return Container(
        key: ValueKey('badge_${manga.sourceId}_${manga.id}'),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: fgColor,
            fontSize: 10,
            fontWeight: FontWeight.bold,
          ),
        ),
      );
    }

    if (hasNewUpdate) {
      return Container(
        key: ValueKey('badge_${manga.sourceId}_${manga.id}'),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: Colors.red,
          borderRadius: BorderRadius.circular(8),
        ),
        child: const Text(
          'NEW',
          style: TextStyle(
            color: Colors.white,
            fontSize: 10,
            fontWeight: FontWeight.bold,
          ),
        ),
      );
    }

    return null;
  }

  Future<void> _showSortAndFilterSheet(BuildContext context) async {
    final cubit = context.read<HomeCubit>();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => _ShelfSortFilterSheet(cubit: cubit),
    );
  }
}

class _ShelfSortFilterSheet extends StatefulWidget {
  final HomeCubit cubit;

  const _ShelfSortFilterSheet({required this.cubit});

  @override
  State<_ShelfSortFilterSheet> createState() => _ShelfSortFilterSheetState();
}

class _ShelfSortFilterSheetState extends State<_ShelfSortFilterSheet> {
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

/// Lightweight descriptor for a category tab (real or virtual).
class _CategoryTab {
  final String id;
  final String name;

  const _CategoryTab({required this.id, required this.name});
}
