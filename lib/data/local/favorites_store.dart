import 'package:flutter/foundation.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'local_storage.dart';

/// 单条收藏漫画元数据增量更新描述（供批量更新单次写盘使用）。
class FavoriteMetadataUpdate {
  final String sourceId;
  final String mangaId;
  final String? latestChapter;
  final int? chapterCount;
  final String? updateTime;
  final bool? isCompleted;

  const FavoriteMetadataUpdate({
    required this.sourceId,
    required this.mangaId,
    this.latestChapter,
    this.chapterCount,
    this.updateTime,
    this.isCompleted,
  });
}

/// Manages favorite manga persistence.
/// Exposes a [ValueNotifier] so UI can reactively listen for changes.
class FavoritesStore {
  final LocalStorage _storage;
  static const _key = 'favorites';
  static const _shelfPrefsField = 'shelfPrefs';

  List<MangaSummary>? _cache;

  /// Maps a manga key ('${sourceId}_${id}') to the list of category ids it
  /// belongs to. A manga absent from this map (or with an empty list) is
  /// treated as "uncategorized". Kept separate from [MangaSummary] so the
  /// domain entity is not touched.
  Map<String, List<String>>? _categoryIds;

  /// 已完结漫画 key 集合（'${sourceId}_${id}'），用于后台自动巡检跳过完结作品。
  Set<String>? _completedKeys;

  /// 书架排序与筛选偏好（嵌套在 favorites JSON 顶层字段中）。
  Map<String, dynamic>? _shelfPrefs;

  /// Notifier that increments whenever favorites change.
  final ValueNotifier<int> notifier = ValueNotifier<int>(0);

  FavoritesStore({required LocalStorage storage}) : _storage = storage;

  static String _mangaKey(String sourceId, String mangaId) =>
      '${sourceId}_$mangaId';

  Future<List<MangaSummary>> getAll() async {
    if (_cache != null) return List.of(_cache!);
    final data = await _storage.read(_key);
    if (data == null) {
      _cache = [];
      _categoryIds = {};
      _completedKeys = {};
      _shelfPrefs = null;
      return [];
    }

    final rawPrefs = data[_shelfPrefsField];
    if (rawPrefs is Map) {
      _shelfPrefs = Map<String, dynamic>.from(rawPrefs);
    } else {
      _shelfPrefs = null;
    }

    if (data['items'] == null) {
      _cache = [];
      _categoryIds = {};
      _completedKeys = {};
      return [];
    }

    final categoryIds = <String, List<String>>{};
    final completedKeys = <String>{};
    final items = (data['items'] as List).map((raw) {
      final json = raw as Map<String, dynamic>;
      final id = json['id'] as String;
      final sourceId = json['sourceId'] as String;
      final itemKey = _mangaKey(sourceId, id);

      final rawCats = json['categoryIds'];
      if (rawCats is List && rawCats.isNotEmpty) {
        categoryIds[itemKey] = rawCats.map((e) => e as String).toList();
      }
      if (json['isCompleted'] == true) {
        completedKeys.add(itemKey);
      }

      final rawAltTitles = json['altTitles'];
      final altTitles = rawAltTitles is List
          ? rawAltTitles.map((e) => e as String).toList()
          : const <String>[];

      final rawHeaders = json['headers'];
      final headers = rawHeaders is Map
          ? rawHeaders.map((k, v) => MapEntry(k.toString(), v.toString()))
          : null;

      return MangaSummary(
        id: id,
        sourceId: sourceId,
        title: json['title'] as String,
        coverUrl: json['coverUrl'] as String,
        author: json['author'] as String? ?? '',
        altTitles: altTitles,
        latestChapter: json['latestChapter'] as String?,
        updateTime: json['updateTime'] as String?,
        headers: headers,
        chapterCount: json['chapterCount'] as int?,
        popularityText: json['popularityText'] as String?,
        description: json['description'] as String?,
      );
    }).toList();

    _cache = items;
    _categoryIds = categoryIds;
    _completedKeys = completedKeys;
    return List.of(items);
  }

  /// 返回所有已知完结漫画的 key（格式 `'${sourceId}_$mangaId'`）。
  Future<Set<String>> getCompletedKeys() async {
    await getAll();
    return Set<String>.unmodifiable(_completedKeys ?? const <String>{});
  }

  /// 读取持久化的书架排序与筛选偏好。
  Future<Map<String, dynamic>?> getShelfPrefs() async {
    await getAll();
    final prefs = _shelfPrefs;
    return prefs == null ? null : Map<String, dynamic>.unmodifiable(prefs);
  }

  /// 保存书架排序与筛选偏好（与收藏列表共用同一个存储对象）。
  Future<void> saveShelfPrefs(Map<String, dynamic> prefs) async {
    await getAll();
    _shelfPrefs = Map<String, dynamic>.from(prefs);
    await _save();
  }

  /// Returns the category ids assigned to a favorite manga (empty = uncategorized).
  Future<List<String>> getCategoryIds(String sourceId, String mangaId) async {
    await getAll();
    return List.of(_categoryIds![_mangaKey(sourceId, mangaId)] ?? const []);
  }

  /// Returns the full manga-key -> category-ids map (for bulk filtering in UI).
  Future<Map<String, List<String>>> getCategoryMap() async {
    await getAll();
    return {
      for (final entry in _categoryIds!.entries) entry.key: List.of(entry.value)
    };
  }

  /// Assigns the given category [ids] to a favorite manga (replaces existing).
  /// Passing an empty list marks the manga as uncategorized.
  Future<void> setCategoryIds(
      String sourceId, String mangaId, List<String> ids) async {
    await getAll();
    final key = _mangaKey(sourceId, mangaId);
    if (ids.isEmpty) {
      _categoryIds!.remove(key);
    } else {
      _categoryIds![key] = List.of(ids);
    }
    await _save();
    notifier.value++;
  }

  Future<bool> isFavorite(String sourceId, String mangaId) async {
    final favorites = await getAll();
    return favorites.any((m) => m.id == mangaId && m.sourceId == sourceId);
  }

  Future<void> add(MangaSummary manga, {bool isCompleted = false}) async {
    final favorites = await getAll();
    if (favorites.any((m) => m.id == manga.id && m.sourceId == manga.sourceId)) {
      return;
    }
    _cache = [...favorites, manga];
    if (isCompleted) {
      _completedKeys!.add(_mangaKey(manga.sourceId, manga.id));
    }
    await _save();
    notifier.value++;
  }

  Future<void> remove(String sourceId, String mangaId) async {
    final favorites = await getAll();
    final itemKey = _mangaKey(sourceId, mangaId);
    _cache = favorites
        .where((m) => !(m.id == mangaId && m.sourceId == sourceId))
        .toList();
    _categoryIds!.remove(itemKey);
    _completedKeys!.remove(itemKey);
    await _save();
    notifier.value++;
  }

  /// Removes all favorites, clearing both the persisted store and the in-memory
  /// cache, then notifies listeners so the UI refreshes immediately.
  Future<void> clear() async {
    await _storage.delete(_key);
    _cache = [];
    _categoryIds = {};
    _completedKeys = {};
    _shelfPrefs = null;
    notifier.value++;
  }

  /// 更新单本收藏漫画的最新章节及可选元数据（保留原条目全部其余字段）。
  Future<void> updateLatestChapter(
    String sourceId,
    String mangaId,
    String? latestChapter, {
    int? chapterCount,
    String? updateTime,
    bool? isCompleted,
  }) async {
    await updateMetadataBatch([
      FavoriteMetadataUpdate(
        sourceId: sourceId,
        mangaId: mangaId,
        latestChapter: latestChapter,
        chapterCount: chapterCount,
        updateTime: updateTime,
        isCompleted: isCompleted,
      ),
    ]);
  }

  /// 批量合并多本收藏漫画的元数据变更，仅执行一次写盘与通知。
  Future<void> updateMetadataBatch(List<FavoriteMetadataUpdate> updates) async {
    if (updates.isEmpty) return;
    await getAll();
    final cache = _cache!;
    final completedKeys = _completedKeys!;
    var changed = false;

    for (final patch in updates) {
      final index = cache.indexWhere(
        (m) => m.id == patch.mangaId && m.sourceId == patch.sourceId,
      );
      if (index == -1) continue;

      final old = cache[index];
      final updated = old.copyWith(
        latestChapter: patch.latestChapter,
        chapterCount: patch.chapterCount,
        updateTime: patch.updateTime,
      );
      if (updated != old) {
        cache[index] = updated;
        changed = true;
      }

      if (patch.isCompleted != null) {
        final itemKey = _mangaKey(patch.sourceId, patch.mangaId);
        final wasCompleted = completedKeys.contains(itemKey);
        if (patch.isCompleted! && !wasCompleted) {
          completedKeys.add(itemKey);
          changed = true;
        } else if (!patch.isCompleted! && wasCompleted) {
          completedKeys.remove(itemKey);
          changed = true;
        }
      }
    }

    if (changed) {
      await _save();
      notifier.value++;
    }
  }

  Future<void> _save() async {
    final categoryIds = _categoryIds ?? {};
    final completedKeys = _completedKeys ?? const <String>{};
    final items = (_cache ?? []).map((m) {
      final itemKey = _mangaKey(m.sourceId, m.id);
      final cats = categoryIds[itemKey];
      return <String, dynamic>{
        'id': m.id,
        'sourceId': m.sourceId,
        'title': m.title,
        'coverUrl': m.coverUrl,
        'author': m.author,
        if (m.altTitles.isNotEmpty) 'altTitles': m.altTitles,
        'latestChapter': m.latestChapter,
        'updateTime': m.updateTime,
        if (m.headers != null && m.headers!.isNotEmpty) 'headers': m.headers,
        if (m.chapterCount != null) 'chapterCount': m.chapterCount,
        if (m.popularityText != null) 'popularityText': m.popularityText,
        if (m.description != null) 'description': m.description,
        if (cats != null && cats.isNotEmpty) 'categoryIds': cats,
        if (completedKeys.contains(itemKey)) 'isCompleted': true,
      };
    }).toList();
    final payload = <String, dynamic>{
      'items': items,
      if (_shelfPrefs != null && _shelfPrefs!.isNotEmpty)
        _shelfPrefsField: _shelfPrefs,
    };
    await _storage.write(_key, payload);
  }
}
