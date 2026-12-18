import 'dart:async';

import 'package:logging/logging.dart';

import 'local_storage.dart';

final _log = Logger('ReadingHistoryStore');

/// A single entry in the reading timeline (most-recent-first).
class HistoryEntry {
  final String sourceId;
  final String mangaId;
  final String mangaTitle;
  final String coverUrl;
  final String chapterId;
  final String chapterTitle;
  final int page;
  final String timestamp; // ISO8601

  const HistoryEntry({
    required this.sourceId,
    required this.mangaId,
    required this.mangaTitle,
    required this.coverUrl,
    required this.chapterId,
    required this.chapterTitle,
    required this.page,
    required this.timestamp,
  });

  /// Identifies the manga (timeline keeps only the latest entry per manga).
  String get mangaKey => '${sourceId}_$mangaId';

  Map<String, dynamic> toJson() => {
        'sourceId': sourceId,
        'mangaId': mangaId,
        'mangaTitle': mangaTitle,
        'coverUrl': coverUrl,
        'chapterId': chapterId,
        'chapterTitle': chapterTitle,
        'page': page,
        'timestamp': timestamp,
      };

  factory HistoryEntry.fromJson(Map<String, dynamic> json) => HistoryEntry(
        sourceId: json['sourceId'] as String? ?? '',
        mangaId: json['mangaId'] as String? ?? '',
        mangaTitle: json['mangaTitle'] as String? ?? '',
        coverUrl: json['coverUrl'] as String? ?? '',
        chapterId: json['chapterId'] as String? ?? '',
        chapterTitle: json['chapterTitle'] as String? ?? '',
        page: json['page'] as int? ?? 0,
        timestamp: json['timestamp'] as String? ?? '',
      );
}

/// Stores reading progress per manga chapter.
class ReadingHistoryStore {
  final LocalStorage _storage;
  final Duration _saveDebounceDuration;
  static const _key = 'reading_history';
  static const _timelineKey = 'reading_timeline';
  static const _maxHistory = 200;
  static const Duration _defaultDebounceDuration = Duration(milliseconds: 650);

  Map<String, dynamic>? _cache;
  Future<Map<String, dynamic>>? _loadingData;
  Timer? _debounceTimer;
  bool _dirty = false;
  Future<void>? _inFlightWrite;

  ReadingHistoryStore({
    required LocalStorage storage,
    Duration saveDebounceDuration = _defaultDebounceDuration,
  })  : _storage = storage,
        _saveDebounceDuration = saveDebounceDuration;

  Future<Map<String, dynamic>> _getData() async {
    if (_cache != null) return _cache!;
    _loadingData ??= () async {
      _cache ??= await _storage.read(_key) ?? <String, dynamic>{};
      return _cache!;
    }()
      ..whenComplete(() => _loadingData = null);
    return _loadingData!;
  }

  void _scheduleSave() {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(_saveDebounceDuration, () {
      _debounceTimer = null;
      unawaited(
        _triggerWrite().catchError((Object e, StackTrace stack) {
          _log.warning('Failed to persist reading history: $e', e, stack);
        }),
      );
    });
  }

  Future<void> _persistNow() async {
    while (_dirty) {
      _dirty = false;
      final snapshot = Map<String, dynamic>.from(_cache ?? const {});
      try {
        await _storage.write(_key, snapshot);
      } catch (e) {
        _dirty = true;
        rethrow;
      }
    }
  }

  Future<void> _triggerWrite() {
    final prev = _inFlightWrite ?? Future<void>.value();
    late final Future<void> next;
    next = prev.catchError((Object _) {}).then((_) => _persistNow());
    _inFlightWrite = next.whenComplete(() {
      if (identical(_inFlightWrite, next)) {
        _inFlightWrite = null;
      }
    });
    return next;
  }

  /// 立即冲刷所有挂起的防抖写盘任务并等待落盘完成。
  Future<void> flush() async {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    if (_dirty) {
      await _triggerWrite();
    } else if (_inFlightWrite != null) {
      await _inFlightWrite;
    }
  }

  /// Get last read chapter and page for a manga.
  /// Returns {'chapterId': String, 'page': int} or null.
  Future<Map<String, dynamic>?> getProgress(
      String sourceId, String mangaId) async {
    final data = await _getData();
    final key = '${sourceId}_$mangaId';
    final entry = data[key];
    if (entry is Map<String, dynamic>) return entry;
    return null;
  }

  /// Save reading progress (updates in-memory cache immediately and debounces disk write).
  Future<void> saveProgress(
      String sourceId, String mangaId, String chapterId, int page) async {
    final data = await _getData();
    final key = '${sourceId}_$mangaId';
    data[key] = <String, dynamic>{
      'chapterId': chapterId,
      'page': page,
      'timestamp': DateTime.now().toIso8601String(),
    };
    _cache = data;
    _dirty = true;
    _scheduleSave();
  }

  /// Get all chapter IDs that have been read for a manga.
  Future<Set<String>> getReadChapters(String sourceId, String mangaId) async {
    final data = await _getData();
    final Set<String> result = {};
    // The main progress key stores the last-read chapter
    final key = '${sourceId}_$mangaId';
    final entry = data[key];
    if (entry is Map<String, dynamic> && entry['chapterId'] != null) {
      result.add(entry['chapterId'] as String);
    }
    // Also check per-chapter keys if stored
    final chapterHistoryKey = '${sourceId}_${mangaId}_chapters';
    final chapters = data[chapterHistoryKey];
    if (chapters is List) {
      result.addAll(chapters.cast<String>());
    }
    return result;
  }

  /// Record that a chapter has been visited (updates in-memory cache immediately and debounces disk write).
  Future<void> markChapterRead(String sourceId, String mangaId, String chapterId) async {
    final data = await _getData();
    final key = '${sourceId}_${mangaId}_chapters';
    final chapters = (data[key] as List<dynamic>?)?.cast<String>().toSet() ?? {};
    chapters.add(chapterId);
    data[key] = chapters.toList();
    _cache = data;
    _dirty = true;
    _scheduleSave();
  }

  // ---- Reading timeline (most-recent-first, de-duplicated per manga) ----

  List<HistoryEntry>? _timelineCache;
  Future<List<HistoryEntry>>? _loadingTimeline;
  Future<void>? _timelineWriteChain;

  Future<List<HistoryEntry>> _getTimeline() async {
    if (_timelineCache != null) return _timelineCache!;
    _loadingTimeline ??= () async {
      if (_timelineCache != null) return _timelineCache!;
      final raw = await _storage.read(_timelineKey);
      final items = raw?['items'];
      if (items is List) {
        _timelineCache = items
            .whereType<Map>()
            .map((e) => HistoryEntry.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      } else {
        _timelineCache = [];
      }
      return _timelineCache!;
    }()
      ..whenComplete(() => _loadingTimeline = null);
    return _loadingTimeline!;
  }

  Future<void> _saveTimeline() {
    final snapshot = (_timelineCache ?? []).map((e) => e.toJson()).toList();
    final prev = _timelineWriteChain ?? Future<void>.value();
    late final Future<void> next;
    next = prev.catchError((Object _) {}).then(
          (_) => _storage.write(_timelineKey, {'items': snapshot}),
        );
    _timelineWriteChain = next.whenComplete(() {
      if (identical(_timelineWriteChain, next)) {
        _timelineWriteChain = null;
      }
    });
    return next;
  }

  /// Append an entry to the reading timeline. If the same manga already exists,
  /// the previous entry is removed and the new one is placed at the top (most
  /// recent). The list is capped at [_maxHistory].
  Future<void> addHistory(HistoryEntry entry) async {
    final timeline = await _getTimeline();
    timeline.removeWhere((e) => e.mangaKey == entry.mangaKey);
    timeline.insert(0, entry);
    if (timeline.length > _maxHistory) {
      timeline.removeRange(_maxHistory, timeline.length);
    }
    _timelineCache = timeline;
    await _saveTimeline();
  }

  /// Get the reading timeline, most-recent-first.
  Future<List<HistoryEntry>> getHistory() async {
    return List.of(await _getTimeline());
  }

  /// Remove a single manga's entry from the timeline.
  Future<void> removeHistory(String sourceId, String mangaId) async {
    final timeline = await _getTimeline();
    final key = '${sourceId}_$mangaId';
    timeline.removeWhere((e) => e.mangaKey == key);
    _timelineCache = timeline;
    await _saveTimeline();
  }

  /// Clear the entire reading timeline.
  Future<void> clearHistory() async {
    _timelineCache = [];
    await _storage.write(_timelineKey, {'items': []});
  }
}
