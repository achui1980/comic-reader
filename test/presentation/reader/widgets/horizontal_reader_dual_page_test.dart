import 'dart:async';
import 'dart:convert' show base64Encode;

import 'package:bloc_test/bloc_test.dart';
import 'package:comic_reader/data/local/settings_store.dart' show DualPageMode;
import 'package:comic_reader/data/translation/models/page_translation.dart';
import 'package:comic_reader/data/translation/models/text_region.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_bloc.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_event.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_state.dart';
import 'package:comic_reader/presentation/reader/border_crop_detector.dart';
import 'package:comic_reader/presentation/reader/widgets/horizontal_reader.dart';
import 'package:comic_reader/presentation/reader/widgets/manga_image.dart';
import 'package:comic_reader/presentation/reader/widgets/reader_translation_overlay_painter.dart';
import 'package:comic_reader/presentation/reader/widgets/spread_zoom_page.dart';
import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mocktail/mocktail.dart';

class _MockReaderBloc extends MockBloc<ReaderEvent, ReaderState>
    implements ReaderBloc {}

String _makePngDataUri(int width, int height, {int seed = 100}) {
  final image = img.Image(width: width, height: height);
  img.fill(
    image,
    color: img.ColorRgb8(seed % 255, (seed + 40) % 255, (seed + 80) % 255),
  );
  final bytes = img.encodePng(image);
  return 'data:image/png;base64,${base64Encode(bytes)}';
}

Future<void> _pumpAsyncDecode(WidgetTester tester, {int rounds = 5}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    });
    await tester.pump();
  }
  await tester.pump();
}

Widget _buildHarness({
  required ReaderBloc bloc,
  required List<ChapterImage> images,
  required Size viewportSize,
  int initialPage = 0,
  ReadingDirection direction = ReadingDirection.ltr,
}) {
  return MediaQuery(
    data: MediaQueryData(size: viewportSize),
    child: MaterialApp(
      home: BlocProvider<ReaderBloc>.value(
        value: bloc,
        child: Scaffold(
          body: SizedBox(
            width: viewportSize.width,
            height: viewportSize.height,
            child: HorizontalReader(
              images: images,
              initialPage: initialPage,
              direction: direction,
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  setUpAll(() {
    registerFallbackValue(const PageChanged(0));
    registerFallbackValue(const ClearSeek());
    registerFallbackValue(const LoadNextChapter());
    registerFallbackValue(const LoadPreviousChapter());
    registerFallbackValue(const TranslatePageRequested(pageIndex: 0));
    registerFallbackValue(const ReportViewportSize(Size(1024, 768)));
    registerFallbackValue(
      const ReportPageImageSize(pageIndex: 0, width: 100, height: 150),
    );
  });

  setUp(() {
    BorderCropDetector.instance.clearCache();
  });

  testWidgets(
      'renders two pages side-by-side flushed to center gutter on wide viewport and forwards borderCropAxes',
      (tester) async {
    const viewport = Size(1024, 768);
    await tester.binding.setSurfaceSize(viewport);
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final portraitUri = _makePngDataUri(200, 300);
    final images = List.generate(4, (_) => ChapterImage(url: portraitUri));

    final bloc = _MockReaderBloc();
    whenListen(
      bloc,
      const Stream<ReaderState>.empty(),
      initialState: ReaderState(
        status: ReaderStatus.loaded,
        layoutMode: LayoutMode.horizontal,
        images: images,
        totalPages: images.length,
        dualPageMode: DualPageMode.auto,
        dualPageCoverAlone: false,
        cropBorders: true,
      ),
    );

    await tester.pumpWidget(
      _buildHarness(bloc: bloc, images: images, viewportSize: viewport),
    );
    await tester.pump();

    final mangaImages = tester
        .widgetList<MangaImage>(find.byType(MangaImage))
        .toList();
    expect(mangaImages.length, 2);

    final leftWidget = mangaImages.firstWhere((m) => m.imageIndex == 0);
    final rightWidget = mangaImages.firstWhere((m) => m.imageIndex == 1);

    expect(leftWidget.imageAlignment, Alignment.centerRight);
    expect(leftWidget.fit, BoxFit.contain);
    expect(leftWidget.disableGesture, isTrue);
    expect(leftWidget.borderCropAxes, BorderCropAxes.allFour);

    expect(rightWidget.imageAlignment, Alignment.centerLeft);
    expect(rightWidget.fit, BoxFit.contain);
    expect(rightWidget.disableGesture, isTrue);
    expect(rightWidget.borderCropAxes, BorderCropAxes.allFour);

    final leftRect = tester.getRect(
      find.byWidgetPredicate((w) => w is MangaImage && w.imageIndex == 0),
    );
    final rightRect = tester.getRect(
      find.byWidgetPredicate((w) => w is MangaImage && w.imageIndex == 1),
    );

    // Zero-gap center gutter at x = 512
    expect(leftRect.left, closeTo(0.0, 0.5));
    expect(leftRect.right, closeTo(512.0, 0.5));
    expect(rightRect.left, closeTo(512.0, 0.5));
    expect(rightRect.right, closeTo(1024.0, 0.5));
  });

  testWidgets('reverses left/right page order in spread between LTR and RTL',
      (tester) async {
    const viewport = Size(1024, 768);
    await tester.binding.setSurfaceSize(viewport);
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final portraitUri = _makePngDataUri(200, 300);
    final images = List.generate(4, (_) => ChapterImage(url: portraitUri));

    final bloc = _MockReaderBloc();
    final state = ReaderState(
      status: ReaderStatus.loaded,
      layoutMode: LayoutMode.horizontal,
      images: images,
      totalPages: images.length,
      dualPageMode: DualPageMode.dual,
      dualPageCoverAlone: false,
    );
    whenListen(bloc, const Stream<ReaderState>.empty(), initialState: state);

    // LTR: page 0 on left (< 512), page 1 on right (> 512)
    await tester.pumpWidget(
      _buildHarness(
        bloc: bloc,
        images: images,
        viewportSize: viewport,
        direction: ReadingDirection.ltr,
      ),
    );
    await tester.pump();

    final ltrPage0Center = tester.getCenter(
      find.byWidgetPredicate((w) => w is MangaImage && w.imageIndex == 0),
    );
    final ltrPage1Center = tester.getCenter(
      find.byWidgetPredicate((w) => w is MangaImage && w.imageIndex == 1),
    );
    expect(ltrPage0Center.dx, lessThan(512.0));
    expect(ltrPage1Center.dx, greaterThan(512.0));

    // RTL: page 1 on left (< 512), page 0 on right (> 512)
    await tester.pumpWidget(
      _buildHarness(
        bloc: bloc,
        images: images,
        viewportSize: viewport,
        direction: ReadingDirection.rtl,
      ),
    );
    await tester.pump();

    final rtlPage0Center = tester.getCenter(
      find.byWidgetPredicate((w) => w is MangaImage && w.imageIndex == 0),
    );
    final rtlPage1Center = tester.getCenter(
      find.byWidgetPredicate((w) => w is MangaImage && w.imageIndex == 1),
    );
    expect(rtlPage1Center.dx, lessThan(512.0));
    expect(rtlPage0Center.dx, greaterThan(512.0));
  });

  testWidgets(
      'displays cover alone in slot 0 and pairs [1, 2] in slot 1 when dualPageCoverAlone is true',
      (tester) async {
    const viewport = Size(1024, 768);
    await tester.binding.setSurfaceSize(viewport);
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final portraitUri = _makePngDataUri(200, 300);
    final images = List.generate(5, (_) => ChapterImage(url: portraitUri));

    final bloc = _MockReaderBloc();
    whenListen(
      bloc,
      const Stream<ReaderState>.empty(),
      initialState: ReaderState(
        status: ReaderStatus.loaded,
        layoutMode: LayoutMode.horizontal,
        images: images,
        totalPages: images.length,
        dualPageMode: DualPageMode.dual,
        dualPageCoverAlone: true,
      ),
    );

    await tester.pumpWidget(
      _buildHarness(bloc: bloc, images: images, viewportSize: viewport),
    );
    await tester.pump();

    // Slot 0: cover page 0 centered alone
    var visibleImages = tester
        .widgetList<MangaImage>(find.byType(MangaImage))
        .toList();
    expect(visibleImages.length, 1);
    expect(visibleImages.single.imageIndex, 0);
    expect(visibleImages.single.imageAlignment, Alignment.center);

    // Tap right edge to advance to slot 1 -> should display [1, 2] and emit PageChanged(1)
    await tester.tapAt(const Offset(900, 384));
    await tester.pump(kDoubleTapTimeout);
    await tester.pump(const Duration(milliseconds: 350));

    verify(() => bloc.add(const PageChanged(1))).called(1);

    visibleImages = tester
        .widgetList<MangaImage>(find.byType(MangaImage))
        .toList();
    expect(visibleImages.map((m) => m.imageIndex).toSet(), {1, 2});
  });

  testWidgets(
      'dispatches ReportPageImageSize on decode and isolates wide page into its own single slot',
      (tester) async {
    const viewport = Size(1024, 768);
    await tester.binding.setSurfaceSize(viewport);
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final wideUri = _makePngDataUri(300, 200, seed: 40); // ratio 1.5 >= 1.15
    final portraitUri = _makePngDataUri(200, 300, seed: 120);
    final images = [
      ChapterImage(url: wideUri),
      ChapterImage(url: portraitUri),
      ChapterImage(url: portraitUri),
    ];

    final bloc = _MockReaderBloc();
    final controller = StreamController<ReaderState>.broadcast();
    addTearDown(controller.close);

    final initialState = ReaderState(
      status: ReaderStatus.loaded,
      layoutMode: LayoutMode.horizontal,
      images: images,
      totalPages: images.length,
      dualPageMode: DualPageMode.dual,
      dualPageCoverAlone: false,
    );
    whenListen(bloc, controller.stream, initialState: initialState);

    await tester.pumpWidget(
      _buildHarness(bloc: bloc, images: images, viewportSize: viewport),
    );
    await _pumpAsyncDecode(tester);

    verify(
      () => bloc.add(
        const ReportPageImageSize(pageIndex: 0, width: 300, height: 200),
      ),
    ).called(1);

    // Simulate ReaderBloc marking page 0 as wide -> slot 0 becomes single(0), slot 1 becomes pair(1, 2)
    controller.add(initialState.copyWith(widePageIndices: const {0}));
    await tester.pump();
    await tester.pump();

    final visibleImages = tester
        .widgetList<MangaImage>(find.byType(MangaImage))
        .toList();
    expect(visibleImages.length, 1);
    expect(visibleImages.single.imageIndex, 0);
    expect(visibleImages.single.imageAlignment, Alignment.center);
  });

  testWidgets(
      'falls back to single-page on narrow viewport in auto mode and preserves reading page across resize & seek',
      (tester) async {
    const narrowViewport = Size(400, 800);
    const wideViewport = Size(1024, 768);
    await tester.binding.setSurfaceSize(narrowViewport);
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final portraitUri = _makePngDataUri(200, 300);
    final images = List.generate(6, (_) => ChapterImage(url: portraitUri));

    final bloc = _MockReaderBloc();
    final controller = StreamController<ReaderState>.broadcast();
    addTearDown(controller.close);

    final baseState = ReaderState(
      status: ReaderStatus.loaded,
      layoutMode: LayoutMode.horizontal,
      images: images,
      currentPage: 3,
      totalPages: images.length,
      dualPageMode: DualPageMode.auto,
      dualPageCoverAlone: true, // spreads when wide: [0], [1,2], [3,4], [5]
    );
    whenListen(bloc, controller.stream, initialState: baseState);

    // Narrow viewport (400 < 720): single-page mode showing page 3
    await tester.pumpWidget(
      _buildHarness(
        bloc: bloc,
        images: images,
        viewportSize: narrowViewport,
        initialPage: 3,
      ),
    );
    await tester.pump();

    var visibleImages = tester
        .widgetList<MangaImage>(find.byType(MangaImage))
        .toList();
    expect(visibleImages.length, 1);
    expect(visibleImages.single.imageIndex, 3);

    // Rotate / expand to wide viewport (1024 >= 720): activates dual-page and aligns to spread [3, 4]
    await tester.binding.setSurfaceSize(wideViewport);
    await tester.pumpWidget(
      _buildHarness(
        bloc: bloc,
        images: images,
        viewportSize: wideViewport,
        initialPage: 3,
      ),
    );
    await tester.pump();
    await tester.pump();

    visibleImages = tester
        .widgetList<MangaImage>(find.byType(MangaImage))
        .toList();
    expect(visibleImages.map((m) => m.imageIndex).toSet(), {3, 4});

    // SeekToPage(5) jumps to last spread [5] and clears seek
    controller.add(baseState.copyWith(currentPage: 5, seekPage: 5));
    await tester.pump();
    await tester.pump();

    verify(() => bloc.add(const ClearSeek())).called(1);
    visibleImages = tester
        .widgetList<MangaImage>(find.byType(MangaImage))
        .toList();
    expect(visibleImages.length, 1);
    expect(visibleImages.single.imageIndex, 5);
  });

  testWidgets(
      'edge taps step by spread, trigger LoadNextChapter on final spread [N-2, N-1], and lock when zoomed',
      (tester) async {
    const viewport = Size(1024, 768);
    await tester.binding.setSurfaceSize(viewport);
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final portraitUri = _makePngDataUri(200, 300);
    final images = List.generate(4, (_) => ChapterImage(url: portraitUri));

    final bloc = _MockReaderBloc();
    final controller = StreamController<ReaderState>.broadcast();
    addTearDown(controller.close);

    // 4 pages, coverAlone=false -> spreads: slot 0 = [0, 1], slot 1 = [2, 3]
    final initialState = ReaderState(
      status: ReaderStatus.loaded,
      layoutMode: LayoutMode.horizontal,
      images: images,
      currentPage: 0,
      totalPages: images.length,
      dualPageMode: DualPageMode.dual,
      dualPageCoverAlone: false,
    );
    whenListen(bloc, controller.stream, initialState: initialState);

    await tester.pumpWidget(
      _buildHarness(bloc: bloc, images: images, viewportSize: viewport),
    );
    await tester.pump();

    // Tap right edge -> advances from slot 0 [0, 1] to slot 1 [2, 3]
    await tester.tapAt(const Offset(950, 384));
    await tester.pump(kDoubleTapTimeout);
    await tester.pump(const Duration(milliseconds: 350));
    verify(() => bloc.add(const PageChanged(2))).called(1);
    controller.add(initialState.copyWith(currentPage: 2));
    await tester.pump();

    // Double-tap center to zoom in (> 1.02x) -> PageView locks & edge tap does NOT trigger LoadNextChapter
    await tester.tapAt(const Offset(512, 384));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(const Offset(512, 384));
    await tester.pump();

    final zoomedPageView = tester.widget<PageView>(find.byType(PageView));
    expect(zoomedPageView.physics, isA<NeverScrollableScrollPhysics>());

    await tester.pump(kDoubleTapTimeout);
    await tester.tapAt(const Offset(950, 384));
    await tester.pump(kDoubleTapTimeout);
    verifyNever(() => bloc.add(const LoadNextChapter()));

    // Double-tap again to reset zoom -> tapping right edge on final spread [2, 3] triggers LoadNextChapter
    await tester.tapAt(const Offset(512, 384));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(const Offset(512, 384));
    await tester.pump();
    await tester.pump(kDoubleTapTimeout);

    await tester.tapAt(const Offset(950, 384));
    await tester.pump(kDoubleTapTimeout);
    verify(() => bloc.add(const LoadNextChapter())).called(1);
  });

  testWidgets(
      'renders independent translation overlays flushed to center gutter for both pages in spread',
      (tester) async {
    const viewport = Size(1024, 768);
    await tester.binding.setSurfaceSize(viewport);
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final portraitUri = _makePngDataUri(200, 400);
    final images = [
      ChapterImage(url: portraitUri),
      ChapterImage(url: portraitUri),
    ];

    const page0Translation = PageTranslation(
      sourceId: 'src',
      mangaId: 'm1',
      chapterId: 'c1',
      pageIndex: 0,
      translatedAt: 1000,
      regions: [
        TextRegion(
          box: [20, 30, 80, 40],
          originalText: 'Left',
          translatedText: '左页对白',
        ),
      ],
    );
    const page1Translation = PageTranslation(
      sourceId: 'src',
      mangaId: 'm1',
      chapterId: 'c1',
      pageIndex: 1,
      translatedAt: 1000,
      regions: [
        TextRegion(
          box: [40, 60, 80, 40],
          originalText: 'Right',
          translatedText: '右页对白',
        ),
      ],
    );

    final bloc = _MockReaderBloc();
    whenListen(
      bloc,
      const Stream<ReaderState>.empty(),
      initialState: ReaderState(
        status: ReaderStatus.loaded,
        layoutMode: LayoutMode.horizontal,
        images: images,
        totalPages: images.length,
        dualPageMode: DualPageMode.dual,
        dualPageCoverAlone: false,
        translationFeatureEnabled: true,
        translationEnabled: true,
        pageTranslations: const {
          0: PageTranslationInfo(
            status: PageTranslationStatus.done,
            translation: page0Translation,
            imageSize: Size(200, 400),
          ),
          1: PageTranslationInfo(
            status: PageTranslationStatus.done,
            translation: page1Translation,
            imageSize: Size(200, 400),
          ),
        },
      ),
    );

    await tester.pumpWidget(
      _buildHarness(bloc: bloc, images: images, viewportSize: viewport),
    );
    await tester.pump();

    final overlayFinder = find.byWidgetPredicate(
      (w) => w is CustomPaint && w.painter is ReaderTranslationOverlayPainter,
    );
    expect(overlayFinder, findsNWidgets(2));

    // Each half-viewport is 512x768; a 200x400 image fitted with BoxFit.contain scales to 384x768.
    // Left half (centerRight) lands on [128..512, 0..768]; right half (centerLeft) lands on [512..896, 0..768].
    final rects = overlayFinder
        .evaluate()
        .map((el) => tester.getRect(find.byWidget(el.widget)))
        .toList()
      ..sort((a, b) => a.left.compareTo(b.left));

    expect(rects[0].left, closeTo(128.0, 0.5));
    expect(rects[0].right, closeTo(512.0, 0.5));
    expect(rects[0].height, closeTo(768.0, 0.5));

    expect(rects[1].left, closeTo(512.0, 0.5));
    expect(rects[1].right, closeTo(896.0, 0.5));
    expect(rects[1].height, closeTo(768.0, 0.5));
  });

  testWidgets(
      'RTL mode advances spread on left-edge tap and triggers LoadNextChapter on final spread',
      (tester) async {
    const viewport = Size(1024, 768);
    await tester.binding.setSurfaceSize(viewport);
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final portraitUri = _makePngDataUri(10, 16);
    final images = List.generate(4, (_) => ChapterImage(url: portraitUri));

    final bloc = _MockReaderBloc();
    whenListen(
      bloc,
      const Stream<ReaderState>.empty(),
      initialState: ReaderState(
        status: ReaderStatus.loaded,
        layoutMode: LayoutMode.horizontal,
        direction: ReadingDirection.rtl,
        images: images,
        totalPages: images.length,
        dualPageMode: DualPageMode.dual,
        dualPageCoverAlone: false,
      ),
    );

    await tester.pumpWidget(
      _buildHarness(
        bloc: bloc,
        images: images,
        viewportSize: viewport,
        direction: ReadingDirection.rtl,
      ),
    );
    await tester.pump();
    clearInteractions(bloc);

    // In RTL, left edge advances from slot 0 [0, 1] to slot 1 [2, 3]
    await tester.tapAt(const Offset(80, 384));
    await tester.pump(kDoubleTapTimeout);
    await tester.pump(const Duration(milliseconds: 350));
    verify(() => bloc.add(const PageChanged(2))).called(1);

    // On final slot [2, 3], tapping left edge again triggers LoadNextChapter
    await tester.tapAt(const Offset(80, 384));
    await tester.pump(kDoubleTapTimeout);
    verify(() => bloc.add(const LoadNextChapter())).called(1);
  });

  testWidgets(
      'aligns cropped translation overlays flush to center gutter when onCropResolved fires',
      (tester) async {
    const viewport = Size(1024, 768);
    await tester.binding.setSurfaceSize(viewport);
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final portraitUri = _makePngDataUri(200, 400);
    final images = [
      ChapterImage(url: portraitUri),
      ChapterImage(url: portraitUri),
    ];

    const page0Translation = PageTranslation(
      sourceId: 'src',
      mangaId: 'm1',
      chapterId: 'c1',
      pageIndex: 0,
      translatedAt: 1000,
      regions: [
        TextRegion(
          box: [40, 40, 80, 40],
          originalText: 'L',
          translatedText: '左',
        ),
      ],
    );
    const page1Translation = PageTranslation(
      sourceId: 'src',
      mangaId: 'm1',
      chapterId: 'c1',
      pageIndex: 1,
      translatedAt: 1000,
      regions: [
        TextRegion(
          box: [40, 40, 80, 40],
          originalText: 'R',
          translatedText: '右',
        ),
      ],
    );

    final bloc = _MockReaderBloc();
    whenListen(
      bloc,
      const Stream<ReaderState>.empty(),
      initialState: ReaderState(
        status: ReaderStatus.loaded,
        layoutMode: LayoutMode.horizontal,
        images: images,
        totalPages: images.length,
        dualPageMode: DualPageMode.dual,
        dualPageCoverAlone: false,
        cropBorders: true,
        translationFeatureEnabled: true,
        translationEnabled: true,
        pageTranslations: const {
          0: PageTranslationInfo(
            status: PageTranslationStatus.done,
            translation: page0Translation,
            imageSize: Size(200, 400),
          ),
          1: PageTranslationInfo(
            status: PageTranslationStatus.done,
            translation: page1Translation,
            imageSize: Size(200, 400),
          ),
        },
      ),
    );

    await tester.pumpWidget(
      _buildHarness(bloc: bloc, images: images, viewportSize: viewport),
    );
    await tester.pump();

    // Simulate border crop resolution on both MangaImage widgets (10% horizontal white margins)
    final mangaImages = tester
        .widgetList<MangaImage>(find.byType(MangaImage))
        .toList()
      ..sort((a, b) => (a.imageIndex ?? 0).compareTo(b.imageIndex ?? 0));
    mangaImages[0].onCropResolved?.call(
      const NormalizedCropRect(left: 0.1, top: 0.0, right: 0.9, bottom: 1.0),
    );
    mangaImages[1].onCropResolved?.call(
      const NormalizedCropRect(left: 0.1, top: 0.0, right: 0.9, bottom: 1.0),
    );
    await tester.pump();

    // Cropped content is 160x400 -> fitted into 512x768 scales by 1.92 to 307.2 x 768.
    // Left half clipRect: [204.8 .. 512.0, 0 .. 768]; right half clipRect: [512.0 .. 819.2, 0 .. 768].
    final leftClipRect = tester.getRect(
      find.byKey(const ValueKey<String>('translation_overlay_clip_0')),
    );
    final rightClipRect = tester.getRect(
      find.byKey(const ValueKey<String>('translation_overlay_clip_1')),
    );

    expect(leftClipRect.left, closeTo(204.8, 0.5));
    expect(leftClipRect.right, closeTo(512.0, 0.5));
    expect(rightClipRect.left, closeTo(512.0, 0.5));
    expect(rightClipRect.right, closeTo(819.2, 0.5));
  });

  testWidgets(
      'DualPageMode.auto falls back to single-page mode when tall webtoon strips are detected',
      (tester) async {
    const wideViewport = Size(1280, 800);
    await tester.binding.setSurfaceSize(wideViewport);
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final stripUri = _makePngDataUri(10, 22);
    final images = List.generate(4, (_) => ChapterImage(url: stripUri));

    final bloc = _MockReaderBloc();
    final controller = StreamController<ReaderState>.broadcast();
    addTearDown(controller.close);

    final initialState = ReaderState(
      status: ReaderStatus.loaded,
      layoutMode: LayoutMode.horizontal,
      images: images,
      currentPage: 1,
      totalPages: images.length,
      dualPageMode: DualPageMode.auto,
      dualPageCoverAlone: true,
    );
    whenListen(bloc, controller.stream, initialState: initialState);

    await tester.pumpWidget(
      _buildHarness(
        bloc: bloc,
        images: images,
        viewportSize: wideViewport,
        initialPage: 1,
      ),
    );
    await tester.pump();

    // Initially before strip dimensions arrive, auto mode shows paired spread [1, 2]
    expect(find.byType(SpreadZoomPage), findsOneWidget);
    expect(find.byType(MangaImage), findsNWidgets(2));

    // Once >=2 pages are measured as tall strips (height/width >= 1.85), auto mode switches to single page 1
    controller.add(
      initialState.copyWith(
        isStripChapter: true,
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.byType(SpreadZoomPage), findsNothing);
    expect(find.byType(MangaImage), findsOneWidget);
    expect(tester.widget<MangaImage>(find.byType(MangaImage)).imageIndex, 1);
  });

  testWidgets(
      'SeekToPage with seekAnimate=true smoothly animates adjacent spread transition and defers realignment during active scroll',
      (tester) async {
    const viewport = Size(1024, 768);
    await tester.binding.setSurfaceSize(viewport);
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final portraitUri = _makePngDataUri(10, 16);
    final images = List.generate(6, (_) => ChapterImage(url: portraitUri));

    final bloc = _MockReaderBloc();
    final controller = StreamController<ReaderState>.broadcast();
    addTearDown(controller.close);

    // spreads: slot 0 = [0], slot 1 = [1, 2], slot 2 = [3, 4], slot 3 = [5]
    final baseState = ReaderState(
      status: ReaderStatus.loaded,
      layoutMode: LayoutMode.horizontal,
      images: images,
      currentPage: 0,
      totalPages: images.length,
      dualPageMode: DualPageMode.dual,
      dualPageCoverAlone: true,
    );
    whenListen(bloc, controller.stream, initialState: baseState);

    await tester.pumpWidget(
      _buildHarness(bloc: bloc, images: images, viewportSize: viewport),
    );
    await tester.pump();

    final pageView = tester.widget<PageView>(find.byType(PageView));
    final pageController = pageView.controller!;
    expect(pageController.page, closeTo(0.0, 0.01));

    // Emit adjacent animated seek to page 1 (slot 1)
    controller.add(
      baseState.copyWith(currentPage: 1, seekPage: 1, seekAnimate: true),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));

    // Mid-flight: controller.page is strictly between 0 and 1 (smooth animation, not instant jump)
    expect(pageController.page!, greaterThan(0.01));
    expect(pageController.page!, lessThan(0.99));

    // Emit widePageIndices update mid-scroll -> must NOT snap/abort active animation!
    controller.add(
      baseState.copyWith(
        currentPage: 1,
        widePageIndices: const {3},
      ),
    );
    await tester.pump(const Duration(milliseconds: 40));
    expect(pageController.position.isScrollingNotifier.value, isTrue);

    // Finish animation -> settles cleanly on slot 1 [1, 2]
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(pageController.page, closeTo(1.0, 0.01));
    expect(pageController.position.isScrollingNotifier.value, isFalse);
  });
}
