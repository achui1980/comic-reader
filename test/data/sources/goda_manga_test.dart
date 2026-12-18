import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/sources/goda_manga.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late GodaManga source;

  setUp(() {
    source = GodaManga();
  });

  group('GodaManga metadata', () {
    test('exposes stable identity, app user-agent, headers, and flags', () {
      expect(source.id, 'godamanga');
      expect(source.name, 'GoDa漫画');
      expect(source.shortName, 'GoDa');
      expect(source.href, 'https://godamh.com');
      expect(source.isAdult, isFalse);
      expect(source.needsProxy, isFalse);
      expect(source.needsCloudflare, isFalse);
      expect(source.userAgent, 'baozimh_android/1.0.31/gb/adset');
      expect(
        source.defaultHeaders?['Referer'],
        'https://appgb3.baozimh.com/baozimhapp/',
      );
      expect(source.defaultHeaders?['User-Agent'], source.userAgent);
    });

    test('exposes region, type, and state discovery filters', () {
      expect(
        source.discoveryFilters.map((f) => f.name).toList(),
        ['region', 'type', 'state'],
      );
      for (final filter in source.discoveryFilters) {
        expect(filter.defaultValue, 'all');
        expect(filter.choices, isNotEmpty);
      }
    });
  });

  group('GodaManga discovery', () {
    test('prepareDiscoveryFetch builds default classify request', () {
      final config = source.prepareDiscoveryFetch(1, {});

      expect(config.url, 'https://appgb3.baozimh.com/baozimhapp/classify');
      expect(config.method, HttpMethod.get);
      expect(
        config.headers?['Referer'],
        'https://appgb3.baozimh.com/baozimhapp/',
      );
      expect(config.queryParameters, {
        'type': 'all',
        'region': 'all',
        'state': 'all',
        'filter': '*',
        'page': '1',
        'limit': '36',
      });
    });

    test('prepareDiscoveryFetch forwards page and filter options', () {
      final config = source.prepareDiscoveryFetch(2, {
        'region': 'kr',
        'type': 'hanman',
        'state': 'serial',
      });

      expect(config.queryParameters, {
        'type': 'hanman',
        'region': 'kr',
        'state': 'serial',
        'filter': '*',
        'page': '2',
        'limit': '36',
      });
    });

    test('parseDiscovery parses send_app_msg onclick cards and CDN cover fallback',
        () {
      const html = '''
        <div class="classify-items">
          <div class="comics-card">
            <div class="comics-card__poster"
                 aria-label="我独自升级"
                 onclick="send_app_msg('call_page', ['comic', 'woduzishengji-dubu'])">
              <img data-src="https://s.baozicdn.com/baozimhapp/cover/custom.jpg"
                   src="/static/pixel.gif" />
            </div>
            <small class="tags">DUBU</small>
          </div>
          <div class="comics-card">
            <div class="comics-card__poster"
                 onclick="send_app_msg('call_page', ['comic', 'fallback-slug'])">
              <img src="https://s.baozicdn.com/default_cover.png" />
            </div>
            <div class="comics-card__title"><h3>默认封面漫画</h3></div>
            <div class="tags">作者乙</div>
          </div>
          <div class="comics-card">
            <div class="comics-card__poster" onclick="invalid()"></div>
          </div>
        </div>
      ''';

      final list = source.parseDiscovery(html);
      expect(list, hasLength(2));

      expect(list[0].id, 'woduzishengji-dubu');
      expect(list[0].sourceId, 'godamanga');
      expect(list[0].title, '我独自升级');
      expect(list[0].coverUrl, 'https://s.baozicdn.com/baozimhapp/cover/custom.jpg');
      expect(list[0].author, 'DUBU');
      expect(
        list[0].headers?['Referer'],
        'https://appgb3.baozimh.com/baozimhapp/',
      );

      expect(list[1].id, 'fallback-slug');
      expect(list[1].title, '默认封面漫画');
      expect(
        list[1].coverUrl,
        'https://s.baozicdn.com/baozimhapp/cover/fallback-slug.jpg?w=285&h=380&q=100',
      );
      expect(list[1].author, '作者乙');

      expect(source.parseDiscovery('<div></div>'), isEmpty);
    });
  });

  group('GodaManga search', () {
    test('prepareSearchFetch encodes keyword and page query parameters', () {
      final config = source.prepareSearchFetch('独自升级', 2, {});

      expect(config.url, 'https://appgb3.baozimh.com/baozimhapp/search');
      expect(config.method, HttpMethod.get);
      expect(config.queryParameters, {'q': '独自升级', 'page': '2'});
      expect(
        config.headers?['Referer'],
        'https://appgb3.baozimh.com/baozimhapp/',
      );
    });

    test('parseSearch parses .comics-card entries and empty responses', () {
      const html = '''
        <div class="search-results">
          <div class="comics-card">
            <div class="comics-card__poster"
                 onclick="send_app_msg('call_page', ['comic', 'quanzhiduzhe'])">
              <img data-src="https://s.baozicdn.com/baozimhapp/cover/qzdz.jpg" />
            </div>
            <div class="comics-card__title">全知读者视角</div>
            <small class="tags">UMI</small>
          </div>
        </div>
      ''';

      final results = source.parseSearch(html);
      expect(results, hasLength(1));
      expect(results.single.id, 'quanzhiduzhe');
      expect(results.single.title, '全知读者视角');
      expect(results.single.author, 'UMI');
      expect(
        results.single.coverUrl,
        'https://s.baozicdn.com/baozimhapp/cover/qzdz.jpg',
      );

      expect(source.parseSearch('<html></html>'), isEmpty);
    });
  });

  group('GodaManga manga info & chapter list', () {
    test('prepareMangaInfoFetch targets /comic/<mangaId> with 120s timeout', () {
      final config = source.prepareMangaInfoFetch('woduzishengji-dubu');

      expect(
        config.url,
        'https://appgb3.baozimh.com/baozimhapp/comic/woduzishengji-dubu',
      );
      expect(config.timeout, const Duration(seconds: 120));
    });

    test('parseMangaInfo extracts metadata, deduplicates, and sorts chapters numerically',
        () {
      const html = '''
        <html><body>
          <h1 class="comics-detail__title">我独自升级</h1>
          <h2 class="comics-detail__author">DUBU</h2>
          <p class="comics-detail__desc">十年前，连接异次元与当前世界的通道打开了。</p>
          <div class="tag-list">
            <span class="tag">連載中</span>
            <span class="tag">奇幻</span>
            <span class="tag">热血</span>
          </div>
          <div class="supporting-text">
            <a href="javascript:void(0)">第10话</a>
            <em>2026年06月15日</em>
          </div>
          <div class="latest-chapters">
            <div class="comics-chapters__item"
                 onclick="send_app_msg('call_page', ['chapter', 'woduzishengji-dubu', 0, 10])">
              <span>第10话</span>
            </div>
            <div class="comics-chapters__item"
                 onclick="send_app_msg('call_page', ['chapter', 'woduzishengji-dubu', 0, 2])">
              <span>第2话</span>
            </div>
          </div>
          <div class="all-chapters">
            <div class="comics-chapters__item"
                 onclick="send_app_msg('call_page', ['chapter', 'woduzishengji-dubu', 0, 1])">
              <span>第1话</span>
            </div>
            <div class="comics-chapters__item"
                 onclick="send_app_msg('call_page', ['chapter', 'woduzishengji-dubu', 0, 2])">
              <span>第2话</span>
            </div>
            <div class="comics-chapters__item"
                 onclick="send_app_msg('call_page', ['chapter', 'woduzishengji-dubu', 0, 10])">
              <span>第10话</span>
            </div>
            <div class="comics-chapters__item"
                 onclick="send_app_msg('call_page', ['chapter', 'woduzishengji-dubu', 1, 1])">
              <span>外传1</span>
            </div>
          </div>
        </body></html>
      ''';

      final detail = source.parseMangaInfo(html, 'woduzishengji-dubu');

      expect(detail.id, 'woduzishengji-dubu');
      expect(detail.sourceId, 'godamanga');
      expect(detail.title, '我独自升级');
      expect(
        detail.coverUrl,
        'https://s.baozicdn.com/baozimhapp/cover/woduzishengji-dubu.jpg?w=285&h=380&q=100',
      );
      expect(detail.author, 'DUBU');
      expect(detail.description, '十年前，连接异次元与当前世界的通道打开了。');
      expect(detail.tags, ['奇幻', '热血']);
      expect(detail.status, MangaStatus.ongoing);
      expect(detail.latestChapter, '第10话');
      expect(detail.updateTime, '2026-06-15');
      expect(
        detail.chapters.map((c) => c.id).toList(),
        ['0_1', '0_2', '0_10', '1_1'],
      );
      expect(
        detail.chapters.map((c) => c.title).toList(),
        ['第1话', '第2话', '第10话', '外传1'],
      );
    });

    test('parseMangaInfo detects completed status and 今天 updateTime', () {
      const html = '''
        <html><head><title>完结漫画</title></head><body>
          <div class="tag-list"><span class="tag">已完结</span></div>
          <div class="supporting-text"><em>今天更新</em></div>
        </body></html>
      ''';

      final detail = source.parseMangaInfo(html, 'completed-slug');
      expect(detail.title, '完结漫画');
      expect(detail.status, MangaStatus.completed);
      expect(detail.updateTime, matches(RegExp(r'^\d{4}-\d{2}-\d{2}$')));
    });

    test('prepareChapterListFetch is null and parseChapterList is empty', () {
      expect(source.prepareChapterListFetch('woduzishengji-dubu', 1), isNull);
      expect(
        source.parseChapterList('', 'woduzishengji-dubu').chapters,
        isEmpty,
      );
    });
  });

  group('GodaManga chapter content, pagination & web URL', () {
    test('prepareChapterFetch builds page 1 and sub-page URLs, plus getChapterWebUrl',
        () {
      final page1 = source.prepareChapterFetch('woduzishengji-dubu', '0_1', 1);
      expect(
        page1.url,
        'https://appgb3.baozimh.com/baozimhapp/comic/chapter/woduzishengji-dubu/0_1.html',
      );
      expect(
        page1.headers?['Referer'],
        'https://appgb3.baozimh.com/baozimhapp/',
      );

      final page3 = source.prepareChapterFetch('woduzishengji-dubu', '0_1', 3);
      expect(
        page3.url,
        'https://appgb3.baozimh.com/baozimhapp/comic/chapter/woduzishengji-dubu/0_1_3.html',
      );

      expect(
        source.getChapterWebUrl('woduzishengji-dubu', '0_1'),
        'https://godamh.com/comic/woduzishengji-dubu/0_1',
      );
    });

    test('parseChapter extracts img.comic-contain__item, skips pixel.gif, and detects next page',
        () {
      const html = '''
        <div class="header"><span class="title">第1话 (1/2)</span></div>
        <div class="comic-contain">
          <img class="comic-contain__item"
               data-src="https://s1.baozicdn.com/scomic/wdzsj/0/1-1.jpg"
               src="/static/pixel.gif" />
          <img class="comic-contain__item" src="/static/pixel.gif" />
          <img class="comic-contain__item"
               data-src="https://s1.baozicdn.com/scomic/wdzsj/0/1-2.jpg" />
        </div>
        <div class="next_chapter">
          <a href="/baozimhapp/comic/chapter/woduzishengji-dubu/0_1_2.html">下一页</a>
        </div>
      ''';

      final result = source.parseChapter(html, 'woduzishengji-dubu', '0_1', 1);

      expect(result.chapter.id, '0_1');
      expect(result.chapter.title, '第1话 (1/2)');
      expect(result.chapter.images, hasLength(2));
      expect(
        result.chapter.images[0].url,
        'https://s1.baozicdn.com/scomic/wdzsj/0/1-1.jpg',
      );
      expect(
        result.chapter.images[0].headers?['Referer'],
        'https://appgb3.baozimh.com/baozimhapp/',
      );
      expect(result.canLoadMore, isTrue);
      expect(result.nextPage, 2);
    });

    test('parseChapter falls back to .comic-contain amp-img/img and stops on last sub-page',
        () {
      const html = '''
        <div class="header"><span class="title">第1话 (2/2)</span></div>
        <div class="comic-contain">
          <img src="/static/loading.svg" />
          <amp-img data-src="https://s1.baozicdn.com/scomic/wdzsj/0/1-3.jpg"></amp-img>
        </div>
        <a class="nextBtn" href="/baozimhapp/comic/chapter/woduzishengji-dubu/0_2.html">下一话</a>
      ''';

      final result = source.parseChapter(html, 'woduzishengji-dubu', '0_1', 2);

      expect(result.chapter.images, hasLength(1));
      expect(
        result.chapter.images.single.url,
        'https://s1.baozicdn.com/scomic/wdzsj/0/1-3.jpg',
      );
      expect(result.canLoadMore, isFalse);
      expect(result.nextPage, isNull);
    });
  });
}
