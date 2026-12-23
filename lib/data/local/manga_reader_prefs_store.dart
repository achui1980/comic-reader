import 'package:equatable/equatable.dart';

import 'local_storage.dart';
import 'settings_store.dart';

/// 单本漫画独立的阅读偏好覆盖项。
///
/// 所有字段均为可空（`null` 表示跟随全局 [AppSettings] 默认值），
/// 避免在阅读某部条漫/日漫时修改布局方向或双页策略污染其他漫画。
class MangaReaderPrefs extends Equatable {
  final LayoutMode? layoutMode;
  final ReadingDirection? readingDirection;
  final DualPageMode? dualPageMode;
  final bool? dualPageCoverAlone;
  final bool? cropBorders;

  const MangaReaderPrefs({
    this.layoutMode,
    this.readingDirection,
    this.dualPageMode,
    this.dualPageCoverAlone,
    this.cropBorders,
  });

  bool get isEmpty =>
      layoutMode == null &&
      readingDirection == null &&
      dualPageMode == null &&
      dualPageCoverAlone == null &&
      cropBorders == null;

  MangaReaderPrefs copyWith({
    LayoutMode? layoutMode,
    ReadingDirection? readingDirection,
    DualPageMode? dualPageMode,
    bool? dualPageCoverAlone,
    bool? cropBorders,
  }) {
    return MangaReaderPrefs(
      layoutMode: layoutMode ?? this.layoutMode,
      readingDirection: readingDirection ?? this.readingDirection,
      dualPageMode: dualPageMode ?? this.dualPageMode,
      dualPageCoverAlone: dualPageCoverAlone ?? this.dualPageCoverAlone,
      cropBorders: cropBorders ?? this.cropBorders,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      if (layoutMode != null) 'layoutMode': layoutMode!.name,
      if (readingDirection != null) 'readingDirection': readingDirection!.name,
      if (dualPageMode != null) 'dualPageMode': dualPageMode!.name,
      if (dualPageCoverAlone != null) 'dualPageCoverAlone': dualPageCoverAlone,
      if (cropBorders != null) 'cropBorders': cropBorders,
    };
  }

  factory MangaReaderPrefs.fromJson(Map<String, dynamic> json) {
    T? parseEnum<T extends Enum>(List<T> values, Object? raw) {
      if (raw is int && raw >= 0 && raw < values.length) {
        return values[raw];
      }
      if (raw is String) {
        for (final v in values) {
          if (v.name == raw) return v;
        }
      }
      return null;
    }

    return MangaReaderPrefs(
      layoutMode: parseEnum(LayoutMode.values, json['layoutMode']),
      readingDirection:
          parseEnum(ReadingDirection.values, json['readingDirection']),
      dualPageMode: parseEnum(DualPageMode.values, json['dualPageMode']),
      dualPageCoverAlone: json['dualPageCoverAlone'] as bool?,
      cropBorders: json['cropBorders'] as bool?,
    );
  }

  @override
  List<Object?> get props => [
        layoutMode,
        readingDirection,
        dualPageMode,
        dualPageCoverAlone,
        cropBorders,
      ];
}

/// 按 `(sourceId, mangaId)` 持久化单漫阅读偏好覆盖项。
class MangaReaderPrefsStore {
  final LocalStorage _storage;
  static const _key = 'manga_reader_prefs';
  Future<void> _serial = Future<void>.value();

  MangaReaderPrefsStore({required LocalStorage storage}) : _storage = storage;

  static String _entryKey(String sourceId, String mangaId) =>
      '$sourceId:$mangaId';

  Future<MangaReaderPrefs?> getPrefs(String sourceId, String mangaId) async {
    if (sourceId.isEmpty || mangaId.isEmpty) return null;
    final data = await _storage.read(_key);
    if (data == null) return null;
    final raw = data[_entryKey(sourceId, mangaId)];
    if (raw is! Map) return null;
    final prefs = MangaReaderPrefs.fromJson(Map<String, dynamic>.from(raw));
    return prefs.isEmpty ? null : prefs;
  }

  Future<void> savePrefs(
    String sourceId,
    String mangaId,
    MangaReaderPrefs prefs,
  ) {
    return updatePrefs(sourceId, mangaId, (_) => prefs);
  }

  Future<void> updatePrefs(
    String sourceId,
    String mangaId,
    MangaReaderPrefs Function(MangaReaderPrefs current) updater,
  ) {
    if (sourceId.isEmpty || mangaId.isEmpty) return Future<void>.value();
    return _enqueue(() async {
      final currentMap = Map<String, dynamic>.from(
        await _storage.read(_key) ?? const <String, dynamic>{},
      );
      final key = _entryKey(sourceId, mangaId);
      final existingRaw = currentMap[key];
      final existing = existingRaw is Map
          ? MangaReaderPrefs.fromJson(Map<String, dynamic>.from(existingRaw))
          : const MangaReaderPrefs();
      final next = updater(existing);
      if (next.isEmpty) {
        currentMap.remove(key);
      } else {
        currentMap[key] = next.toJson();
      }
      if (currentMap.isEmpty) {
        await _storage.delete(_key);
      } else {
        await _storage.write(_key, currentMap);
      }
    });
  }

  Future<void> clearPrefs(String sourceId, String mangaId) {
    if (sourceId.isEmpty || mangaId.isEmpty) return Future<void>.value();
    return _enqueue(() async {
      final current = Map<String, dynamic>.from(
        await _storage.read(_key) ?? const <String, dynamic>{},
      );
      if (!current.containsKey(_entryKey(sourceId, mangaId))) return;
      current.remove(_entryKey(sourceId, mangaId));
      if (current.isEmpty) {
        await _storage.delete(_key);
      } else {
        await _storage.write(_key, current);
      }
    });
  }

  Future<void> _enqueue(Future<void> Function() op) {
    final next = _serial.then((_) => op());
    _serial = next.catchError((_) {});
    return next;
  }
}
