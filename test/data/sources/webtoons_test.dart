import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/sources/webtoons.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late WebtoonsSource source;

  setUp(() {
    source = WebtoonsSource();
  });

  group('WebtoonsSource metadata', () {
    test('exposes expected identity, flags, headers and discovery filters', () {
      expect(source.id, 'webtoons');
      expect(source.name, 'Webtoons');
      expect(source.shortName, 'Webtoons');
      expect(source.description, 'webtoons.com (繁體中文)');
      expect(source.score, 4.5);
      expect(source.href, 'https://www.webtoons.com/zh-hant');
      expect(source.isAdult, isTrue);
      expect(source.needsProxy, isFalse);
      expect(source.needsCloudflare, isFalse);
      expect(source.disabled, isFalse);
      expect(source.defaultHeaders?['Referer'], 'https://www.webtoons.com/zh-hant/');
      expect(source.defaultHeaders?['User-Agent'], contains('Chrome'));

      expect(source.discoveryFilters.map((f) => f.name).toList(), ['genre', 'sortOrder']);
      expect(source.discoveryFilters[0].defaultValue, 'ACTION');
      expect(source.discoveryFilters[1].defaultValue, 'UPDATE');
    });
  });

  group('WebtoonsSource discovery', () {
    test('prepareDiscoveryFetch lowercases genre path and sets sortOrder/page query params', () {
      final defaultConfig = source.prepareDiscoveryFetch(1, const {});
      expect(defaultConfig.url, 'https://www.webtoons.com/zh-hant/genres/action');
      expect(defaultConfig.queryParameters, {'sortOrder': 'UPDATE', 'page': '1'});
      expect(defaultConfig.method, HttpMethod.get);

      final filteredConfig = source.prepareDiscoveryFetch(3, const {
        'genre': 'WESTERN_PALACE',
        'sortOrder': 'MANA',
      });
      expect(filteredConfig.url, 'https://www.webtoons.com/zh-hant/genres/western_palace');
      expect(filteredConfig.queryParameters, {'sortOrder': 'MANA', 'page': '3'});
    });

    test('parseDiscovery extracts genre cards, deduplicates title_no and tolerates empty HTML', () {
      const html = '''
      <ul class="webtoon_list">
        <li>
          <a class="link _genre_title_a" data-title-no="4567" href="https://www.webtoons.com/zh-hant/action/solo/list?title_no=4567">
            <img src="https://swebtoon-phinf.pstatic.net/4567.jpg" />
            <div class="info_text">
              <p class="title">全知讀者視角</p>
              <p class="author">UMI / Sleepy-C</p>
            </div>
          </a>
        </li>
        <li>
          <a class="link _genre_title_a" data-title-no="4567" href="#">
            <div class="info_text"><p class="title">重複卡片</p></div>
          </a>
        </li>
        <li>
          <a class="link _genre_title_a" data-title-no="9999" href="#">
            <div class="info_text"><p class="title">   </p></div>
          </a>
        </li>
      </ul>
      ''';

      final list = source.parseDiscovery(html);
      expect(list, hasLength(1));
      expect(list.single.id, '4567');
      expect(list.single.sourceId, 'webtoons');
      expect(list.single.title, '全知讀者視角');
      expect(list.single.author, 'UMI / Sleepy-C');
      expect(list.single.coverUrl, 'https://swebtoon-phinf.pstatic.net/4567.jpg');
      expect(list.single.headers?['Referer'], 'https://www.webtoons.com/zh-hant/');

      expect(source.parseDiscovery('<html></html>'), isEmpty);
    });
  });

  group('WebtoonsSource search', () {
    test('prepareSearchFetch builds search URL with keyword query param', () {
      final config = source.prepareSearchFetch('全知讀者視角', 1, const {});
      expect(config.url, 'https://www.webtoons.com/zh-hant/search');
      expect(config.queryParameters, {'keyword': '全知讀者視角'});
    });

    test('parseSearch keeps official WEBTOON cards and ignores CANVAS items', () {
      const html = '''
      <div class="search_wrap">
        <a class="link _card_item" data-webtoon-type="WEBTOON" data-title-no="4567" href="#">
          <img data-url="https://swebtoon-phinf.pstatic.net/4567.jpg" />
          <div class="info_text">
            <p class="title">全知讀者視角</p>
            <p class="author">UMI</p>
          </div>
        </a>
        <a class="link _card_item" data-webtoon-type="CANVAS" data-title-no="8888" href="#">
          <img src="https://swebtoon-phinf.pstatic.net/8888.jpg" />
          <div class="info_text">
            <p class="title">新星投稿作品</p>
            <p class="author">路人</p>
          </div>
        </a>
      </div>
      ''';

      final results = source.parseSearch(html);
      expect(results, hasLength(1));
      expect(results.single.id, '4567');
      expect(results.single.title, '全知讀者視角');
      expect(results.single.coverUrl, 'https://swebtoon-phinf.pstatic.net/4567.jpg');
    });
  });

  group('WebtoonsSource manga info & chapter list pagination', () {
    const infoAndListHtml = '''
    <html>
    <head>
      <title>全知讀者視角 - 奇幻冒險 | LINE WEBTOON</title>
      <link rel="canonical" href="https://www.webtoons.com/zh-hant/fantasy/omniscient-reader/list?title_no=4567" />
    </head>
    <body>
      <div class="detail_header">
        <span class="thmb"><img src="https://swebtoon-phinf.pstatic.net/cover4567.jpg" /></span>
        <h2 class="genre">奇幻冒險 動作</h2>
        <h1 class="subj">全知讀者視角</h1>
        <div class="author_area">UMI , Sleepy-C <button type="button">作家資訊</button></div>
      </div>
      <div class="detail_body">
        <p class="summary">只有我知道這個世界結局的小說變成了現實。</p>
        <ul id="_listUl">
          <li data-episode-no="20"><span class="subj"><span>第20話 夜幕</span></span></li>
          <li data-episode-no="19"><span class="subj"><span>第19話 契約</span></span></li>
        </ul>
        <div class="paginate">
          <a href="#" aria-current="true"><span>1</span></a>
          <a href="/zh-hant/fantasy/omniscient-reader/list?title_no=4567&page=2"><span>2</span></a>
          <a href="/zh-hant/fantasy/omniscient-reader/list?title_no=4567&page=3"><span>3</span></a>
        </div>
      </div>
    </body>
    </html>
    ''';

    test('prepareMangaInfoFetch starts with fallback /comic/{titleNo}/list and switches to canonical after parse', () {
      final initial = source.prepareMangaInfoFetch('4567');
      expect(initial.url, 'https://www.webtoons.com/zh-hant/comic/4567/list');
      expect(initial.queryParameters, {'title_no': '4567'});

      final detail = source.parseMangaInfo(infoAndListHtml, '4567');
      expect(detail.id, '4567::fantasy/omniscient-reader');
      expect(detail.sourceId, 'webtoons');
      expect(detail.title, '全知讀者視角');
      expect(detail.coverUrl, 'https://swebtoon-phinf.pstatic.net/cover4567.jpg');
      expect(detail.author, 'UMI , Sleepy-C');
      expect(detail.tags, ['奇幻冒險', '動作']);
      expect(detail.description, '只有我知道這個世界結局的小說變成了現實。');
      expect(detail.status, MangaStatus.ongoing);
      expect(detail.chapters, isEmpty);

      // Subsequent chapter list fetch uses canonical path via encoded id OR cache.
      final listCfgFromCache = source.prepareChapterListFetch('4567', 2);
      expect(
        listCfgFromCache?.url,
        'https://www.webtoons.com/zh-hant/fantasy/omniscient-reader/list',
      );
      expect(listCfgFromCache?.queryParameters, {'title_no': '4567', 'page': '2'});
    });

    test('parseMangaInfo detects completed status and <title> fallback', () {
      const completedHtml = '''
      <html>
      <head><title>某完結漫畫 - 劇情 | WEBTOON</title></head>
      <body data-sc-event-parameter="{serial_status:COMPLETED}">
        <p class="summary">完結簡介</p>
      </body>
      </html>
      ''';
      final detail = source.parseMangaInfo(completedHtml, '123');
      expect(detail.title, '某完結漫畫');
      expect(detail.status, MangaStatus.completed);
    });

    test('parseChapterList handles aria-current pagination and final page termination', () {
      final page1 = source.parseChapterList(
        infoAndListHtml,
        '4567::fantasy/omniscient-reader',
      );
      expect(page1.chapters.map((c) => c.id).toList(), ['20', '19']);
      expect(page1.chapters.first.title, '第20話 夜幕');
      expect(page1.canLoadMore, isTrue);
      expect(page1.nextPage, 2);

      const finalPageHtml = '''
      <html><body>
        <ul id="_listUl">
          <li data-episode-no="1"><span class="subj"></span></li>
        </ul>
        <div class="paginate">
          <a href="?title_no=4567&page=1"><span>1</span></a>
          <a href="?title_no=4567&page=2"><span>2</span></a>
          <a href="#" aria-current="true"><span>3</span></a>
        </div>
      </body></html>
      ''';
      final page3 = source.parseChapterList(
        finalPageHtml,
        '4567::fantasy/omniscient-reader',
      );
      expect(page3.chapters, hasLength(1));
      expect(page3.chapters.single.id, '1');
      expect(page3.chapters.single.title, '第1話');
      expect(page3.canLoadMore, isFalse);
      expect(page3.nextPage, isNull);
    });
  });

  group('WebtoonsSource chapter viewer', () {
    test('prepareChapterFetch uses canonical viewer path when encoded or cached, fallback otherwise', () {
      final uncached = source.prepareChapterFetch('777', '1', 1);
      expect(uncached.url, 'https://www.webtoons.com/zh-hant/comic/777/ep/viewer');
      expect(uncached.queryParameters, {'title_no': '777', 'episode_no': '1'});

      final withCanonical = source.prepareChapterFetch(
        '4567::fantasy/omniscient-reader',
        '20',
        1,
      );
      expect(
        withCanonical.url,
        'https://www.webtoons.com/zh-hant/fantasy/omniscient-reader/x/viewer',
      );
      expect(withCanonical.queryParameters, {'title_no': '4567', 'episode_no': '20'});
      expect(
        source.getChapterWebUrl('4567::fantasy/omniscient-reader', '20'),
        'https://www.webtoons.com/zh-hant/fantasy/omniscient-reader/x/viewer?title_no=4567&episode_no=20',
      );
    });

    test('parseChapter extracts images, filters placeholders and attaches Referer header', () {
      const viewerHtml = '''
      <html>
      <head><title>第20話 夜幕 - 全知讀者視角</title></head>
      <body>
        <div id="_imageList">
          <img class="_images" src="https://webtoons-static.pstatic.net/bg_transparency.png" data-url="https://swebtoon-phinf.pstatic.net/ep20/1.jpg" />
          <img class="_images" data-url="https://webtoons-static.pstatic.net/bg_transparency.png" />
          <img class="_images" src="https://swebtoon-phinf.pstatic.net/ep20/2.jpg" />
        </div>
      </body>
      </html>
      ''';

      final result = source.parseChapter(
        viewerHtml,
        '4567::fantasy/omniscient-reader',
        '20',
        1,
      );
      expect(result.canLoadMore, isFalse);
      expect(result.chapter.id, '20');
      expect(result.chapter.title, '第20話 夜幕');
      expect(result.chapter.images.map((i) => i.url).toList(), [
        'https://swebtoon-phinf.pstatic.net/ep20/1.jpg',
        'https://swebtoon-phinf.pstatic.net/ep20/2.jpg',
      ]);
      for (final img in result.chapter.images) {
        expect(img.headers, {'Referer': 'https://www.webtoons.com/'});
      }
    });

    test('parseChapter returns empty images without throwing on paywalled or empty page', () {
      final result = source.parseChapter('<html><head><title>搶先看</title></head></html>', '4567', '99', 1);
      expect(result.chapter.title, '第99話');
      expect(result.chapter.images, isEmpty);
    });
  });
}
