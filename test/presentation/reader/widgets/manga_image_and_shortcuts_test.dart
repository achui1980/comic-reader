import 'dart:io';

import 'package:bloc_test/bloc_test.dart';
import 'package:comic_reader/core/utils/scrambled_image_exporter.dart';
import 'package:comic_reader/data/local/chapter_cache_service.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_bloc.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_event.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_state.dart';
import 'package:comic_reader/presentation/reader/reader_screen.dart';
import 'package:comic_reader/presentation/reader/widgets/manga_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mocktail/mocktail.dart';

class _MockReaderBloc extends MockBloc<ReaderEvent, ReaderState>
    implements ReaderBloc {}

void main() {
  setUpAll(() {
    registerFallbackValue(const LoadChapter(
      sourceId: '',
      mangaId: '',
      chapterId: '',
    ));
    registerFallbackValue(const SeekToPage(0));
    registerFallbackValue(const PageChanged(0));
    registerFallbackValue(const HideControls());
    registerFallbackValue(const LoadNextChapter());
    registerFallbackValue(const LoadPreviousChapter());
  });

  group('MangaImage decryptFailed placeholder & vertical sizing', () {
    testWidgets(
        'renders explicit error panel on decryptFailed and dispatches LoadChapter on retry',
        (tester) async {
      final bloc = _MockReaderBloc();
      whenListen(
        bloc,
        const Stream<ReaderState>.empty(),
        initialState: const ReaderState(
          status: ReaderStatus.loaded,
          sourceId: 'hanabi',
          mangaId: 'm1',
          chapterId: 'c1',
          currentPage: 2,
          mangaTitle: 'Test Manga',
          coverUrl: 'https://example.com/cover.jpg',
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: BlocProvider<ReaderBloc>.value(
            value: bloc,
            child: const Scaffold(
              body: MangaImage(
                image: ChapterImage(
                  url: 'https://example.com/broken.jpg',
                  decryptFailed: true,
                ),
                disableGesture: true,
              ),
            ),
          ),
        ),
      );

      expect(find.text('图片解密失败'), findsOneWidget);
      expect(find.text('重新加载本章'), findsOneWidget);

      await tester.tap(find.text('重新加载本章'));
      await tester.pump();

      verify(
        () => bloc.add(
          any(
            that: isA<LoadChapter>()
                .having((e) => e.sourceId, 'sourceId', 'hanabi')
                .having((e) => e.mangaId, 'mangaId', 'm1')
                .having((e) => e.chapterId, 'chapterId', 'c1')
                .having((e) => e.initialPage, 'initialPage', 2),
          ),
        ),
      ).called(1);
    });

    testWidgets(
        'uses stable 1.4x screenWidth placeholder height in vertical mode when url is empty',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        const MediaQuery(
          data: MediaQueryData(size: Size(400, 800)),
          child: MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topCenter,
                child: MangaImage(
                  image: ChapterImage(url: ''),
                  disableGesture: true,
                ),
              ),
            ),
          ),
        ),
      );

      final size = tester.getSize(find.byType(MangaImage));
      expect(size.height, closeTo(400.0 * 1.4, 0.5));
    });
  });

  group('Scrambled image exporter', () {
    testWidgets(
        'unscrambleImageBytesToPng reverses horizontal strips into clean PNG',
        (tester) async {
      // Build a 10x4 image where top half (rows 0..1) is RED and bottom half (rows 2..3) is BLUE.
      // With segments = 2, JmcUnscramblePainter swaps strip 0 and strip 1,
      // so the scrambled input has BLUE on top and RED on bottom; unscrambling
      // must put RED back on top and BLUE on bottom!
      final scrambled = img.Image(width: 10, height: 4);
      for (var y = 0; y < 2; y++) {
        for (var x = 0; x < 10; x++) {
          scrambled.setPixelRgb(x, y, 0, 0, 255); // top: blue
        }
      }
      for (var y = 2; y < 4; y++) {
        for (var x = 0; x < 10; x++) {
          scrambled.setPixelRgb(x, y, 255, 0, 0); // bottom: red
        }
      }
      final rawBytes = img.encodePng(scrambled);

      final pngBytes = await tester.runAsync(
        () => unscrambleImageBytesToPng(
          rawBytes,
          resolveSegments: (_, __) => 2,
        ),
      );

      expect(pngBytes, isNotNull);
      final restored = img.decodePng(pngBytes!)!;
      expect(restored.width, 10);
      expect(restored.height, 4);

      final topPixel = restored.getPixel(5, 0);
      final bottomPixel = restored.getPixel(5, 3);
      expect(topPixel.r, 255);
      expect(topPixel.b, 0);
      expect(bottomPixel.r, 0);
      expect(bottomPixel.b, 255);
    });
  });

  group('ChapterCacheService manifest memory cache', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('manifest_cache_test_');
      ChapterCacheService.customDownloadDirectory = tempDir.path;
    });

    tearDown(() async {
      ChapterCacheService.customDownloadDirectory = null;
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('serves cached manifest without re-reading disk and invalidates on deleteChapter',
        () async {
      final service = ChapterCacheService();
      await service.saveImage(
        'jmc',
        'm1',
        'c1',
        0,
        Uint8List.fromList([1, 2, 3]),
        scrambleType: ScrambleType.jmc,
        scrambleId: 220980,
      );

      final first = await service.readScrambleManifest('jmc', 'm1', 'c1');
      expect(first, isNotNull);
      expect(first!['0000']['scrambleType'], 'jmc');

      // Delete underlying .manifest.json behind the service's back:
      // memory cache should still return the cached entry without disk IO!
      final manifestFile = File(
        '${tempDir.path}/jmc/m1/c1/.manifest.json',
      );
      expect(await manifestFile.exists(), isTrue);
      await manifestFile.delete();

      final second = await service.readScrambleManifest('jmc', 'm1', 'c1');
      expect(second, isNotNull);
      expect(second!['0000']['scrambleId'], 220980);

      // deleteChapter invalidates memory cache entry
      await service.deleteChapter('jmc', 'm1', 'c1');
      final afterDelete = await service.readScrambleManifest('jmc', 'm1', 'c1');
      expect(afterDelete, isNull);
    });
  });

  group('ReaderScreen keyboard & volume key shortcuts', () {
    final threeImages = const [
      ChapterImage(url: ''),
      ChapterImage(url: ''),
      ChapterImage(url: ''),
    ];

    testWidgets(
        'desktop ArrowRight/ArrowLeft respect LTR & RTL, and Escape hides controls or pops',
        (tester) async {
      final bloc = _MockReaderBloc();
      var state = ReaderState(
        status: ReaderStatus.loaded,
        layoutMode: LayoutMode.horizontal,
        direction: ReadingDirection.ltr,
        images: threeImages,
        currentPage: 1,
        totalPages: 3,
        showControls: true,
      );
      when(() => bloc.state).thenAnswer((_) => state);
      whenListen(bloc, const Stream<ReaderState>.empty(), initialState: state);

      var popped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              // Verify handleReaderKeyEvent directly across LTR, RTL, Escape, and chapter edges
              final ltrRight = handleReaderKeyEvent(
                context: context,
                bloc: bloc,
                state: state,
                event: const KeyDownEvent(
                  physicalKey: PhysicalKeyboardKey.arrowRight,
                  logicalKey: LogicalKeyboardKey.arrowRight,
                  timeStamp: Duration.zero,
                ),
              );
              expect(ltrRight, KeyEventResult.handled);
              verify(
                () => bloc.add(const SeekToPage(2, animate: true)),
              ).called(1);
              verify(() => bloc.add(const PageChanged(2))).called(1);

              // RTL inverts ArrowRight -> previous page (0) and ArrowLeft -> next page (2)
              final rtlState = state.copyWith(direction: ReadingDirection.rtl);
              final rtlRight = handleReaderKeyEvent(
                context: context,
                bloc: bloc,
                state: rtlState,
                event: const KeyDownEvent(
                  physicalKey: PhysicalKeyboardKey.arrowRight,
                  logicalKey: LogicalKeyboardKey.arrowRight,
                  timeStamp: Duration.zero,
                ),
              );
              expect(rtlRight, KeyEventResult.handled);
              verify(
                () => bloc.add(const SeekToPage(0, animate: true)),
              ).called(1);

              final rtlLeft = handleReaderKeyEvent(
                context: context,
                bloc: bloc,
                state: rtlState,
                event: const KeyDownEvent(
                  physicalKey: PhysicalKeyboardKey.arrowLeft,
                  logicalKey: LogicalKeyboardKey.arrowLeft,
                  timeStamp: Duration.zero,
                ),
              );
              expect(rtlLeft, KeyEventResult.handled);
              verify(
                () => bloc.add(const SeekToPage(2, animate: true)),
              ).called(1);

              // Escape when controls visible -> HideControls
              final escControls = handleReaderKeyEvent(
                context: context,
                bloc: bloc,
                state: state,
                event: const KeyDownEvent(
                  physicalKey: PhysicalKeyboardKey.escape,
                  logicalKey: LogicalKeyboardKey.escape,
                  timeStamp: Duration.zero,
                ),
              );
              expect(escControls, KeyEventResult.handled);
              verify(() => bloc.add(const HideControls())).called(1);

              // Chapter boundary -> LoadNextChapter / LoadPreviousChapter
              final edgeState = state.copyWith(
                currentPage: 2,
                chapterList: const [
                  ChapterItem(id: 'c1', mangaId: 'm1', title: 'Ch1'),
                  ChapterItem(id: 'c2', mangaId: 'm1', title: 'Ch2'),
                ],
                currentChapterIndex: 0,
              );
              handleReaderKeyEvent(
                context: context,
                bloc: bloc,
                state: edgeState,
                event: const KeyDownEvent(
                  physicalKey: PhysicalKeyboardKey.space,
                  logicalKey: LogicalKeyboardKey.space,
                  timeStamp: Duration.zero,
                ),
              );
              verify(() => bloc.add(const LoadNextChapter())).called(1);

              popped = true;
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(popped, isTrue);
    });

    testWidgets(
        'volume keys return ignored when volumeKeyTurn is false and handled when true',
        (tester) async {
      final bloc = _MockReaderBloc();
      final baseState = ReaderState(
        status: ReaderStatus.loaded,
        images: threeImages,
        currentPage: 1,
        totalPages: 3,
        volumeKeyTurn: false,
      );
      whenListen(bloc, const Stream<ReaderState>.empty(), initialState: baseState);

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              final ignoredDown = handleReaderKeyEvent(
                context: context,
                bloc: bloc,
                state: baseState,
                event: const KeyDownEvent(
                  physicalKey: PhysicalKeyboardKey.audioVolumeDown,
                  logicalKey: LogicalKeyboardKey.audioVolumeDown,
                  timeStamp: Duration.zero,
                ),
              );
              expect(ignoredDown, KeyEventResult.ignored);
              verifyNever(() => bloc.add(any()));

              final enabledState = baseState.copyWith(volumeKeyTurn: true);
              final handledDown = handleReaderKeyEvent(
                context: context,
                bloc: bloc,
                state: enabledState,
                event: const KeyDownEvent(
                  physicalKey: PhysicalKeyboardKey.audioVolumeDown,
                  logicalKey: LogicalKeyboardKey.audioVolumeDown,
                  timeStamp: Duration.zero,
                ),
              );
              expect(handledDown, KeyEventResult.handled);
              verify(
                () => bloc.add(const SeekToPage(2, animate: true)),
              ).called(1);
              verify(() => bloc.add(const PageChanged(2))).called(1);

              final handledUp = handleReaderKeyEvent(
                context: context,
                bloc: bloc,
                state: enabledState,
                event: const KeyDownEvent(
                  physicalKey: PhysicalKeyboardKey.audioVolumeUp,
                  logicalKey: LogicalKeyboardKey.audioVolumeUp,
                  timeStamp: Duration.zero,
                ),
              );
              expect(handledUp, KeyEventResult.handled);
              verify(
                () => bloc.add(const SeekToPage(0, animate: true)),
              ).called(1);
              verify(() => bloc.add(const PageChanged(0))).called(1);

              return const SizedBox.shrink();
            },
          ),
        ),
      );
    });
  });
}
