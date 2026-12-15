import 'dart:io';

import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/hongguo/hongguo_client.dart';
import 'package:comic_reader/data/sources/hongguo_manga.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;

void main() {
  test(
    'loads the available directory for 最后一个阴阳先生',
    () async {
      const bookId = '7120521810789010445';
      final source = HongguoManga();
      final client = HongguoLocalClient(
        proxyAddress: Platform.environment['HONGGUO_PROXY'] ?? '127.0.0.1:2222',
        registerKey: () async => throw StateError('实时测试不执行密钥注册'),
      );
      Uri uriFor(FetchConfig config) => Uri.parse(config.url).replace(
            queryParameters: config.queryParameters
                ?.map((key, value) => MapEntry(key, value.toString())),
          );
      final detail = await client.loadJson(uriFor(source.prepareMangaInfoFetch(bookId)));
      final data = detail['data'] as Map;
      expect(data['book_name'], '最后一个阴阳先生');
      final response = await client.loadJson(
        uriFor(source.prepareChapterListFetch(bookId, 1)!),
      );
      final chapters = source.parseChapterList(response, bookId).chapters;
      expect(chapters.length, greaterThan(3));
      expect(chapters.length,
          ((response['data'] as Map)['item_data_list'] as List).length);
      expect(chapters.map((chapter) => chapter.id),
          contains(data['first_chapter_item_id'].toString()));
      expect(chapters.map((chapter) => chapter.id),
          contains(data['last_chapter_item_id'].toString()));
    },
    skip: Platform.environment['HONGGUO_LIVE_DIRECTORY'] != '1',
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'opens the known chapter and authenticates its first image',
    () async {
      final client = HongguoLocalClient(
        proxyAddress: Platform.environment['HONGGUO_PROXY'] ?? '127.0.0.1:2222',
        registerKey: () async => throw StateError('实时测试不执行密钥注册'),
      );
      final chapter = await client.loadChapter(
        '7012224788982664228',
        '7012259784548155917',
      );
      expect(chapter.pages, isNotEmpty);
      final bytes = await client.loadPage(chapter, 0);
      final decoded = image.decodeImage(bytes);
      expect(decoded, isNotNull);
      expect(decoded!.width, chapter.pages.first.width);
      expect(decoded.height, chapter.pages.first.height);
    },
    skip: Platform.environment['HONGGUO_LIVE'] != '1',
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
