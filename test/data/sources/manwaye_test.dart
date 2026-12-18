import 'dart:convert';

import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/sources/manwaye.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Manwaye source;

  setUp(() {
    source = Manwaye();
  });

  group('Manwaye metadata', () {
    test('uses current live domain www.manwacs.cc and requires proxy', () {
      expect(source.id, 'manwaye');
      expect(source.name, '漫蛙漫画');
      expect(source.href, 'https://www.manwacs.cc');
      expect(source.needsProxy, true);
      expect(source.isAdult, true);
      expect(source.transformsImageBytes, true);
      expect(source.defaultHeaders?['Referer'], 'https://www.manwacs.cc/');
    });
  });

  group('Manwaye request builders & parsers', () {
    test('prepareDiscoveryFetch posts JSON payload to www.manwacs.cc/api/cate/', () {
      final config = source.prepareDiscoveryFetch(2, {
        'sort': '3',
        'tag': '恋爱',
        'areaId': '2',
        'status': '0',
      });

      expect(config.url, 'https://www.manwacs.cc/api/cate/');
      expect(config.method, HttpMethod.post);
      expect(config.headers?['Content-Type'], 'application/json');

      final body = jsonDecode(config.body as String) as Map<String, dynamic>;
      expect(body['category'], 'comic');
      expect(body['sort'], 3);
      expect(body['page'], {'page': 2, 'pageSize': 36});
      expect(body['comic'], {
        'status': 0,
        'day': 0,
        'tag': '恋爱',
        'level': 0,
        'areaId': 2,
      });
    });

    test('parseDiscovery parses comic summaries from /api/cate/ payload', () {
      final list = source.parseDiscovery(jsonEncode({
        'code': 200,
        'data': {
          'total': 1,
          'list': [
            {
              'url': '/comic/43683',
              'title': '测试漫画',
              'pic': 'https://52.128.238.250:5367/uploads/cover.jpg',
              'author': 'SAVAN',
              'intro': '简介文本',
            },
          ],
        },
      }));

      expect(list, hasLength(1));
      expect(list.first.id, '43683');
      expect(list.first.title, '测试漫画');
      expect(list.first.author, 'SAVAN');
      expect(list.first.description, '简介文本');
    });

    test('prepareSearchFetch targets www.manwacs.cc/api/search', () {
      final config = source.prepareSearchFetch('海贼', 1, {'field': 'author'});

      expect(config.url, 'https://www.manwacs.cc/api/search');
      expect(config.method, HttpMethod.get);
      expect(config.queryParameters, {
        'type': 'mh',
        'page': 1,
        'pageSize': 20,
        'author': '海贼',
      });
    });

    test('prepareMangaInfoFetch and parseMangaInfo handle comic metadata', () {
      final config = source.prepareMangaInfoFetch('43683');
      expect(config.url, 'https://www.manwacs.cc/api/comic/43683');

      final detail = source.parseMangaInfo(
        jsonEncode({
          'code': 200,
          'data': {
            'id': 43683,
            'title': '测试漫画',
            'alias': '别名A',
            'cover': 'https://52.128.238.250:5367/uploads/cover.jpg',
            'intro': '简介内容',
            'author': 'SAVAN',
            'tags': '恋爱,少男',
            'status': 1,
            'cName': '第53话',
            'editTime': '2026-04-20',
          },
        }),
        '43683',
      );

      expect(detail.id, '43683');
      expect(detail.status, MangaStatus.completed);
      expect(detail.tags, ['恋爱', '少男']);
      expect(detail.altTitles, ['别名A']);
    });

    test('prepareChapterListFetch and parseChapterList build www.manwacs.cc hrefs', () {
      expect(
        source.prepareChapterListFetch('43683', 1)?.url,
        'https://www.manwacs.cc/api/comic/43683/chapters',
      );
      expect(source.prepareChapterListFetch('43683', 2), isNull);

      final result = source.parseChapterList(
        jsonEncode({
          'code': 200,
          'data': {
            'list': [
              {'id': 948893, 'title': '第1话', 'isVip': false},
              {'id': 948894, 'title': '第2话', 'isVip': true},
            ],
          },
        }),
        '43683',
      );

      expect(result.canLoadMore, false);
      expect(result.chapters, hasLength(2));
      expect(result.chapters[0].href, 'https://www.manwacs.cc/comic/43683/948893');
      expect(result.chapters[1].title, '第2话 🔒');
    });

    test('prepareChapterFetch and parseChapter handle images and pagination', () {
      final config = source.prepareChapterFetch('43683', '948893', 1);
      expect(config.url, 'https://www.manwacs.cc/api/comic/image/948893');
      expect(config.queryParameters?['image_source'], 'https://tu.mwzu.cc');

      final result = source.parseChapter(
        jsonEncode({
          'code': 200,
          'data': {
            'images': [
              {'url': 'https://tu.mwzu.cc/uploads/1.jpg'},
            ],
            'pagination': {
              'current_page': 1,
              'page_size': 100,
              'total': 120,
              'total_pages': 2,
            },
          },
        }),
        '43683',
        '948893',
        1,
      );

      expect(result.chapter.images, hasLength(1));
      expect(result.canLoadMore, true);
      expect(result.nextPage, 2);
    });
  });
}
