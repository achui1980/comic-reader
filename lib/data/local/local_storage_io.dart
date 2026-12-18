import 'dart:async';
import 'dart:io';
import 'package:path_provider/path_provider.dart';

/// Native (iOS/Android/macOS/Linux/Windows) file-based storage backend.
class StorageBackend {
  static final Map<String, Future<void>> _writeChains = {};
  static int _tmpCounter = 0;

  String? _basePath;

  Future<String> get _path async {
    _basePath ??= (await getApplicationDocumentsDirectory()).path;
    return _basePath!;
  }

  Future<T> _serialize<T>(String name, Future<T> Function() action) {
    final previous = _writeChains[name] ?? Future<void>.value();
    final completer = Completer<T>();
    late final Future<void> current;
    current = previous.catchError((Object _) {}).then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    _writeChains[name] = current;
    current.whenComplete(() {
      if (identical(_writeChains[name], current)) {
        _writeChains.remove(name);
      }
    });
    return completer.future;
  }

  Future<String?> readString(String name) async {
    final dir = await _path;
    final file = File('$dir/$name.json');
    if (await file.exists()) {
      return await file.readAsString();
    }
    return null;
  }

  /// Writes [content] to the storage file for [name] atomically.
  ///
  /// Serializes writes per [name] in FIFO order, writes to a unique temporary
  /// sibling file first (flushing to disk), then renames it over the
  /// destination. Rename within the same directory is atomic on the mainstream
  /// filesystems this app targets, so a crash or kill mid-write can never leave
  /// the destination file truncated or empty.
  Future<void> writeString(String name, String content) {
    return _serialize(name, () async {
      final dir = await _path;
      final file = File('$dir/$name.json');
      final seq = ++_tmpCounter;
      final tmpFile = File('$dir/$name.json.$seq.tmp');
      try {
        final sink = tmpFile.openWrite();
        sink.write(content);
        await sink.flush();
        await sink.close();
        await tmpFile.rename(file.path);
      } catch (_) {
        if (await tmpFile.exists()) {
          try {
            await tmpFile.delete();
          } catch (_) {}
        }
        rethrow;
      }
    });
  }

  Future<void> deleteKey(String name) {
    return _serialize(name, () async {
      final dir = await _path;
      final file = File('$dir/$name.json');
      if (await file.exists()) {
        await file.delete();
      }
    });
  }
}
