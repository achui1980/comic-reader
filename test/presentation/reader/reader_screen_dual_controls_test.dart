import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:comic_reader/data/local/settings_store.dart' show DualPageMode;
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_bloc.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_event.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_state.dart';
import 'package:comic_reader/presentation/reader/reader_screen.dart';
import 'package:comic_reader/presentation/reader/widgets/reader_controls.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _MockReaderBloc extends MockBloc<ReaderEvent, ReaderState>
    implements ReaderBloc {}

void main() {
  setUpAll(() {
    registerFallbackValue(const SeekToPage(0));
    registerFallbackValue(const PageChanged(0));
    registerFallbackValue(const LoadNextChapter());
    registerFallbackValue(const LoadPreviousChapter());
    registerFallbackValue(const ChangeDualPageMode(DualPageMode.single));
    registerFallbackValue(const ToggleDualPageCoverAlone());
    registerFallbackValue(const ToggleCropBorders());
  });

  List<ChapterImage> buildImages(int count) =>
      List<ChapterImage>.generate(count, (_) => const ChapterImage(url: ''));

  group('ReaderScreen dual-page keyboard & volume key stepping', () {
    testWidgets(
      'steps across entire SpreadSlots in LTR/RTL and triggers LoadNextChapter on final paired spread',
      (tester) async {
        final bloc = _MockReaderBloc();
        // 5 pages with coverAlone=true -> spreads: [0], [1, 2], [3, 4]
        final fiveImages = buildImages(5);
        final chapters = const [
          ChapterItem(id: 'c1', mangaId: 'm1', title: 'Ch1'),
          ChapterItem(id: 'c2', mangaId: 'm1', title: 'Ch2'),
        ];

        final baseState = ReaderState(
          status: ReaderStatus.loaded,
          layoutMode: LayoutMode.horizontal,
          direction: ReadingDirection.ltr,
          dualPageMode: DualPageMode.dual,
          dualPageCoverAlone: true,
          viewportSize: const Size(1280, 800),
          volumeKeyTurn: true,
          images: fiveImages,
          totalPages: 5,
          currentPage: 1, // spread [1, 2]
          chapterList: chapters,
          currentChapterIndex: 0,
        );
        whenListen(
          bloc,
          const Stream<ReaderState>.empty(),
          initialState: baseState,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) {
                // 1) From spread [1, 2], ArrowRight jumps to next spread [3, 4] (primaryPage 3)
                final rightRes = handleReaderKeyEvent(
                  context: context,
                  bloc: bloc,
                  state: baseState,
                  event: const KeyDownEvent(
                    physicalKey: PhysicalKeyboardKey.arrowRight,
                    logicalKey: LogicalKeyboardKey.arrowRight,
                    timeStamp: Duration.zero,
                  ),
                );
                expect(rightRes, KeyEventResult.handled);
                verify(
                  () => bloc.add(const SeekToPage(3, animate: true)),
                ).called(1);
                verify(() => bloc.add(const PageChanged(3))).called(1);
                verifyNever(
                  () => bloc.add(const SeekToPage(2, animate: true)),
                );

                // 2) From spread [3, 4] (currentPage: 3), VolumeUp steps back to spread [1, 2] (primaryPage 1)
                clearInteractions(bloc);
                final onLastSpread = baseState.copyWith(currentPage: 3);
                final volUpRes = handleReaderKeyEvent(
                  context: context,
                  bloc: bloc,
                  state: onLastSpread,
                  event: const KeyDownEvent(
                    physicalKey: PhysicalKeyboardKey.audioVolumeUp,
                    logicalKey: LogicalKeyboardKey.audioVolumeUp,
                    timeStamp: Duration.zero,
                  ),
                );
                expect(volUpRes, KeyEventResult.handled);
                verify(
                  () => bloc.add(const SeekToPage(1, animate: true)),
                ).called(1);

                // 3) From final paired spread [3, 4] (currentPage: 3 < 4!), Space triggers LoadNextChapter
                clearInteractions(bloc);
                final spaceAtEnd = handleReaderKeyEvent(
                  context: context,
                  bloc: bloc,
                  state: onLastSpread,
                  event: const KeyDownEvent(
                    physicalKey: PhysicalKeyboardKey.space,
                    logicalKey: LogicalKeyboardKey.space,
                    timeStamp: Duration.zero,
                  ),
                );
                expect(spaceAtEnd, KeyEventResult.handled);
                verify(() => bloc.add(const LoadNextChapter())).called(1);
                verifyNever(
                  () => bloc.add(const SeekToPage(4, animate: true)),
                );

                // 4) RTL inverts ArrowLeft -> next spread (3) and ArrowRight -> previous spread (0)
                clearInteractions(bloc);
                final rtlState =
                    baseState.copyWith(direction: ReadingDirection.rtl);
                handleReaderKeyEvent(
                  context: context,
                  bloc: bloc,
                  state: rtlState,
                  event: const KeyDownEvent(
                    physicalKey: PhysicalKeyboardKey.arrowLeft,
                    logicalKey: LogicalKeyboardKey.arrowLeft,
                    timeStamp: Duration.zero,
                  ),
                );
                verify(
                  () => bloc.add(const SeekToPage(3, animate: true)),
                ).called(1);

                handleReaderKeyEvent(
                  context: context,
                  bloc: bloc,
                  state: rtlState,
                  event: const KeyDownEvent(
                    physicalKey: PhysicalKeyboardKey.arrowRight,
                    logicalKey: LogicalKeyboardKey.arrowRight,
                    timeStamp: Duration.zero,
                  ),
                );
                verify(
                  () => bloc.add(const SeekToPage(0, animate: true)),
                ).called(1);

                // 5) From first spread [0] on chapter index 1, ArrowLeft triggers LoadPreviousChapter
                clearInteractions(bloc);
                final onFirstSpreadCh2 = baseState.copyWith(
                  currentPage: 0,
                  currentChapterIndex: 1,
                );
                handleReaderKeyEvent(
                  context: context,
                  bloc: bloc,
                  state: onFirstSpreadCh2,
                  event: const KeyDownEvent(
                    physicalKey: PhysicalKeyboardKey.arrowLeft,
                    logicalKey: LogicalKeyboardKey.arrowLeft,
                    timeStamp: Duration.zero,
                  ),
                );
                verify(() => bloc.add(const LoadPreviousChapter())).called(1);

                return const SizedBox.shrink();
              },
            ),
          ),
        );
      },
    );

    testWidgets(
      'DualPageMode.auto uses MediaQuery viewport fallback when state.viewportSize is Size.zero',
      (tester) async {
        final bloc = _MockReaderBloc();
        final autoState = ReaderState(
          status: ReaderStatus.loaded,
          layoutMode: LayoutMode.horizontal,
          direction: ReadingDirection.ltr,
          dualPageMode: DualPageMode.auto,
          dualPageCoverAlone: true,
          viewportSize: Size.zero,
          images: buildImages(5),
          totalPages: 5,
          currentPage: 1,
        );
        whenListen(
          bloc,
          const Stream<ReaderState>.empty(),
          initialState: autoState,
        );

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(size: Size(1280, 800)),
            child: MaterialApp(
              home: Builder(
                builder: (context) {
                  handleReaderKeyEvent(
                    context: context,
                    bloc: bloc,
                    state: autoState,
                    event: const KeyDownEvent(
                      physicalKey: PhysicalKeyboardKey.arrowRight,
                      logicalKey: LogicalKeyboardKey.arrowRight,
                      timeStamp: Duration.zero,
                    ),
                  );
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        );

        verify(() => bloc.add(const SeekToPage(3, animate: true))).called(1);
      },
    );
  });

  group('ReaderScreen & ReaderControls dual-page page range labels', () {
    test('formatReaderPageLabel formats single and paired spread slots', () {
      const base = ReaderState(
        status: ReaderStatus.loaded,
        layoutMode: LayoutMode.horizontal,
        dualPageMode: DualPageMode.dual,
        dualPageCoverAlone: true,
        viewportSize: Size(1280, 800),
        totalPages: 20,
        currentPage: 0,
      );

      expect(formatReaderPageLabel(base), '1 / 20');
      expect(formatReaderPageLabel(base.copyWith(currentPage: 1)), '2-3 / 20');
      expect(formatReaderPageLabel(base.copyWith(currentPage: 2)), '2-3 / 20');
      expect(formatReaderPageLabel(base.copyWith(currentPage: 19)), '20 / 20');
      expect(
        formatReaderPageLabel(
          base.copyWith(
            currentPage: 1,
            dualPageMode: DualPageMode.single,
          ),
        ),
        '2 / 20',
      );
    });
    testWidgets(
      'displays 1 / 20 on cover single slot and 2-3 / 20 on paired spread in pill and bottom bar',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final bloc = _MockReaderBloc();
        final controller = StreamController<ReaderState>.broadcast();
        addTearDown(controller.close);

        final coverState = ReaderState(
          status: ReaderStatus.loaded,
          layoutMode: LayoutMode.horizontal,
          dualPageMode: DualPageMode.dual,
          dualPageCoverAlone: true,
          viewportSize: const Size(1280, 800),
          images: buildImages(20),
          totalPages: 20,
          currentPage: 0,
          showPageNumber: true,
          showControls: false,
        );
        whenListen(bloc, controller.stream, initialState: coverState);

        await tester.pumpWidget(
          MaterialApp(
            home: ReaderScreen(
              sourceId: 's1',
              mangaId: 'm1',
              chapterId: 'c1',
              bloc: bloc,
            ),
          ),
        );
        await tester.pump();

        // Both the corner page pill and ReaderControls bottom bar render '1 / 20'
        expect(find.text('1 / 20'), findsNWidgets(2));

        // Move to paired spread [1, 2] -> both should display '2-3 / 20'
        final spreadState = coverState.copyWith(currentPage: 1);
        controller.add(spreadState);
        await tester.pump();

        expect(find.text('2-3 / 20'), findsNWidgets(2));
        expect(find.text('2 / 20'), findsNothing);
      },
    );
  });

  group('ReaderControls quick display settings sheet & spread slider', () {
    testWidgets(
      'opens quick settings sheet and dispatches ChangeDualPageMode, ToggleDualPageCoverAlone, and ToggleCropBorders',
      (tester) async {
        final bloc = _MockReaderBloc();
        final controller = StreamController<ReaderState>.broadcast();
        addTearDown(controller.close);

        final initialState = const ReaderState(
          status: ReaderStatus.loaded,
          layoutMode: LayoutMode.horizontal,
          dualPageMode: DualPageMode.single,
          dualPageCoverAlone: true,
          cropBorders: false,
          totalPages: 20,
          currentPage: 0,
          showControls: true,
        );
        whenListen(bloc, controller.stream, initialState: initialState);

        await tester.pumpWidget(
          MaterialApp(
            home: BlocProvider<ReaderBloc>.value(
              value: bloc,
              child: const Scaffold(body: ReaderControls()),
            ),
          ),
        );

        final settingsBtn = find.byTooltip('显示与双页设置');
        expect(settingsBtn, findsOneWidget);

        await tester.tap(settingsBtn);
        await tester.pumpAndSettle();

        expect(find.text('显示与双页设置'), findsOneWidget);
        expect(find.text('单页'), findsOneWidget);
        expect(find.text('自动宽屏'), findsOneWidget);
        expect(find.text('双页'), findsOneWidget);
        expect(find.text('首页封面单独显示'), findsOneWidget);
        expect(find.text('自动裁切白边/黑边'), findsOneWidget);
        expect(find.text('从左到右'), findsOneWidget);
        expect(find.text('从右到左 (日漫)'), findsOneWidget);

        // Select '从右到左 (日漫)' -> ChangeDirection(ReadingDirection.rtl)
        await tester.tap(find.text('从右到左 (日漫)'));
        await tester.pump();
        verify(
          () => bloc.add(const ChangeDirection(ReadingDirection.rtl)),
        ).called(1);

        // Select '双页' -> ChangeDualPageMode(DualPageMode.dual)
        await tester.tap(find.text('双页'));
        await tester.pump();
        verify(
          () => bloc.add(const ChangeDualPageMode(DualPageMode.dual)),
        ).called(1);

        // Emit updated state with dual mode enabled and toggle cover-alone & crop-borders
        controller.add(initialState.copyWith(dualPageMode: DualPageMode.dual));
        await tester.pump();

        await tester.tap(find.text('首页封面单独显示'));
        await tester.pump();
        verify(() => bloc.add(const ToggleDualPageCoverAlone())).called(1);

        await tester.tap(find.text('自动裁切白边/黑边'));
        await tester.pump();
        verify(() => bloc.add(const ToggleCropBorders())).called(1);
      },
    );

    testWidgets(
      'disables dual-page mode selector with hint in vertical webtoon mode while keeping cropBorders enabled',
      (tester) async {
        final bloc = _MockReaderBloc();
        const verticalState = ReaderState(
          status: ReaderStatus.loaded,
          layoutMode: LayoutMode.vertical,
          dualPageMode: DualPageMode.single,
          cropBorders: false,
          totalPages: 10,
          currentPage: 0,
          showControls: true,
        );
        whenListen(
          bloc,
          const Stream<ReaderState>.empty(),
          initialState: verticalState,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: BlocProvider<ReaderBloc>.value(
              value: bloc,
              child: const Scaffold(body: ReaderControls()),
            ),
          ),
        );

        await tester.tap(find.byTooltip('显示与双页设置'));
        await tester.pumpAndSettle();

        expect(find.textContaining('仅横向'), findsOneWidget);

        await tester.tap(find.text('双页'));
        await tester.pump();
        verifyNever(() => bloc.add(any(that: isA<ChangeDualPageMode>())));

        await tester.tap(find.text('自动裁切白边/黑边'));
        await tester.pump();
        verify(() => bloc.add(const ToggleCropBorders())).called(1);
      },
    );

    testWidgets(
      'bottom slider seeks to target spread primaryPage instead of raw secondary page in dual mode',
      (tester) async {
        final bloc = _MockReaderBloc();
        const dualState = ReaderState(
          status: ReaderStatus.loaded,
          layoutMode: LayoutMode.horizontal,
          dualPageMode: DualPageMode.dual,
          dualPageCoverAlone: true,
          viewportSize: Size(1280, 800),
          totalPages: 20,
          currentPage: 0,
          showControls: true,
        );
        whenListen(
          bloc,
          const Stream<ReaderState>.empty(),
          initialState: dualState,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: BlocProvider<ReaderBloc>.value(
              value: bloc,
              child: const Scaffold(body: ReaderControls()),
            ),
          ),
        );

        final slider = tester.widget<Slider>(find.byType(Slider));
        // Page index 2 is the right-hand page of SpreadSlot.pair(1, 2) -> primaryPage is 1
        slider.onChanged!(2.0);
        await tester.pump();

        verify(() => bloc.add(const SeekToPage(1))).called(1);
        verifyNever(() => bloc.add(const SeekToPage(2)));
      },
    );

    testWidgets(
      'shows auto-switch strip SnackBar with 切回横向 action and supports resetting per-manga prefs',
      (tester) async {
        final bloc = _MockReaderBloc();
        final controller = StreamController<ReaderState>.broadcast();
        addTearDown(controller.close);

        final initialState = ReaderState(
          status: ReaderStatus.loaded,
          layoutMode: LayoutMode.horizontal,
          images: buildImages(4),
          totalPages: 4,
          currentPage: 0,
          showControls: true,
          hasMangaPrefsOverride: true,
        );
        whenListen(bloc, controller.stream, initialState: initialState);

        await tester.pumpWidget(
          MaterialApp(
            home: ReaderScreen(
              sourceId: 'mhgm',
              mangaId: 'm1',
              chapterId: 'c1',
              bloc: bloc,
            ),
          ),
        );
        await tester.pump();

        // Trigger stripAutoSwitchedNotice -> SnackBar with 切回横向 appears
        controller.add(initialState.copyWith(
          layoutMode: LayoutMode.vertical,
          stripAutoSwitchedNotice: true,
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        expect(find.textContaining('已自动切换为纵向'), findsOneWidget);
        verify(() => bloc.add(const ClearStripAutoSwitchNotice())).called(1);

        await tester.tap(find.text('切回横向'));
        await tester.pump();
        verify(() => bloc.add(const ChangeLayoutMode(LayoutMode.horizontal)))
            .called(1);

        // Open display settings sheet -> shows per-manga reset button
        await tester.tap(find.byTooltip('显示与双页设置'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(find.text('恢复全局默认'), findsOneWidget);
        await tester.tap(find.text('恢复全局默认'));
        await tester.pump();
        verify(() => bloc.add(const ResetMangaReaderPrefs())).called(1);
      },
    );
  });
}
