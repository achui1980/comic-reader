import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/sources/zaimanhua.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Zaimanhua source;

  setUp(() {
    source = Zaimanhua();
  });

  group('Zaimanhua metadata', () {
    test('exposes stable identity, adult/proxy flags, and headers', () {
      expect(source.id, 'zaimanhua');
      expect(source.name, '再漫画');
      expect(source.shortName, 'ZMH');
      expect(source.href, 'https://www.zaimanhua.com');
      expect(source.isAdult, isTrue);
      expect(source.needsProxy, isFalse);
      expect(source.needsCloudflare, isFalse);
      expect(source.defaultHeaders?['Platform'], 'pc');
      expect(source.defaultHeaders?['Referer'], 'https://www.zaimanhua.com/');
    });

    test('exposes audience, status, and sort discovery filters', () {
      expect(
        source.discoveryFilters.map((f) => f.name).toList(),
        ['audience', 'status', 'sort'],
      );
      for (final filter in source.discoveryFilters) {
        expect(filter.defaultValue, '0');
        expect(filter.choices, isNotEmpty);
      }
    });
  });

  group('Zaimanhua discovery', () {
    test('prepareDiscoveryFetch sets common params and empty firstLetter default',
        () {
      final config = source.prepareDiscoveryFetch(1, {});

      expect(config.url, 'https://v4api.zaimanhua.com/api/v1/comic1/filter');
      expect(config.method, HttpMethod.get);
      expect(config.headers?['Referer'], 'https://www.zaimanhua.com/');
      expect(config.queryParameters?['channel'], 'pc');
      expect(config.queryParameters?['app_name'], 'zmh');
      expect(config.queryParameters?['version'], '1.0.0');
      expect(config.queryParameters?['timestamp'], isNotEmpty);
      expect(config.queryParameters?['status'], '0');
      expect(config.queryParameters?['audience'], '0');
      expect(config.queryParameters?['sort'], '0');
      expect(config.queryParameters?['firstLetter'], '');
      expect(config.queryParameters?['page'], '1');
    });

    test('prepareDiscoveryFetch forwards pagination and filter values', () {
      final config = source.prepareDiscoveryFetch(3, {
        'audience': '3262',
        'status': '1',
        'sort': '1',
        'theme': '8',
        'firstLetter': 'Z',
      });

      expect(config.queryParameters?['audience'], '3262');
      expect(config.queryParameters?['status'], '1');
      expect(config.queryParameters?['sort'], '1');
      expect(config.queryParameters?['theme'], '8');
      expect(config.queryParameters?['firstLetter'], 'Z');
      expect(config.queryParameters?['page'], '3');
    });

    test('parseDiscovery maps comicList entries and author formats', () {
      final list = source.parseDiscovery({
        'errno': 0,
        'errmsg': '',
        'data': {
          'comicList': [
            {
              'id': 54321,
              'comic_py': 'zangsongdefulilian',
              'name': '葬送的芙莉莲',
              'cover': 'https://images.zaimanhua.com/cover/frieren.jpg',
              'authors': [
                {'name': '山田钟人'},
                {'name': '阿部司'},
              ],
              'last_update_chapter_name': '第140话',
            },
            {
              'id': 99999,
              'name': '备用ID作品',
              'cover': 'https://images.zaimanhua.com/cover/99999.jpg',
              'authors': '单独作者',
            },
          ],
        },
      });

      expect(list, hasLength(2));
      expect(list[0].id, 'zangsongdefulilian');
      expect(list[0].sourceId, 'zaimanhua');
      expect(list[0].title, '葬送的芙莉莲');
      expect(list[0].coverUrl, 'https://images.zaimanhua.com/cover/frieren.jpg');
      expect(list[0].author, '山田钟人, 阿部司');
      expect(list[0].latestChapter, '第140话');
      expect(list[0].headers?['Referer'], 'https://www.zaimanhua.com/');

      expect(list[1].id, '99999');
      expect(list[1].author, '单独作者');
    });

    test('parseDiscovery returns empty on non-zero errno or missing comicList',
        () {
      expect(source.parseDiscovery({'errno': 1, 'errmsg': 'error'}), isEmpty);
      expect(
        source.parseDiscovery({
          'errno': 0,
          'data': {'comicList': null},
        }),
        isEmpty,
      );
    });
  });

  group('Zaimanhua search', () {
    test('prepareSearchFetch targets /app/v1/search/index with keyword and page',
        () {
      final config = source.prepareSearchFetch('芙莉莲', 2, {});

      expect(config.url, 'https://v4api.zaimanhua.com/app/v1/search/index');
      expect(config.method, HttpMethod.get);
      expect(config.queryParameters?['keyword'], '芙莉莲');
      expect(config.queryParameters?['page'], '2');
      expect(config.queryParameters?['size'], '20');
      expect(config.queryParameters?['source'], '');
    });

    test('parseSearch maps search list items and handles error responses', () {
      final results = source.parseSearch({
        'errno': 0,
        'data': {
          'list': [
            {
              'id': 54321,
              'comic_py': 'zangsongdefulilian',
              'title': '葬送的芙莉莲',
              'cover': 'https://images.zaimanhua.com/cover/frieren.jpg',
              'authors': '山田钟人',
              'last_name': '第140话',
            },
          ],
        },
      });

      expect(results, hasLength(1));
      expect(results.single.id, 'zangsongdefulilian');
      expect(results.single.title, '葬送的芙莉莲');
      expect(results.single.author, '山田钟人');
      expect(results.single.latestChapter, '第140话');

      expect(source.parseSearch({'errno': 500}), isEmpty);
      expect(
        source.parseSearch({
          'errno': 0,
          'data': {'list': null},
        }),
        isEmpty,
      );
    });
  });

  group('Zaimanhua manga info & chapter list', () {
    test('prepareMangaInfoFetch passes comic_py query parameter', () {
      final config = source.prepareMangaInfoFetch('zangsongdefulilian');

      expect(
        config.url,
        'https://v4api.zaimanhua.com/api/v1/comic1/comic/detail',
      );
      expect(config.queryParameters?['comic_py'], 'zangsongdefulilian');
    });

    test('parseMangaInfo parses comicInfo metadata and encodes numeric comicId into chapters',
        () {
      final detail = source.parseMangaInfo(
        {
          'errno': 0,
          'data': {
            'comicInfo': {
              'id': 54321,
              'title': '葬送的芙莉莲',
              'cover': 'https://images.zaimanhua.com/cover/frieren.jpg',
              'description': '打倒魔王之后勇者一行人的后日谈。',
              'authorInfo': {'authorName': '山田钟人'},
              'status': 1,
              'types': [
                {'name': '奇幻'},
                {'name': '冒险'},
              ],
              'lastUpdateChapterName': '第140话',
              'chapterList': [
                {
                  'title': '连载',
                  'data': [
                    {'chapter_id': 98765, 'chapter_title': '第1话 冒险的结束'},
                    {'chapter_id': 98766, 'chapter_title': '第2话 僧侣的诡计'},
                  ],
                },
              ],
            },
          },
        },
        'zangsongdefulilian',
      );

      expect(detail.id, 'zangsongdefulilian');
      expect(detail.sourceId, 'zaimanhua');
      expect(detail.title, '葬送的芙莉莲');
      expect(detail.coverUrl, 'https://images.zaimanhua.com/cover/frieren.jpg');
      expect(detail.description, '打倒魔王之后勇者一行人的后日谈。');
      expect(detail.author, '山田钟人');
      expect(detail.tags, ['奇幻', '冒险']);
      expect(detail.status, MangaStatus.ongoing);
      expect(detail.latestChapter, '第140话');
      expect(detail.chapters, hasLength(2));
      expect(detail.chapters[0].id, '54321_98765');
      expect(detail.chapters[0].title, '第1话 冒险的结束');
      expect(detail.chapters[1].id, '54321_98766');
    });

    test('parseMangaInfo handles list authorInfo, string status/types, and error fallback',
        () {
      final completed = source.parseMangaInfo(
        {
          'errno': 0,
          'data': {
            'comicInfo': {
              'id': 100,
              'title': '迷宫饭',
              'cover': 'https://images.zaimanhua.com/cover/mgf.jpg',
              'authorInfo': [
                {'authorName': '九井谅子'},
              ],
              'status': '已完结',
              'types': '美食, 奇幻',
            },
          },
        },
        'migongfan',
      );

      expect(completed.author, '九井谅子');
      expect(completed.status, MangaStatus.completed);
      expect(completed.tags, ['美食', '奇幻']);

      final fallback = source.parseMangaInfo({'errno': -1}, 'migongfan');
      expect(fallback.id, 'migongfan');
      expect(fallback.title, 'migongfan');
      expect(fallback.chapters, isEmpty);
    });

    test('prepareChapterListFetch is null and parseChapterList is empty', () {
      expect(source.prepareChapterListFetch('zangsongdefulilian', 1), isNull);
      expect(
        source.parseChapterList({}, 'zangsongdefulilian').chapters,
        isEmpty,
      );
    });
  });

  group('Zaimanhua chapter content & web URL', () {
    test('prepareChapterFetch decodes composite chapterId and builds web URL',
        () {
      final config = source.prepareChapterFetch(
        'zangsongdefulilian',
        '54321_98765',
        1,
      );
      expect(
        config.url,
        'https://v4api.zaimanhua.com/api/v1/comic1/chapter/detail',
      );
      expect(config.queryParameters?['comic_id'], '54321');
      expect(config.queryParameters?['chapter_id'], '98765');

      final rawFallback = source.prepareChapterFetch(
        'zangsongdefulilian',
        '98765',
        1,
      );
      expect(rawFallback.queryParameters?['comic_id'], '');
      expect(rawFallback.queryParameters?['chapter_id'], '98765');

      expect(
        source.getChapterWebUrl('zangsongdefulilian', '54321_98765'),
        'https://www.zaimanhua.com/view/zangsongdefulilian/98765/1',
      );
    });

    test('parseChapter maps page_url images with Referer and handles errors',
        () {
      final result = source.parseChapter(
        {
          'errno': 0,
          'data': {
            'chapterInfo': {
              'title': '第1话 冒险的结束',
              'page_url': [
                'https://images.zaimanhua.com/page/01.jpg',
                '',
                'https://images.zaimanhua.com/page/02.jpg',
              ],
            },
          },
        },
        'zangsongdefulilian',
        '54321_98765',
        1,
      );

      expect(result.chapter.id, '54321_98765');
      expect(result.chapter.mangaId, 'zangsongdefulilian');
      expect(result.chapter.title, '第1话 冒险的结束');
      expect(result.chapter.images, hasLength(2));
      expect(
        result.chapter.images[0].url,
        'https://images.zaimanhua.com/page/01.jpg',
      );
      expect(
        result.chapter.images[0].headers?['Referer'],
        'https://www.zaimanhua.com/',
      );
      expect(result.canLoadMore, isFalse);

      final errResult = source.parseChapter(
        {'errno': 404},
        'zangsongdefulilian',
        '54321_98765',
        1,
      );
      expect(errResult.chapter.images, isEmpty);
    });

    test('gracefully handles JSON string and null/empty data envelopes without TypeError',
        () {
      expect(
        source.parseDiscovery('{"errno":0,"data":null}'),
        isEmpty,
      );
      expect(
        source.parseSearch({'errno': 0, 'data': <dynamic>[]}),
        isEmpty,
      );
      final infoFallback = source.parseMangaInfo(
        {'errno': 0, 'data': null},
        'zangsongdefulilian',
      );
      expect(infoFallback.id, 'zangsongdefulilian');
      expect(infoFallback.chapters, isEmpty);

      final chapterFallback = source.parseChapter(
        {'errno': 0, 'data': <String, dynamic>{}},
        'zangsongdefulilian',
        '54321_98765',
        1,
      );
      expect(chapterFallback.chapter.images, isEmpty);
    });
  });
}
