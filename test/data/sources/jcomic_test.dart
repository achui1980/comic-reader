import 'package:flutter_test/flutter_test.dart';
import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/sources/jcomic.dart';
import 'package:comic_reader/domain/entities/entities.dart';

void main() {
  late JComic source;

  setUp(() {
    source = JComic();
  });

  group('JComic metadata', () {
    test('exposes expected identity and flags', () {
      expect(source.id, 'jcomic');
      expect(source.name, 'JComic');
      expect(source.shortName, 'JC');
      expect(source.description, 'jcomic.net');
      expect(source.score, 4.0);
      expect(source.href, 'https://jcomic.net');
      expect(source.isAdult, true);
      expect(source.disabled, false);
      expect(source.needsProxy, false);
      expect(source.needsCloudflare, false);
      expect(source.usesWebViewFetch, false);
      expect(source.cloudflareUrl, isNull);
      expect(source.webDirectImage, false);
      expect(source.requiresLogin, false);
    });

    test('provides desktop User-Agent and Referer default headers', () {
      expect(source.userAgent, isNotNull);
      expect(source.userAgent, contains('Chrome/135.0.0.0'));
      expect(source.defaultHeaders?['User-Agent'], source.userAgent);
      expect(source.defaultHeaders?['Referer'], 'https://jcomic.net');
    });

    test('exposes category discovery filter defaulting to 最近更新', () {
      final filters = source.discoveryFilters;
      expect(filters, hasLength(1));
      final category = filters.single;
      expect(category.name, 'category');
      expect(category.label, '分類');
      expect(category.defaultValue, '最近更新');
      expect(
        category.choices.map((c) => c.value),
        containsAll(<String>['最近更新', '隨機', '全彩', '單行本', '同人', '英語 ENG']),
      );
    });
  });

  group('JComic discovery', () {
    test('parseDiscovery uses stable image CDN for failing primary covers', () {
      const html = '''
        <div class="col-lg-4 col-md-6 col-xs-12">
          <a href="/eps/AREAO"><img class="img-responsive"
            src="https://img.jcomic.net/6b1abae0229b552d785ceb31/1/001_ComfyUI_00203_.jpg"
            onerror="this.src='https://images.jcomic.net/6b1abae0229b552d785ceb31/1/001_ComfyUI_00203_.jpg?X-Amz-Expires=60';" /></a>
          <div class="comic-title">測試作品</div>
        </div>
      ''';

      expect(source.parseDiscovery(html).single.coverUrl,
          'https://images.jcomic.net/6b1abae0229b552d785ceb31/1/001_ComfyUI_00203_.jpg');
      expect(source.parseSearch(html).single.coverUrl,
          'https://images.jcomic.net/6b1abae0229b552d785ceb31/1/001_ComfyUI_00203_.jpg');
    });

    test('prepareDiscoveryFetch uses default category on page 1', () {
      final config = source.prepareDiscoveryFetch(1, const {});
      expect(
        config.url,
        'https://jcomic.net/cat/%E6%9C%80%E8%BF%91%E6%9B%B4%E6%96%B0/1',
      );
      expect(config.method, HttpMethod.get);
      expect(config.headers?['Referer'], 'https://jcomic.net');
    });

    test('prepareDiscoveryFetch encodes selected category and page', () {
      final config = source.prepareDiscoveryFetch(3, const {
        'category': '英語 ENG',
      });
      expect(config.url, 'https://jcomic.net/cat/%E8%8B%B1%E8%AA%9E%20ENG/3');
    });

    test('parseDiscovery parses multi-chapter and single-chapter cards', () {
      const html = '''
        <div class="container">
          <div class="row col-lg-4 col-md-6 col-xs-12">
            <a href="/eps/series-alpha">
              <img class="img-responsive" src="https://images.jcomic.net/covers/alpha.jpg" />
            </a>
            <div class="comic-title">異世界後宮記 (128)</div>
            <a href="/author/%E4%BD%9C%E8%80%85A"><button>作者A</button></a>
            <div class="comic-date">最後更新: 2025-04-12 18:30</div>
          </div>
          <div class="row col-lg-4 col-md-6 col-xs-12">
            <a href="/page/oneshot-100%25">
              <img class="img-responsive" src="https://images.jcomic.net/covers/oneshot.jpg" />
            </a>
            <div class="comic-title">夏日短篇 (32)</div>
            <a href="/author/%E4%BD%9C%E8%80%85B">作者B</a>
            <div class="comic-date">無日期資訊</div>
          </div>
          <div class="row col-lg-4 col-md-6 col-xs-12">
            <a href="/other/invalid"></a>
            <div class="comic-title">無效連結</div>
          </div>
          <div class="row col-lg-4 col-md-6 col-xs-12">
            <a href="/eps/empty-title"></a>
            <div class="comic-title">   </div>
          </div>
        </div>
      ''';

      final items = source.parseDiscovery(html);
      expect(items, hasLength(2));

      expect(items[0].id, 'series-alpha');
      expect(items[0].sourceId, 'jcomic');
      expect(items[0].title, '異世界後宮記');
      expect(items[0].coverUrl, 'https://images.jcomic.net/covers/alpha.jpg');
      expect(items[0].author, '作者A');
      expect(items[0].updateTime, '2025-04-12');
      expect(items[0].headers?['Referer'], 'https://jcomic.net');
      expect(items[0].headers?['Cookie'], 'jcomic_access=verified_user');

      expect(items[1].id, '__single__oneshot-100%25');
      expect(items[1].title, '夏日短篇');
      expect(items[1].author, '作者B');
      expect(items[1].updateTime, isNull);
    });

    test('parseDiscovery merges extra stored cookies and User-Agent into image headers', () {
      source.syncExtraData({
        'cookie': 'session_id=abc123',
        'userAgent': 'CustomUA/1.0',
      });
      const html = '''
        <div class="col-lg-4 col-md-6 col-xs-12">
          <a href="/eps/test-id"><img class="img-responsive" src="https://images.jcomic.net/c.jpg" /></a>
          <div class="comic-title">測試作品</div>
        </div>
      ''';

      final items = source.parseDiscovery(html);
      expect(items, hasLength(1));
      expect(
        items.single.headers?['Cookie'],
        'jcomic_access=verified_user; session_id=abc123',
      );
      expect(items.single.headers?['User-Agent'], 'CustomUA/1.0');
    });

    test('parseDiscovery handles empty or malformed HTML gracefully', () {
      expect(source.parseDiscovery(''), isEmpty);
      expect(source.parseDiscovery('<html><body><div>Nothing</div></body></html>'), isEmpty);
    });
  });

  group('JComic search', () {
    test('prepareSearchFetch encodes keyword on page 1 without emptyPage flag', () {
      final config = source.prepareSearchFetch('純愛 NTR', 1, const {});
      expect(config.url, 'https://jcomic.net/search/%E7%B4%94%E6%84%9B%20NTR');
      expect(config.extra, isNull);
    });

    test('prepareSearchFetch marks page > 1 with emptyPage extra flag', () {
      final config = source.prepareSearchFetch('純愛', 2, const {});
      expect(config.url, 'https://jcomic.net/search/%E7%B4%94%E6%84%9B');
      expect(config.extra?['emptyPage'], true);
    });

    test('parseSearch extracts matching manga cards', () {
      const html = '''
        <div class="col-lg-4 col-md-6 col-xs-12">
          <a href="/page/pure-love"><img class="img-responsive" src="https://images.jcomic.net/1.jpg" /></a>
          <div class="comic-title">純愛物語 (24)</div>
        </div>
      ''';
      final results = source.parseSearch(html);
      expect(results, hasLength(1));
      expect(results.single.id, '__single__pure-love');
      expect(results.single.title, '純愛物語');
    });
  });

  group('JComic manga info & chapter list', () {
    test('parseMangaInfo normalizes multi-chapter covers', () {
      const html = '''
        <div class="comic-title">測試作品</div>
        <img class="img-responsive" src="https://img.jcomic.net/book/1/封面.png" />
      ''';
      expect(source.parseMangaInfo(html, 'AREAO').coverUrl,
          'https://images.jcomic.net/book/1/%E5%B0%81%E9%9D%A2.png');
    });

    test('parseMangaInfo uses lazy image as single-chapter cover', () {
      const html = '''
        <h1>測試作品</h1>
        <img class="img-responsive comic-thumb lazy-page" src="/placeholder.gif"
          data-src="https://img.jcomic.net/book/1/001.jpg" />
      ''';
      expect(source.parseMangaInfo(html, '__single__AREAO').coverUrl,
          'https://images.jcomic.net/book/1/001.jpg');
    });

    test('prepareMangaInfoFetch routes multi-chapter to /eps/ and single to /page/', () {
      final multi = source.prepareMangaInfoFetch('series-alpha');
      expect(multi.url, 'https://jcomic.net/eps/series-alpha');

      final single = source.prepareMangaInfoFetch('__single__oneshot-1');
      expect(single.url, 'https://jcomic.net/page/oneshot-1');
    });

    test('parseMangaInfo parses multi-chapter page and sorts episodes numerically', () {
      const html = '''
        <html><body>
          <div class="comic-title">異世界後宮記 (128)</div>
          <img class="img-responsive" src="https://images.jcomic.net/covers/alpha.jpg" />
          <a href="/author/AuthorX"><button>AuthorX</button></a>
          <a href="/cat/%E5%85%A8%E5%BD%A9"><button>全彩</button></a>
          <a href="/cat/%E9%95%B7%E7%AF%87"><button>長篇</button></a>
          <div class="comic-date">最後更新: 2025-05-01 09:00</div>
          <div class="episodes">
            <a href="/page/series-alpha/10"><button>第10話</button></a>
            <a href="/page/series-alpha/2"><button>第2話</button></a>
            <a href="/page/series-alpha/1"><button>第1話</button></a>
            <a href="/page/series-alpha/not-a-num"><button>無效話數</button></a>
          </div>
        </body></html>
      ''';

      final detail = source.parseMangaInfo(html, 'series-alpha');
      expect(detail.id, 'series-alpha');
      expect(detail.sourceId, 'jcomic');
      expect(detail.title, '異世界後宮記');
      expect(detail.coverUrl, 'https://images.jcomic.net/covers/alpha.jpg');
      expect(detail.author, 'AuthorX');
      expect(detail.tags, <String>['全彩', '長篇']);
      expect(detail.status, MangaStatus.unknown);
      expect(detail.updateTime, '2025-05-01');
      expect(detail.headers?['Cookie'], 'jcomic_access=verified_user');
      expect(detail.chapters.map((c) => c.id).toList(), <String>['1', '2', '10']);
      expect(detail.chapters.first.title, '第1話');
      expect(detail.chapters.last.title, '第10話');
    });

    test('parseMangaInfo parses single-chapter reading page into fixed 全一話 chapter', () {
      const html = '''
        <html><body>
          <h1>夏日短篇 (18)</h1>
          <a href="/author/ArtistY"><button>ArtistY</button></a>
          <a href="/cat/%E7%9F%AD%E7%AF%87"><button>短篇</button></a>
          <img class="img-responsive comic-thumb" src="https://images.jcomic.net/s3/001.jpg" />
          <img class="img-responsive comic-thumb" src="https://images.jcomic.net/s3/002.jpg" />
        </body></html>
      ''';

      final detail = source.parseMangaInfo(html, '__single__oneshot-1');
      expect(detail.id, '__single__oneshot-1');
      expect(detail.title, '夏日短篇');
      expect(detail.coverUrl, 'https://images.jcomic.net/s3/001.jpg');
      expect(detail.author, 'ArtistY');
      expect(detail.tags, <String>['短篇']);
      expect(detail.status, MangaStatus.unknown);
      expect(detail.chapters, hasLength(1));
      expect(detail.chapters.single.id, '1');
      expect(detail.chapters.single.title, '全一話');
    });

    test('prepareChapterListFetch returns null because chapters are embedded', () {
      expect(source.prepareChapterListFetch('series-alpha', 1), isNull);
      expect(source.parseChapterList('', 'series-alpha').chapters, isEmpty);
    });
  });

  group('JComic chapter content', () {
    test('parseChapter includes primary and lazy images in page order', () {
      const html = '''
        <h1>測試作品 (3)</h1>
        <img class="img-responsive comic-thumb jcomic-img"
          src="https://img.jcomic.net/book/1/001.jpg" />
        <img class="img-responsive comic-thumb jcomic-img lazy-page"
          data-src="https://img.jcomic.net/book/1/002.jpg"
          data-fallback="https://images.jcomic.net/book/1/002.jpg?X-Amz-Expires=60" />
        <img class="img-responsive comic-thumb lazy-page" src="/placeholder.gif"
          data-src="https://images.jcomic.net/book/1/003.jpg?X-Amz-Signature=old" />
        <img class="img-responsive comic-thumb" src="https://images.jcomic.net.evil.test/ad.jpg" />
        <img class="img-responsive comic-thumb" src="https://other.test/images.jcomic.net/ad.jpg" />
      ''';

      final result = source.parseChapter(html, 'AREAO', '1', 1);
      expect(result.chapter.images.map((image) => image.url), [
        'https://images.jcomic.net/book/1/001.jpg',
        'https://images.jcomic.net/book/1/002.jpg',
        'https://images.jcomic.net/book/1/003.jpg?X-Amz-Signature=old',
      ]);
      expect(result.chapter.images.first.headers?['Cookie'],
          'jcomic_access=verified_user');
    });

    test('prepareChapterFetch and getChapterWebUrl handle multi and single IDs', () {
      final multiCfg = source.prepareChapterFetch('series-alpha', '3', 1);
      expect(multiCfg.url, 'https://jcomic.net/page/series-alpha/3');
      expect(
        source.getChapterWebUrl('series-alpha', '3'),
        'https://jcomic.net/page/series-alpha/3',
      );

      final singleCfg = source.prepareChapterFetch('__single__oneshot-1', '1', 1);
      expect(singleCfg.url, 'https://jcomic.net/page/oneshot-1');
      expect(
        source.getChapterWebUrl('__single__oneshot-1', '1'),
        'https://jcomic.net/page/oneshot-1',
      );
    });

    test('parseChapter extracts only images.jcomic.net URLs with access cookie headers', () {
      const html = '''
        <html><body>
          <h1>異世界後宮記 第3話 (20)</h1>
          <img class="img-responsive comic-thumb" src="https://jcomic.net/static/ad-banner.jpg" />
          <img class="img-responsive comic-thumb" src="https://images.jcomic.net/bucket/p1.webp?X-Amz-Signature=1" />
          <img class="img-responsive comic-thumb" src="https://images.jcomic.net/bucket/p2.webp?X-Amz-Signature=2" />
        </body></html>
      ''';

      final result = source.parseChapter(html, 'series-alpha', '3', 1);
      expect(result.canLoadMore, false);
      expect(result.chapter.id, '3');
      expect(result.chapter.mangaId, 'series-alpha');
      expect(result.chapter.title, '異世界後宮記 第3話');
      expect(result.chapter.images, hasLength(2));
      expect(
        result.chapter.images[0].url,
        'https://images.jcomic.net/bucket/p1.webp?X-Amz-Signature=1',
      );
      expect(
        result.chapter.images[0].headers?['Cookie'],
        'jcomic_access=verified_user',
      );
      expect(result.chapter.images[0].headers?['Referer'], 'https://jcomic.net');
    });

    test('parseChapter falls back to #eps or default chapter title when h1 is missing', () {
      const epsHtml = '<div id="eps">第5話</div>';
      expect(
        source.parseChapter(epsHtml, 'series-alpha', '5', 1).chapter.title,
        '第5話',
      );

      const emptyHtml = '<div></div>';
      final fallback = source.parseChapter(emptyHtml, 'series-alpha', '5', 1);
      expect(fallback.chapter.title, 'Chapter 5');
      expect(fallback.chapter.images, isEmpty);
    });
  });
}
