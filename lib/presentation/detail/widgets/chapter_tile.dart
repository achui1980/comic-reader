import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:get_it/get_it.dart';
import 'package:go_router/go_router.dart';
import 'package:comic_reader/app/router/routes.dart';
import 'package:comic_reader/data/local/reading_history_store.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import '../bloc/detail_cubit.dart';
import '../bloc/download_state.dart';

class ChapterTile extends StatelessWidget {
  final ChapterItem chapter;
  final ChapterDownloadStatus downloadStatus;
  final int? progress;
  final int? total;
  final bool isRead;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  const ChapterTile({
    super.key,
    required this.chapter,
    required this.downloadStatus,
    this.progress,
    this.total,
    this.isRead = false,
    required this.onTap,
    required this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final mutedTextColor = colorScheme.onSurface.withValues(alpha: 0.5);
    final updateTime = chapter.updateTime;
    final hasUpdateTime = updateTime != null && updateTime.isNotEmpty;
    final lockColor = Theme.of(context).brightness == Brightness.dark
        ? Colors.amber.shade300
        : Colors.amber.shade800;

    return Material(
      color: isRead
          ? colorScheme.surfaceContainerHighest.withValues(alpha: 0.5)
          : colorScheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        onLongPress: onLongPress,
        child: Stack(
          children: [
            Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            chapter.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.2,
                              color: isRead ? mutedTextColor : null,
                            ),
                          ),
                        ),
                        if (chapter.isLocked) ...[
                          const SizedBox(width: 4),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 3,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: lockColor.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.lock_rounded,
                                  size: 10,
                                  color: lockColor,
                                ),
                                const SizedBox(width: 1),
                                Text(
                                  'VIP',
                                  style: TextStyle(
                                    fontSize: 9,
                                    height: 1.0,
                                    fontWeight: FontWeight.w600,
                                    color: lockColor,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (hasUpdateTime) ...[
                      const SizedBox(height: 2),
                      Text(
                        updateTime,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 9,
                          height: 1.1,
                          color: isRead
                              ? colorScheme.onSurface.withValues(alpha: 0.4)
                              : colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            // Download status indicator
            Positioned(
              top: 4,
              right: 4,
              child: _buildStatusIcon(),
            ),
            // Read indicator
            if (isRead)
              Positioned(
                bottom: 4,
                left: 4,
                child: Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: colorScheme.primary.withValues(alpha: 0.7),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusIcon() {
    switch (downloadStatus) {
      case ChapterDownloadStatus.none:
      case ChapterDownloadStatus.failed:
        return const SizedBox.shrink();
      case ChapterDownloadStatus.queued:
        return const Icon(Icons.hourglass_empty, size: 12, color: Colors.orange);
      case ChapterDownloadStatus.downloading:
        if (progress != null && total != null && total! > 0) {
          return SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(
              value: progress! / total!,
              strokeWidth: 2,
              color: Colors.blue,
            ),
          );
        }
        return const SizedBox(
          width: 14,
          height: 14,
          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.blue),
        );
      case ChapterDownloadStatus.cached:
        return const Icon(Icons.check_circle, size: 14, color: Colors.green);
      case ChapterDownloadStatus.paused:
        return const Icon(Icons.pause_circle_outline, size: 14, color: Colors.grey);
      case ChapterDownloadStatus.partiallyFailed:
        return const Icon(Icons.error_outline, size: 14, color: Colors.orange);
    }
  }
}

class DetailReadButton extends StatefulWidget {
  final MangaDetail manga;
  const DetailReadButton({super.key, required this.manga});

  @override
  State<DetailReadButton> createState() => _DetailReadButtonState();
}

class _DetailReadButtonState extends State<DetailReadButton> {
  Map<String, dynamic>? _progress;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _loadProgress();
  }

  Future<void> _loadProgress() async {
    final cubit = context.read<DetailCubit>();
    final progress = await GetIt.instance<ReadingHistoryStore>()
        .getProgress(cubit.sourceId, cubit.mangaId);
    if (mounted) {
      setState(() {
        _progress = progress;
        _loaded = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<DetailCubit>();
    final hasProgress = _loaded && _progress != null;
    return SizedBox(
      width: double.infinity,
      child: FilledButton.icon(
        onPressed: () {
          String chapterId;
          int initialPage;
          if (hasProgress) {
            chapterId = _progress!['chapterId'] as String;
            initialPage = (_progress!['page'] as num?)?.toInt() ?? 0;
          } else if (cubit.state.chapters.isNotEmpty) {
            chapterId = cubit.state.chapters.first.id;
            initialPage = 0;
          } else {
            // Fallback for single-chapter manga with no explicit chapter list
            chapterId = cubit.mangaId;
            initialPage = 0;
          }
          context.push(
            AppRoutes.readerPath(cubit.sourceId, cubit.mangaId, chapterId),
            extra: <String, dynamic>{
              'chapterList': cubit.state.chapters.isNotEmpty
                  ? cubit.state.chapters
                  : [ChapterItem(id: chapterId, mangaId: cubit.mangaId, title: '开始阅读', href: '')],
              'initialPage': initialPage,
              'mangaTitle': cubit.state.manga?.title ?? '',
              'coverUrl': cubit.state.manga?.coverUrl ?? '',
            },
          );
        },
        icon: Icon(hasProgress ? Icons.play_circle_outline : Icons.play_arrow),
        label: Text(hasProgress ? '继续阅读' : '开始阅读'),
      ),
    );
  }
}

class MangaStatusBadge extends StatelessWidget {
  final MangaStatus status;
  const MangaStatusBadge({super.key, required this.status});

  @override
  Widget build(BuildContext context) {
    final (label, color) = switch (status) {
      MangaStatus.ongoing => ('连载中', Colors.green),
      MangaStatus.completed => ('已完结', Colors.blue),
      MangaStatus.unknown => ('未知', Colors.grey),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Text(label, style: TextStyle(fontSize: 10, color: color)),
    );
  }
}
