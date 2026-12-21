import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:comic_reader/domain/entities/entities.dart';
import 'package:logging/logging.dart';

final _log = Logger('ChapterScrambleManifest');

/// Filename used for the per-chapter scramble manifest written alongside
/// numbered image files. Dot-prefixed so image scans ignore it.
const String scrambleManifestFileName = '.manifest.json';

/// Returns `true` when [path] refers to the scramble manifest file (or its
/// temporary atomic-write staging file).
bool isManifestFileName(String path) =>
    path.endsWith('/$scrambleManifestFileName') ||
    path == scrambleManifestFileName ||
    path.endsWith('/$scrambleManifestFileName.tmp') ||
    path == '$scrambleManifestFileName.tmp';

/// Resolves the effective scramble info for [original] at [index] using
/// [manifest] when present, falling back to [original] otherwise.
ChapterImage resolveScrambleFromManifest(
  ChapterImage original,
  Map<String, dynamic>? manifest,
  int index,
) {
  if (manifest == null) return original;
  final key = index.toString().padLeft(4, '0');
  final entry = manifest[key];
  if (entry is! Map) return original;
  final rawType = entry['scrambleType'];
  ScrambleType? parsedType;
  if (rawType is String) {
    for (final t in ScrambleType.values) {
      if (t.name == rawType) {
        parsedType = t;
        break;
      }
    }
  }
  if (parsedType == null) return original;
  final rawScrambleId = entry['scrambleId'];
  final scrambleId = rawScrambleId is int ? rawScrambleId : null;
  return ChapterImage(
    url: original.url,
    scrambleType: parsedType,
    responseEncoding: original.responseEncoding,
    headers: original.headers,
    scrambleId: scrambleId,
    wu55BookId: original.wu55BookId,
    wu55PageNumber: original.wu55PageNumber,
  );
}

/// Encapsulates per-chapter `.manifest.json` LRU caching, single-flight disk
/// reads, and per-directory serialized atomic entry writes.
class ChapterScrambleManifestStore {
  static const int defaultMaxCacheEntries = 20;

  final int maxCacheEntries;
  final Future<String> Function(File file) _readFileAsString;

  final LinkedHashMap<String, Map<String, dynamic>?> _manifestCache =
      LinkedHashMap<String, Map<String, dynamic>?>();
  final Map<String, Future<Map<String, dynamic>?>> _manifestReadInFlight = {};
  final Map<String, Future<void>> _manifestLocks = {};

  ChapterScrambleManifestStore({
    this.maxCacheEntries = defaultMaxCacheEntries,
    Future<String> Function(File file)? readFileAsString,
  }) : _readFileAsString = readFileAsString ?? ((file) => file.readAsString());

  void _putCache(String dir, Map<String, dynamic>? manifest) {
    _manifestCache.remove(dir);
    _manifestCache[dir] =
        manifest == null ? null : Map<String, dynamic>.unmodifiable(manifest);
    while (_manifestCache.length > maxCacheEntries) {
      _manifestCache.remove(_manifestCache.keys.first);
    }
  }

  Future<void> _runExclusive(String dir, Future<void> Function() action) async {
    final previous = _manifestLocks[dir] ?? Future<void>.value();
    final completer = Completer<void>();
    _manifestLocks[dir] = completer.future;
    try {
      await previous;
      await action();
    } finally {
      completer.complete();
      if (identical(_manifestLocks[dir], completer.future)) {
        _manifestLocks.remove(dir);
      }
    }
  }

  /// Reads the scramble manifest for [dir], deduplicating concurrent cold reads
  /// and awaiting any in-flight write on the same directory.
  Future<Map<String, dynamic>?> readManifest(String dir) async {
    final pendingWrite = _manifestLocks[dir];
    if (pendingWrite != null) {
      await pendingWrite;
    }
    if (_manifestCache.containsKey(dir)) {
      final cached = _manifestCache.remove(dir);
      _manifestCache[dir] = cached;
      return cached;
    }
    final existingRead = _manifestReadInFlight[dir];
    if (existingRead != null) {
      return existingRead;
    }
    final readFuture = _readFromDisk(dir);
    _manifestReadInFlight[dir] = readFuture;
    try {
      return await readFuture;
    } finally {
      if (identical(_manifestReadInFlight[dir], readFuture)) {
        _manifestReadInFlight.remove(dir);
      }
    }
  }

  Future<Map<String, dynamic>?> _readFromDisk(String dir) async {
    final file = File('$dir/$scrambleManifestFileName');
    if (!await file.exists()) {
      _putCache(dir, null);
      return null;
    }
    try {
      final decoded = jsonDecode(await _readFileAsString(file));
      if (decoded is Map<String, dynamic>) {
        _putCache(dir, Map<String, dynamic>.from(decoded));
        return _manifestCache[dir];
      }
      _putCache(dir, null);
      return null;
    } catch (e) {
      _log.warning('Failed to parse scramble manifest at $dir: $e');
      _putCache(dir, null);
      return null;
    }
  }

  /// Serialized atomic read-modify-write of [index] into [dir]'s manifest.
  Future<void> writeEntry(
    String dir,
    int index,
    ScrambleType scrambleType,
    int? scrambleId,
  ) async {
    await _runExclusive(dir, () async {
      final file = File('$dir/$scrambleManifestFileName');
      Map<String, dynamic> manifest = {};
      if (_manifestCache.containsKey(dir) && _manifestCache[dir] != null) {
        manifest = Map<String, dynamic>.from(_manifestCache[dir]!);
      } else if (await file.exists()) {
        try {
          final decoded = jsonDecode(await _readFileAsString(file));
          if (decoded is Map<String, dynamic>) {
            manifest = decoded;
          }
        } catch (e) {
          _log.warning(
            'Existing scramble manifest at $dir was unreadable, '
            'recreating: $e',
          );
        }
      }
      final entry = <String, dynamic>{'scrambleType': scrambleType.name};
      if (scrambleId != null) entry['scrambleId'] = scrambleId;
      manifest[index.toString().padLeft(4, '0')] = entry;

      if (!await file.parent.exists()) {
        await file.parent.create(recursive: true);
      }
      final tmpFile = File('$dir/$scrambleManifestFileName.tmp');
      await tmpFile.writeAsString(jsonEncode(manifest));
      await tmpFile.rename(file.path);

      _putCache(dir, Map<String, dynamic>.from(manifest));
      _manifestReadInFlight.remove(dir);
    });
  }

  /// Evicts cached manifest state for [dir].
  void evict(String dir) {
    _manifestCache.remove(dir);
    _manifestReadInFlight.remove(dir);
  }

  /// Clears all cached manifest entries.
  void clear() {
    _manifestCache.clear();
    _manifestReadInFlight.clear();
  }
}
