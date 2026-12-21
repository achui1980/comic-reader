import 'package:flutter/material.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/presentation/common/manga_cover_image.dart';

/// Bookshelf card widget displaying a manga cover, unread/update badge,
/// selection overlay, single-manga download button, title, and source label.
class ShelfMangaCard extends StatelessWidget {
  final MangaSummary manga;
  final String? sourceName;
  final int? unreadCount;
  final bool hasNewUpdate;
  final bool isSelecting;
  final bool isSelected;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onDownloadTap;

  const ShelfMangaCard({
    super.key,
    required this.manga,
    this.sourceName,
    this.unreadCount,
    this.hasNewUpdate = false,
    this.isSelecting = false,
    this.isSelected = false,
    this.onTap,
    this.onLongPress,
    this.onDownloadTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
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
                if (_buildCornerBadge(context) case final badge?)
                  Positioned(top: 4, right: 4, child: badge),
                if (isSelecting)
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
                if (!isSelecting)
                  Positioned(
                    bottom: 4,
                    right: 4,
                    child: Material(
                      color: Colors.black54,
                      shape: const CircleBorder(),
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: onDownloadTap,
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
          if (sourceName case final name?)
            Text(
              name,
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

  Widget? _buildCornerBadge(BuildContext context) {
    final unread = unreadCount;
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
}
