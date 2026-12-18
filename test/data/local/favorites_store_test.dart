import 'package:comic_reader/data/local/favorites_store.dart';
import 'package:comic_reader/data/local/local_storage.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class InMemoryLocalStorage implements LocalStorage {
  final Map<String, Map<String, dynamic>> _db = {};
  int writeCount = 0;

  @override
  Future<Map<String, dynamic>?> read(String key) async {
    final val = _db[key];
    return val == null ? null : Map<String, dynamic>.from(val);
  }

  @override
  Future<void> write(String key, Map<String, dynamic> data) async {
    writeCount++;
    _db[key] = Map<String, dynamic>.from(data);
  }

  @override
  Future<void> delete(String key) async {
    _db.remove(key);
  }
}

class MockLocalStorage extends Mock implements LocalStorage {}

void main() {
  group('FavoritesStore 元数据保真与批量更新', () {
    late InMemoryLocalStorage storage;

    setUp(() {
      storage = InMemoryLocalStorage();
    });

    test('持久化并完整还原 chapterCount、altTitles、popularityText、description、headers 与 isCompleted',
        () async {
      final store1 = FavoritesStore(storage: storage);
      const manga = MangaSummary(
        id: 'm1',
        sourceId: 'src1',
        title: '测试漫画',
        coverUrl: 'https://example.com/c.jpg',
        author: '作者A',
        altTitles: ['别名1', 'Alias 2'],
        latestChapter: '第50话',
        updateTime: '2026-05-01',
        headers: {'Referer': 'https://example.com'},
        chapterCount: 50,
        popularityText: '9.8万',
        description: '这是一段简介',
      );

      await store1.add(manga, isCompleted: true);
      await store1.setCategoryIds('src1', 'm1', ['cat1']);

      // 重新实例化，验证从磁盘 JSON 还原不丢失任何字段
      final store2 = FavoritesStore(storage: storage);
      final all = await store2.getAll();
      expect(all, hasLength(1));
      final restored = all.first;
      expect(restored.id, 'm1');
      expect(restored.sourceId, 'src1');
      expect(restored.title, '测试漫画');
      expect(restored.author, '作者A');
      expect(restored.altTitles, ['别名1', 'Alias 2']);
      expect(restored.latestChapter, '第50话');
      expect(restored.updateTime, '2026-05-01');
      expect(restored.headers, {'Referer': 'https://example.com'});
      expect(restored.chapterCount, 50);
      expect(restored.popularityText, '9.8万');
      expect(restored.description, '这是一段简介');
      expect(await store2.getCategoryIds('src1', 'm1'), ['cat1']);
      expect(await store2.getCompletedKeys(), contains('src1_m1'));
    });

    test('updateLatestChapter 保留原条目全部字段并支持更新 chapterCount / updateTime / isCompleted',
        () async {
      final store = FavoritesStore(storage: storage);
      const manga = MangaSummary(
        id: 'm1',
        sourceId: 'src1',
        title: '连载漫画',
        coverUrl: 'https://example.com/c.jpg',
        author: '作者B',
        altTitles: ['原名'],
        latestChapter: '第10话',
        updateTime: '2026-01-01',
        headers: {'Referer': 'https://ref.test'},
        chapterCount: 10,
        popularityText: '1000',
        description: '原有简介',
      );
      await store.add(manga);

      await store.updateLatestChapter(
        'src1',
        'm1',
        '第12话',
        chapterCount: 12,
        updateTime: '2026-02-01',
        isCompleted: true,
      );

      final reloadedStore = FavoritesStore(storage: storage);
      final updated = (await reloadedStore.getAll()).single;
      expect(updated.latestChapter, '第12话');
      expect(updated.chapterCount, 12);
      expect(updated.updateTime, '2026-02-01');
      expect(updated.altTitles, ['原名']);
      expect(updated.popularityText, '1000');
      expect(updated.description, '原有简介');
      expect(updated.headers, {'Referer': 'https://ref.test'});
      expect(await reloadedStore.getCompletedKeys(), contains('src1_m1'));
    });

    test('updateMetadataBatch 合并多本漫画变更并仅写盘一次', () async {
      final store = FavoritesStore(storage: storage);
      await store.add(const MangaSummary(
        id: '1',
        sourceId: 's',
        title: '漫画1',
        coverUrl: 'u1',
        latestChapter: '1话',
        chapterCount: 1,
        description: '简介1',
      ));
      await store.add(const MangaSummary(
        id: '2',
        sourceId: 's',
        title: '漫画2',
        coverUrl: 'u2',
        latestChapter: '5话',
        chapterCount: 5,
      ));
      await store.add(const MangaSummary(
        id: '3',
        sourceId: 's',
        title: '漫画3',
        coverUrl: 'u3',
        latestChapter: '9话',
        chapterCount: 9,
      ));

      storage.writeCount = 0;

      await store.updateMetadataBatch(const [
        FavoriteMetadataUpdate(
          sourceId: 's',
          mangaId: '1',
          latestChapter: '2话',
          chapterCount: 2,
          updateTime: '2026-03-01',
        ),
        FavoriteMetadataUpdate(
          sourceId: 's',
          mangaId: '2',
          latestChapter: '6话',
          chapterCount: 6,
          isCompleted: true,
        ),
        FavoriteMetadataUpdate(
          sourceId: 's',
          mangaId: '3',
          chapterCount: 10,
        ),
      ]);

      expect(storage.writeCount, 1);

      final reloaded = FavoritesStore(storage: storage);
      final all = await reloaded.getAll();
      expect(all[0].latestChapter, '2话');
      expect(all[0].chapterCount, 2);
      expect(all[0].updateTime, '2026-03-01');
      expect(all[0].description, '简介1');
      expect(all[1].latestChapter, '6话');
      expect(all[1].chapterCount, 6);
      expect(all[2].latestChapter, '9话');
      expect(all[2].chapterCount, 10);
      expect(await reloaded.getCompletedKeys(), {'s_2'});
    });

    test('书架排序与筛选偏好持久化后与收藏条目互不覆盖', () async {
      final store1 = FavoritesStore(storage: storage);
      await store1.add(const MangaSummary(
        id: '1',
        sourceId: 's',
        title: '漫画1',
        coverUrl: 'u1',
      ));
      await store1.saveShelfPrefs({
        'sortMode': 'unreadDesc',
        'filterUnreadOnly': true,
        'filterUpdatedOnly': false,
      });

      // 再新增一本漫画，确认不会冲掉 shelfPrefs
      await store1.add(const MangaSummary(
        id: '2',
        sourceId: 's',
        title: '漫画2',
        coverUrl: 'u2',
      ));

      final store2 = FavoritesStore(storage: storage);
      final prefs = await store2.getShelfPrefs();
      expect(prefs, {
        'sortMode': 'unreadDesc',
        'filterUnreadOnly': true,
        'filterUpdatedOnly': false,
      });
      expect(await store2.getAll(), hasLength(2));
    });

    test('remove 同步清理 completedKeys', () async {
      final store = FavoritesStore(storage: storage);
      await store.add(
        const MangaSummary(id: '1', sourceId: 's', title: 'T', coverUrl: 'u'),
        isCompleted: true,
      );
      expect(await store.getCompletedKeys(), {'s_1'});

      await store.remove('s', '1');
      expect(await store.getCompletedKeys(), isEmpty);
    });
  });
}
