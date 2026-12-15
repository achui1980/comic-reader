import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:comic_reader/data/hongguo/hongguo_chapter.dart';
import 'package:comic_reader/data/hongguo/hongguo_client.dart';
import 'package:comic_reader/presentation/hongguo/hongguo_reader_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeClient implements HongguoClient {
  bool fail = false;
  int pageCount = 2;
  final requestedPages = <int>[];

  @override
  Future<HongguoChapter> loadChapter(String bookId, String chapterId) async {
    HongguoLocalClient.validateIds(bookId, chapterId);
    if (fail) throw const FormatException('章节暂不可读取（crypt_status=2）');
    return HongguoChapter.fromJson({
      'itemId': chapterId,
      'encrypt': true,
      'encrypt_key': '00112233445566778899aabbccddeeff',
      'picInfos': [
        for (var i = 0; i < pageCount; i++)
          {
            'picUrl': 'https://p3-novel1-sign.byteimg.com/$i',
            'width': 1,
            'height': 1,
          },
      ],
    }, chapterId);
  }

  @override
  Future<Uint8List> loadPage(HongguoChapter chapter, int index) async {
    requestedPages.add(index);
    return base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScL6WQAAAABJRU5ErkJggg==',
    );
  }
}

class DelayedPageClient extends FakeClient {
  final nextPage = Completer<Uint8List>();

  @override
  Future<Uint8List> loadPage(HongguoChapter chapter, int index) {
    if (index == 1 && !requestedPages.contains(1)) {
      requestedPages.add(index);
      return nextPage.future;
    }
    return super.loadPage(chapter, index);
  }
}

void main() {
  testWidgets('prefetches the next page and reuses an in-flight request', (
    tester,
  ) async {
    final client = DelayedPageClient();
    await tester.pumpWidget(
      MaterialApp(home: HongguoReaderScreen(client: client)),
    );
    await tester.enterText(find.byKey(const Key('hongguo-book-id')), '123');
    await tester.enterText(find.byKey(const Key('hongguo-chapter-id')), '456');
    await tester.tap(find.text('打开章节'));
    await tester.pump();
    await tester.pump();
    expect(find.text('第 1 / 2 页'), findsOneWidget);
    expect(client.requestedPages, [0, 1]);

    await tester.tap(find.text('下一页'));
    await tester.pump();
    expect(client.requestedPages, [0, 1]);
    client.nextPage.complete(
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScL6WQAAAABJRU5ErkJggg==',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('第 2 / 2 页'), findsOneWidget);
    await tester.tap(find.text('上一页'));
    await tester.pumpAndSettle();
    expect(find.text('第 1 / 2 页'), findsOneWidget);
    expect(client.requestedPages, [0, 1]);
  });

  testWidgets('retries a failed prefetch when the page is requested', (
    tester,
  ) async {
    final client = DelayedPageClient();
    await tester.pumpWidget(
      MaterialApp(home: HongguoReaderScreen(client: client)),
    );
    await tester.enterText(find.byKey(const Key('hongguo-book-id')), '123');
    await tester.enterText(find.byKey(const Key('hongguo-chapter-id')), '456');
    await tester.tap(find.text('打开章节'));
    await tester.pump();
    await tester.pump();
    client.nextPage.completeError(const FormatException('网络错误'));
    await tester.pump();
    await tester.tap(find.text('下一页'));
    await tester.pumpAndSettle();
    expect(find.text('第 2 / 2 页'), findsOneWidget);
    expect(client.requestedPages, [0, 1, 1]);
  });

  testWidgets('does not reuse cached pages after opening another chapter', (
    tester,
  ) async {
    final client = DelayedPageClient();
    await tester.pumpWidget(
      MaterialApp(home: HongguoReaderScreen(client: client)),
    );
    await tester.enterText(find.byKey(const Key('hongguo-book-id')), '123');
    await tester.enterText(find.byKey(const Key('hongguo-chapter-id')), '456');
    await tester.tap(find.text('打开章节'));
    await tester.pump();
    await tester.pump();
    await tester.enterText(find.byKey(const Key('hongguo-chapter-id')), '789');
    await tester.tap(find.text('打开章节'));
    await tester.pumpAndSettle();
    expect(client.requestedPages, [0, 1, 0, 1]);
    client.nextPage.completeError(const FormatException('旧章节请求失败'));
    await tester.pump();
    await tester.tap(find.text('下一页'));
    await tester.pumpAndSettle();
    expect(find.text('第 2 / 2 页'), findsOneWidget);
    expect(client.requestedPages, [0, 1, 0, 1]);
  });

  testWidgets('keeps the current image while flipping and prefetches two ahead', (
    tester,
  ) async {
    final client = DelayedPageClient()..pageCount = 4;
    await tester.pumpWidget(
      MaterialApp(home: HongguoReaderScreen(client: client)),
    );
    await tester.enterText(find.byKey(const Key('hongguo-book-id')), '123');
    await tester.enterText(find.byKey(const Key('hongguo-chapter-id')), '456');
    await tester.tap(find.text('打开章节'));
    await tester.pump();
    await tester.pump();
    expect(client.requestedPages, [0, 1, 2]);
    await tester.tap(find.text('下一页'));
    await tester.pump();
    expect(find.byType(Image), findsOneWidget);
    client.nextPage.complete(
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScL6WQAAAABJRU5ErkJggg==',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('第 2 / 4 页'), findsOneWidget);
    expect(client.requestedPages, [0, 1, 2, 3]);
  });

  testWidgets('loads an entered chapter and moves between pages', (
    tester,
  ) async {
    final client = FakeClient();
    await tester.pumpWidget(
      MaterialApp(home: HongguoReaderScreen(client: client)),
    );
    await tester.enterText(find.byKey(const Key('hongguo-book-id')), '123');
    await tester.enterText(find.byKey(const Key('hongguo-chapter-id')), '456');
    await tester.tap(find.text('打开章节'));
    await tester.pumpAndSettle();
    expect(find.text('第 1 / 2 页'), findsOneWidget);
    await tester.tap(find.text('下一页'));
    await tester.pumpAndSettle();
    expect(find.text('第 2 / 2 页'), findsOneWidget);
    expect(client.requestedPages, [0, 1]);
  });

  testWidgets('shows source errors instead of a success screen', (
    tester,
  ) async {
    final client = FakeClient()..fail = true;
    await tester.pumpWidget(
      MaterialApp(home: HongguoReaderScreen(client: client)),
    );
    await tester.enterText(find.byKey(const Key('hongguo-book-id')), '123');
    await tester.enterText(find.byKey(const Key('hongguo-chapter-id')), '456');
    await tester.tap(find.text('打开章节'));
    await tester.pumpAndSettle();
    expect(find.textContaining('crypt_status=2'), findsOneWidget);
    expect(find.textContaining('第 1 /'), findsNothing);
  });
}
