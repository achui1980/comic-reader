import 'package:comic_reader/data/local/backup_service.dart';
import 'package:comic_reader/data/local/local_storage.dart';
import 'package:comic_reader/data/local/manga_reader_prefs_store.dart';
import 'package:comic_reader/data/local/settings_store.dart';
import 'package:flutter_test/flutter_test.dart';

class _MemoryLocalStorage implements LocalStorage {
  final Map<String, Map<String, dynamic>> data = {};

  @override
  Future<Map<String, dynamic>?> read(String name) async => data[name];

  @override
  Future<void> write(String name, Map<String, dynamic> value) async {
    data[name] = Map<String, dynamic>.from(value);
  }

  @override
  Future<void> delete(String name) async {
    data.remove(name);
  }
}

void main() {
  group('MangaReaderPrefs', () {
    test('toJson / fromJson 往返保留全部非空字段并忽略未知枚举值', () {
      const prefs = MangaReaderPrefs(
        layoutMode: LayoutMode.vertical,
        readingDirection: ReadingDirection.rtl,
        dualPageMode: DualPageMode.auto,
        dualPageCoverAlone: false,
        cropBorders: true,
      );
      expect(prefs.isEmpty, isFalse);

      final restored = MangaReaderPrefs.fromJson(prefs.toJson());
      expect(restored, equals(prefs));

      final unknown = MangaReaderPrefs.fromJson(const {
        'layoutMode': 'unknown_mode',
        'readingDirection': 'unknown_dir',
        'dualPageMode': 'unknown_dual',
      });
      expect(unknown.isEmpty, isTrue);
    });
  });

  group('MangaReaderPrefsStore', () {
    test('按 (sourceId, mangaId) 独立读写与重置，互不串扰', () async {
      final storage = _MemoryLocalStorage();
      final store = MangaReaderPrefsStore(storage: storage);

      expect(await store.getPrefs('mhgm', '1001'), isNull);

      await store.updatePrefs(
        'mhgm',
        '1001',
        (cur) => cur.copyWith(
          layoutMode: LayoutMode.vertical,
          cropBorders: true,
        ),
      );
      await store.updatePrefs(
        'mhgm',
        '1002',
        (cur) => cur.copyWith(
          layoutMode: LayoutMode.horizontal,
          readingDirection: ReadingDirection.rtl,
          dualPageMode: DualPageMode.dual,
        ),
      );

      final p1 = await store.getPrefs('mhgm', '1001');
      final p2 = await store.getPrefs('mhgm', '1002');
      expect(p1?.layoutMode, LayoutMode.vertical);
      expect(p1?.cropBorders, isTrue);
      expect(p1?.dualPageMode, isNull);

      expect(p2?.layoutMode, LayoutMode.horizontal);
      expect(p2?.readingDirection, ReadingDirection.rtl);
      expect(p2?.dualPageMode, DualPageMode.dual);

      await store.clearPrefs('mhgm', '1001');
      expect(await store.getPrefs('mhgm', '1001'), isNull);
      expect(await store.getPrefs('mhgm', '1002'), isNotNull);
    });

    test('BackupService.storageKeys 纳入 manga_reader_prefs', () {
      expect(BackupService.storageKeys, contains('manga_reader_prefs'));
    });
  });
}
