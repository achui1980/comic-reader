import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/sources/dongmanmanhua.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Dongmanmanhua source;

  setUp(() {
    source = Dongmanmanhua();
  });

  group('Dongmanmanhua metadata', () {
    test('exposes expected identity, flags, headers and genre filters', () {
      expect(source.id, 'dongmanmanhua');
      expect(source.name, '咚漫漫画');
      expect(source.shortName, '咚漫');
      expect(source.description, 'LINE Webtoon 中国版 · 官方在线漫画');
      expect(source.score, 4.5);
      expect(source.href, 'https://www.dongmanmanhua.cn');
      expect(source.isAdult, isFalse);
      expect(source.needsProxy, isFalse);
      expect(source.needsCloudflare, isFalse);
      expect(source.disabled, isFalse);
      expect(source.defaultHeaders?['Referer'], 'https://www.dongmanmanhua.cn/');
      expect(source.defaultHeaders?['User-Agent'], contains('Chrome'));

      expect(source.discoveryFilters, hasLength(1));
      final genreFilter = source.discoveryFilters.single;
      expect(genreFilter.name, 'genre');
      expect(genreFilter.defaultValue, '');
      expect(genreFilter.choices.map((c) => c.value), containsAll(['', 'LOVE', 'BOY', 'SUSPENSE']));
    });
  });

  group('Dongmanmanhua discovery', () {
    test('prepareDiscoveryFetch requests home page when genre is empty', () {
      final config = source.prepareDiscoveryFetch(1, const {});
      expect(config.url, 'https://www.dongmanmanhua.cn');
      expect(config.method, HttpMethod.get);
      expect(config.headers?['Referer'], 'https://www.dongmanmanhua.cn/');
    });

    test('prepareDiscoveryFetch requests /genre when genre filter is selected', () {
      final config = source.prepareDiscoveryFetch(1, const {'genre': 'LOVE'});
      expect(config.url, 'https://www.dongmanmanhua.cn/genre');
    });

    test('parseDiscovery parses home recommendation cards and deduplicates title_no', () {
      source.prepareDiscoveryFetch(1, const {});
      const html = '''
      <div class="daily_lst">
        <a href="https://www.dongmanmanhua.cn/LOVE/girlfriend/list?title_no=1320">
          <img src="https://cdn.dongmanmanhua.cn/1320.jpg" />
          <p class="subj">女神降临</p>
          <p class="author">猫咪</p>
        </a>
        <a href="https://www.dongmanmanhua.cn/LOVE/girlfriend/list?title_no=1320">
          <p class="subj">女神降临重复</p>
        </a>
        <a href="/BOY/lookism/list?title_no=1001">
          <img data-url="https://cdn.dongmanmanhua.cn/1001.jpg" />
          <span class="title">看脸时代</span>
          <p class="author">朴泰俊</p>
        </a>
      </div>
      ''';

      final list = source.parseDiscovery(html);
      expect(list, hasLength(2));
      expect(list[0].id, '1320');
      expect(list[0].sourceId, 'dongmanmanhua');
      expect(list[0].title, '女神降临');
      expect(list[0].coverUrl, 'https://cdn.dongmanmanhua.cn/1320.jpg');
      expect(list[0].author, '猫咪');
      expect(list[0].headers?['Referer'], 'https://www.dongmanmanhua.cn/');

      expect(list[1].id, '1001');
      expect(list[1].title, '看脸时代');
      expect(list[1].coverUrl, 'https://cdn.dongmanmanhua.cn/1001.jpg');
    });

    test('parseDiscovery scopes to selected h2[data-genre-seo] section and stops on page > 1', () {
      const genreHtml = '''
      <div class="genre_wrap">
        <h2 data-genre-seo="LOVE">恋爱</h2>
        <ul class="card_lst">
          <li data-title-no="1320">
            <img src="https://cdn.dongmanmanhua.cn/1320.jpg" />
            <p class="subj">女神降临</p>
            <p class="author">猫咪</p>
          </li>
        </ul>
        <h2 data-genre-seo="BOY">少年</h2>
        <ul class="card_lst">
          <li data-title-no="1001">
            <img src="https://cdn.dongmanmanhua.cn/1001.jpg" />
            <p class="subj">看脸时代</p>
            <p class="author">朴泰俊</p>
          </li>
        </ul>
      </div>
      ''';

      source.prepareDiscoveryFetch(1, const {'genre': 'LOVE'});
      final page1 = source.parseDiscovery(genreHtml);
      expect(page1, hasLength(1));
      expect(page1.single.id, '1320');
      expect(page1.single.title, '女神降临');

      // Page 2 returns empty list to stop pagination.
      source.prepareDiscoveryFetch(2, const {'genre': 'LOVE'});
      expect(source.parseDiscovery(genreHtml), isEmpty);
    });

    test('parseDiscovery falls back cleanly when genre section is absent or HTML is empty', () {
      source.prepareDiscoveryFetch(1, const {'genre': 'UNKNOWN'});
      const fallbackHtml = '''
      <a href="/FANTASY/tower/list?title_no=2002">
        <p class="subj">神之塔</p>
      </a>
      ''';
      final list = source.parseDiscovery(fallbackHtml);
      expect(list, hasLength(1));
      expect(list.single.id, '2002');

      source.prepareDiscoveryFetch(1, const {});
      expect(source.parseDiscovery(''), isEmpty);
    });
  });

  group('Dongmanmanhua search', () {
    test('prepareSearchFetch passes keyword in queryParameters', () {
      final config = source.prepareSearchFetch('女神降临', 1, const {});
      expect(config.url, 'https://www.dongmanmanhua.cn/search');
      expect(config.queryParameters, {'keyword': '女神降临'});
      expect(config.headers?['Referer'], 'https://www.dongmanmanhua.cn/');
    });

    test('parseSearch parses ul.card_lst items and falls back to title_no anchors', () {
      const cardListHtml = '''
      <ul class="card_lst">
        <li data-title-no="1320">
          <img src="https://cdn.dongmanmanhua.cn/1320.jpg" />
          <p class="subj">女神降临</p>
          <p class="author">猫咪</p>
        </li>
      </ul>
      ''';
      final res1 = source.parseSearch(cardListHtml);
      expect(res1, hasLength(1));
      expect(res1.single.id, '1320');
      expect(res1.single.author, '猫咪');

      const anchorHtml = '''
      <div class="search_result">
        <a href="/BOY/lookism/list?title_no=1001">
          <p class="subj">看脸时代</p>
          <p class="author">朴泰俊</p>
        </a>
      </div>
      ''';
      final res2 = source.parseSearch(anchorHtml);
      expect(res2, hasLength(1));
      expect(res2.single.id, '1001');

      expect(source.parseSearch('<html><body>无搜索结果</body></html>'), isEmpty);
    });
  });

  group('Dongmanmanhua manga info & paginated chapter list', () {
    const detailHtml = '''
    <html>
    <head>
      <title>女神降临_官方在线漫画</title>
      <link rel="canonical" href="https://www.dongmanmanhua.cn/LOVE/nvshenjianglin/list?title_no=1320" />
    </head>
    <body data-sc-event-parameter="{serial_status:SERIES}">
      <div class="detail_header">
        <span class="thmb"><img src="https://cdn.dongmanmanhua.cn/cover1320.jpg" /></span>
        <h2 class="genre">恋爱 校园</h2>
        <h1 class="subj">女神降临</h1>
        <span class="author">猫咪 <a href="#author">作家信息</a></span>
      </div>
      <p class="summary">靠化妆变身女神的青春恋爱故事。</p>
      <ul id="_listUl">
        <li data-episode-no="10"><span class="subj"><span>第10话</span></span></li>
        <li data-episode-no="9"><span class="subj"><span>第9话</span></span></li>
      </ul>
      <div class="paginate">
        <span class="on">1</span>
        <a href="/LOVE/nvshenjianglin/list?title_no=1320&page=2">2</a>
        <a href="/LOVE/nvshenjianglin/list?title_no=1320&page=3">3</a>
      </div>
    </body>
    </html>
    ''';

    test('prepareMangaInfoFetch uses placeholder /comic/{titleNo}/list before canonical is cached', () {
      final config = source.prepareMangaInfoFetch('1320');
      expect(config.url, 'https://www.dongmanmanhua.cn/comic/1320/list');
      expect(config.queryParameters, {'title_no': '1320'});
    });

    test('parseMangaInfo encodes canonical path, strips author link text and leaves chapters empty for pagination', () {
      final detail = source.parseMangaInfo(detailHtml, '1320');
      expect(detail.id, '1320::LOVE/nvshenjianglin');
      expect(detail.sourceId, 'dongmanmanhua');
      expect(detail.title, '女神降临');
      expect(detail.coverUrl, 'https://cdn.dongmanmanhua.cn/cover1320.jpg');
      expect(detail.author, '猫咪');
      expect(detail.tags, ['恋爱', '校园']);
      expect(detail.description, '靠化妆变身女神的青春恋爱故事。');
      expect(detail.status, MangaStatus.ongoing);
      expect(detail.chapters, isEmpty);

      // Cached canonical path is reused even when called with bare titleNo.
      final listConfig = source.prepareChapterListFetch('1320', 2);
      expect(listConfig?.url, 'https://www.dongmanmanhua.cn/LOVE/nvshenjianglin/list');
      expect(listConfig?.queryParameters, {'title_no': '1320', 'page': '2'});
    });

    test('parseMangaInfo handles completed status and <title> fallback', () {
      const completedHtml = '''
      <html>
      <head><title>完结作品_咚漫</title></head>
      <body data-sc-event-parameter="{serial_status:COMPLETED}">
        <p class="summary">已完结简介</p>
      </body>
      </html>
      ''';
      final detail = source.parseMangaInfo(completedHtml, '999');
      expect(detail.id, '999');
      expect(detail.title, '完结作品');
      expect(detail.status, MangaStatus.completed);
    });

    test('parseChapterList parses episodes and pagination state across pages', () {
      final page1Result = source.parseChapterList(detailHtml, '1320::LOVE/nvshenjianglin');
      expect(page1Result.chapters.map((c) => c.id).toList(), ['10', '9']);
      expect(page1Result.chapters.first.mangaId, '1320::LOVE/nvshenjianglin');
      expect(page1Result.chapters.first.title, '第10话');
      expect(page1Result.canLoadMore, isTrue);
      expect(page1Result.nextPage, 2);

      const lastPageHtml = '''
      <html><body>
        <ul id="_listUl">
          <li data-episode-no="">
            <a href="/LOVE/nvshenjianglin/ep1/viewer?title_no=1320&episode_no=1">
              <span class="subj"><span></span></span>
            </a>
          </li>
        </ul>
        <div class="paginate">
          <a href="?title_no=1320&page=1">1</a>
          <a href="?title_no=1320&page=2">2</a>
          <span class="on">3</span>
        </div>
      </body></html>
      ''';
      final page3Result = source.parseChapterList(lastPageHtml, '1320::LOVE/nvshenjianglin');
      expect(page3Result.chapters, hasLength(1));
      expect(page3Result.chapters.single.id, '1');
      expect(page3Result.chapters.single.title, '第 1 话');
      expect(page3Result.canLoadMore, isFalse);
      expect(page3Result.nextPage, isNull);
    });
  });

  group('Dongmanmanhua chapter content', () {
    test('prepareChapterFetch and getChapterWebUrl strip encoded canonical suffix from mangaId', () {
      final config = source.prepareChapterFetch('1320::LOVE/nvshenjianglin', '10', 1);
      expect(config.url, 'https://www.dongmanmanhua.cn/comic/1320/ep/viewer');
      expect(config.queryParameters, {'title_no': '1320', 'episode_no': '10'});
      expect(
        source.getChapterWebUrl('1320::LOVE/nvshenjianglin', '10'),
        'https://www.dongmanmanhua.cn/comic/1320/ep/viewer?title_no=1320&episode_no=10',
      );
    });

    test('parseChapter extracts data-url images, skips bg_transparency placeholders and attaches headers', () {
      const viewerHtml = '''
      <html>
      <head><title>第10话 秘密 - 10 | 女神降临</title></head>
      <body>
        <div id="_imageList">
          <img class="_images" src="https://ssl.pstatic.net/static/comic/images/bg_transparency.png" data-url="https://cdn.dongmanmanhua.cn/ep10/001.jpg" />
          <img class="_images" data-url="https://ssl.pstatic.net/static/comic/images/bg_transparency.png" />
          <img class="_images" src="https://cdn.dongmanmanhua.cn/ep10/002.jpg" />
        </div>
      </body>
      </html>
      ''';

      final result = source.parseChapter(viewerHtml, '1320::LOVE/nvshenjianglin', '10', 1);
      expect(result.canLoadMore, isFalse);
      expect(result.chapter.id, '10');
      expect(result.chapter.title, '第10话 秘密');
      expect(result.chapter.images.map((i) => i.url).toList(), [
        'https://cdn.dongmanmanhua.cn/ep10/001.jpg',
        'https://cdn.dongmanmanhua.cn/ep10/002.jpg',
      ]);
      for (final img in result.chapter.images) {
        expect(img.headers?['Referer'], 'https://www.dongmanmanhua.cn/');
      }
    });

    test('parseChapter falls back to generic title and empty images when viewer has no images', () {
      final result = source.parseChapter('<html><head><title>无分隔标题</title></head></html>', '1320', '5', 1);
      expect(result.chapter.title, '第 5 话');
      expect(result.chapter.images, isEmpty);
    });
  });
}
