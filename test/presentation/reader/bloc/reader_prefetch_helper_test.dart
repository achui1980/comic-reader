import 'dart:async';
import 'dart:typed_data';

import 'package:comic_reader/data/local/chapter_cache_service.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/domain/repositories/manga_repository.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_prefetch_helper.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _MockMangaRepository extends Mock implements MangaRepository {}

class _MockChapterCacheService extends Mock implements ChapterCacheService {}

void main() {
  late _MockMangaRepository repository;
  late _MockChapterCacheService cacheService;

  setUpAll(() {
    registerFallbackValue(Uint8List(0));
    registerFallbackValue(ScrambleType.none);
  });

  setUp(() {
    repository = _MockMangaRepository();
    cacheService = _MockChapterCacheService();
  });

  group('ReaderPrefetchHelper', () {
    test('caps prefetch to max 5 images with concurrency 2', () async {
      final images = List.generate(
        10,
        (i) => ChapterImage(url: 'https://img.example/$i.jpg'),
      );
      when(() => repository.getChapter('copy', 'manga', 'c2', 1)).thenAnswer(
        (_) async => ChapterResult(
          chapter: Chapter(
            id: 'c2',
            mangaId: 'manga',
            title: 'Ch 2',
            images: images,
          ),
        ),
      );

      var inFlight = 0;
      var maxConcurrency = 0;
      final fetched = <int>[];
      final gates = List.generate(10, (_) => Completer<void>());

      final helper = ReaderPrefetchHelper(
        repository: repository,
        loadImageBytes: ({
          required ChapterImage image,
          String? sourceId,
          String? mangaId,
          String? chapterId,
          int? imageIndex,
        }) async {
          final idx = imageIndex!;
          fetched.add(idx);
          inFlight++;
          if (inFlight > maxConcurrency) maxConcurrency = inFlight;
          await gates[idx].future;
          inFlight--;
          return Uint8List.fromList([idx]);
        },
      );

      final future = helper.prefetchChapter(
        sourceId: 'copy',
        mangaId: 'manga',
        nextChapterId: 'c2',
        isCancelled: () => false,
      );

      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(inFlight, 2);
      expect(fetched, [0, 1]);

      for (final g in gates) {
        g.complete();
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await future;

      expect(fetched, [0, 1, 2, 3, 4]);
      expect(maxConcurrency, 2);
    });

    test('deduplicates same chapter and allows retry after error', () async {
      var attempts = 0;
      when(() => repository.getChapter('copy', 'manga', 'c2', 1)).thenAnswer((
        _,
      ) async {
        attempts++;
        if (attempts == 1) {
          throw Exception('network down');
        }
        return const ChapterResult(
          chapter: Chapter(
            id: 'c2',
            mangaId: 'manga',
            title: 'Ch 2',
            images: [ChapterImage(url: 'https://img.example/0.jpg')],
          ),
        );
      });

      var loadedCount = 0;
      final helper = ReaderPrefetchHelper(
        repository: repository,
        loadImageBytes: ({
          required ChapterImage image,
          String? sourceId,
          String? mangaId,
          String? chapterId,
          int? imageIndex,
        }) async {
          loadedCount++;
          return Uint8List.fromList([1]);
        },
      );

      // First attempt fails -> must not throw, and must allow retry.
      await helper.prefetchChapter(
        sourceId: 'copy',
        mangaId: 'manga',
        nextChapterId: 'c2',
        isCancelled: () => false,
      );
      expect(attempts, 1);
      expect(loadedCount, 0);

      // Retry succeeds.
      await helper.prefetchChapter(
        sourceId: 'copy',
        mangaId: 'manga',
        nextChapterId: 'c2',
        isCancelled: () => false,
      );
      expect(attempts, 2);
      expect(loadedCount, 1);

      // Third call is deduplicated.
      await helper.prefetchChapter(
        sourceId: 'copy',
        mangaId: 'manga',
        nextChapterId: 'c2',
        isCancelled: () => false,
      );
      expect(attempts, 2);
      expect(loadedCount, 1);
    });

    test('stops remaining downloads on cancellation or dispose', () async {
      final images = List.generate(
        5,
        (i) => ChapterImage(url: 'https://img.example/$i.jpg'),
      );
      when(() => repository.getChapter('copy', 'manga', 'c2', 1)).thenAnswer(
        (_) async => ChapterResult(
          chapter: Chapter(
            id: 'c2',
            mangaId: 'manga',
            title: 'Ch 2',
            images: images,
          ),
        ),
      );

      final fetched = <int>[];
      final gate = Completer<void>();
      late ReaderPrefetchHelper helper;
      helper = ReaderPrefetchHelper(
        repository: repository,
        loadImageBytes: ({
          required ChapterImage image,
          String? sourceId,
          String? mangaId,
          String? chapterId,
          int? imageIndex,
        }) async {
          fetched.add(imageIndex!);
          await gate.future;
          return Uint8List.fromList([1]);
        },
      );

      final future = helper.prefetchChapter(
        sourceId: 'copy',
        mangaId: 'manga',
        nextChapterId: 'c2',
        isCancelled: () => false,
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(fetched, [0, 1]);

      helper.dispose();
      gate.complete();
      await future;

      expect(fetched, [0, 1]);
    });

    test('checks ChapterCacheService first and saves fetched images when provided', () async {
      const images = [
        ChapterImage(
          url: 'https://img.example/0.jpg',
          scrambleType: ScrambleType.none,
        ),
        ChapterImage(
          url: 'https://img.example/1.jpg',
          scrambleType: ScrambleType.jmc,
          scrambleId: 220980,
        ),
      ];
      when(() => repository.getChapter('jmc', 'manga', 'c2', 1)).thenAnswer(
        (_) async => const ChapterResult(
          chapter: Chapter(
            id: 'c2',
            mangaId: 'manga',
            title: 'Ch 2',
            images: images,
          ),
        ),
      );
      when(
        () => cacheService.getImageFile('jmc', 'manga', 'c2', 0),
      ).thenAnswer((_) async => '/cached/0000.jpg');
      when(
        () => cacheService.getImageFile('jmc', 'manga', 'c2', 1),
      ).thenAnswer((_) async => null);
      when(
        () => cacheService.saveImage(
          any(),
          any(),
          any(),
          any(),
          any(),
          scrambleType: any(named: 'scrambleType'),
          scrambleId: any(named: 'scrambleId'),
        ),
      ).thenAnswer((_) async {});

      final fetchedIndices = <int>[];
      final payload = Uint8List.fromList([9, 8, 7]);
      final helper = ReaderPrefetchHelper(
        repository: repository,
        cacheService: cacheService,
        loadImageBytes: ({
          required ChapterImage image,
          String? sourceId,
          String? mangaId,
          String? chapterId,
          int? imageIndex,
        }) async {
          fetchedIndices.add(imageIndex!);
          return payload;
        },
      );

      await helper.prefetchChapter(
        sourceId: 'jmc',
        mangaId: 'manga',
        nextChapterId: 'c2',
        isCancelled: () => false,
      );

      // Image 0 was already cached -> skipped; image 1 was fetched and saved.
      expect(fetchedIndices, [1]);
      verify(
        () => cacheService.saveImage(
          'jmc',
          'manga',
          'c2',
          1,
          payload,
          scrambleType: ScrambleType.jmc,
          scrambleId: 220980,
        ),
      ).called(1);
    });
  });

  group('SerialAsyncQueue', () {
    test('runs operations sequentially, handles errors, and drains cleanly', () async {
      final queue = SerialAsyncQueue();
      final events = <String>[];
      final errors = <Object>[];
      final firstGate = Completer<void>();

      unawaited(
        queue.enqueue(() async {
          events.add('start:1');
          await firstGate.future;
          events.add('end:1');
        }),
      );
      unawaited(
        queue.enqueue(
          () async {
            events.add('start:2');
            throw StateError('boom');
          },
          onError: (e, _) => errors.add(e),
        ),
      );
      unawaited(
        queue.enqueue(() async {
          events.add('start:3');
          events.add('end:3');
        }),
      );

      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(events, ['start:1']);

      firstGate.complete();
      await queue.drain();

      expect(events, ['start:1', 'end:1', 'start:2', 'start:3', 'end:3']);
      expect(errors, hasLength(1));
      expect(errors.single, isA<StateError>());
    });
  });

  group('resolveChapterForGlobalPage', () {
    test('maps global page across chapterBoundaries accurately', () {
      const state = ReaderState(
        chapterId: 'c1',
        chapterTitle: 'Ch 1',
        currentChapterIndex: 0,
        chapterList: [
          ChapterItem(id: 'c1', mangaId: 'm', title: 'Ch 1'),
          ChapterItem(id: 'c2', mangaId: 'm', title: 'Ch 2'),
        ],
        images: [
          ChapterImage(url: '0'),
          ChapterImage(url: '1'),
          ChapterImage(url: '2'),
          ChapterImage(url: '3'),
          ChapterImage(url: '4'),
        ],
        chapterBoundaries: [
          ChapterBoundary(startIndex: 0, chapterId: 'c1', chapterTitle: 'Ch 1'),
          ChapterBoundary(startIndex: 2, chapterId: 'c2', chapterTitle: 'Ch 2'),
        ],
      );

      final first = resolveChapterForGlobalPage(state, 1);
      expect(first.chapterId, 'c1');
      expect(first.chapterIndex, 0);
      expect(first.pageInChapter, 1);
      expect(first.chapterTotalPages, 2);

      final second = resolveChapterForGlobalPage(state, 3);
      expect(second.chapterId, 'c2');
      expect(second.chapterIndex, 1);
      expect(second.pageInChapter, 1);
      expect(second.chapterTotalPages, 3);
    });
  });
}
