import 'dart:async';
import 'dart:convert' show base64Encode;

import 'package:bloc_test/bloc_test.dart';
import 'package:comic_reader/data/translation/models/page_translation.dart';
import 'package:comic_reader/data/translation/models/text_region.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_bloc.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_event.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_state.dart';
import 'package:comic_reader/presentation/reader/widgets/horizontal_reader.dart';
import 'package:comic_reader/presentation/reader/widgets/reader_controls.dart';
import 'package:comic_reader/presentation/reader/widgets/reader_translation_overlay_painter.dart';
import 'package:comic_reader/presentation/reader/widgets/translation_badge.dart';
import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mocktail/mocktail.dart';

class _MockReaderBloc extends MockBloc<ReaderEvent, ReaderState>
    implements ReaderBloc {}

String _makePngDataUri(int width, int height) {
  final image = img.Image(width: width, height: height);
  img.fill(image, color: img.ColorRgb8(100, 120, 140));
  final bytes = img.encodePng(image);
  return 'data:image/png;base64,${base64Encode(bytes)}';
}

void main() {
  setUpAll(() {
    registerFallbackValue(const TranslatePageRequested(pageIndex: 0));
    registerFallbackValue(const TranslatePageRetried(pageIndex: 0));
    registerFallbackValue(const ClearSeek());
    registerFallbackValue(const PageChanged(0));
  });

  testWidgets(
      'HorizontalReader requests translation, renders overlay & error badge',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final pngUri = _makePngDataUri(200, 300);
    final images = [
      ChapterImage(url: pngUri),
      ChapterImage(url: pngUri),
      ChapterImage(url: pngUri),
    ];

    final bloc = _MockReaderBloc();
    final controller = StreamController<ReaderState>.broadcast();
    addTearDown(controller.close);

    const readyTranslation = PageTranslation(
      sourceId: 'src',
      mangaId: 'm1',
      chapterId: 'c1',
      pageIndex: 0,
      translatedAt: 1000,
      regions: [
        TextRegion(
          box: [20, 30, 80, 40],
          originalText: 'Hello',
          translatedText: '你好',
        ),
      ],
    );

    final initialState = ReaderState(
      status: ReaderStatus.loaded,
      layoutMode: LayoutMode.horizontal,
      images: images,
      currentPage: 0,
      totalPages: images.length,
      translationFeatureEnabled: true,
      translationEnabled: false,
    );

    whenListen(bloc, controller.stream, initialState: initialState);

    await tester.pumpWidget(
      MaterialApp(
        home: BlocProvider<ReaderBloc>.value(
          value: bloc,
          child: Scaffold(
            body: HorizontalReader(images: images, initialPage: 0),
          ),
        ),
      ),
    );
    await tester.pump();

    verifyNever(() => bloc.add(any(that: isA<TranslatePageRequested>())));

    // Toggling translationEnabled to true immediately triggers current & next page
    final enabledState = initialState.copyWith(
      translationEnabled: true,
      pageTranslations: const {
        0: PageTranslationInfo(
          status: PageTranslationStatus.done,
          translation: readyTranslation,
          imageSize: Size(200, 300),
        ),
      },
    );
    controller.add(enabledState);
    await tester.pump();
    await tester.pump();

    verify(() => bloc.add(const TranslatePageRequested(pageIndex: 0))).called(1);
    verify(() => bloc.add(const TranslatePageRequested(pageIndex: 1))).called(1);

    final overlayFinder = find.byWidgetPredicate(
      (w) =>
          w is CustomPaint &&
          w.painter is ReaderTranslationOverlayPainter,
    );
    expect(overlayFinder, findsOneWidget);

    // Error state renders TranslationBadge and tapping retries
    controller.add(
      initialState.copyWith(
        translationEnabled: true,
        pageTranslations: const {
          0: PageTranslationInfo(
            status: PageTranslationStatus.error,
            errorMessage: 'API error',
          ),
        },
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.byType(TranslationBadge), findsOneWidget);
    await tester.tap(find.byType(TranslationBadge));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('API error'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pump();
    verify(() => bloc.add(const TranslatePageRetried(pageIndex: 0))).called(1);
  });

  testWidgets(
      'HorizontalReader wraps JMC scrambled pages in InteractiveViewer and locks PageView when zoomed',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final pngUri = _makePngDataUri(100, 150);
    final images = [
      ChapterImage(
        url: pngUri,
        scrambleType: ScrambleType.jmc,
        scrambleId: 220980,
      ),
      ChapterImage(
        url: pngUri,
        scrambleType: ScrambleType.jmc,
        scrambleId: 220980,
      ),
    ];

    final bloc = _MockReaderBloc();
    whenListen(
      bloc,
      const Stream<ReaderState>.empty(),
      initialState: ReaderState(
        status: ReaderStatus.loaded,
        layoutMode: LayoutMode.horizontal,
        images: images,
        chapterId: '999999',
        totalPages: images.length,
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: BlocProvider<ReaderBloc>.value(
          value: bloc,
          child: Scaffold(
            body: HorizontalReader(images: images, initialPage: 0),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(InteractiveViewer), findsOneWidget);
    var pageView = tester.widget<PageView>(find.byType(PageView));
    expect(pageView.physics, isA<PageScrollPhysics>());

    // Double-tap center to zoom in (> 1.02x) -> PageView physics locks to NeverScrollableScrollPhysics
    final viewerCenter = tester.getCenter(find.byType(InteractiveViewer));
    await tester.tapAt(viewerCenter);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(viewerCenter);
    await tester.pump();

    pageView = tester.widget<PageView>(find.byType(PageView));
    expect(pageView.physics, isA<NeverScrollableScrollPhysics>());

    // Wait past double-tap cooldown and double-tap again to reset zoom -> PageScrollPhysics restored
    await tester.pump(kDoubleTapTimeout);
    await tester.tapAt(viewerCenter);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(viewerCenter);
    await tester.pump();

    pageView = tester.widget<PageView>(find.byType(PageView));
    expect(pageView.physics, isA<PageScrollPhysics>());
    await tester.pump(kDoubleTapTimeout);
  });

  testWidgets(
      'ReaderControls displays translation toggle button in horizontal mode when feature enabled',
      (tester) async {
    final bloc = _MockReaderBloc();
    whenListen(
      bloc,
      const Stream<ReaderState>.empty(),
      initialState: const ReaderState(
        status: ReaderStatus.loaded,
        layoutMode: LayoutMode.horizontal,
        showControls: true,
        totalPages: 5,
        translationFeatureEnabled: true,
        translationEnabled: false,
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: BlocProvider<ReaderBloc>.value(
          value: bloc,
          child: const Scaffold(body: ReaderControls()),
        ),
      ),
    );

    expect(find.byIcon(Icons.translate_outlined), findsOneWidget);
  });
}
