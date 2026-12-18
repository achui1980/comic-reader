import 'package:comic_reader/data/local/favorites_store.dart';
import 'package:comic_reader/data/local/library_update_service.dart';
import 'package:comic_reader/data/local/local_storage.dart';
import 'package:comic_reader/data/local/update_store.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/domain/repositories/manga_repository.dart';
import 'package:comic_reader/main.dart' show scheduleStartupLibraryUpdate;
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:mocktail/mocktail.dart';

class InMemoryLocalStorage implements LocalStorage {
  final Map<String, Map<String, dynamic>> _db = {};
  final Map<String, int> writeCounts = {};

  @override
  Future<Map<String, dynamic>?> read(String key) async {
    final val = _db[key];
    return val == null ? null : Map<String, dynamic>.from(val);
  }

  @override
  Future<void> write(String key, Map<String, dynamic> data) async {
    writeCounts[key] = (writeCounts[key] ?? 0) + 1;
    _db[key] = Map<String, dynamic>.from(data);
  }

  @override
  Future<void> delete(String key) async {
    _db.remove(key);
  }
}

class MockMangaRepository extends Mock implements MangaRepository {}

void main() {
  late InMemoryLocalStorage storage;
  late FavoritesStore favoritesStore;
  late UpdateStore updateStore;
  late MockMangaRepository repository;
  late LibraryUpdateService service;

  setUp(() async {
    await GetIt.instance.reset();
    storage = InMemoryLocalStorage();
    favoritesStore = FavoritesStore(storage: storage);
    updateStore = UpdateStore(storage: storage);
    repository = MockMangaRepository();
    service = LibraryUpdateService(
      favoritesStore: favoritesStore,
      updateStore: updateStore,
      repository: repository,
    );
  });

  tearDown(() async {
    await GetIt.instance.reset();
  });

  group('UpdateStore.lastAutoUpdateAt', () {
    test('持久化并还原 lastAutoUpdateAt，且 clearAll 与 addNewChapter 不丢失该时间戳',
        () async {
      final ts = DateTime.utc(2026, 6, 15, 10, 30);
      await updateStore.setLastAutoUpdateAt(ts);
      await updateStore.addNewChapter(const NewChapter(
        sourceId: 's1',
        mangaId: 'm1',
        mangaTitle: '漫画1',
        coverUrl: 'u1',
        chapterTitle: '第2话',
        foundAt: '2026-06-15T10:30:00.000Z',
      ));

      final reloaded1 = UpdateStore(storage: storage);
      expect(await reloaded1.getLastAutoUpdateAt(), ts);
      expect(await reloaded1.hasUpdate('s1', 'm1'), isTrue);

      await reloaded1.clearAll();
      final reloaded2 = UpdateStore(storage: storage);
      expect(await reloaded2.getAllUpdated(), isEmpty);
      expect(await reloaded2.getLastAutoUpdateAt(), ts);
    });
  });

  group('LibraryUpdateService', () {
    test('isAuto=true 时跳过已知完结漫画，手动巡检仍检查全部漫画', () async {
      await favoritesStore.add(
        const MangaSummary(
          id: 'done',
          sourceId: 's1',
          title: '已完结作品',
          coverUrl: 'u1',
          latestChapter: '最终话',
        ),
        isCompleted: true,
      );
      await favoritesStore.add(
        const MangaSummary(
          id: 'ongoing',
          sourceId: 's1',
          title: '连载作品',
          coverUrl: 'u2',
          latestChapter: '第10话',
        ),
      );

      when(() => repository.getMangaInfo('s1', 'ongoing')).thenAnswer(
        (_) async => const MangaDetail(
          id: 'ongoing',
          sourceId: 's1',
          title: '连载作品',
          coverUrl: 'u2',
          latestChapter: '第11话',
          status: MangaStatus.ongoing,
        ),
      );
      when(() => repository.getMangaInfo('s1', 'done')).thenAnswer(
        (_) async => const MangaDetail(
          id: 'done',
          sourceId: 's1',
          title: '已完结作品',
          coverUrl: 'u1',
          latestChapter: '番外篇',
          status: MangaStatus.completed,
        ),
      );

      final autoFound = await service.runUpdate(isAuto: true);
      expect(autoFound, 1);
      verifyNever(() => repository.getMangaInfo('s1', 'done'));
      verify(() => repository.getMangaInfo('s1', 'ongoing')).called(1);

      // 手动巡检（isAuto 默认 false）不跳过已完结作品
      final manualFound = await service.runUpdate();
      expect(manualFound, 1);
      verify(() => repository.getMangaInfo('s1', 'done')).called(1);
    });

    test('多本漫画发现新章节与完结状态时，FavoritesStore 仅批量写盘一次并记录 lastAutoUpdateAt',
        () async {
      for (var i = 1; i <= 3; i++) {
        await favoritesStore.add(MangaSummary(
          id: 'm$i',
          sourceId: 's1',
          title: '漫画$i',
          coverUrl: 'u$i',
          latestChapter: '第1话',
          chapterCount: 1,
          description: '保留简介$i',
        ));
      }

      storage.writeCounts.clear();

      for (var i = 1; i <= 3; i++) {
        when(() => repository.getMangaInfo('s1', 'm$i')).thenAnswer(
          (_) async => MangaDetail(
            id: 'm$i',
            sourceId: 's1',
            title: '漫画$i',
            coverUrl: 'u$i',
            latestChapter: '第2话',
            updateTime: '2026-07-01',
            status: i == 3 ? MangaStatus.completed : MangaStatus.ongoing,
            chapters: const [
              ChapterItem(id: 'c1', mangaId: 'm', title: '第1话'),
              ChapterItem(id: 'c2', mangaId: 'm', title: '第2话'),
            ],
          ),
        );
      }

      final found = await service.runUpdate();
      expect(found, 3);
      // 3 本全部有变更，但 favorites 只批量写盘 1 次！
      expect(storage.writeCounts['favorites'], 1);

      final all = await favoritesStore.getAll();
      for (var i = 0; i < 3; i++) {
        expect(all[i].latestChapter, '第2话');
        expect(all[i].chapterCount, 2);
        expect(all[i].description, '保留简介${i + 1}');
      }
      expect(await favoritesStore.getCompletedKeys(), {'s1_m3'});
      expect(await updateStore.getLastAutoUpdateAt(), isNotNull);
    });
  });

  group('scheduleStartupLibraryUpdate 冷启动延迟与 30 分钟节流', () {
    testWidgets('延迟 3 秒后才触发，且 30 分钟冷却期内跳过自动巡检', (tester) async {
      GetIt.instance.registerSingleton<UpdateStore>(updateStore);
      GetIt.instance.registerSingleton<LibraryUpdateService>(service);

      await favoritesStore.add(const MangaSummary(
        id: 'm1',
        sourceId: 's1',
        title: '漫画1',
        coverUrl: 'u1',
        latestChapter: '第1话',
      ));

      when(() => repository.getMangaInfo('s1', 'm1')).thenAnswer(
        (_) async => const MangaDetail(
          id: 'm1',
          sourceId: 's1',
          title: '漫画1',
          coverUrl: 'u1',
          latestChapter: '第2话',
        ),
      );

      final baseTime = DateTime.utc(2026, 8, 1, 12, 0);
      final firstRun = scheduleStartupLibraryUpdate(now: () => baseTime);

      // 2 秒时不应触发任何请求
      await tester.pump(const Duration(seconds: 2));
      verifyNever(() => repository.getMangaInfo(any(), any()));

      // 满 3 秒后触发首次自动巡检
      await tester.pump(const Duration(seconds: 1));
      await firstRun;
      verify(() => repository.getMangaInfo('s1', 'm1')).called(1);

      // 手动写入上次自动巡检时间为 baseTime，模拟 10 分钟后再次冷启动 -> 跳过
      await updateStore.setLastAutoUpdateAt(baseTime);

      final skippedRun = scheduleStartupLibraryUpdate(
        now: () => baseTime.add(const Duration(minutes: 10)),
      );
      await tester.pump(const Duration(seconds: 3));
      await skippedRun;
      verifyNever(() => repository.getMangaInfo('s1', 'm1'));

      // 模拟 31 分钟后冷启动 -> 允许触发
      final allowedRun = scheduleStartupLibraryUpdate(
        now: () => baseTime.add(const Duration(minutes: 31)),
      );
      await tester.pump(const Duration(seconds: 3));
      await allowedRun;
      verify(() => repository.getMangaInfo('s1', 'm1')).called(1);
    });
  });
}
