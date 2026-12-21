import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:comic_reader/data/local/category_store.dart';
import 'package:comic_reader/data/local/download_manager.dart';
import 'package:comic_reader/data/local/favorites_store.dart';
import 'package:comic_reader/data/local/library_update_service.dart';
import 'package:comic_reader/data/local/reading_history_store.dart';
import 'package:comic_reader/data/local/update_store.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/domain/repositories/manga_repository.dart';
import 'package:comic_reader/presentation/home/bloc/home_cubit.dart';
import 'package:comic_reader/presentation/home/bloc/home_state.dart';
import 'package:comic_reader/presentation/home/widgets/shelf_category_dialogs.dart';
import 'package:comic_reader/presentation/home/widgets/shelf_manga_card.dart';
import 'package:comic_reader/presentation/home/widgets/shelf_sort_filter_sheet.dart';

class _MockFavoritesStore extends Mock implements FavoritesStore {}

class _MockUpdateStore extends Mock implements UpdateStore {}

class _MockCategoryStore extends Mock implements CategoryStore {}

class _MockLibraryUpdateService extends Mock implements LibraryUpdateService {}

class _MockReadingHistoryStore extends Mock implements ReadingHistoryStore {}

class _MockDownloadManager extends Mock implements DownloadManager {}

class _MockMangaRepository extends Mock implements MangaRepository {}

void main() {
  const sampleManga = MangaSummary(
    id: 'm1',
    sourceId: 's1',
    title: 'Sample Manga',
    coverUrl: '',
  );

  Widget wrapCard(Widget child) {
    return MaterialApp(
      home: Scaffold(body: SizedBox(width: 160, height: 240, child: child)),
    );
  }

  group('ShelfMangaCard', () {
    testWidgets('未读数角标：展示准确数字、99+ 封顶、NEW 降级角标及无角标状态', (tester) async {
      await tester.pumpWidget(
        wrapCard(
          const ShelfMangaCard(
            manga: sampleManga,
            unreadCount: 7,
            sourceName: '拷贝',
          ),
        ),
      );
      expect(find.byKey(const ValueKey('badge_s1_m1')), findsOneWidget);
      expect(find.text('7'), findsOneWidget);
      expect(find.text('拷贝'), findsOneWidget);

      await tester.pumpWidget(
        wrapCard(
          const ShelfMangaCard(
            manga: sampleManga,
            unreadCount: 120,
            hasNewUpdate: true,
          ),
        ),
      );
      expect(find.text('99+'), findsOneWidget);
      expect(find.text('拷贝'), findsNothing);

      await tester.pumpWidget(
        wrapCard(const ShelfMangaCard(manga: sampleManga, hasNewUpdate: true)),
      );
      expect(find.text('NEW'), findsOneWidget);

      await tester.pumpWidget(
        wrapCard(
          const ShelfMangaCard(
            manga: sampleManga,
            unreadCount: 0,
            hasNewUpdate: false,
          ),
        ),
      );
      expect(find.byKey(const ValueKey('badge_s1_m1')), findsNothing);
    });

    testWidgets('多选状态：切换勾选圆圈与下载按钮显隐', (tester) async {
      await tester.pumpWidget(
        wrapCard(
          const ShelfMangaCard(
            manga: sampleManga,
            isSelecting: false,
            isSelected: false,
          ),
        ),
      );
      expect(find.byIcon(Icons.download), findsOneWidget);
      expect(find.byIcon(Icons.check), findsNothing);

      await tester.pumpWidget(
        wrapCard(
          const ShelfMangaCard(
            manga: sampleManga,
            isSelecting: true,
            isSelected: false,
          ),
        ),
      );
      expect(find.byIcon(Icons.download), findsNothing);
      expect(find.byIcon(Icons.check), findsNothing);

      await tester.pumpWidget(
        wrapCard(
          const ShelfMangaCard(
            manga: sampleManga,
            isSelecting: true,
            isSelected: true,
          ),
        ),
      );
      expect(find.byIcon(Icons.download), findsNothing);
      expect(find.byIcon(Icons.check), findsOneWidget);
    });

    testWidgets('交互回调：点击、长按与单本下载按钮分别触发对应回调', (tester) async {
      var tapCount = 0;
      var longPressCount = 0;
      var downloadCount = 0;

      await tester.pumpWidget(
        wrapCard(
          ShelfMangaCard(
            manga: sampleManga,
            onTap: () => tapCount++,
            onLongPress: () => longPressCount++,
            onDownloadTap: () => downloadCount++,
          ),
        ),
      );

      await tester.tap(find.text('Sample Manga'));
      await tester.pump();
      expect(tapCount, 1);

      await tester.longPress(find.text('Sample Manga'));
      await tester.pump();
      expect(longPressCount, 1);

      await tester.tap(find.byIcon(Icons.download));
      await tester.pump();
      expect(downloadCount, 1);
    });
  });

  group('ShelfSortFilterSheet & Category Dialogs', () {
    late _MockFavoritesStore favoritesStore;
    late _MockUpdateStore updateStore;
    late _MockCategoryStore categoryStore;
    late _MockLibraryUpdateService libraryUpdateService;
    late _MockReadingHistoryStore historyStore;
    late _MockDownloadManager downloadManager;
    late _MockMangaRepository repository;
    late HomeCubit cubit;

    setUp(() {
      favoritesStore = _MockFavoritesStore();
      updateStore = _MockUpdateStore();
      categoryStore = _MockCategoryStore();
      libraryUpdateService = _MockLibraryUpdateService();
      historyStore = _MockReadingHistoryStore();
      downloadManager = _MockDownloadManager();
      repository = _MockMangaRepository();

      when(
        () => favoritesStore.getAll(),
      ).thenAnswer((_) async => [sampleManga]);
      when(
        () => favoritesStore.getCategoryMap(),
      ).thenAnswer((_) async => <String, List<String>>{});
      when(() => favoritesStore.getShelfPrefs()).thenAnswer((_) async => null);
      when(() => favoritesStore.saveShelfPrefs(any())).thenAnswer((_) async {});
      when(
        () => updateStore.getAllUpdated(),
      ).thenAnswer((_) async => <String>{});
      when(() => categoryStore.getAll()).thenAnswer((_) async => <Category>[]);
      when(() => historyStore.getHistory()).thenAnswer((_) async => []);

      cubit = HomeCubit(
        favoritesStore: favoritesStore,
        updateStore: updateStore,
        categoryStore: categoryStore,
        libraryUpdateService: libraryUpdateService,
        repository: repository,
        historyStore: historyStore,
        downloadManager: downloadManager,
      );
    });

    tearDown(() async {
      await cubit.close();
    });

    testWidgets('ShelfSortFilterSheet 支持搜索、快捷筛选、排序切换与一键重置', (tester) async {
      await cubit.loadFavorites();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ShelfSortFilterSheet(cubit: cubit)),
        ),
      );

      final resetBtnInitial = tester.widget<TextButton>(
        find.widgetWithText(TextButton, '一键重置'),
      );
      expect(resetBtnInitial.onPressed, isNull);

      await tester.enterText(find.byType(TextField), 'Sample');
      await tester.pump();
      expect(cubit.state.searchQuery, 'Sample');
      expect(find.byIcon(Icons.clear), findsOneWidget);

      await tester.tap(find.text('仅看未读'));
      await tester.pump();
      expect(cubit.state.filterUnreadOnly, isTrue);

      await tester.tap(find.text('仅看有新更新'));
      await tester.pump();
      expect(cubit.state.filterUpdatedOnly, isTrue);

      await tester.tap(find.text('书名 A-Z'));
      await tester.pump();
      expect(cubit.state.sortMode, ShelfSortMode.titleAsc);

      await tester.tap(find.text('一键重置'));
      await tester.pump();

      expect(cubit.state.searchQuery, isEmpty);
      expect(cubit.state.filterUnreadOnly, isFalse);
      expect(cubit.state.filterUpdatedOnly, isFalse);
      expect(cubit.state.sortMode, ShelfSortMode.addedOrder);
    });

    testWidgets('分类对话框：空分类时提示添加分类，分类管理支持展示空状态', (tester) async {
      await cubit.loadFavorites();

      await tester.pumpWidget(
        BlocProvider.value(
          value: cubit,
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => Column(
                  children: [
                    ElevatedButton(
                      onPressed: () => showShelfCategoryManager(context),
                      child: const Text('打开分类管理'),
                    ),
                    ElevatedButton(
                      onPressed: () =>
                          showSetMangaCategoriesDialog(context, cubit.state),
                      child: const Text('打开设置分类'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开设置分类'));
      await tester.pump();
      expect(find.text('请先在“分类管理”中添加分类'), findsOneWidget);

      await tester.tap(find.text('打开分类管理'));
      await tester.pumpAndSettle();
      expect(find.text('暂无分类，点击下方按钮添加'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
    });
  });
}
