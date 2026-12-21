import 'package:comic_reader/presentation/search/widgets/aggregate_results.dart';
import 'package:comic_reader/presentation/search/widgets/search_controls.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SearchHistoryPanel', () {
    testWidgets('展示历史词条并触发选择、单条删除与清空回调', (tester) async {
      String? selected;
      String? deleted;
      var cleared = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SearchHistoryPanel(
              history: const ['海贼王', '火影忍者'],
              onSelect: (q) => selected = q,
              onDelete: (q) => deleted = q,
              onClear: () => cleared = true,
            ),
          ),
        ),
      );

      expect(find.text('最近搜索'), findsOneWidget);
      expect(find.text('清空'), findsOneWidget);
      expect(find.widgetWithText(InputChip, '海贼王'), findsOneWidget);
      expect(find.widgetWithText(InputChip, '火影忍者'), findsOneWidget);

      await tester.tap(find.widgetWithText(InputChip, '海贼王'));
      await tester.pump();
      expect(selected, '海贼王');

      final deleteIcon = find.descendant(
        of: find.widgetWithText(InputChip, '火影忍者'),
        matching: find.byIcon(Icons.close),
      );
      await tester.tap(deleteIcon);
      await tester.pump();
      expect(deleted, '火影忍者');

      await tester.tap(find.text('清空'));
      await tester.pump();
      expect(cleared, isTrue);
    });
  });

  group('AggregateStatusBanner', () {
    testWidgets('totalSourcesCount <= 0 时不渲染任何内容', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AggregateStatusBanner(
              completedSourcesCount: 0,
              totalSourcesCount: 0,
              failedSourcesCount: 0,
              isSearching: false,
              groupByWork: true,
              onToggleView: () {},
            ),
          ),
        ),
      );

      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.textContaining('已搜索'), findsNothing);
      expect(find.text('按源查看'), findsNothing);
    });

    testWidgets('搜索进行中展示细进度条、加载圈与进度文案', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AggregateStatusBanner(
              completedSourcesCount: 2,
              totalSourcesCount: 5,
              failedSourcesCount: 0,
              isSearching: true,
              groupByWork: true,
              onToggleView: () {},
            ),
          ),
        ),
      );

      final bar = tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      expect(bar.value, closeTo(0.4, 0.001));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('已完成 2 / 5 个源...'), findsOneWidget);
      expect(find.text('按源查看'), findsOneWidget);
    });

    testWidgets('搜索完成后收起进度条，区分成功汇总与失败汇总并支持视图切换', (tester) async {
      var toggled = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AggregateStatusBanner(
              completedSourcesCount: 4,
              totalSourcesCount: 4,
              failedSourcesCount: 1,
              isSearching: false,
              groupByWork: false,
              onToggleView: () => toggled++,
            ),
          ),
        ),
      );

      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('已搜索 4 个源（1 个超时/失败）'), findsOneWidget);
      expect(find.text('按作品聚合'), findsOneWidget);

      await tester.tap(find.text('按作品聚合'));
      await tester.pump();
      expect(toggled, 1);
    });
  });
}
