import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:comic_reader/data/local/favorites_store.dart';
import 'package:comic_reader/data/local/reading_history_store.dart';
import 'package:comic_reader/data/sources/hongguo_manga.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/domain/repositories/manga_repository.dart';
import 'package:comic_reader/presentation/detail/bloc/detail_cubit.dart';
import 'package:comic_reader/presentation/detail/bloc/detail_state.dart';

class MockMangaRepository extends Mock implements MangaRepository {}

class MockFavoritesStore extends Mock implements FavoritesStore {}

class MockReadingHistoryStore extends Mock implements ReadingHistoryStore {}

class FakeMangaSummary extends Fake implements MangaSummary {}

void main() {
  setUpAll(() {
    registerFallbackValue(FakeMangaSummary());
  });
  late MockMangaRepository mockRepository;
  late MockFavoritesStore mockFavoritesStore;
  late MockReadingHistoryStore mockHistoryStore;

  const sourceId = 's1';
  const mangaId = 'm1';

  ChapterItem chapter(String id) =>
      ChapterItem(id: id, mangaId: mangaId, title: 'Chapter $id');

  setUp(() {
    mockRepository = MockMangaRepository();
    mockFavoritesStore = MockFavoritesStore();
    mockHistoryStore = MockReadingHistoryStore();
  });

  DetailCubit build() => DetailCubit(
        repository: mockRepository,
        favoritesStore: mockFavoritesStore,
        historyStore: mockHistoryStore,
        sourceId: sourceId,
        mangaId: mangaId,
      );

  test('Hongguo detail loads the complete directory instead of anchors', () async {
    const bookId = '7120521810789010445';
    final source = HongguoManga();
    final detail = source.parseMangaInfo({
      'code': 0,
      'data': {
        'book_name': '最后一个阴阳先生',
        'first_chapter_item_id': '1',
        'second_chapter_item_id': '2',
        'last_chapter_item_id': '4',
      },
    }, bookId);
    final directory = source.parseChapterList({
      'code': 0,
      'data': {
        'item_data_list': [
          {'item_id': '1', 'title': '第1话'},
          {'item_id': '2', 'title': '第2话'},
          {'item_id': '3', 'title': '第3话'},
          {'item_id': '4', 'title': '第4话'},
        ],
      },
    }, bookId);
    when(() => mockRepository.getMangaInfo('hongguo', bookId))
        .thenAnswer((_) async => detail);
    when(() => mockRepository.getChapterList('hongguo', bookId, 1))
        .thenAnswer((_) async => directory);
    when(() => mockFavoritesStore.isFavorite('hongguo', bookId))
        .thenAnswer((_) async => false);
    when(() => mockHistoryStore.getReadChapters('hongguo', bookId))
        .thenAnswer((_) async => <String>{});
    final cubit = DetailCubit(
      repository: mockRepository,
      favoritesStore: mockFavoritesStore,
      historyStore: mockHistoryStore,
      sourceId: 'hongguo',
      mangaId: bookId,
    );

    await cubit.loadDetail();
    expect(cubit.state.chapters.map((chapter) => chapter.id), ['1', '2', '3', '4']);
    verify(() => mockRepository.getChapterList('hongguo', bookId, 1)).called(1);
    await cubit.close();
  });

  group('loadChapters', () {
    blocTest<DetailCubit, DetailState>(
      'sets chaptersError and resets pagination to retry page 1 when the '
      'very first page fails',
      build: build,
      act: (cubit) => cubit.loadChapters(),
      setUp: () {
        when(() => mockRepository.getChapterList(sourceId, mangaId, 1))
            .thenThrow(Exception('network down'));
      },
      expect: () => [
        // chaptersLoading: true, error cleared
        isA<DetailState>()
            .having((s) => s.chaptersLoading, 'chaptersLoading', true)
            .having((s) => s.chaptersError, 'chaptersError', isNull),
        // failure: error set, pagination reset so retry starts at page 1
        isA<DetailState>()
            .having((s) => s.chaptersLoading, 'chaptersLoading', false)
            .having((s) => s.chaptersError, 'chaptersError', isNotNull)
            .having((s) => s.canLoadMoreChapters, 'canLoadMoreChapters', true)
            .having((s) => s.chapterPage, 'chapterPage', 0)
            .having((s) => s.chapters, 'chapters', isEmpty),
      ],
    );

    blocTest<DetailCubit, DetailState>(
      'keeps already-fetched chapters and correct pagination when a later '
      'page fails mid-pagination',
      build: build,
      act: (cubit) => cubit.loadChapters(),
      setUp: () {
        when(() => mockRepository.getChapterList(sourceId, mangaId, 1))
            .thenAnswer((_) async => ChapterListResult(
                  chapters: [chapter('c1')],
                  canLoadMore: true,
                ));
        when(() => mockRepository.getChapterList(sourceId, mangaId, 2))
            .thenThrow(Exception('page 2 failed'));
      },
      expect: () => [
        // chaptersLoading: true, error cleared
        isA<DetailState>()
            .having((s) => s.chaptersLoading, 'chaptersLoading', true)
            .having((s) => s.chaptersError, 'chaptersError', isNull),
        // page 1 succeeded, emitted immediately
        isA<DetailState>()
            .having((s) => s.chapters.length, 'chapters.length', 1)
            .having((s) => s.chaptersLoading, 'chaptersLoading', true)
            .having((s) => s.canLoadMoreChapters, 'canLoadMoreChapters', true)
            .having((s) => s.chapterPage, 'chapterPage', 1),
        // page 2 failed: chapter 1 preserved, pagination state left as-is
        // so a retry continues from page 2, not from scratch
        isA<DetailState>()
            .having((s) => s.chapters.length, 'chapters.length', 1)
            .having((s) => s.chaptersLoading, 'chaptersLoading', false)
            .having((s) => s.chaptersError, 'chaptersError', isNotNull)
            .having((s) => s.canLoadMoreChapters, 'canLoadMoreChapters', true)
            .having((s) => s.chapterPage, 'chapterPage', 1),
      ],
    );

    blocTest<DetailCubit, DetailState>(
      'clears a previous chaptersError when called again',
      build: build,
      seed: () => const DetailState(chaptersError: 'previous failure'),
      act: (cubit) => cubit.loadChapters(),
      setUp: () {
        when(() => mockRepository.getChapterList(sourceId, mangaId, 1))
            .thenAnswer((_) async => const ChapterListResult(
                  chapters: [],
                  canLoadMore: false,
                ));
      },
      expect: () => [
        // loading starts, error cleared immediately
        isA<DetailState>()
            .having((s) => s.chaptersLoading, 'chaptersLoading', true)
            .having((s) => s.chaptersError, 'chaptersError', isNull),
        // page 1 emit and the final post-loop emit produce an identical
        // state here (canLoadMore is false from the start), so Cubit's
        // Equatable-based dedup collapses them into a single emission.
        isA<DetailState>()
            .having((s) => s.chaptersLoading, 'chaptersLoading', false)
            .having((s) => s.chaptersError, 'chaptersError', isNull),
      ],
    );
  });

  group('loadMoreChapters', () {
    blocTest<DetailCubit, DetailState>(
      'retries the failed page, clears chaptersError, and appends new '
      'chapters on success',
      build: build,
      seed: () => DetailState(
        chapters: [chapter('c1')],
        canLoadMoreChapters: true,
        chapterPage: 1,
        chaptersError: 'page 2 failed',
      ),
      act: (cubit) => cubit.loadMoreChapters(),
      setUp: () {
        when(() => mockRepository.getChapterList(sourceId, mangaId, 2))
            .thenAnswer((_) async => ChapterListResult(
                  chapters: [chapter('c2')],
                  canLoadMore: false,
                ));
      },
      expect: () => [
        // loading starts, error cleared immediately
        isA<DetailState>()
            .having((s) => s.chaptersLoading, 'chaptersLoading', true)
            .having((s) => s.chaptersError, 'chaptersError', isNull),
        // success: new chapter appended after the existing one
        isA<DetailState>()
            .having((s) => s.chapters.map((c) => c.id).toList(),
                'chapter ids', ['c1', 'c2'])
            .having((s) => s.chaptersLoading, 'chaptersLoading', false)
            .having((s) => s.chaptersError, 'chaptersError', isNull)
            .having((s) => s.canLoadMoreChapters, 'canLoadMoreChapters', false)
            .having((s) => s.chapterPage, 'chapterPage', 2),
      ],
      verify: (_) {
        verify(() => mockRepository.getChapterList(sourceId, mangaId, 2))
            .called(1);
      },
    );

    blocTest<DetailCubit, DetailState>(
      'sets chaptersError again and keeps existing chapters when the retry '
      'itself fails',
      build: build,
      seed: () => DetailState(
        chapters: [chapter('c1')],
        canLoadMoreChapters: true,
        chapterPage: 1,
      ),
      act: (cubit) => cubit.loadMoreChapters(),
      setUp: () {
        when(() => mockRepository.getChapterList(sourceId, mangaId, 2))
            .thenThrow(Exception('still down'));
      },
      expect: () => [
        isA<DetailState>()
            .having((s) => s.chaptersLoading, 'chaptersLoading', true)
            .having((s) => s.chaptersError, 'chaptersError', isNull),
        isA<DetailState>()
            .having((s) => s.chapters.length, 'chapters.length', 1)
            .having((s) => s.chaptersLoading, 'chaptersLoading', false)
            .having((s) => s.chaptersError, 'chaptersError', isNotNull)
            .having((s) => s.chapterPage, 'chapterPage', 1),
      ],
    );

    blocTest<DetailCubit, DetailState>(
      'does nothing when canLoadMoreChapters is false',
      build: build,
      seed: () => DetailState(
        chapters: [chapter('c1')],
        canLoadMoreChapters: false,
        chapterPage: 1,
      ),
      act: (cubit) => cubit.loadMoreChapters(),
      expect: () => [],
      verify: (_) {
        verifyNever(() => mockRepository.getChapterList(any(), any(), any()));
      },
    );

    blocTest<DetailCubit, DetailState>(
      'continues draining all remaining pages and deduplicates chapter ids '
      'after retrying a mid-pagination failure',
      build: build,
      seed: () => DetailState(
        chapters: [chapter('c1')],
        canLoadMoreChapters: true,
        chapterPage: 1,
        chaptersError: 'page 2 failed',
      ),
      act: (cubit) => cubit.loadMoreChapters(),
      setUp: () {
        when(() => mockRepository.getChapterList(sourceId, mangaId, 2))
            .thenAnswer((_) async => ChapterListResult(
                  chapters: [chapter('c1'), chapter('c2')],
                  canLoadMore: true,
                ));
        when(() => mockRepository.getChapterList(sourceId, mangaId, 3))
            .thenAnswer((_) async => ChapterListResult(
                  chapters: [chapter('c3')],
                  canLoadMore: false,
                ));
      },
      expect: () => [
        isA<DetailState>()
            .having((s) => s.chaptersLoading, 'chaptersLoading', true)
            .having((s) => s.chaptersError, 'chaptersError', isNull),
        isA<DetailState>()
            .having((s) => s.chapters.map((c) => c.id).toList(),
                'chapter ids after page 2', ['c1', 'c2'])
            .having((s) => s.chaptersLoading, 'chaptersLoading', true)
            .having((s) => s.canLoadMoreChapters, 'canLoadMoreChapters', true)
            .having((s) => s.chapterPage, 'chapterPage', 2),
        isA<DetailState>()
            .having((s) => s.chapters.map((c) => c.id).toList(),
                'chapter ids after page 3', ['c1', 'c2', 'c3'])
            .having((s) => s.chaptersLoading, 'chaptersLoading', false)
            .having((s) => s.canLoadMoreChapters, 'canLoadMoreChapters', false)
            .having((s) => s.chapterPage, 'chapterPage', 3),
      ],
      verify: (_) {
        verify(() => mockRepository.getChapterList(sourceId, mangaId, 2))
            .called(1);
        verify(() => mockRepository.getChapterList(sourceId, mangaId, 3))
            .called(1);
      },
    );

    blocTest<DetailCubit, DetailState>(
      'preserves newly fetched pages and updates chapterPage when a subsequent '
      'page fails during retry continuation',
      build: build,
      seed: () => DetailState(
        chapters: [chapter('c1')],
        canLoadMoreChapters: true,
        chapterPage: 1,
        chaptersError: 'page 2 failed',
      ),
      act: (cubit) => cubit.loadMoreChapters(),
      setUp: () {
        when(() => mockRepository.getChapterList(sourceId, mangaId, 2))
            .thenAnswer((_) async => ChapterListResult(
                  chapters: [chapter('c2')],
                  canLoadMore: true,
                ));
        when(() => mockRepository.getChapterList(sourceId, mangaId, 3))
            .thenThrow(Exception('page 3 failed'));
      },
      expect: () => [
        isA<DetailState>()
            .having((s) => s.chaptersLoading, 'chaptersLoading', true)
            .having((s) => s.chaptersError, 'chaptersError', isNull),
        isA<DetailState>()
            .having((s) => s.chapters.map((c) => c.id).toList(),
                'chapter ids after page 2', ['c1', 'c2'])
            .having((s) => s.chaptersLoading, 'chaptersLoading', true)
            .having((s) => s.canLoadMoreChapters, 'canLoadMoreChapters', true)
            .having((s) => s.chapterPage, 'chapterPage', 2),
        isA<DetailState>()
            .having((s) => s.chapters.map((c) => c.id).toList(),
                'chapter ids preserved on page 3 failure', ['c1', 'c2'])
            .having((s) => s.chaptersLoading, 'chaptersLoading', false)
            .having((s) => s.chaptersError, 'chaptersError', isNotNull)
            .having((s) => s.canLoadMoreChapters, 'canLoadMoreChapters', true)
            .having((s) => s.chapterPage, 'chapterPage', 2),
      ],
    );
  });

  group('收藏夹 chapterCount 与完结状态同步', () {
    test('toggleFavorite 加入收藏时携带 chapterCount、altTitles、description 与完结状态',
        () async {
      MangaSummary? capturedManga;
      bool? capturedCompleted;
      when(
        () => mockFavoritesStore.add(
          any(),
          isCompleted: any(named: 'isCompleted'),
        ),
      ).thenAnswer((inv) async {
        capturedManga = inv.positionalArguments[0] as MangaSummary;
        capturedCompleted = inv.namedArguments[#isCompleted] as bool?;
      });

      final cubit = build();
      cubit.emit(DetailState(
        status: DetailStatus.loaded,
        isFavorite: false,
        manga: const MangaDetail(
          id: mangaId,
          sourceId: sourceId,
          title: '完结神作',
          coverUrl: 'https://img/1.jpg',
          author: '作者X',
          altTitles: ['Alias A'],
          description: '作品简介',
          status: MangaStatus.completed,
          latestChapter: '第3话',
        ),
        chapters: [chapter('c1'), chapter('c2'), chapter('c3')],
      ));

      await cubit.toggleFavorite();

      expect(capturedManga, isNotNull);
      expect(capturedManga!.chapterCount, 3);
      expect(capturedManga!.altTitles, ['Alias A']);
      expect(capturedManga!.description, '作品简介');
      expect(capturedCompleted, isTrue);
      await cubit.close();
    });

    test('loadChapters 拉取完整章节列表后，已收藏漫画自动写回最新 chapterCount 与完结状态',
        () async {
      when(() => mockRepository.getChapterList(sourceId, mangaId, 1))
          .thenAnswer((_) async => ChapterListResult(
                chapters: [chapter('c1'), chapter('c2')],
                canLoadMore: true,
              ));
      when(() => mockRepository.getChapterList(sourceId, mangaId, 2))
          .thenAnswer((_) async => ChapterListResult(
                chapters: [chapter('c3'), chapter('c4')],
                canLoadMore: false,
              ));
      when(
        () => mockFavoritesStore.updateLatestChapter(
          sourceId,
          mangaId,
          any(),
          chapterCount: any(named: 'chapterCount'),
          updateTime: any(named: 'updateTime'),
          isCompleted: any(named: 'isCompleted'),
        ),
      ).thenAnswer((_) async {});

      final cubit = build();
      cubit.emit(const DetailState(
        status: DetailStatus.loaded,
        isFavorite: true,
        manga: MangaDetail(
          id: mangaId,
          sourceId: sourceId,
          title: '老收藏',
          coverUrl: 'u',
          status: MangaStatus.completed,
        ),
      ));

      await cubit.loadChapters();

      verify(
        () => mockFavoritesStore.updateLatestChapter(
          sourceId,
          mangaId,
          null,
          chapterCount: 4,
          isCompleted: true,
        ),
      ).called(1);
      await cubit.close();
    });

    test('loadMoreChapters 断点续拉拿满全部章节后，已收藏漫画自动写回最新 chapterCount 与完结状态',
        () async {
      when(() => mockRepository.getChapterList(sourceId, mangaId, 2))
          .thenAnswer((_) async => ChapterListResult(
                chapters: [chapter('c2'), chapter('c3')],
                canLoadMore: true,
              ));
      when(() => mockRepository.getChapterList(sourceId, mangaId, 3))
          .thenAnswer((_) async => ChapterListResult(
                chapters: [chapter('c4')],
                canLoadMore: false,
              ));
      when(
        () => mockFavoritesStore.updateLatestChapter(
          sourceId,
          mangaId,
          any(),
          chapterCount: any(named: 'chapterCount'),
          updateTime: any(named: 'updateTime'),
          isCompleted: any(named: 'isCompleted'),
        ),
      ).thenAnswer((_) async {});

      final cubit = build();
      cubit.emit(DetailState(
        status: DetailStatus.loaded,
        isFavorite: true,
        manga: const MangaDetail(
          id: mangaId,
          sourceId: sourceId,
          title: '老收藏',
          coverUrl: 'u',
          status: MangaStatus.completed,
        ),
        chapters: [chapter('c1')],
        canLoadMoreChapters: true,
        chapterPage: 1,
        chaptersError: 'page 2 failed',
      ));

      await cubit.loadMoreChapters();

      verify(
        () => mockFavoritesStore.updateLatestChapter(
          sourceId,
          mangaId,
          null,
          chapterCount: 4,
          isCompleted: true,
        ),
      ).called(1);
      await cubit.close();
    });
  });
}
