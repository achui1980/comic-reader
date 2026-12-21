import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:get_it/get_it.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/domain/repositories/manga_repository.dart';
import 'package:comic_reader/data/local/favorites_store.dart';
import 'package:comic_reader/data/local/reading_history_store.dart';
import 'package:comic_reader/data/local/chapter_cache_service.dart';
import 'package:comic_reader/data/local/download_manager.dart';
import 'package:comic_reader/presentation/common/manga_cover_image.dart';
import 'package:comic_reader/app/router/routes.dart';
import 'package:comic_reader/presentation/common/cloudflare_dialog.dart';
import 'bloc/detail_cubit.dart';
import 'bloc/detail_state.dart';
import 'bloc/download_cubit.dart';
import 'bloc/download_state.dart';
import 'widgets/ai_metadata_section.dart';
import 'widgets/alternative_sources_list.dart';
import 'widgets/chapter_tile.dart';

class DetailScreen extends StatelessWidget {
  final String sourceId;
  final String mangaId;

  const DetailScreen({super.key, required this.sourceId, required this.mangaId});

  @override
  Widget build(BuildContext context) {
    return MultiBlocProvider(
      providers: [
        BlocProvider(
          create: (_) => DetailCubit(
            repository: GetIt.instance<MangaRepository>(),
            favoritesStore: GetIt.instance<FavoritesStore>(),
            historyStore: GetIt.instance<ReadingHistoryStore>(),
            sourceId: sourceId,
            mangaId: mangaId,
          )..loadDetail(),
        ),
        BlocProvider(
          create: (context) => DownloadCubit(
            cacheService: GetIt.instance<ChapterCacheService>(),
            repository: GetIt.instance<MangaRepository>(),
            downloadManager: GetIt.instance<DownloadManager>(),
            sourceId: sourceId,
            mangaId: mangaId,
            // Lazily reads DetailCubit's loaded manga title at download-tap
            // time (this cubit is built before DetailCubit finishes loading,
            // so the title isn't available synchronously here). DetailCubit
            // is provided earlier in this same MultiBlocProvider list, so it
            // is already reachable from this create() callback's context.
            mangaTitleProvider: () =>
                context.read<DetailCubit>().state.manga?.title,
          ),
        ),
      ],
      child: const _DetailView(),
    );
  }
}

class _DetailView extends StatelessWidget {
  const _DetailView();

  @override
  Widget build(BuildContext context) {
    return BlocListener<DetailCubit, DetailState>(
      listenWhen: (prev, curr) => prev.chapters.isEmpty && curr.chapters.isNotEmpty,
      listener: (context, state) {
        // Check which chapters are already cached
        context.read<DownloadCubit>().checkCachedChapters(state.chapters);
      },
      child: BlocBuilder<DetailCubit, DetailState>(
        builder: (context, state) {
          if (state.status == DetailStatus.loading) {
            return const Scaffold(body: Center(child: CircularProgressIndicator()));
          }
          if (state.status == DetailStatus.error) {
            final isCfError = state.errorMessage?.contains('CloudflareException') == true ||
                state.errorMessage?.contains('Cloudflare') == true;
            return Scaffold(
              appBar: AppBar(),
              body: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      isCfError ? Icons.shield_outlined : Icons.error_outline,
                      size: 48,
                      color: isCfError ? Colors.orange : Colors.red,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      isCfError ? '需要完成 Cloudflare 验证' : (state.errorMessage ?? '加载失败'),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 16),
                    if (isCfError)
                      FilledButton.icon(
                        onPressed: () async {
                          await showCloudflareDialog(context, sourceId: context.read<DetailCubit>().sourceId);
                        },
                        icon: const Icon(Icons.verified_user_outlined, size: 18),
                        label: const Text('去验证'),
                      ),
                    if (isCfError) const SizedBox(height: 8),
                    ElevatedButton(
                      onPressed: () => context.read<DetailCubit>().loadDetail(),
                      child: const Text('重试'),
                    ),
                    AlternativeSourcesList(
                      sourceId: context.read<DetailCubit>().sourceId,
                      mangaId: context.read<DetailCubit>().mangaId,
                      inErrorState: true,
                    ),
                  ],
                ),
              ),
            );
          }
          final manga = state.manga;
          if (manga == null) return const Scaffold(body: SizedBox.shrink());
          return Scaffold(
            body: RefreshIndicator(
              onRefresh: () => context.read<DetailCubit>().refresh(),
              child: CustomScrollView(
                slivers: [
                  _buildHeader(context, manga, state.isFavorite),
                  _buildInfo(context, manga),
                  _buildChapterHeader(context, state),
                  _buildChapterGrid(context, state),
                  _buildChaptersErrorBanner(context, state),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildHeader(BuildContext context, MangaDetail manga, bool isFavorite) {
    return SliverAppBar(
      expandedHeight: 260,
      pinned: true,
      actions: [
        IconButton(
          icon: Icon(
            isFavorite ? Icons.favorite : Icons.favorite_border,
            color: isFavorite ? Colors.red : null,
          ),
          onPressed: () => context.read<DetailCubit>().toggleFavorite(),
        ),
      ],
      flexibleSpace: FlexibleSpaceBar(
        title: Text(manga.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        background: Stack(
          fit: StackFit.expand,
          children: [
            MangaCoverImage(
              imageUrl: manga.coverUrl,
              mangaId: manga.id,
              headers: manga.headers,
              sourceId: manga.sourceId,
              fit: BoxFit.cover,
            ),
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.transparent, Colors.black87],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildInfo(BuildContext context, MangaDetail manga) {
    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (manga.author.isNotEmpty) ...[
                  const Icon(Icons.person, size: 14, color: Colors.grey),
                  const SizedBox(width: 4),
                  Text(manga.author, style: Theme.of(context).textTheme.bodySmall),
                  const SizedBox(width: 16),
                ],
                MangaStatusBadge(status: manga.status),
              ],
            ),
            const SizedBox(height: 8),
            if (manga.tags.isNotEmpty)
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: manga.tags
                    .map((tag) => Chip(
                          label: Text(tag, style: const TextStyle(fontSize: 11)),
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ))
                    .toList(),
              ),
            if (manga.description != null) ...[
              const SizedBox(height: 12),
              Text(
                manga.description!,
                style: Theme.of(context).textTheme.bodySmall,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
              ),
            ],
            const SizedBox(height: 16),
            AiMetadataSection(manga: manga),
            AlternativeSourcesList(
              sourceId: manga.sourceId,
              mangaId: manga.id,
            ),
            DetailReadButton(manga: manga),
          ],
        ),
      ),
    );
  }

  Widget _buildChapterHeader(BuildContext context, DetailState state) {
    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: [
            Text('章节列表 (${state.chapters.length})',
                style: Theme.of(context).textTheme.titleSmall),
            const Spacer(),
            // Download all button
            BlocBuilder<DownloadCubit, DownloadState>(
              builder: (context, downloadState) {
                final isDownloading = downloadState.activeChapterId != null;
                return IconButton(
                  icon: Icon(
                    isDownloading ? Icons.downloading : Icons.download_outlined,
                    size: 18,
                  ),
                  onPressed: isDownloading
                      ? () => context.read<DownloadCubit>().cancelDownload()
                      : () => _showDownloadAllDialog(context, state.chapters),
                  tooltip: isDownloading ? '取消下载' : '下载全部',
                );
              },
            ),
            IconButton(
              icon: Icon(
                state.chaptersReversed ? Icons.arrow_upward : Icons.arrow_downward,
                size: 18,
              ),
              onPressed: () => context.read<DetailCubit>().toggleSortOrder(),
              tooltip: '排序',
            ),
          ],
        ),
      ),
    );
  }

  void _showDownloadAllDialog(BuildContext context, List<ChapterItem> chapters) {
    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('下载全部章节'),
        content: Text('确定下载全部 ${chapters.length} 个章节？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.pop(dialogContext);
              context.read<DownloadCubit>().downloadMultiple(chapters);
            },
            child: const Text('下载'),
          ),
        ],
      ),
    );
  }

  Widget _buildChapterGrid(BuildContext context, DetailState state) {
    final chapters = state.displayChapters;
    if (state.chaptersLoading && chapters.isEmpty) {
      return const SliverFillRemaining(
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (chapters.isEmpty) {
      return SliverFillRemaining(
        hasScrollBody: false,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.menu_book_outlined,
                size: 48,
                color: Theme.of(context).disabledColor,
              ),
              const SizedBox(height: 12),
              Text(
                '暂无章节',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Theme.of(context).hintColor,
                    ),
              ),
            ],
          ),
        ),
      );
    }
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      sliver: SliverGrid(
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 200,
          childAspectRatio: 3,
          crossAxisSpacing: 8,
          mainAxisSpacing: 8,
        ),
        delegate: SliverChildBuilderDelegate(
          (context, index) {
            final chapter = chapters[index];
            final cubit = context.read<DetailCubit>();
            return BlocBuilder<DownloadCubit, DownloadState>(
              buildWhen: (prev, curr) =>
                  prev.chapters[chapter.id] != curr.chapters[chapter.id] ||
                  (curr.activeChapterId == chapter.id &&
                      prev.activeProgress != curr.activeProgress),
              builder: (context, downloadState) {
                final status = downloadState.chapters[chapter.id] ??
                    ChapterDownloadStatus.none;
                return ChapterTile(
                  chapter: chapter,
                  downloadStatus: status,
                  isRead: cubit.state.readChapterIds.contains(chapter.id),
                  progress: downloadState.activeChapterId == chapter.id
                      ? downloadState.activeProgress
                      : null,
                  total: downloadState.activeChapterId == chapter.id
                      ? downloadState.activeTotal
                      : null,
                  onTap: () => context.push(
                    AppRoutes.readerPath(cubit.sourceId, cubit.mangaId, chapter.id),
                    extra: <String, dynamic>{
                      'chapterList': cubit.state.chapters,
                      'initialPage': 0,
                      'mangaTitle': cubit.state.manga?.title ?? '',
                      'coverUrl': cubit.state.manga?.coverUrl ?? '',
                    },
                  ),
                  onLongPress: () => _showChapterActions(context, chapter, status),
                );
              },
            );
          },
          childCount: chapters.length,
        ),
      ),
    );
  }

  /// Shows an error banner with a retry button when the most recent
  /// chapter-list page fetch (initial or "load more") failed. Successfully
  /// loaded chapters from earlier pages are preserved and still shown by
  /// `_buildChapterGrid` above this banner.
  Widget _buildChaptersErrorBanner(BuildContext context, DetailState state) {
    if (state.chaptersError == null || state.chaptersLoading) {
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }
    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.errorContainer,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            children: [
              Icon(
                Icons.error_outline,
                color: Theme.of(context).colorScheme.onErrorContainer,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '章节加载失败，可能是网络问题',
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onErrorContainer,
                  ),
                ),
              ),
              TextButton(
                onPressed: () => context.read<DetailCubit>().loadMoreChapters(),
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showChapterActions(
    BuildContext context,
    ChapterItem chapter,
    ChapterDownloadStatus status,
  ) {
    // For a paused/partiallyFailed chapter, the primary download tile must
    // resume/retry the existing DownloadManager task instead of calling
    // downloadChapter() -> addTask(), which silently no-ops (returns false)
    // for a task that already exists in a non-failed status, giving the
    // user zero feedback on tap. The DownloadDrawer already exposes
    // resume/retry, but users may not think to open it from here.
    showModalBottomSheet(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.download),
              title: Text(switch (status) {
                ChapterDownloadStatus.paused => '恢复下载',
                ChapterDownloadStatus.partiallyFailed => '重试',
                _ => '下载此章节',
              }),
              enabled: status != ChapterDownloadStatus.cached &&
                  status != ChapterDownloadStatus.downloading,
              onTap: () {
                Navigator.pop(sheetContext);
                final downloadCubit = context.read<DownloadCubit>();
                switch (status) {
                  case ChapterDownloadStatus.paused:
                    downloadCubit.resumeChapter(chapter.id);
                  case ChapterDownloadStatus.partiallyFailed:
                    downloadCubit.retryChapter(chapter.id);
                  default:
                    downloadCubit.downloadChapter(chapter);
                }
              },
            ),
            if (status == ChapterDownloadStatus.cached)
              ListTile(
                leading: const Icon(Icons.delete_outline, color: Colors.red),
                title: const Text('删除缓存', style: TextStyle(color: Colors.red)),
                onTap: () {
                  Navigator.pop(sheetContext);
                  final cubit = context.read<DetailCubit>();
                  GetIt.instance<ChapterCacheService>().deleteChapter(
                    cubit.sourceId,
                    cubit.mangaId,
                    chapter.id,
                  );
                  // Re-check cache status
                  context
                      .read<DownloadCubit>()
                      .checkCachedChapters(cubit.state.chapters);
                },
              ),
          ],
        ),
      ),
    );
  }
}
