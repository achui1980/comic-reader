import 'dart:async';
import 'dart:convert' show base64Decode;
import 'dart:typed_data';
import 'dart:ui' show Size;

import 'package:bloc_test/bloc_test.dart';
import 'package:comic_reader/data/local/reading_history_store.dart';
import 'package:comic_reader/data/local/settings_store.dart' as settings;
import 'package:comic_reader/data/translation/models/page_translation.dart';
import 'package:comic_reader/data/translation/translation_pipeline.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/domain/repositories/manga_repository.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_bloc.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_event.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_prefetch_helper.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_state.dart';
import 'package:comic_reader/presentation/reader/spread_layout_calculator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:mocktail/mocktail.dart';

class _MockMangaRepository extends Mock implements MangaRepository {}

class _MockReadingHistoryStore extends Mock implements ReadingHistoryStore {}

class _MockSettingsStore extends Mock implements settings.SettingsStore {}

class _MockTranslationPipeline extends Mock implements TranslationPipeline {}

ChapterResult _buildChapterResult(
  int pageCount, {
  String chapterId = 'ch-1',
  String title = '第1话',
}) {
  return ChapterResult(
    chapter: Chapter(
      id: chapterId,
      mangaId: 'manga-1',
      title: title,
      images: List.generate(
        pageCount,
        (i) => ChapterImage(url: 'https://img.example.com/$i.jpg'),
      ),
    ),
  );
}

List<ChapterImage> _buildImages(int count) => List.generate(
  count,
  (i) => ChapterImage(url: 'https://img.example.com/$i.jpg'),
);

final Uint8List _onePixelPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY'
  '42YAAAAASUVORK5CYII=',
);

void main() {
  setUpAll(() {
    registerFallbackValue(const settings.AppSettings());
    registerFallbackValue(Uint8List(0));
    registerFallbackValue(
      const HistoryEntry(
        sourceId: '',
        mangaId: '',
        mangaTitle: '',
        coverUrl: '',
        chapterId: '',
        chapterTitle: '',
        page: 0,
        timestamp: '',
      ),
    );
  });

  late _MockMangaRepository repository;
  late _MockReadingHistoryStore historyStore;
  late _MockSettingsStore settingsStore;
  late _MockTranslationPipeline pipeline;
  late settings.AppSettings storedSettings;

  setUp(() {
    repository = _MockMangaRepository();
    historyStore = _MockReadingHistoryStore();
    settingsStore = _MockSettingsStore();
    pipeline = _MockTranslationPipeline();
    storedSettings = const settings.AppSettings(
      layoutMode: settings.LayoutMode.horizontal,
    );

    if (GetIt.instance.isRegistered<TranslationPipeline>()) {
      GetIt.instance.unregister<TranslationPipeline>();
    }
    GetIt.instance.registerSingleton<TranslationPipeline>(pipeline);

    when(() => settingsStore.load()).thenAnswer((_) async => storedSettings);
    when(() => settingsStore.save(any())).thenAnswer((invocation) async {
      storedSettings =
          invocation.positionalArguments.first as settings.AppSettings;
    });
    when(
      () => historyStore.markChapterRead(any(), any(), any()),
    ).thenAnswer((_) async {});
    when(
      () => historyStore.saveProgress(any(), any(), any(), any()),
    ).thenAnswer((_) async {});
    when(() => historyStore.addHistory(any())).thenAnswer((_) async {});
    when(() => historyStore.flush()).thenAnswer((_) async {});
  });

  tearDown(() {
    if (GetIt.instance.isRegistered<TranslationPipeline>()) {
      GetIt.instance.unregister<TranslationPipeline>();
    }
  });

  ReaderBloc createBloc({ReaderImageBytesLoader? loadImageBytes}) => ReaderBloc(
    repository: repository,
    readingHistoryStore: historyStore,
    settingsStore: settingsStore,
    translationPipeline: pipeline,
    loadImageBytes:
        loadImageBytes ??
        ({
          required ChapterImage image,
          String? sourceId,
          String? mangaId,
          String? chapterId,
          int? imageIndex,
        }) async => _onePixelPng,
  );

  group('ReaderState 双页与裁边字段及辅助方法', () {
    test('默认值、copyWith 与 Equatable props 正确生效', () {
      const initial = ReaderState();
      expect(initial.dualPageMode, settings.DualPageMode.single);
      expect(initial.dualPageCoverAlone, isTrue);
      expect(initial.cropBorders, isFalse);
      expect(initial.widePageIndices, isEmpty);

      final updated = initial.copyWith(
        dualPageMode: settings.DualPageMode.auto,
        dualPageCoverAlone: false,
        cropBorders: true,
        widePageIndices: const {2, 5},
      );

      expect(updated.dualPageMode, settings.DualPageMode.auto);
      expect(updated.dualPageCoverAlone, isFalse);
      expect(updated.cropBorders, isTrue);
      expect(updated.widePageIndices, equals({2, 5}));
      expect(updated, isNot(equals(initial)));
      expect(
        updated,
        equals(
          initial.copyWith(
            dualPageMode: settings.DualPageMode.auto,
            dualPageCoverAlone: false,
            cropBorders: true,
            widePageIndices: const {2, 5},
          ),
        ),
      );
    });

    test('isDualPageActiveFor 与 spreadsFor 按布局、模式、视口与宽页正确计算', () {
      final state = ReaderState(
        status: ReaderStatus.loaded,
        layoutMode: LayoutMode.horizontal,
        dualPageMode: settings.DualPageMode.auto,
        dualPageCoverAlone: true,
        images: _buildImages(5),
        totalPages: 5,
        widePageIndices: const {3},
      );

      // 宽屏横屏下激活双页
      expect(state.isDualPageActiveFor(const Size(1024, 768)), isTrue);
      // 竖屏或窄屏下不激活
      expect(state.isDualPageActiveFor(const Size(900, 1200)), isFalse);
      expect(state.isDualPageActiveFor(const Size(600, 400)), isFalse);

      // 条漫模式下即使强制双页也不激活
      final verticalDual = state.copyWith(
        layoutMode: LayoutMode.vertical,
        dualPageMode: settings.DualPageMode.dual,
      );
      expect(verticalDual.isDualPageActiveFor(const Size(1280, 800)), isFalse);

      // 5 页 + 封面单独 + 第 3 页宽图 -> [0], [1, 2], [3], [4]
      expect(
        state.spreadsFor(const Size(1024, 768)),
        equals(const [
          SpreadSlot.single(0),
          SpreadSlot.pair(1, 2),
          SpreadSlot.single(3),
          SpreadSlot.single(4),
        ]),
      );

      // 窄屏退回单页槽 [0], [1], [2], [3], [4]
      expect(
        state.spreadsFor(const Size(500, 800)),
        equals(const [
          SpreadSlot.single(0),
          SpreadSlot.single(1),
          SpreadSlot.single(2),
          SpreadSlot.single(3),
          SpreadSlot.single(4),
        ]),
      );
    });
  });

  group('ReaderBloc LoadChapter / RefreshChapter 与设置开关事件', () {
    test('LoadChapter 从 SettingsStore 读取双页与裁边配置并重置 widePageIndices', () async {
      storedSettings = const settings.AppSettings(
        dualPageMode: settings.DualPageMode.dual,
        dualPageCoverAlone: false,
        cropBorders: true,
      );
      when(
        () => repository.getChapterStream('src', 'manga-1', 'ch-1', 1),
      ).thenAnswer((_) => Stream.value(_buildChapterResult(6)));
      when(
        () => repository.getChapterStream('src', 'manga-1', 'ch-2', 1),
      ).thenAnswer(
        (_) => Stream.value(_buildChapterResult(4, chapterId: 'ch-2')),
      );

      final bloc = createBloc();
      addTearDown(bloc.close);

      bloc.add(
        const LoadChapter(
          sourceId: 'src',
          mangaId: 'manga-1',
          chapterId: 'ch-1',
        ),
      );
      await bloc.stream.firstWhere((s) => s.status == ReaderStatus.loaded);

      expect(bloc.state.dualPageMode, settings.DualPageMode.dual);
      expect(bloc.state.dualPageCoverAlone, isFalse);
      expect(bloc.state.cropBorders, isTrue);
      expect(bloc.state.widePageIndices, isEmpty);

      // 上报宽页后切换到新章节，widePageIndices 必须清空
      bloc.add(
        const ReportPageImageSize(pageIndex: 2, width: 1600, height: 1000),
      );
      await Future<void>.delayed(Duration.zero);
      expect(bloc.state.widePageIndices, equals({2}));

      bloc.add(
        const LoadChapter(
          sourceId: 'src',
          mangaId: 'manga-1',
          chapterId: 'ch-2',
        ),
      );
      await bloc.stream.firstWhere(
        (s) => s.chapterId == 'ch-2' && s.status == ReaderStatus.loaded,
      );
      expect(bloc.state.widePageIndices, isEmpty);
    });

    test('RefreshChapter 清空 widePageIndices 并重新加载当前章节', () async {
      when(
        () => repository.getChapterStream('src', 'manga-1', 'ch-1', 1),
      ).thenAnswer((_) => Stream.value(_buildChapterResult(4)));

      final bloc = createBloc();
      addTearDown(bloc.close);

      bloc.add(
        const LoadChapter(
          sourceId: 'src',
          mangaId: 'manga-1',
          chapterId: 'ch-1',
        ),
      );
      await bloc.stream.firstWhere((s) => s.status == ReaderStatus.loaded);

      bloc.add(
        const ReportPageImageSize(pageIndex: 1, width: 1800, height: 1200),
      );
      await Future<void>.delayed(Duration.zero);
      expect(bloc.state.widePageIndices, equals({1}));

      bloc.add(const RefreshChapter());
      await bloc.stream.firstWhere(
        (s) => s.status == ReaderStatus.loaded && s.widePageIndices.isEmpty,
      );
      expect(bloc.state.widePageIndices, isEmpty);
    });

    test(
      'ChangeDualPageMode / ToggleDualPageCoverAlone / ToggleCropBorders 立即更新状态并持久化',
      () async {
        final bloc = createBloc();
        addTearDown(bloc.close);
        await Future<void>.delayed(Duration.zero);

        bloc.add(const ChangeDualPageMode(settings.DualPageMode.auto));
        await Future<void>.delayed(Duration.zero);
        expect(bloc.state.dualPageMode, settings.DualPageMode.auto);
        expect(storedSettings.dualPageMode, settings.DualPageMode.auto);

        bloc.add(const ToggleDualPageCoverAlone());
        await Future<void>.delayed(Duration.zero);
        expect(bloc.state.dualPageCoverAlone, isFalse);
        expect(storedSettings.dualPageCoverAlone, isFalse);

        bloc.add(const ToggleCropBorders());
        await Future<void>.delayed(Duration.zero);
        expect(bloc.state.cropBorders, isTrue);
        expect(storedSettings.cropBorders, isTrue);
      },
    );
  });

  group('ReportPageImageSize 宽图判定与幂等去重', () {
    blocTest<ReaderBloc, ReaderState>(
      '仅在宽页集合成员变化时 emit，忽略非法尺寸、越界索引与重复上报',
      build: createBloc,
      seed: () => ReaderState(
        status: ReaderStatus.loaded,
        images: _buildImages(5),
        totalPages: 5,
      ),
      act: (bloc) {
        // 非法尺寸与越界索引：全部忽略
        bloc.add(
          const ReportPageImageSize(pageIndex: 0, width: 0, height: 1000),
        );
        bloc.add(
          const ReportPageImageSize(pageIndex: 0, width: 800, height: -10),
        );
        bloc.add(
          const ReportPageImageSize(pageIndex: -1, width: 1600, height: 1000),
        );
        bloc.add(
          const ReportPageImageSize(pageIndex: 5, width: 1600, height: 1000),
        );
        // 竖图（0.75 <= 1.15），原本不在集合中：忽略不 emit
        bloc.add(
          const ReportPageImageSize(pageIndex: 1, width: 900, height: 1200),
        );
        // 临界比例 1.15（不大于 1.15）：忽略不 emit
        bloc.add(
          const ReportPageImageSize(pageIndex: 1, width: 1150, height: 1000),
        );
        // 宽图（1.5 > 1.15）：加入集合 -> emit #1 ({2})
        bloc.add(
          const ReportPageImageSize(pageIndex: 2, width: 1500, height: 1000),
        );
        // 同一页再次上报宽图：幂等去重 -> 不 emit
        bloc.add(
          const ReportPageImageSize(pageIndex: 2, width: 1800, height: 1000),
        );
        // 原本被标为宽图的第 2 页修正为竖图：移出集合 -> emit #2 ({})
        bloc.add(
          const ReportPageImageSize(pageIndex: 2, width: 800, height: 1200),
        );
      },
      expect: () => [
        isA<ReaderState>().having(
          (s) => s.widePageIndices,
          'widePageIndices after adding page 2',
          equals({2}),
        ),
        isA<ReaderState>().having(
          (s) => s.widePageIndices,
          'widePageIndices after removing page 2',
          isEmpty,
        ),
      ],
    );
  });

  group('AutoPageTick 双页跨页步进', () {
    test('双页激活时按跨页槽主索引步进并在末跨页停止', () async {
      storedSettings = const settings.AppSettings(
        layoutMode: settings.LayoutMode.horizontal,
        dualPageMode: settings.DualPageMode.dual,
        dualPageCoverAlone: true,
      );
      when(
        () => repository.getChapterStream('src', 'manga-1', 'ch-1', 1),
      ).thenAnswer((_) => Stream.value(_buildChapterResult(6)));

      final bloc = createBloc();
      addTearDown(bloc.close);

      bloc.add(
        const LoadChapter(
          sourceId: 'src',
          mangaId: 'manga-1',
          chapterId: 'ch-1',
        ),
      );
      await bloc.stream.firstWhere((s) => s.status == ReaderStatus.loaded);
      bloc.add(const ReportViewportSize(Size(1024, 768)));
      await Future<void>.delayed(Duration.zero);

      // 6 页 + coverAlone: true -> 槽序列为 [0], [1, 2], [3, 4], [5]
      expect(bloc.state.currentPage, 0);

      bloc.add(const AutoPageTick());
      await Future<void>.delayed(Duration.zero);
      expect(bloc.state.currentPage, 1);

      bloc.add(const AutoPageTick());
      await Future<void>.delayed(Duration.zero);
      expect(bloc.state.currentPage, 3);

      bloc.add(const AutoPageTick());
      await Future<void>.delayed(Duration.zero);
      expect(bloc.state.currentPage, 5);

      // 已到末跨页，再次 tick 保持在 5
      bloc.add(const AutoPageTick());
      await Future<void>.delayed(Duration.zero);
      expect(bloc.state.currentPage, 5);
    });

    test('双页末跨页为成对两页 [4, 5] 时在左页 4 停止自动翻页且标记章节已读', () async {
      storedSettings = const settings.AppSettings(
        layoutMode: settings.LayoutMode.horizontal,
        dualPageMode: settings.DualPageMode.dual,
        dualPageCoverAlone: false,
      );
      when(
        () => repository.getChapterStream('src', 'manga-1', 'ch-1', 1),
      ).thenAnswer((_) => Stream.value(_buildChapterResult(6)));

      final bloc = createBloc();
      addTearDown(bloc.close);

      bloc.add(
        const LoadChapter(
          sourceId: 'src',
          mangaId: 'manga-1',
          chapterId: 'ch-1',
        ),
      );
      await bloc.stream.firstWhere((s) => s.status == ReaderStatus.loaded);
      bloc.add(const ReportViewportSize(Size(1024, 768)));
      await Future<void>.delayed(Duration.zero);

      // 6 页 + coverAlone: false -> [0, 1], [2, 3], [4, 5]
      bloc.add(const AutoPageTick());
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(bloc.state.currentPage, 2);

      bloc.add(const AutoPageTick());
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(bloc.state.currentPage, 4);

      // [4, 5] 已是最后一屏，再次 tick 不会跳到 5
      bloc.add(const AutoPageTick());
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(bloc.state.currentPage, 4);

      verify(
        () => historyStore.markChapterRead('src', 'manga-1', 'ch-1'),
      ).called(1);
    });
  });

  group('ReaderHistoryTracker 双页已读判定', () {
    test('双页同屏展示右页跨越阈值或末页时标记章节已读，单页同位置未达阈值不标记', () async {
      final trackerSingle = ReaderHistoryTracker(historyStore: historyStore);
      const baseState = ReaderState(
        status: ReaderStatus.loaded,
        sourceId: 'src',
        mangaId: 'manga-1',
        chapterId: 'ch-1',
        totalPages: 12,
      );
      const ResolvedChapterPage resolvedAt8 = (
        chapterId: 'ch-1',
        chapterTitle: '第1话',
        chapterIndex: 0,
        pageInChapter: 8,
        chapterTotalPages: 12,
      );

      // 单页在 page 8 / 12：(8+1)/12 = 0.75 < 0.8 且 8 < 10 -> 未读完
      trackerSingle.recordPageProgress(
        state: baseState,
        resolved: resolvedAt8,
        visiblePageCount: 1,
      );
      await trackerSingle.flush();
      verifyNever(() => historyStore.markChapterRead(any(), any(), any()));

      // 双页在 [8, 9] / 12：右页 9 -> (9+1)/12 = 0.833 >= 0.8 -> 标记已读，但进度保存左页 8
      final trackerDual = ReaderHistoryTracker(historyStore: historyStore);
      trackerDual.recordPageProgress(
        state: baseState,
        resolved: resolvedAt8,
        visiblePageCount: 2,
      );
      await trackerDual.flush();
      verify(
        () => historyStore.saveProgress('src', 'manga-1', 'ch-1', 8),
      ).called(2);
      verify(
        () => historyStore.markChapterRead('src', 'manga-1', 'ch-1'),
      ).called(1);
    });

    test('2 页短章节在双页无封面独占加载完成时立即标记已读，封面独占时初始不标记', () async {
      // 场景 1：2 页章节，coverAlone: true -> 初始只展示 [0]，不应立即标已读
      storedSettings = const settings.AppSettings(
        layoutMode: settings.LayoutMode.horizontal,
        dualPageMode: settings.DualPageMode.dual,
        dualPageCoverAlone: true,
      );
      when(
        () => repository.getChapterStream('src', 'manga-1', 'ch-short', 1),
      ).thenAnswer(
        (_) => Stream.value(_buildChapterResult(2, chapterId: 'ch-short')),
      );

      final bloc1 = createBloc();
      addTearDown(bloc1.close);
      bloc1.add(const ReportViewportSize(Size(1024, 768)));
      bloc1.add(
        const LoadChapter(
          sourceId: 'src',
          mangaId: 'manga-1',
          chapterId: 'ch-short',
        ),
      );
      await bloc1.stream.firstWhere((s) => s.status == ReaderStatus.loaded);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      verifyNever(
        () => historyStore.markChapterRead('src', 'manga-1', 'ch-short'),
      );

      // 场景 2：2 页章节，coverAlone: false -> 初始同屏展示 [0, 1]，立即标已读
      storedSettings = const settings.AppSettings(
        layoutMode: settings.LayoutMode.horizontal,
        dualPageMode: settings.DualPageMode.dual,
        dualPageCoverAlone: false,
      );
      final bloc2 = createBloc();
      addTearDown(bloc2.close);
      bloc2.add(const ReportViewportSize(Size(1024, 768)));
      bloc2.add(
        const LoadChapter(
          sourceId: 'src',
          mangaId: 'manga-1',
          chapterId: 'ch-short',
        ),
      );
      await bloc2.stream.firstWhere((s) => s.status == ReaderStatus.loaded);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      verify(
        () => historyStore.markChapterRead('src', 'manga-1', 'ch-short'),
      ).called(1);
    });
  });

  group('双页模式翻译协调', () {
    test('开启双页且开启章节翻译时，当前跨页的左右两页均加入翻译队列；翻页后新跨页两页也均被翻译', () async {
      storedSettings = const settings.AppSettings(
        layoutMode: settings.LayoutMode.horizontal,
        mangaTranslationEnabled: true,
        dualPageMode: settings.DualPageMode.dual,
        dualPageCoverAlone: false,
      );
      when(
        () => repository.getChapterStream('src', 'manga-1', 'ch-1', 1),
      ).thenAnswer((_) => Stream.value(_buildChapterResult(4)));
      when(
        () => pipeline.translatePage(any(), any(), any(), any(), any()),
      ).thenAnswer((invocation) async {
        final pageIdx = invocation.positionalArguments[3] as int;
        return PageTranslation(
          sourceId: 'src',
          mangaId: 'manga-1',
          chapterId: 'ch-1',
          pageIndex: pageIdx,
          regions: const [],
          translatedAt: 0,
        );
      });

      final requestedUrls = <String>[];
      final bloc = createBloc(
        loadImageBytes:
            ({
              required ChapterImage image,
              String? sourceId,
              String? mangaId,
              String? chapterId,
              int? imageIndex,
            }) async {
              requestedUrls.add(image.url);
              return _onePixelPng;
            },
      );
      addTearDown(bloc.close);

      bloc.add(const ReportViewportSize(Size(1024, 768)));
      bloc.add(
        const LoadChapter(
          sourceId: 'src',
          mangaId: 'manga-1',
          chapterId: 'ch-1',
        ),
      );
      await bloc.stream.firstWhere((s) => s.status == ReaderStatus.loaded);

      // 开启翻译：当前跨页 [0, 1] 的第 0 页和第 1 页都应完成翻译
      bloc.add(const TranslateChapterToggled(enabled: true));
      await bloc.stream.firstWhere(
        (s) =>
            s.pageTranslations[0]?.status == PageTranslationStatus.done &&
            s.pageTranslations[1]?.status == PageTranslationStatus.done,
      );
      expect(
        requestedUrls,
        containsAll([
          'https://img.example.com/0.jpg',
          'https://img.example.com/1.jpg',
        ]),
      );

      // 翻到下一跨页左页 2（跨页 [2, 3]）：第 2 页与右页第 3 页也应被加入队列完成翻译
      bloc.add(const PageChanged(2));
      await bloc.stream.firstWhere(
        (s) =>
            s.pageTranslations[2]?.status == PageTranslationStatus.done &&
            s.pageTranslations[3]?.status == PageTranslationStatus.done,
      );
      expect(
        requestedUrls,
        containsAll([
          'https://img.example.com/2.jpg',
          'https://img.example.com/3.jpg',
        ]),
      );
    });

    test('双页模式下 TranslatePageRequested 请求左页时一并入队同屏右页', () async {
      storedSettings = const settings.AppSettings(
        layoutMode: settings.LayoutMode.horizontal,
        mangaTranslationEnabled: true,
        dualPageMode: settings.DualPageMode.dual,
        dualPageCoverAlone: true,
      );
      when(
        () => repository.getChapterStream('src', 'manga-1', 'ch-1', 1),
      ).thenAnswer((_) => Stream.value(_buildChapterResult(5)));
      when(
        () => pipeline.translatePage(any(), any(), any(), any(), any()),
      ).thenAnswer((invocation) async {
        final pageIdx = invocation.positionalArguments[3] as int;
        return PageTranslation(
          sourceId: 'src',
          mangaId: 'manga-1',
          chapterId: 'ch-1',
          pageIndex: pageIdx,
          regions: const [],
          translatedAt: 0,
        );
      });

      final bloc = createBloc();
      addTearDown(bloc.close);

      bloc.add(const ReportViewportSize(Size(1024, 768)));
      bloc.add(
        const LoadChapter(
          sourceId: 'src',
          mangaId: 'manga-1',
          chapterId: 'ch-1',
        ),
      );
      await bloc.stream.firstWhere((s) => s.status == ReaderStatus.loaded);

      // 封面单独 -> [0], [1, 2], [3, 4]；先开启翻译（翻译 [0]），再请求 pageIndex: 1
      bloc.add(const TranslateChapterToggled(enabled: true));
      await bloc.stream.firstWhere(
        (s) => s.pageTranslations[0]?.status == PageTranslationStatus.done,
      );

      bloc.add(const TranslatePageRequested(pageIndex: 1));
      await bloc.stream.firstWhere(
        (s) =>
            s.pageTranslations[1]?.status == PageTranslationStatus.done &&
            s.pageTranslations[2]?.status == PageTranslationStatus.done,
      );
      expect(bloc.state.pageTranslations[1]?.status, PageTranslationStatus.done);
      expect(bloc.state.pageTranslations[2]?.status, PageTranslationStatus.done);
    });
  });
}
