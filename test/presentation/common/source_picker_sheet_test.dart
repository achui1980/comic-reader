import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/sources/manga_source.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/presentation/common/source_picker_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _TestSource extends MangaSource {
  @override
  final String id;

  @override
  final String name;

  @override
  final String? description;

  @override
  final bool needsProxy;

  @override
  final bool requiresLogin;

  final bool _authenticated;

  _TestSource({
    required this.id,
    required this.name,
    this.description = '测试漫画源简介',
    this.needsProxy = false,
    this.requiresLogin = false,
    bool authenticated = false,
  }) : _authenticated = authenticated;

  @override
  bool get isAuthenticated => _authenticated;

  @override
  String get shortName => name;

  @override
  double get score => 5;

  @override
  String? get href => null;

  @override
  FetchConfig prepareDiscoveryFetch(int page, Map<String, String> filters) =>
      throw UnimplementedError();

  @override
  List<MangaSummary> parseDiscovery(dynamic data) => throw UnimplementedError();

  @override
  FetchConfig prepareSearchFetch(
    String keyword,
    int page,
    Map<String, String> filters,
  ) =>
      throw UnimplementedError();

  @override
  List<MangaSummary> parseSearch(dynamic data) => throw UnimplementedError();

  @override
  FetchConfig prepareMangaInfoFetch(String mangaId) =>
      throw UnimplementedError();

  @override
  MangaDetail parseMangaInfo(dynamic data, String mangaId) =>
      throw UnimplementedError();

  @override
  FetchConfig? prepareChapterListFetch(String mangaId, int page) => null;

  @override
  ChapterListResult parseChapterList(dynamic data, String mangaId) =>
      throw UnimplementedError();

  @override
  FetchConfig prepareChapterFetch(
    String mangaId,
    String chapterId,
    int page, {
    dynamic extra,
  }) =>
      throw UnimplementedError();

  @override
  ChapterResult parseChapter(
    dynamic data,
    String mangaId,
    String chapterId,
    int page,
  ) =>
      throw UnimplementedError();
}

void main() {
  List<_TestSource> buildSources(int count) => List.generate(
        count,
        (i) => _TestSource(id: 's$i', name: '漫画源 $i'),
      );

  testWidgets('打开漫画源选择器时直接滚动定位到当前选中的漫画源并居中高亮展示', (tester) async {
    final sources = buildSources(35);
    MangaSource? result;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                result = await showSourcePickerSheet(
                  context: context,
                  sources: sources,
                  selectedSourceId: 's22',
                );
              },
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    // 无需手动滚动，第 22 项已经在可视区域内且首项已被滚出顶部
    expect(find.text('漫画源 0'), findsNothing);
    expect(find.text('漫画源 22'), findsOneWidget);

    // 验证当前项被标记为 selected 且展示勾选图标
    final selectedTile = tester.widget<ListTile>(
      find.ancestor(
        of: find.text('漫画源 22'),
        matching: find.byType(ListTile),
      ),
    );
    expect(selectedTile.selected, isTrue);
    expect(
      find.descendant(
        of: find.widgetWithText(ListTile, '漫画源 22'),
        matching: find.byIcon(Icons.check),
      ),
      findsOneWidget,
    );

    // 验证当前项大致位于弹窗垂直中心附近
    final sheetRect = tester.getRect(find.byType(BottomSheet));
    final tileRect = tester.getRect(find.widgetWithText(ListTile, '漫画源 22'));
    expect((tileRect.center.dy - sheetRect.center.dy).abs(), lessThan(40));

    // 点击相邻的漫画源 23 可直接选中并返回
    await tester.tap(find.text('漫画源 23'));
    await tester.pumpAndSettle();
    expect(result?.id, 's23');
  });

  testWidgets('选中首项、末项或少量漫画源时滚动边界安全且不留多余空白', (tester) async {
    final manySources = buildSources(30);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Column(
              children: [
                ElevatedButton(
                  onPressed: () => showSourcePickerSheet(
                    context: context,
                    sources: manySources,
                    selectedSourceId: 's29',
                  ),
                  child: const Text('末项'),
                ),
                ElevatedButton(
                  onPressed: () => showSourcePickerSheet(
                    context: context,
                    sources: buildSources(2),
                    selectedSourceId: 's1',
                  ),
                  child: const Text('短列表'),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    // 末项直接可见，不会越界
    await tester.tap(find.text('末项'));
    await tester.pumpAndSettle();
    expect(find.text('漫画源 29'), findsOneWidget);
    expect(find.text('漫画源 0'), findsNothing);

    // 关闭弹窗
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    // 短列表自适应高度，两项同时可见
    await tester.tap(find.text('短列表'));
    await tester.pumpAndSettle();
    expect(find.text('漫画源 0'), findsOneWidget);
    expect(find.text('漫画源 1'), findsOneWidget);
    final shortSheetRect = tester.getRect(find.byType(BottomSheet));
    expect(shortSheetRect.height, lessThan(200));
  });

  testWidgets('展示代理与未登录状态图标并处理空简介', (tester) async {
    final sources = [
      _TestSource(
        id: 'proxy_src',
        name: '代理源',
        description: '',
        needsProxy: true,
      ),
      _TestSource(
        id: 'login_src',
        name: '需登录源',
        requiresLogin: true,
        authenticated: false,
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showSourcePickerSheet(
                context: context,
                sources: sources,
                selectedSourceId: 'proxy_src',
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.vpn_lock), findsOneWidget);
    expect(find.byIcon(Icons.login), findsOneWidget);
    expect(find.byIcon(Icons.check), findsOneWidget);
  });
}
