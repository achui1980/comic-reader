import 'dart:async';
import 'dart:convert' show base64Encode;
import 'dart:io';

import 'package:bloc_test/bloc_test.dart';
import 'package:comic_reader/data/translation/models/page_translation.dart';
import 'package:comic_reader/data/translation/models/text_region.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_bloc.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_event.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_state.dart';
import 'package:comic_reader/presentation/reader/widgets/manga_image.dart';
import 'package:comic_reader/presentation/reader/widgets/reader_translation_overlay_painter.dart';
import 'package:comic_reader/presentation/reader/widgets/vertical_reader.dart';
import 'package:extended_image/extended_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mocktail/mocktail.dart';

class _MockReaderBloc extends MockBloc<ReaderEvent, ReaderState>
    implements ReaderBloc {}

String _makePngDataUri(int width, int height) {
  final image = img.Image(width: width, height: height);
  img.fill(image, color: img.ColorRgb8(40, 80, 120));
  final bytes = img.encodePng(image);
  return 'data:image/png;base64,${base64Encode(bytes)}';
}

void main() {
  setUpAll(() {
    registerFallbackValue(const PageChanged(0));
    registerFallbackValue(const ClearSeek());
  });

  Widget wrapReader({
    required ReaderBloc bloc,
    required List<ChapterImage> images,
    int initialPage = 0,
    Size screenSize = const Size(400, 800),
  }) {
    return MediaQuery(
      data: MediaQueryData(size: screenSize),
      child: MaterialApp(
        home: BlocProvider<ReaderBloc>.value(
          value: bloc,
          child: Scaffold(
            body: SizedBox(
              width: screenSize.width,
              height: screenSize.height,
              child: VerticalReader(
                images: images,
                initialPage: initialPage,
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('positions ScrollController to initialPage on first mount',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final bloc = _MockReaderBloc();
    // Empty URLs keep stable placeholder height (400 * 1.4 = 560 each)
    final images = List.generate(
      10,
      (_) => const ChapterImage(url: ''),
    );
    const initialState = ReaderState(
      status: ReaderStatus.loaded,
      layoutMode: LayoutMode.vertical,
      images: [],
      currentPage: 4,
      totalPages: 10,
    );
    whenListen(
      bloc,
      const Stream<ReaderState>.empty(),
      initialState: initialState.copyWith(images: images),
    );

    await tester.pumpWidget(
      wrapReader(bloc: bloc, images: images, initialPage: 4),
    );
    await tester.pump();
    await tester.pump();

    final scrollable = tester.state<ScrollableState>(find.byType(Scrollable));
    // 4 pages * 560px = 2240px
    expect(scrollable.position.pixels, closeTo(4 * 560.0, 1.0));
  });

  testWidgets('ListView sets cacheExtent to 2.5x viewport height',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final bloc = _MockReaderBloc();
    final images = List.generate(4, (_) => const ChapterImage(url: ''));
    whenListen(
      bloc,
      const Stream<ReaderState>.empty(),
      initialState: ReaderState(
        status: ReaderStatus.loaded,
        layoutMode: LayoutMode.vertical,
        images: images,
        totalPages: images.length,
      ),
    );

    await tester.pumpWidget(wrapReader(bloc: bloc, images: images));
    final listView = tester.widget<ListView>(find.byType(ListView));
    expect(listView.cacheExtent, equals(800.0 * 2.5));
  });

  testWidgets('listens to seekPage, scrolls to target page, and clears seek',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final bloc = _MockReaderBloc();
    final controller = StreamController<ReaderState>.broadcast();
    addTearDown(controller.close);

    final images = List.generate(10, (_) => const ChapterImage(url: ''));
    final baseState = ReaderState(
      status: ReaderStatus.loaded,
      layoutMode: LayoutMode.vertical,
      images: images,
      currentPage: 0,
      totalPages: images.length,
    );

    whenListen(bloc, controller.stream, initialState: baseState);

    await tester.pumpWidget(wrapReader(bloc: bloc, images: images));
    await tester.pump();

    controller.add(baseState.copyWith(currentPage: 5, seekPage: 5));
    await tester.pump();
    await tester.pump();

    final scrollable = tester.state<ScrollableState>(find.byType(Scrollable));
    expect(scrollable.position.pixels, closeTo(5 * 560.0, 1.0));
    verify(() => bloc.add(const ClearSeek())).called(1);
  });

  testWidgets(
      'tracks real rendered heights for ultra-tall webtoon strips instead of 1.4x width',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    // 10x60 image -> at width 400 with BoxFit.fitWidth renders as 400x2400 (1:6 strip!)
    final tallDataUri = _makePngDataUri(10, 60);
    final images = List.generate(
      5,
      (_) => ChapterImage(url: tallDataUri),
    );

    final bloc = _MockReaderBloc();
    final dispatchedPages = <int>[];
    when(() => bloc.add(any())).thenAnswer((invocation) {
      final event = invocation.positionalArguments.first as ReaderEvent;
      if (event is PageChanged) {
        dispatchedPages.add(event.page);
      }
    });
    whenListen(
      bloc,
      const Stream<ReaderState>.empty(),
      initialState: ReaderState(
        status: ReaderStatus.loaded,
        layoutMode: LayoutMode.vertical,
        images: images,
        currentPage: 0,
        totalPages: images.length,
      ),
    );

    await tester.pumpWidget(wrapReader(bloc: bloc, images: images));
    // Precache the MemoryImage inside runAsync so Flutter's image codec finishes decoding
    // and Image.memory lays out at its real 400x2400 webtoon strip height.
    final elements = tester.elementList(find.byType(Image)).toList();
    await tester.runAsync(() async {
      for (final el in elements) {
        final imgWidget = el.widget as Image;
        await precacheImage(imgWidget.image, el);
      }
    });
    await tester.pump();
    await tester.pump();

    // Scroll down by 1500px: under old 560px estimate this would falsely report page 3,
    // whereas with real 2400px strip height (1500 + 800/3 = 1766 < 2400) we are still on page 0!
    final scrollable = tester.state<ScrollableState>(find.byType(Scrollable));
    scrollable.position.jumpTo(1500);
    await tester.pump();

    expect(dispatchedPages.where((p) => p >= 2), isEmpty);

    // Now scroll to 2500px (2500 + 266 = 2766, inside page 1 [2400..4800])
    scrollable.position.jumpTo(2500);
    await tester.pump();

    expect(dispatchedPages.last, equals(1));
  });

  testWidgets('resets scroll to top when switching chapters with initialPage 0',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final bloc = _MockReaderBloc();
    final pngB64 = base64Encode(
      img.encodePng(img.Image(width: 10, height: 14)),
    );
    final oldImages = List.generate(
      8,
      (i) => ChapterImage(url: 'data:image/png;id=old$i;base64,$pngB64'),
    );
    final newImages = List.generate(
      8,
      (i) => ChapterImage(url: 'data:image/png;id=new$i;base64,$pngB64'),
    );
    whenListen(
      bloc,
      const Stream<ReaderState>.empty(),
      initialState: ReaderState(
        status: ReaderStatus.loaded,
        layoutMode: LayoutMode.vertical,
        images: oldImages,
        currentPage: 3,
        totalPages: oldImages.length,
      ),
    );

    await tester.pumpWidget(
      wrapReader(bloc: bloc, images: oldImages, initialPage: 3),
    );
    await tester.pump();
    await tester.pump();

    final scrollable = tester.state<ScrollableState>(find.byType(Scrollable));
    expect(scrollable.position.pixels, greaterThan(1000));

    await tester.pumpWidget(
      wrapReader(bloc: bloc, images: newImages, initialPage: 0),
    );
    await tester.pump();
    await tester.pump();

    expect(scrollable.position.pixels, equals(0.0));
  });

  Future<File> writeTempPng(int width, int height) async {
    final dir = await Directory.systemTemp.createTemp('vertical_reader_test_');
    final file = File('${dir.path}/strip_${width}x$height.png');
    final image = img.Image(width: width, height: height);
    img.fill(image, color: img.ColorRgb8(60, 100, 160));
    await file.writeAsBytes(img.encodePng(image));
    return file;
  }

  Future<void> warmFileImage(WidgetTester tester, File file) async {
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    final ctx = tester.element(find.byType(SizedBox));
    await tester.runAsync(() async {
      await precacheImage(ExtendedFileImageProvider(File(file.path)), ctx);
    });
  }

  testWidgets(
      'centers narrow webtoon strip to 840px reading column on wide desktop viewport instead of pinning left',
      (tester) async {
    const screenSize = Size(1400, 900);
    await tester.binding.setSurfaceSize(screenSize);
    addTearDown(() => tester.binding.setSurfaceSize(null));

    late File tempFile;
    await tester.runAsync(() async {
      tempFile = await writeTempPng(300, 600);
    });
    addTearDown(() async {
      await tester.runAsync(() async {
        if (await tempFile.parent.exists()) {
          await tempFile.parent.delete(recursive: true);
        }
      });
    });
    await warmFileImage(tester, tempFile);

    final images = [ChapterImage(url: Uri.file(tempFile.path).toString())];
    final bloc = _MockReaderBloc();
    whenListen(
      bloc,
      const Stream<ReaderState>.empty(),
      initialState: ReaderState(
        status: ReaderStatus.loaded,
        layoutMode: LayoutMode.vertical,
        images: images,
        totalPages: 1,
      ),
    );

    await tester.pumpWidget(
      wrapReader(bloc: bloc, images: images, screenSize: screenSize),
    );
    await tester.pump();
    await tester.pump();

    final rect = tester.getRect(find.byType(ExtendedRawImage));
    // Must fill the 840px centered column (not stay at 300px on the left edge!)
    expect(rect.width, closeTo(840.0, 0.5));
    expect(rect.height, closeTo(1680.0, 0.5));
    expect(rect.center.dx, closeTo(700.0, 0.5));
    expect(rect.left, closeTo((1400.0 - 840.0) / 2, 0.5));
  });

  testWidgets(
      'stretches narrow file-backed strip across full viewport width on narrow mobile screen',
      (tester) async {
    const screenSize = Size(400, 800);
    await tester.binding.setSurfaceSize(screenSize);
    addTearDown(() => tester.binding.setSurfaceSize(null));

    late File tempFile;
    await tester.runAsync(() async {
      tempFile = await writeTempPng(200, 400);
    });
    addTearDown(() async {
      await tester.runAsync(() async {
        if (await tempFile.parent.exists()) {
          await tempFile.parent.delete(recursive: true);
        }
      });
    });
    await warmFileImage(tester, tempFile);

    final images = [ChapterImage(url: Uri.file(tempFile.path).toString())];
    final bloc = _MockReaderBloc();
    whenListen(
      bloc,
      const Stream<ReaderState>.empty(),
      initialState: ReaderState(
        status: ReaderStatus.loaded,
        layoutMode: LayoutMode.vertical,
        images: images,
        totalPages: 1,
      ),
    );

    await tester.pumpWidget(
      wrapReader(bloc: bloc, images: images, screenSize: screenSize),
    );
    await tester.pump();
    await tester.pump();

    final rect = tester.getRect(find.byType(ExtendedRawImage));
    expect(rect.left, closeTo(0.0, 0.5));
    expect(rect.width, closeTo(400.0, 0.5));
    expect(rect.height, closeTo(800.0, 0.5));
  });

  testWidgets(
      'aligns AI translation overlay to the centered 840px column on wide desktop viewport',
      (tester) async {
    const screenSize = Size(1400, 900);
    await tester.binding.setSurfaceSize(screenSize);
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final dataUri = _makePngDataUri(700, 1400);
    final images = [ChapterImage(url: dataUri)];
    final bloc = _MockReaderBloc();
    whenListen(
      bloc,
      const Stream<ReaderState>.empty(),
      initialState: ReaderState(
        status: ReaderStatus.loaded,
        layoutMode: LayoutMode.vertical,
        images: images,
        totalPages: 1,
        translationEnabled: true,
        pageTranslations: {
          0: const PageTranslationInfo(
            status: PageTranslationStatus.done,
            imageSize: Size(700, 1400),
            translation: PageTranslation(
              sourceId: 'src',
              mangaId: 'm1',
              chapterId: 'c1',
              pageIndex: 0,
              translatedAt: 1,
              regions: [
                TextRegion(
                  box: [100, 200, 200, 100],
                  originalText: 'hello',
                  translatedText: '你好',
                ),
              ],
            ),
          ),
        },
      ),
    );

    await tester.pumpWidget(
      wrapReader(bloc: bloc, images: images, screenSize: screenSize),
    );
    await tester.pump();
    await tester.pump();

    final overlayFinder = find.byWidgetPredicate(
      (w) =>
          w is CustomPaint && w.painter is ReaderTranslationOverlayPainter,
    );
    expect(overlayFinder, findsOneWidget);
    final overlayRect = tester.getRect(overlayFinder);
    expect(overlayRect.width, closeTo(840.0, 0.5));
    expect(overlayRect.center.dx, closeTo(700.0, 0.5));
  });

  testWidgets(
      'MangaImage with fitWidth and disableGesture fills loose maxWidth constraint for file images',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(600, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    late File tempFile;
    await tester.runAsync(() async {
      tempFile = await writeTempPng(200, 300);
    });
    addTearDown(() async {
      await tester.runAsync(() async {
        if (await tempFile.parent.exists()) {
          await tempFile.parent.delete(recursive: true);
        }
      });
    });

    await warmFileImage(tester, tempFile);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Align(
              alignment: Alignment.topLeft,
              child: MangaImage(
                image: ChapterImage(url: Uri.file(tempFile.path).toString()),
                fit: BoxFit.fitWidth,
                disableGesture: true,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    final rect = tester.getRect(find.byType(ExtendedRawImage));
    expect(rect.width, closeTo(600.0, 0.5));
    expect(rect.height, closeTo(900.0, 0.5));
  });
}
