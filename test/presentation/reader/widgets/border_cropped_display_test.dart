import 'dart:async';
import 'dart:convert' show base64Encode;

import 'package:bloc_test/bloc_test.dart';
import 'package:comic_reader/data/sources/wu55comic_decoder.dart';
import 'package:comic_reader/data/translation/models/page_translation.dart';
import 'package:comic_reader/data/translation/models/text_region.dart';
import 'package:comic_reader/domain/entities/chapter.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_bloc.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_event.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_state.dart';
import 'package:comic_reader/presentation/reader/border_crop_detector.dart';
import 'package:comic_reader/presentation/reader/widgets/border_cropped_display.dart';
import 'package:comic_reader/presentation/reader/widgets/manga_image.dart';
import 'package:comic_reader/presentation/reader/widgets/reader_translation_overlay_painter.dart';
import 'package:comic_reader/presentation/reader/widgets/vertical_reader.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mocktail/mocktail.dart';

class _MockReaderBloc extends MockBloc<ReaderEvent, ReaderState>
    implements ReaderBloc {}

/// Builds a PNG data URI of [width]x[height] with pure white borders and a
/// dark patterned interior so [BorderCropDetector] detects exact margins.
String _makeBorderedPngDataUri({
  required int width,
  required int height,
  int leftBorder = 0,
  int rightBorder = 0,
  int topBorder = 0,
  int bottomBorder = 0,
}) {
  final image = _makeBorderedImage(
    width: width,
    height: height,
    leftBorder: leftBorder,
    rightBorder: rightBorder,
    topBorder: topBorder,
    bottomBorder: bottomBorder,
  );
  final bytes = img.encodePng(image);
  return 'data:image/png;base64,${base64Encode(bytes)}';
}

img.Image _makeBorderedImage({
  required int width,
  required int height,
  int leftBorder = 0,
  int rightBorder = 0,
  int topBorder = 0,
  int bottomBorder = 0,
}) {
  final image = img.Image(width: width, height: height);
  img.fill(image, color: img.ColorRgb8(255, 255, 255));
  for (var y = topBorder; y < height - bottomBorder; y++) {
    for (var x = leftBorder; x < width - rightBorder; x++) {
      final shade = ((x * 7 + y * 13) % 140) + 30;
      image.setPixelRgb(x, y, shade, (shade + 40) % 200, (shade + 80) % 200);
    }
  }
  return image;
}

/// Scrambles [unscrambled] using the inverse of `JmcUnscramblePainter` so that
/// unscrambling with [segments] restores [unscrambled] pixel-for-pixel.
String _scrambleHorizontalStripsToDataUri(img.Image unscrambled, int segments) {
  final w = unscrambled.width;
  final h = unscrambled.height;
  final scrambled = img.Image(width: w, height: h);
  final over = h % segments;
  final move = h ~/ segments;

  for (var i = 0; i < segments; i++) {
    final ySrcInScrambled = h - (move * (i + 1)) - over;
    final yDstInUnscrambled = i == 0 ? 0 : (move * i + over);
    final segHeight = i == 0 ? (move + over) : move;

    for (var dy = 0; dy < segHeight; dy++) {
      for (var x = 0; x < w; x++) {
        final pixel = unscrambled.getPixel(x, yDstInUnscrambled + dy);
        scrambled.setPixel(x, ySrcInScrambled + dy, pixel);
      }
    }
  }

  final bytes = img.encodePng(scrambled);
  return 'data:image/png;base64,${base64Encode(bytes)}';
}

/// Pumps alternating real-engine async slices and FakeAsync microtask/frame
/// flushes so multi-step `ui.instantiateImageCodec` -> `Picture.toImage` ->
/// `Image.toByteData` pipelines complete deterministically in `testWidgets`.
Future<void> _pumpAsyncEngine(WidgetTester tester, {int rounds = 6}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    await tester.pump();
  }
  await tester.pump();
}

void main() {
  setUp(() {
    BorderCropDetector.instance.clearCache();
  });

  setUpAll(() {
    registerFallbackValue(const PageChanged(0));
    registerFallbackValue(const ClearSeek());
  });

  group('computeCroppedLayout pure geometry', () {
    test('returns uncropped layout when axes is none or crop is identity', () {
      final layout = computeCroppedLayout(
        originalSize: const Size(1000, 1600),
        viewportSize: const Size(400, 800),
        cropRect: const NormalizedCropRect(
          left: 0.1,
          top: 0.1,
          right: 0.9,
          bottom: 0.9,
        ),
        axes: BorderCropAxes.none,
        fit: BoxFit.contain,
        alignment: Alignment.center,
      );

      expect(layout.isCropped, isFalse);
      expect(layout.layoutSize, const Size(400, 800));
      // 1000x1600 fitted into 400x800 -> 400x640 centered at (0, 80)
      expect(layout.destRect, const Rect.fromLTWH(0, 80, 400, 640));
      expect(layout.childRect, const Rect.fromLTWH(0, 80, 400, 640));
      expect(layout.clipRect, const Rect.fromLTWH(0, 80, 400, 640));
    });

    test('maps cropped sub-rect to fill destRect in bounded horizontal contain mode', () {
      final layout = computeCroppedLayout(
        originalSize: const Size(1000, 1600),
        viewportSize: const Size(400, 800),
        cropRect: const NormalizedCropRect(
          left: 0.1,
          top: 0.1,
          right: 0.9,
          bottom: 0.9,
        ),
        axes: BorderCropAxes.allFour,
        fit: BoxFit.contain,
        alignment: Alignment.center,
      );

      expect(layout.isCropped, isTrue);
      expect(layout.layoutSize, const Size(400, 800));
      expect(layout.destRect, const Rect.fromLTWH(0, 80, 400, 640));
      expect(layout.clipRect, const Rect.fromLTWH(0, 80, 400, 640));
      // Full image must be 500x800 shifted by (-50, 0) so [0.1..0.9] lands on [0..400, 80..720]
      expect(layout.childRect.left, closeTo(-50.0, 1e-6));
      expect(layout.childRect.top, closeTo(0.0, 1e-6));
      expect(layout.childRect.width, closeTo(500.0, 1e-6));
      expect(layout.childRect.height, closeTo(800.0, 1e-6));
    });

    test('aligns dual-page gutter edges flush without white seam', () {
      // Left half-viewport: right gutter has 10% white margin, aligned centerRight
      final leftHalf = computeCroppedLayout(
        originalSize: const Size(1000, 2000),
        viewportSize: const Size(500, 800),
        cropRect: const NormalizedCropRect(
          left: 0.0,
          top: 0.0,
          right: 0.9,
          bottom: 1.0,
        ),
        axes: BorderCropAxes.allFour,
        fit: BoxFit.contain,
        alignment: Alignment.centerRight,
      );

      // Cropped 900x2000 in 500x800 -> scale 0.4 -> dest 360x800 flush at right=500
      expect(leftHalf.destRect, const Rect.fromLTWH(140, 0, 360, 800));
      expect(leftHalf.clipRect, const Rect.fromLTWH(140, 0, 360, 800));
      expect(leftHalf.childRect.left, closeTo(140.0, 1e-6));
      expect(leftHalf.childRect.width, closeTo(400.0, 1e-6));
      // Content right edge (0.9 * 400 + 140) lands at x = 500.0 (gutter)
      expect(
        leftHalf.childRect.left + 0.9 * leftHalf.childRect.width,
        closeTo(500.0, 1e-6),
      );

      // Right half-viewport: left gutter has 10% white margin, aligned centerLeft
      final rightHalf = computeCroppedLayout(
        originalSize: const Size(1000, 2000),
        viewportSize: const Size(500, 800),
        cropRect: const NormalizedCropRect(
          left: 0.1,
          top: 0.0,
          right: 1.0,
          bottom: 1.0,
        ),
        axes: BorderCropAxes.allFour,
        fit: BoxFit.contain,
        alignment: Alignment.centerLeft,
      );

      expect(rightHalf.destRect, const Rect.fromLTWH(0, 0, 360, 800));
      expect(rightHalf.clipRect, const Rect.fromLTWH(0, 0, 360, 800));
      expect(rightHalf.childRect.left, closeTo(-40.0, 1e-6));
      expect(rightHalf.childRect.width, closeTo(400.0, 1e-6));
      // Content left edge (0.1 * 400 - 40) lands at x = 0.0 (gutter)
      expect(
        rightHalf.childRect.left + 0.1 * rightHalf.childRect.width,
        closeTo(0.0, 1e-6),
      );
    });

    test('scales width and height uniformly by 1/wFactor in vertical unbounded mode', () {
      // Asymmetric horizontal margins: left=0.15, right=0.95 -> wFactor=0.80
      // Vertical margins (0.10, 0.90) must be ignored under horizontalOnly!
      final layout = computeCroppedLayout(
        originalSize: const Size(1000, 2000),
        viewportSize: const Size(400, double.infinity),
        cropRect: const NormalizedCropRect(
          left: 0.15,
          top: 0.10,
          right: 0.95,
          bottom: 0.90,
        ),
        axes: BorderCropAxes.horizontalOnly,
        fit: BoxFit.fitWidth,
      );

      expect(layout.isCropped, isTrue);
      // Uncropped at width 400 would be 400x800; magnified by 1/0.8 = 1.25 -> 400x1000
      expect(layout.layoutSize.width, closeTo(400.0, 1e-6));
      expect(layout.layoutSize.height, closeTo(1000.0, 1e-6));
      expect(layout.clipRect.left, closeTo(0.0, 1e-6));
      expect(layout.clipRect.top, closeTo(0.0, 1e-6));
      expect(layout.clipRect.width, closeTo(400.0, 1e-6));
      expect(layout.clipRect.height, closeTo(1000.0, 1e-6));
      expect(layout.childRect.width, closeTo(500.0, 1e-6));
      expect(layout.childRect.height, closeTo(1000.0, 1e-6));
      expect(layout.childRect.left, closeTo(-75.0, 1e-6));
      expect(layout.childRect.top, closeTo(0.0, 1e-6));
    });
  });

  group('BorderCroppedDisplay widget', () {
    testWidgets('short-circuits with zero wrapper overhead when crop is identity', (
      tester,
    ) async {
      const childKey = Key('raw-child');
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox(
              width: 400,
              height: 800,
              child: BorderCroppedDisplay(
                originalSize: Size(1000, 1600),
                cropRect: NormalizedCropRect(
                  left: 0.1,
                  top: 0.1,
                  right: 0.9,
                  bottom: 0.9,
                ),
                axes: BorderCropAxes.none,
                child: SizedBox(key: childKey),
              ),
            ),
          ),
        ),
      );

      expect(find.byKey(childKey), findsOneWidget);
      expect(find.byType(ClipRect), findsNothing);
      expect(find.byType(CustomSingleChildLayout), findsNothing);
    });

    testWidgets('positions and clips child accurately in bounded horizontal viewport', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      const childKey = Key('cropped-child');
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 400,
              height: 800,
              child: BorderCroppedDisplay(
                originalSize: Size(1000, 1600),
                cropRect: NormalizedCropRect(
                  left: 0.1,
                  top: 0.1,
                  right: 0.9,
                  bottom: 0.9,
                ),
                axes: BorderCropAxes.allFour,
                fit: BoxFit.contain,
                child: SizedBox(key: childKey),
              ),
            ),
          ),
        ),
      );

      final childRect = tester.getRect(find.byKey(childKey));
      expect(childRect.left, closeTo(-50.0, 0.01));
      expect(childRect.top, closeTo(0.0, 0.01));
      expect(childRect.width, closeTo(500.0, 0.01));
      expect(childRect.height, closeTo(800.0, 0.01));

      final clipWidget = tester.widget<ClipRect>(find.byType(ClipRect));
      expect(clipWidget.clipper, isNotNull);
      expect(
        clipWidget.clipper!.getClip(const Size(400, 800)),
        const Rect.fromLTWH(0, 80, 400, 640),
      );
    });

    testWidgets('expands item height proportionally in unbounded vertical ListView', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(400, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      const childKey = Key('webtoon-child');
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: ListView(
            children: const [
              BorderCroppedDisplay(
                originalSize: Size(1000, 2000),
                cropRect: NormalizedCropRect(
                  left: 0.1,
                  top: 0.1,
                  right: 0.9,
                  bottom: 0.9,
                ),
                axes: BorderCropAxes.horizontalOnly,
                fit: BoxFit.fitWidth,
                child: SizedBox(key: childKey),
              ),
            ],
          ),
        ),
      );

      final displaySize = tester.getSize(find.byType(BorderCroppedDisplay));
      expect(displaySize.width, closeTo(400.0, 0.01));
      expect(displaySize.height, closeTo(1000.0, 0.01));

      final childRect = tester.getRect(find.byKey(childKey));
      expect(childRect.left, closeTo(-50.0, 0.01));
      expect(childRect.top, closeTo(0.0, 0.01));
      expect(childRect.width, closeTo(500.0, 0.01));
      expect(childRect.height, closeTo(1000.0, 0.01));
    });
  });

  group('MangaImage size callback & border detection', () {
    testWidgets('reports resolved size once and detects four-edge borders for data URI', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      // 200x300 image with 20px (10%) left/right white borders and 30px (10%) top/bottom white borders
      final dataUri = _makeBorderedPngDataUri(
        width: 200,
        height: 300,
        leftBorder: 20,
        rightBorder: 20,
        topBorder: 30,
        bottomBorder: 30,
      );

      final reportedSizes = <Size>[];
      final reportedCrops = <NormalizedCropRect>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 800,
              child: MangaImage(
                image: ChapterImage(url: dataUri),
                fit: BoxFit.contain,
                borderCropAxes: BorderCropAxes.allFour,
                onResolvedImageSize: reportedSizes.add,
                onCropResolved: reportedCrops.add,
              ),
            ),
          ),
        ),
      );

      await _pumpAsyncEngine(tester);

      expect(reportedSizes, equals([const Size(200, 300)]));
      expect(reportedCrops, isNotEmpty);
      final latestCrop = reportedCrops.last;
      expect(latestCrop.left, closeTo(0.10, 0.02));
      expect(latestCrop.top, closeTo(0.10, 0.02));
      expect(latestCrop.right, closeTo(0.90, 0.02));
      expect(latestCrop.bottom, closeTo(0.90, 0.02));
    });

    testWidgets('unscrambles wu55 strips before detecting top/bottom/side borders', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      const bookId = 12345;
      const pageNumber = 1;
      final slices = Wu55ComicDecoder.getSliceCount(bookId, pageNumber);
      final unscrambled = _makeBorderedImage(
        width: 200,
        height: 320,
        leftBorder: 20,
        rightBorder: 20,
        topBorder: 32,
        bottomBorder: 32,
      );
      final scrambledUri = _scrambleHorizontalStripsToDataUri(
        unscrambled,
        slices,
      );

      Size? resolvedSize;
      NormalizedCropRect? resolvedCrop;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 800,
              child: MangaImage(
                image: ChapterImage(
                  url: scrambledUri,
                  scrambleType: ScrambleType.wu55,
                  wu55BookId: bookId,
                  wu55PageNumber: pageNumber,
                ),
                fit: BoxFit.contain,
                borderCropAxes: BorderCropAxes.allFour,
                onResolvedImageSize: (s) => resolvedSize = s,
                onCropResolved: (c) => resolvedCrop = c,
              ),
            ),
          ),
        ),
      );

      await _pumpAsyncEngine(tester);

      expect(resolvedSize, const Size(200, 320));
      expect(resolvedCrop, isNotNull);
      expect(resolvedCrop!.left, closeTo(0.10, 0.02));
      expect(resolvedCrop!.right, closeTo(0.90, 0.02));
      expect(resolvedCrop!.top, closeTo(0.10, 0.02));
      expect(resolvedCrop!.bottom, closeTo(0.90, 0.02));
    });

    testWidgets(
      'toggles borderCropAxes dynamically without re-reporting unchanged size and hits detector cache',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(400, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final dataUri = _makeBorderedPngDataUri(
          width: 200,
          height: 300,
          leftBorder: 20,
          rightBorder: 20,
          topBorder: 30,
          bottomBorder: 30,
        );
        final image = ChapterImage(url: dataUri);
        final sizes = <Size>[];
        final crops = <NormalizedCropRect>[];

        Widget buildSubject(BorderCropAxes axes) {
          return MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 400,
                height: 800,
                child: MangaImage(
                  image: image,
                  fit: BoxFit.contain,
                  borderCropAxes: axes,
                  onResolvedImageSize: sizes.add,
                  onCropResolved: crops.add,
                ),
              ),
            ),
          );
        }

        // 1. Start with cropping disabled
        await tester.pumpWidget(buildSubject(BorderCropAxes.none));
        await _pumpAsyncEngine(tester);
        expect(sizes, equals([const Size(200, 300)]));
        expect(crops.last, NormalizedCropRect.full);

        // 2. Enable allFour cropping -> detects from cached ui.Image without re-reporting size
        await tester.pumpWidget(buildSubject(BorderCropAxes.allFour));
        await _pumpAsyncEngine(tester);
        expect(sizes, equals([const Size(200, 300)]));
        expect(crops.last.left, closeTo(0.10, 0.02));
        expect(crops.last.top, closeTo(0.10, 0.02));

        // 3. Switch to horizontalOnly -> hits BorderCropDetector cache synchronously,
        //    zeroing top/bottom while keeping left/right!
        await tester.pumpWidget(buildSubject(BorderCropAxes.horizontalOnly));
        await tester.pump();
        expect(sizes, equals([const Size(200, 300)]));
        expect(crops.last.left, closeTo(0.10, 0.02));
        expect(crops.last.right, closeTo(0.90, 0.02));
        expect(crops.last.top, 0.0);
        expect(crops.last.bottom, 1.0);

        // 4. Disable cropping again -> immediately returns to full identity
        await tester.pumpWidget(buildSubject(BorderCropAxes.none));
        await tester.pump();
        expect(crops.last, NormalizedCropRect.full);
      },
    );
  });

  group('VerticalReader cropBorders + translation overlay alignment', () {
    testWidgets(
      'crops horizontal borders in VerticalReader and aligns translation overlay identically',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(400, 1200));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        // 200x400 image with 20px (10%) white borders on left and right -> wFactor = 0.80
        final dataUri = _makeBorderedPngDataUri(
          width: 200,
          height: 400,
          leftBorder: 20,
          rightBorder: 20,
        );
        final images = [ChapterImage(url: dataUri)];

        final bloc = _MockReaderBloc();
        final state = ReaderState(
          status: ReaderStatus.loaded,
          layoutMode: LayoutMode.vertical,
          cropBorders: true,
          translationEnabled: true,
          images: images,
          totalPages: 1,
          pageTranslations: const {
            0: PageTranslationInfo(
              status: PageTranslationStatus.done,
              imageSize: Size(200, 400),
              translation: PageTranslation(
                sourceId: 's',
                mangaId: 'm',
                chapterId: 'c',
                pageIndex: 0,
                translatedAt: 0,
                regions: [
                  TextRegion(
                    box: [40, 60, 120, 80],
                    originalText: 'raw',
                    translatedText: '译文',
                  ),
                ],
              ),
            ),
          },
        );
        whenListen(bloc, const Stream<ReaderState>.empty(), initialState: state);

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(size: Size(400, 1200)),
            child: MaterialApp(
              home: BlocProvider<ReaderBloc>.value(
                value: bloc,
                child: Scaffold(
                  body: SizedBox(
                    width: 400,
                    height: 1200,
                    child: VerticalReader(images: images),
                  ),
                ),
              ),
            ),
          ),
        );

        await _pumpAsyncEngine(tester);

        // Uncropped height at width 400 is 800; with 10% left + 10% right cropped
        // (wFactor = 0.8), rendered height scales to 800 / 0.8 = 1000!
        final mangaImageSize = tester.getSize(find.byType(MangaImage));
        expect(mangaImageSize.width, closeTo(400.0, 2.0));
        expect(mangaImageSize.height, closeTo(1000.0, 25.0));

        // Both the underlying Image and the translation overlay CustomPaint
        // must occupy the exact same shifted full-image rect!
        final rawImageRect = tester.getRect(find.byType(Image));
        final overlayPaintFinder = find.byWidgetPredicate(
          (w) =>
              w is CustomPaint && w.painter is ReaderTranslationOverlayPainter,
        );
        expect(overlayPaintFinder, findsOneWidget);
        final overlayRect = tester.getRect(overlayPaintFinder);

        expect(overlayRect.left, closeTo(rawImageRect.left, 0.5));
        expect(overlayRect.top, closeTo(rawImageRect.top, 0.5));
        expect(overlayRect.width, closeTo(rawImageRect.width, 0.5));
        expect(overlayRect.height, closeTo(rawImageRect.height, 0.5));
        expect(rawImageRect.left, closeTo(-50.0, 12.0));
        expect(rawImageRect.width, closeTo(500.0, 15.0));
      },
    );
  });
}
