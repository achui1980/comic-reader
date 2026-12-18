import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/sources/hmjd9.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Hmjd9 source;

  setUp(() {
    source = Hmjd9();
  });

  group('Hmjd9 metadata', () {
    test('exposes expected identity, flags and discovery filters', () {
      expect(source.id, 'hmjd9');
      expect(source.name, '韓漫基地');
      expect(source.shortName, 'HM');
      expect(source.description, '成人韓漫（繁體中文）');
      expect(source.score, 3.5);
      expect(source.href, 'https://hmjd9.com');
      expect(source.isAdult, isTrue);
      expect(source.needsProxy, isFalse);
      expect(source.needsCloudflare, isFalse);
      expect(source.disabled, isFalse);

      expect(
        source.discoveryFilters.map((f) => f.name).toList(),
        ['category', 'order', 'status'],
      );
      expect(source.discoveryFilters[0].defaultValue, 'all');
      expect(source.discoveryFilters[1].defaultValue, 'time');
      expect(source.discoveryFilters[2].defaultValue, 'all');
    });
  });

  group('Hmjd9 discovery', () {
    test('prepareDiscoveryFetch builds default URL and encodes CJK category segment', () {
      final defaultCfg = source.prepareDiscoveryFetch(1, const {});
      expect(defaultCfg.url, 'https://hmjd9.com/manhua/all/ob/time/st/all/page/1');
      expect(defaultCfg.method, HttpMethod.get);

      final filteredCfg = source.prepareDiscoveryFetch(2, const {
        'category': '有夫之婦',
        'order': 'hits',
        'status': 'completed',
      });
      expect(
        filteredCfg.url,
        'https://hmjd9.com/manhua/${Uri.encodeComponent('有夫之婦')}/ob/hits/st/completed/page/2',
      );
    });

    test('parseDiscovery parses cards and routes .hl-item-sub to date, hits or chapter', () {
      const html = '''
      <div class="hl-vod-list">
        <div class="hl-list-item">
          <a class="hl-item-thumb" href="/manhua-10521.html" data-original="https://p8.jmpic.xyz/cover/10521.jpg" title="社團學姐"></a>
          <div class="hl-item-title"><a href="/manhua-10521.html">社團學姐</a></div>
          <div class="hl-item-sub">2026-08-01</div>
        </div>
        <div class="hl-list-item">
          <a class="hl-item-thumb" href="/manhua-10522.html" data-src="//p8.nnpic.xyz/cover/10522.jpg" title="秘密教學"></a>
          <div class="hl-item-sub">閱讀：5,404,000</div>
        </div>
        <div class="hl-list-item">
          <a class="hl-item-thumb" href="/manhua-10523.html" src="data:image/gif;base64,R0lGODlhAQABAIAAAP///wAAACH5BAEAAAAALAAAAAABAAEAAAICRAEAOw==" title="鄰居姐姐"></a>
          <div class="hl-item-sub">第88話</div>
        </div>
        <div class="hl-list-item">
          <a class="hl-item-thumb" href="/other-link.html"></a>
        </div>
      </div>
      ''';

      final results = source.parseDiscovery(html);
      expect(results, hasLength(3));

      expect(results[0].id, '10521');
      expect(results[0].sourceId, 'hmjd9');
      expect(results[0].title, '社團學姐');
      expect(results[0].coverUrl, 'https://p8.jmpic.xyz/cover/10521.jpg');
      expect(results[0].updateTime, '2026-08-01');
      expect(results[0].popularityText, '更新 2026-08-01');
      expect(results[0].latestChapter, isNull);
      expect(results[0].headers, {'Referer': 'https://hmjd9.com'});

      expect(results[1].id, '10522');
      expect(results[1].title, '秘密教學');
      expect(results[1].coverUrl, 'https://p8.nnpic.xyz/cover/10522.jpg');
      expect(results[1].popularityText, '閱讀：5,404,000');
      expect(results[1].updateTime, isNull);

      expect(results[2].id, '10523');
      expect(results[2].coverUrl, '');
      expect(results[2].latestChapter, '第88話');
    });

    test('parseDiscovery returns empty list on empty HTML', () {
      expect(source.parseDiscovery(''), isEmpty);
      expect(source.parseDiscovery('<html><body>無資料</body></html>'), isEmpty);
    });
  });

  group('Hmjd9 search', () {
    test('prepareSearchFetch targets /catalog.php with key query parameter', () {
      final config = source.prepareSearchFetch('學姐', 1, const {});
      expect(config.url, 'https://hmjd9.com/catalog.php');
      expect(config.queryParameters, {'key': '學姐'});
    });

    test('parseSearch parses catalog result cards', () {
      const html = '''
      <div class="hl-list-item">
        <a class="hl-item-thumb" href="/manhua-10521.html" data-original="https://p8.jmpic.xyz/cover/10521.jpg"></a>
        <div class="hl-item-title"><a href="/manhua-10521.html">社團學姐</a></div>
      </div>
      ''';
      final results = source.parseSearch(html);
      expect(results, hasLength(1));
      expect(results.single.id, '10521');
      expect(results.single.title, '社團學姐');
    });
  });

  group('Hmjd9 manga info & chapter list', () {
    test('prepareMangaInfoFetch targets /manhua-{id}.html and prepareChapterListFetch is null', () {
      expect(
        source.prepareMangaInfoFetch('10521').url,
        'https://hmjd9.com/manhua-10521.html',
      );
      expect(source.prepareChapterListFetch('10521', 1), isNull);
      expect(source.parseChapterList('', '10521').chapters, isEmpty);
    });

    test('parseMangaInfo extracts metadata rows and reverses newest-first chapters to ascending order', () {
      const html = '''
      <html><body>
        <h1 class="hl-dc-title">社團學姐</h1>
        <div class="hl-dc-pic">
          <img data-original="https://p8.jmpic.xyz/cover/10521.jpg" src="/static/loading.gif" />
        </div>
        <div class="hl-full-box">
          <ul>
            <li><em>作者：</em><a href="/author/a">金作家</a><a href="/author/b">李畫師</a></li>
            <li><em>TAG：</em><a href="/tag/1">校園</a><a href="/tag/2">正妹</a></li>
            <li><em>進度：</em>連載中</li>
            <li><em>簡介：</em>大學社團裡的青春曖昧故事。</li>
          </ul>
        </div>
        <ul id="hl-plays-list">
          <li><a href="/manhua-10521/c3Hash99.html" title="第03話">第03話</a></li>
          <li><a href="/manhua-10521/c2Hash88.html">第02話</a></li>
          <li><a href="/manhua-10521/c1Hash77.html">第01話</a></li>
          <li><a href="/invalid/link.html">無效連結</a></li>
        </ul>
      </body></html>
      ''';

      final detail = source.parseMangaInfo(html, '10521');
      expect(detail.id, '10521');
      expect(detail.sourceId, 'hmjd9');
      expect(detail.title, '社團學姐');
      expect(detail.coverUrl, 'https://p8.jmpic.xyz/cover/10521.jpg');
      expect(detail.author, '金作家 & 李畫師');
      expect(detail.tags, ['校園', '正妹']);
      expect(detail.status, MangaStatus.ongoing);
      expect(detail.description, '大學社團裡的青春曖昧故事。');
      expect(detail.latestChapter, '第03話');
      expect(detail.headers, {'Referer': 'https://hmjd9.com'});

      expect(detail.chapters.map((c) => c.id).toList(), [
        'c1Hash77',
        'c2Hash88',
        'c3Hash99',
      ]);
      expect(detail.chapters.first.title, '第01話');
      expect(
        detail.chapters.first.href,
        'https://hmjd9.com/manhua-10521/c1Hash77.html',
      );
    });

    test('parseMangaInfo handles plain-text author, completed status and empty description', () {
      const html = '''
      <html><body>
        <h1>完結韓漫</h1>
        <div class="hl-full-box">
          <ul>
            <li><em>作者：</em>匿名作者</li>
            <li><em>进度：</em>已完結</li>
            <li><em>简介：</em>   </li>
          </ul>
        </div>
      </body></html>
      ''';

      final detail = source.parseMangaInfo(html, '10999');
      expect(detail.title, '完結韓漫');
      expect(detail.author, '匿名作者');
      expect(detail.status, MangaStatus.completed);
      expect(detail.description, isNull);
      expect(detail.chapters, isEmpty);
    });
  });

  group('Hmjd9 chapter reader', () {
    test('prepareChapterFetch sets info-page Referer and getChapterWebUrl returns chapter URL', () {
      final config = source.prepareChapterFetch('10521', 'c1Hash77', 1);
      expect(config.url, 'https://hmjd9.com/manhua-10521/c1Hash77.html');
      expect(config.headers, {'Referer': 'https://hmjd9.com/manhua-10521.html'});
      expect(
        source.getChapterWebUrl('10521', 'c1Hash77'),
        'https://hmjd9.com/manhua-10521/c1Hash77.html',
      );
    });

    test('parseChapter keeps only *pic.xyz CDN images across rotating subdomains and lazy attributes', () {
      const html = '''
      <html>
      <head><title>第01話 - 《社團學姐》無遮擋版免費在線閱讀 - 韓漫基地</title></head>
      <body>
        <img src="https://hmjd9.com/static/images/logo.png" />
        <img data-original="https://p8.jmpic.xyz/upload/10521/01.jpg" src="/static/loading.gif" />
        <img data-src="https://img2.nnpic.xyz/upload/10521/02.jpg" />
        <img src="//p3.xxpic.xyz/upload/10521/03.webp" />
        <img src="https://other-cdn.example.com/ad.jpg" />
      </body>
      </html>
      ''';

      final result = source.parseChapter(html, '10521', 'c1Hash77', 1);
      expect(result.canLoadMore, isFalse);
      expect(result.chapter.id, 'c1Hash77');
      expect(result.chapter.mangaId, '10521');
      expect(result.chapter.title, '第01話');
      expect(result.chapter.images.map((i) => i.url).toList(), [
        'https://p8.jmpic.xyz/upload/10521/01.jpg',
        'https://img2.nnpic.xyz/upload/10521/02.jpg',
        'https://p3.xxpic.xyz/upload/10521/03.webp',
      ]);
      for (final img in result.chapter.images) {
        expect(img.headers, {'Referer': 'https://hmjd9.com'});
      }
    });

    test('parseChapter falls back to generic page label when <title> is missing', () {
      final result = source.parseChapter('<html><body></body></html>', '10521', 'c1', 1);
      expect(result.chapter.title, '第1话');
      expect(result.chapter.images, isEmpty);
    });
  });
}
