import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/domain/repositories/manga_repository.dart';
import 'favorites_store.dart';
import 'update_store.dart';

/// Scans the entire favorites library for new chapters in the background.
///
/// For each favorited manga it fetches the latest info via [MangaRepository],
/// compares `latestChapter` against the stored value, and on change records a
/// structured [NewChapter] in [UpdateStore] and batch-updates the favorites'
/// cached metadata at the end of the scan.
class LibraryUpdateService extends ChangeNotifier {
  final FavoritesStore _favoritesStore;
  final UpdateStore _updateStore;
  final MangaRepository _repository;

  static const int _concurrency = 3;

  bool _isRunning = false;
  int _progress = 0;
  int _total = 0;
  int _foundCount = 0;

  LibraryUpdateService({
    required FavoritesStore favoritesStore,
    required UpdateStore updateStore,
    required MangaRepository repository,
  })  : _favoritesStore = favoritesStore,
        _updateStore = updateStore,
        _repository = repository;

  bool get isRunning => _isRunning;
  int get progress => _progress;
  int get total => _total;
  int get foundCount => _foundCount;

  /// Runs a library update scan. Safe to call fire-and-forget; if a scan is
  /// already running the call is ignored. When [isAuto] is true, known
  /// completed manga are skipped to save network requests.
  Future<int> runUpdate({bool isAuto = false}) async {
    if (_isRunning) return 0;

    final favorites = await _favoritesStore.getAll();
    if (favorites.isEmpty) return 0;

    final List<MangaSummary> queue;
    if (isAuto) {
      final completedKeys = await _favoritesStore.getCompletedKeys();
      queue = favorites
          .where((m) => !completedKeys.contains('${m.sourceId}_${m.id}'))
          .toList();
    } else {
      queue = List.of(favorites);
    }

    if (queue.isEmpty) {
      await _updateStore.setLastAutoUpdateAt(DateTime.now());
      return 0;
    }

    _isRunning = true;
    _progress = 0;
    _total = queue.length;
    _foundCount = 0;
    notifyListeners();

    final pendingMetadataUpdates = <FavoriteMetadataUpdate>[];
    var index = 0;

    Future<void> worker() async {
      while (true) {
        if (index >= queue.length) return;
        final manga = queue[index++];
        try {
          final detail =
              await _repository.getMangaInfo(manga.sourceId, manga.id);
          final latest = detail.latestChapter;
          final hasNewChapter = latest != null &&
              latest.isNotEmpty &&
              latest != manga.latestChapter;

          if (hasNewChapter) {
            await _updateStore.addNewChapter(NewChapter(
              sourceId: manga.sourceId,
              mangaId: manga.id,
              mangaTitle: manga.title,
              coverUrl: manga.coverUrl,
              chapterTitle: latest,
              foundAt: DateTime.now().toIso8601String(),
            ));
            _foundCount++;
          }

          final nextChapterCount = (detail.chapters.isNotEmpty &&
                  detail.chapters.length > (manga.chapterCount ?? 0))
              ? detail.chapters.length
              : null;
          final nextUpdateTime = (detail.updateTime != null &&
                  detail.updateTime!.isNotEmpty &&
                  detail.updateTime != manga.updateTime)
              ? detail.updateTime
              : null;
          final nextIsCompleted =
              detail.status == MangaStatus.completed ? true : null;

          if (hasNewChapter ||
              nextChapterCount != null ||
              nextUpdateTime != null ||
              nextIsCompleted != null) {
            pendingMetadataUpdates.add(FavoriteMetadataUpdate(
              sourceId: manga.sourceId,
              mangaId: manga.id,
              latestChapter: hasNewChapter ? latest : null,
              chapterCount: nextChapterCount,
              updateTime: nextUpdateTime,
              isCompleted: nextIsCompleted,
            ));
          }
        } catch (e) {
          debugPrint('[library-update] 单本漫画检查更新失败: $e');
          // Ignore per-manga failures (network/parse); keep scanning.
        } finally {
          _progress++;
          notifyListeners();
        }
      }
    }

    try {
      await Future.wait(
        List.generate(_concurrency, (_) => worker()),
      );
      if (pendingMetadataUpdates.isNotEmpty) {
        await _favoritesStore.updateMetadataBatch(pendingMetadataUpdates);
      }
      await _updateStore.setLastAutoUpdateAt(DateTime.now());
    } finally {
      _isRunning = false;
      notifyListeners();
    }

    return _foundCount;
  }
}
