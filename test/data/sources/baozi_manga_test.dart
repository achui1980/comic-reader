import 'dart:convert';

import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/sources/baozi_manga.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late BaoziManga source;

  setUp(() {
    source = BaoziManga();
  });

  group('BaoziManga metadata', () {
    test('exposes stable source identity, headers, and flags', () {
      expect(source.id, 'baozimh');
      expect(source.name, '包子漫画');
      expect(source.shortName, 'BZM');
      expect(source.href, 'https://www.baozimh.com');
      expect(source.isAdult, isFalse);
      expect(source.needsProxy, isFalse);
      expect(source.needsCloudflare, isFalse);
      expect(source.userAgent, contains('iPhone'));
      expect(source.defaultHeaders?['Referer'], 'https://www.baozimh.com/');
      expect(source.defaultHeaders?['User-Agent'], source.userAgent);
    });

    test('exposes type, region, and status discovery filters', () {
      expect(
        source.discoveryFilters.map((f) => f.name).toList(),
        ['type', 'region', 'status'],
      );
      for (final filter in source.discoveryFilters) {
        expect(filter.defaultValue, 'all');
        expect(filter.choices, isNotEmpty);
      }
    });
  });

  group('BaoziManga discovery', () {
    test('prepareDiscoveryFetch builds default form POST request', () {
      final config = source.prepareDiscoveryFetch(1, {});

      expect(config.url, 'https://www.baozimh.com/api/bzmhq/amp_comic_list');
      expect(config.method, HttpMethod.post);
      expect(
        config.headers?['Content-Type'],
        'application/x-www-form-urlencoded',
      );
      expect(config.headers?['Referer'], 'https://www.baozimh.com/');
      expect(config.body, {
        'type': 'all',
        'region': 'all',
        'state': 'all',
        'filter': '*',
        'page': '1',
        'limit': '36',
        'language': 'cn',
        '__amp_source_origin': 'https://www.baozimh.com',
      });
    });

    test('prepareDiscoveryFetch maps page and filter options to form body', () {
      final config = source.prepareDiscoveryFetch(3, {
        'type': '恋爱',
        'region': 'kr',
        'status': 'serial',
      });

      final body = config.body as Map<String, dynamic>;
      expect(body['type'], '恋爱');
      expect(body['region'], 'kr');
      expect(body['state'], 'serial');
      expect(body['page'], '3');
    });

    test('parseDiscovery parses JSON string and Map responses', () {
      final payload = {
        'items': [
          {
            'comic_id': 'yirenzhixia-mier',
            'name': '一人之下',
            'author': '米二',
            'topic_img': 'yirenzhixia.jpg',
          },
          {
            'comic_id': 'no-cover-id',
            'name': '无封面测试',
            'author': '佚名',
            'topic_img': '',
          },
        ],
        'next': 'https://www.baozimh.com/api/bzmhq/amp_comic_list?page=2',
      };

      final fromString = source.parseDiscovery(jsonEncode(payload));
      expect(fromString, hasLength(2));
      expect(fromString[0].id, 'yirenzhixia-mier');
      expect(fromString[0].sourceId, 'baozimh');
      expect(fromString[0].title, '一人之下');
      expect(fromString[0].author, '米二');
      expect(
        fromString[0].coverUrl,
        'https://static-tw.baozimh.com/cover/yirenzhixia.jpg',
      );
      expect(fromString[1].coverUrl, '');

      final fromMap = source.parseDiscovery(payload);
      expect(fromMap, hasLength(2));
      expect(fromMap.first.id, 'yirenzhixia-mier');
    });

    test('parseDiscovery tolerates malformed, empty, or unexpected responses',
        () {
      expect(source.parseDiscovery('not valid json'), isEmpty);
      expect(source.parseDiscovery('[]'), isEmpty);
      expect(source.parseDiscovery(<String, dynamic>{}), isEmpty);
      expect(source.parseDiscovery({'items': null}), isEmpty);
      expect(source.parseDiscovery(null), isEmpty);
    });
  });

  group('BaoziManga search', () {
    test('prepareSearchFetch encodes keyword in queryParameters', () {
      final config = source.prepareSearchFetch('一人之下 番外', 2, {});

      expect(config.url, 'https://www.baozimh.com/search');
      expect(config.method, HttpMethod.get);
      expect(config.queryParameters, {'q': '一人之下 番外'});
    });

    test('parseSearch parses AMP and regular img cards and cleans cover URLs',
        () {
      const html = '''
        <div class="classify-items">
          <div class="comics-card">
            <a class="comics-card__poster" href="/comic/yirenzhixia-mier?from=search">
              <amp-img src="https://static-tw.baozimh.com/cover/yrzx.jpg?w=285&amp;h=380"></amp-img>
            </a>
            <div class="comics-card__info">
              <div class="comics-card__title"> 一人之下 </div>
              <small class="tags"> 米二 </small>
            </div>
          </div>
          <div class="comics-card">
            <a class="comics-card__poster" href="/comic/hujianghu-ruosen">
              <img src="https://static-tw.baozimh.com/cover/hjh.jpg" />
            </a>
            <div class="comics-card__info">
              <div class="comics-card__title">画江湖</div>
              <small class="tags">若森数字</small>
            </div>
          </div>
          <div class="comics-card">
            <a class="comics-card__poster" href="/invalid/path"></a>
          </div>
        </div>
      ''';

      final results = source.parseSearch(html);
      expect(results, hasLength(2));

      expect(results[0].id, 'yirenzhixia-mier');
      expect(results[0].sourceId, 'baozimh');
      expect(results[0].title, '一人之下');
      expect(results[0].author, '米二');
      expect(results[0].coverUrl, 'https://static-tw.baozimh.com/cover/yrzx.jpg');

      expect(results[1].id, 'hujianghu-ruosen');
      expect(results[1].title, '画江湖');
      expect(results[1].coverUrl, 'https://static-tw.baozimh.com/cover/hjh.jpg');

      expect(source.parseSearch('<html><body></body></html>'), isEmpty);
    });
  });

  group('BaoziManga manga info & chapter list', () {
    test('prepareMangaInfoFetch targets /comic/<mangaId>', () {
      final config = source.prepareMangaInfoFetch('yirenzhixia-mier');
      expect(config.url, 'https://www.baozimh.com/comic/yirenzhixia-mier');
    });

    test('parseMangaInfo extracts metadata, ongoing status, date, and reverses chapters',
        () {
      const html = '''
        <div class="comics-detail">
          <div class="l-content">
            <amp-img src="https://static-tw.baozimh.com/cover/yrzx.jpg?t=123"></amp-img>
            <h1 class="comics-detail__title"> 一人之下 </h1>
            <h2 class="comics-detail__author"> 米二 </h2>
            <div class="tag-list">
              <span class="tag">连载中</span>
              <span class="tag">异能</span>
              <span class="tag">热血</span>
            </div>
            <div class="supporting-text">
              <div class="tag-list"><span class="tag">连载中</span></div>
              <div>
                最新：<a href="/user/page_direct?comic_id=yrzx&amp;section_slot=0&amp;chapter_slot=2">第2话 冯宝宝</a>
                <em>(2024年03月15日 更新)</em>
              </div>
            </div>
            <div id="chapter-items">
              <div>
                <a href="/user/page_direct?comic_id=yrzx&amp;section_slot=0&amp;chapter_slot=2">
                  <span>第2话 冯宝宝</span>
                </a>
              </div>
              <div>
                <a href="/user/page_direct?comic_id=yrzx&section_slot=0&chapter_slot=1">
                  <span>第1话 姐姐</span>
                </a>
              </div>
            </div>
          </div>
        </div>
      ''';

      final detail = source.parseMangaInfo(html, 'yirenzhixia-mier');

      expect(detail.id, 'yirenzhixia-mier');
      expect(detail.sourceId, 'baozimh');
      expect(detail.title, '一人之下');
      expect(detail.coverUrl, 'https://static-tw.baozimh.com/cover/yrzx.jpg');
      expect(detail.author, '米二');
      expect(detail.tags, ['异能', '热血']);
      expect(detail.status, MangaStatus.ongoing);
      expect(detail.latestChapter, '第2话 冯宝宝');
      expect(detail.updateTime, '2024-03-15');
      expect(detail.chapters, hasLength(2));
      expect(detail.chapters[0].id, '0_1');
      expect(detail.chapters[0].title, '第1话 姐姐');
      expect(detail.chapters[1].id, '0_2');
      expect(detail.chapters[1].title, '第2话 冯宝宝');
    });

    test('parseMangaInfo handles completed status and relative update time', () {
      const html = '''
        <div class="comics-detail">
          <div class="l-content">
            <img src="https://static-tw.baozimh.com/cover/done.jpg" />
            <h1 class="comics-detail__title">完结作品</h1>
            <div class="tag-list">
              <span class="tag">已完結</span>
              <span class="tag">奇幻</span>
            </div>
            <div class="supporting-text">
              <div><em>今天 更新</em></div>
            </div>
          </div>
        </div>
      ''';

      final detail = source.parseMangaInfo(html, 'done-comic');
      expect(detail.status, MangaStatus.completed);
      expect(detail.tags, ['奇幻']);
      expect(detail.updateTime, matches(RegExp(r'^\d{4}-\d{2}-\d{2}$')));
    });

    test('prepareChapterListFetch is null and parseChapterList returns empty',
        () {
      expect(source.prepareChapterListFetch('yirenzhixia-mier', 1), isNull);
      expect(
        source.parseChapterList('', 'yirenzhixia-mier').chapters,
        isEmpty,
      );
    });
  });

  group('BaoziManga chapter content & pagination', () {
    test('prepareChapterFetch builds page 1 and multi-page URLs with Referer',
        () {
      final page1 = source.prepareChapterFetch('yirenzhixia-mier', '0_5', 1);
      expect(
        page1.url,
        'https://www.twmanga.com/comic/chapter/yirenzhixia-mier/0_5.html',
      );
      expect(page1.headers?['Referer'], 'https://www.baozimh.com/');

      final page2 = source.prepareChapterFetch('yirenzhixia-mier', '0_5', 2);
      expect(
        page2.url,
        'https://www.twmanga.com/comic/chapter/yirenzhixia-mier/0_5_2.html',
      );
    });

    test('parseChapter extracts amp-img pages, filters ads, and detects next page',
        () {
      const html = '''
        <div class="comic-chapter">
          <div class="header"><span class="title">第5话 (1/2)</span></div>
          <div class="comic-contain">
            <div id="div_top_ads">
              <amp-img src="https://ads.example.com/ad1.jpg"></amp-img>
            </div>
            <div class="mobadsq">
              <amp-img src="https://ads.example.com/ad2.jpg"></amp-img>
            </div>
            <div>
              <amp-img src="https://s1.baozicdn.com/scomic/yrzx/0/5-1.jpg"></amp-img>
              <amp-img src="https://s1.baozicdn.com/scomic/default_cover.jpg"></amp-img>
              <amp-img data-src="https://s1.baozicdn.com/scomic/yrzx/0/5-2.jpg"></amp-img>
            </div>
          </div>
          <div class="next_chapter">
            <a href="/comic/chapter/yirenzhixia-mier/0_5_2.html">下一页</a>
          </div>
        </div>
      ''';

      final result = source.parseChapter(html, 'yirenzhixia-mier', '0_5', 1);

      expect(result.chapter.id, '0_5');
      expect(result.chapter.mangaId, 'yirenzhixia-mier');
      expect(result.chapter.title, '第5话 (1/2)');
      expect(result.chapter.images, hasLength(2));
      expect(
        result.chapter.images[0].url,
        'https://s1.baozicdn.com/scomic/yrzx/0/5-1.jpg',
      );
      expect(
        result.chapter.images[1].url,
        'https://s1.baozicdn.com/scomic/yrzx/0/5-2.jpg',
      );
      expect(
        result.chapter.images[0].headers?['Referer'],
        'https://www.baozimh.com/',
      );
      expect(result.canLoadMore, isTrue);
      expect(result.nextPage, 2);
    });

    test('parseChapter falls back to img tags and stops when on final sub-page',
        () {
      const html = '''
        <div class="header">
          <div class="l-content"><span class="title">第5话 (2/2)</span></div>
        </div>
        <div class="comic-contain">
          <div>
            <img data-src="https://s1.baozicdn.com/scomic/yrzx/0/5-3.jpg" />
          </div>
        </div>
        <div class="next_chapter">
          <a href="/comic/chapter/yirenzhixia-mier/0_6.html">下一话</a>
        </div>
      ''';

      final result = source.parseChapter(html, 'yirenzhixia-mier', '0_5', 2);

      expect(result.chapter.title, '第5话 (2/2)');
      expect(result.chapter.images, hasLength(1));
      expect(
        result.chapter.images.single.url,
        'https://s1.baozicdn.com/scomic/yrzx/0/5-3.jpg',
      );
      expect(result.canLoadMore, isFalse);
      expect(result.nextPage, isNull);
    });
  });
}
