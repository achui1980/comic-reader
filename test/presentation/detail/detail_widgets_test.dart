import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/presentation/detail/bloc/download_state.dart';
import 'package:comic_reader/presentation/detail/widgets/chapter_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _wrap(Widget child) {
  return MaterialApp(
    home: Scaffold(
      body: Center(
        child: SizedBox(width: 200, height: 64, child: child),
      ),
    ),
  );
}

void main() {
  group('ChapterTile', () {
    const baseChapter = ChapterItem(
      id: 'ch-1',
      mangaId: 'manga-1',
      title: '第1话 初遇',
      href: '/ch/1',
    );

    testWidgets('renders title and fires onTap and onLongPress callbacks', (
      tester,
    ) async {
      var tapCount = 0;
      var longPressCount = 0;

      await tester.pumpWidget(
        _wrap(
          ChapterTile(
            chapter: baseChapter,
            downloadStatus: ChapterDownloadStatus.none,
            onTap: () => tapCount++,
            onLongPress: () => longPressCount++,
          ),
        ),
      );

      expect(find.text('第1话 初遇'), findsOneWidget);
      expect(find.text('VIP'), findsNothing);

      await tester.tap(find.byType(ChapterTile));
      await tester.pump();
      expect(tapCount, 1);

      await tester.longPress(find.byType(ChapterTile));
      await tester.pump();
      expect(longPressCount, 1);
    });

    testWidgets('renders read indicator dot and muted style when isRead', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(
          ChapterTile(
            chapter: baseChapter,
            downloadStatus: ChapterDownloadStatus.none,
            isRead: false,
            onTap: () {},
            onLongPress: () {},
          ),
        ),
      );

      Finder readDotFinder() => find.byWidgetPredicate(
        (w) =>
            w is Container &&
            w.decoration is BoxDecoration &&
            (w.decoration as BoxDecoration).shape == BoxShape.circle,
      );

      expect(readDotFinder(), findsNothing);

      await tester.pumpWidget(
        _wrap(
          ChapterTile(
            chapter: baseChapter,
            downloadStatus: ChapterDownloadStatus.none,
            isRead: true,
            onTap: () {},
            onLongPress: () {},
          ),
        ),
      );

      expect(readDotFinder(), findsOneWidget);
      final titleText = tester.widget<Text>(find.text('第1话 初遇'));
      expect(titleText.style?.color, isNotNull);
    });

    testWidgets('renders VIP lock badge and updateTime when present', (
      tester,
    ) async {
      const lockedChapter = ChapterItem(
        id: 'ch-2',
        mangaId: 'manga-1',
        title: '第2话 付费篇',
        href: '/ch/2',
        updateTime: '2026-05-01',
        isLocked: true,
      );

      await tester.pumpWidget(
        _wrap(
          ChapterTile(
            chapter: lockedChapter,
            downloadStatus: ChapterDownloadStatus.none,
            onTap: () {},
            onLongPress: () {},
          ),
        ),
      );

      expect(find.text('VIP'), findsOneWidget);
      expect(find.byIcon(Icons.lock_rounded), findsOneWidget);
      expect(find.text('2026-05-01'), findsOneWidget);
    });

    testWidgets('renders expected indicator for each ChapterDownloadStatus', (
      tester,
    ) async {
      Future<void> pumpStatus(
        ChapterDownloadStatus status, {
        int? progress,
        int? total,
      }) async {
        await tester.pumpWidget(
          _wrap(
            ChapterTile(
              chapter: baseChapter,
              downloadStatus: status,
              progress: progress,
              total: total,
              onTap: () {},
              onLongPress: () {},
            ),
          ),
        );
      }

      await pumpStatus(ChapterDownloadStatus.none);
      expect(find.byIcon(Icons.check_circle), findsNothing);
      expect(find.byIcon(Icons.hourglass_empty), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);

      await pumpStatus(ChapterDownloadStatus.failed);
      expect(find.byIcon(Icons.error_outline), findsNothing);

      await pumpStatus(ChapterDownloadStatus.queued);
      expect(find.byIcon(Icons.hourglass_empty), findsOneWidget);

      await pumpStatus(
        ChapterDownloadStatus.downloading,
        progress: 3,
        total: 10,
      );
      final indicator = tester.widget<CircularProgressIndicator>(
        find.byType(CircularProgressIndicator),
      );
      expect(indicator.value, closeTo(0.3, 1e-6));

      await pumpStatus(ChapterDownloadStatus.cached);
      expect(find.byIcon(Icons.check_circle), findsOneWidget);

      await pumpStatus(ChapterDownloadStatus.paused);
      expect(find.byIcon(Icons.pause_circle_outline), findsOneWidget);

      await pumpStatus(ChapterDownloadStatus.partiallyFailed);
      expect(find.byIcon(Icons.error_outline), findsOneWidget);
    });
  });

  group('MangaStatusBadge', () {
    testWidgets('renders status labels for ongoing, completed, and unknown', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(const MangaStatusBadge(status: MangaStatus.ongoing)),
      );
      expect(find.text('连载中'), findsOneWidget);

      await tester.pumpWidget(
        _wrap(const MangaStatusBadge(status: MangaStatus.completed)),
      );
      expect(find.text('已完结'), findsOneWidget);

      await tester.pumpWidget(
        _wrap(const MangaStatusBadge(status: MangaStatus.unknown)),
      );
      expect(find.text('未知'), findsOneWidget);
    });
  });
}
