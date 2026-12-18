import 'dart:async';

import 'package:comic_reader/data/local/local_storage.dart';
import 'package:comic_reader/data/local/reading_history_store.dart';
import 'package:flutter_test/flutter_test.dart';

class _RecordingLocalStorage implements LocalStorage {
  final Map<String, Map<String, dynamic>> _store = {};
  int writeCount = 0;
  Completer<void>? writeGate;

  int writesForKey(String key) => _keyWriteCounts[key] ?? 0;
  final Map<String, int> _keyWriteCounts = {};

  @override
  Future<Map<String, dynamic>?> read(String name) async {
    final existing = _store[name];
    if (existing == null) return null;
    return Map<String, dynamic>.from(existing);
  }

  @override
  Future<void> write(String name, Map<String, dynamic> data) async {
    writeCount++;
    _keyWriteCounts[name] = (_keyWriteCounts[name] ?? 0) + 1;
    if (writeGate != null) {
      await writeGate!.future;
    }
    _store[name] = Map<String, dynamic>.from(data);
  }

  @override
  Future<void> delete(String name) async {
    _store.remove(name);
  }
}

void main() {
  group('ReadingHistoryStore debounced persistence & flush', () {
    test(
      'coalesces 20 rapid page turns into a single disk write while updating memory immediately',
      () async {
        final storage = _RecordingLocalStorage();
        final store = ReadingHistoryStore(
          storage: storage,
          saveDebounceDuration: const Duration(milliseconds: 60),
        );

        for (var p = 0; p < 20; p++) {
          await store.saveProgress('s1', 'm1', 'c1', p);
        }
        await store.markChapterRead('s1', 'm1', 'c1');

        // Memory cache reflects latest page & read chapter immediately before disk write.
        final immediateProgress = await store.getProgress('s1', 'm1');
        expect(immediateProgress?['page'], 19);
        expect(await store.getReadChapters('s1', 'm1'), contains('c1'));
        expect(storage.writesForKey('reading_history'), 0);

        // Wait past debounce window: exactly 1 write occurs.
        await Future<void>.delayed(const Duration(milliseconds: 110));
        expect(storage.writesForKey('reading_history'), 1);

        // Reopen with a brand-new store instance to confirm persisted data.
        final reopened = ReadingHistoryStore(storage: storage);
        expect((await reopened.getProgress('s1', 'm1'))?['page'], 19);
        expect(await reopened.getReadChapters('s1', 'm1'), contains('c1'));
      },
    );

    test(
      'flush() immediately persists pending debounced updates and cancels scheduled timer',
      () async {
        final storage = _RecordingLocalStorage();
        final store = ReadingHistoryStore(
          storage: storage,
          saveDebounceDuration: const Duration(milliseconds: 650),
        );

        for (var p = 0; p < 10; p++) {
          await store.saveProgress('s1', 'm1', 'c2', p);
        }
        expect(storage.writesForKey('reading_history'), 0);

        await store.flush();
        expect(storage.writesForKey('reading_history'), 1);

        final reopened = ReadingHistoryStore(storage: storage);
        expect((await reopened.getProgress('s1', 'm1'))?['page'], 9);

        // Subsequent flush when clean does no extra write, and cancelled timer never fires.
        await store.flush();
        await Future<void>.delayed(const Duration(milliseconds: 700));
        expect(storage.writesForKey('reading_history'), 1);
      },
    );

    test('flush() awaits an already in-flight disk write before returning', () async {
      final storage = _RecordingLocalStorage();
      final gate = Completer<void>();
      storage.writeGate = gate;

      final store = ReadingHistoryStore(
        storage: storage,
        saveDebounceDuration: const Duration(milliseconds: 20),
      );

      await store.saveProgress('s1', 'm1', 'c1', 5);
      // Let debounce timer fire so write is now in-flight and blocked on gate.
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(storage.writesForKey('reading_history'), 1);

      var flushCompleted = false;
      final flushFuture = store.flush().then((_) {
        flushCompleted = true;
      });
      await Future<void>.delayed(const Duration(milliseconds: 15));
      expect(flushCompleted, isFalse);

      gate.complete();
      await flushFuture;
      expect(flushCompleted, isTrue);
    });
  });
}
