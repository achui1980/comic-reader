import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/sources/mangabz.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Mangabz source;

  setUp(() {
    source = Mangabz();
  });

  group('Mangabz metadata', () {
    test('exposes expected identity, flags, headers and discovery filters', () {
      expect(source.id, 'mangabz');
      expect(source.name, '漫畫bz');
      expect(source.shortName, 'MBZ');
      expect(source.description, '繁体中文日漫');
      expect(source.score, 4.0);
      expect(source.href, 'https://mangabz.com');
      expect(source.isAdult, isFalse);
      expect(source.needsProxy, isFalse);
      expect(source.needsCloudflare, isFalse);
      expect(source.disabled, isFalse);
      expect(source.userAgent, contains('iPhone'));
      expect(source.defaultHeaders?['User-Agent'], contains('iPhone'));
      expect(source.defaultHeaders?['Referer'], 'https://mangabz.com/');

      expect(
        source.discoveryFilters.map((f) => f.name).toList(),
        ['tagid', 'status', 'sort'],
      );
      expect(source.discoveryFilters[0].defaultValue, '0');
      expect(source.discoveryFilters[1].defaultValue, '0');
      expect(source.discoveryFilters[2].defaultValue, '10');
    });
  });

  group('Mangabz discovery', () {
    test('prepareDiscoveryFetch builds default page 1 URL without -p suffix', () {
      final config = source.prepareDiscoveryFetch(1, const {});
      expect(config.url, 'https://mangabz.com/manga-list-0-0-10/');
      expect(config.method, HttpMethod.get);
      expect(config.headers?['Referer'], 'https://mangabz.com/');
    });

    test('prepareDiscoveryFetch maps filters and path-based pagination', () {
      final config = source.prepareDiscoveryFetch(3, const {
        'tagid': '31',
        'status': '1',
        'sort': '2',
      });
      expect(config.url, 'https://mangabz.com/manga-list-31-1-2-p3/');
    });

    test('parseDiscovery extracts list cards, resolves covers and skips invalid items', () {
      const html = '''
      <div class="manga-i-list">
        <div class="manga-i-list-item">
          <a href="/242bz/">
            <img class="manga-i-cover" src="//image.mangabz.com/cover/242.jpg" alt="籃球少年王" />
          </a>
          <p class="manga-i-list-title">籃球少年王</p>
          <p class="manga-i-list-subtitle">第50卷</p>
        </div>
        <div class="manga-i-list-item">
          <a href="/242bz/">
            <img class="manga-i-cover" src="https://image.mangabz.com/cover/dup.jpg" />
          </a>
          <p class="manga-i-list-title">重複條目</p>
        </div>
        <div class="manga-i-list-item">
          <a href="/889bz">
            <img data-src="/upload/cover889.jpg" alt="藍色監獄" />
          </a>
        </div>
        <div class="manga-i-list-item">
          <a href="/m16752/">
            <img src="https://image.mangabz.com/cover/ch.jpg" alt="章節連結不應當作漫畫" />
          </a>
          <p class="manga-i-list-title">章節連結</p>
        </div>
        <div class="manga-i-list-item">
          <a href="/999bz/"><img src="https://image.mangabz.com/cover/999.jpg" /></a>
        </div>
      </div>
      ''';

      final list = source.parseDiscovery(html);
      expect(list, hasLength(2));

      expect(list[0].id, '242bz');
      expect(list[0].sourceId, 'mangabz');
      expect(list[0].title, '籃球少年王');
      expect(list[0].coverUrl, 'https://image.mangabz.com/cover/242.jpg');
      expect(list[0].latestChapter, '第50卷');
      expect(list[0].headers?['Referer'], 'https://mangabz.com/');

      expect(list[1].id, '889bz');
      expect(list[1].title, '藍色監獄');
      expect(list[1].coverUrl, 'https://mangabz.com/upload/cover889.jpg');
    });

    test('parseDiscovery returns empty list on empty or unrelated HTML', () {
      expect(source.parseDiscovery(''), isEmpty);
      expect(source.parseDiscovery('<html><body><div>無結果</div></body></html>'), isEmpty);
    });
  });

  group('Mangabz search', () {
    test('prepareSearchFetch encodes keyword and page in queryParameters', () {
      final config = source.prepareSearchFetch('海賊王', 2, const {});
      expect(config.url, 'https://mangabz.com/search/');
      expect(config.queryParameters, {'title': '海賊王', 'page': '2'});
      expect(config.headers?['Referer'], 'https://mangabz.com/');
    });

    test('parseSearch parses .manga-item search cards', () {
      const html = '''
      <div class="manga-list">
        <a class="manga-item" href="/242bz/">
          <img class="manga-item-cover" src="https://image.mangabz.com/242.jpg" />
          <p class="manga-item-title">籃球少年王</p>
          <p class="manga-item-subtitle">日向武史</p>
        </a>
        <div class="manga-item">
          <a href="/510bz/">
            <img data-src="//image.mangabz.com/510.jpg" alt="排球少年" />
          </a>
          <p class="manga-item-subtitle">古館春一</p>
        </div>
      </div>
      ''';

      final results = source.parseSearch(html);
      expect(results, hasLength(2));
      expect(results[0].id, '242bz');
      expect(results[0].title, '籃球少年王');
      expect(results[0].author, '日向武史');
      expect(results[0].coverUrl, 'https://image.mangabz.com/242.jpg');

      expect(results[1].id, '510bz');
      expect(results[1].title, '排球少年');
      expect(results[1].author, '古館春一');
      expect(results[1].coverUrl, 'https://image.mangabz.com/510.jpg');
    });

    test('parseSearch falls back to .manga-i-list-item layout and handles empty HTML', () {
      const fallbackHtml = '''
      <div class="manga-i-list-item">
        <a href="/777bz/">
          <img class="manga-i-cover" src="https://image.mangabz.com/777.jpg" />
        </a>
        <p class="manga-i-list-title">咒術迴戰</p>
      </div>
      ''';
      final results = source.parseSearch(fallbackHtml);
      expect(results, hasLength(1));
      expect(results.single.id, '777bz');
      expect(results.single.title, '咒術迴戰');

      expect(source.parseSearch('<html></html>'), isEmpty);
    });
  });

  group('Mangabz manga info & chapter list', () {
    test('prepareMangaInfoFetch targets /{mangaId}/', () {
      final config = source.prepareMangaInfoFetch('242bz');
      expect(config.url, 'https://mangabz.com/242bz/');
      expect(config.headers?['Referer'], 'https://mangabz.com/');
    });

    test('prepareChapterListFetch is null and parseChapterList returns empty', () {
      expect(source.prepareChapterListFetch('242bz', 1), isNull);
      final listResult = source.parseChapterList('', '242bz');
      expect(listResult.chapters, isEmpty);
      expect(listResult.canLoadMore, isFalse);
    });

    test('parseMangaInfo extracts full metadata, ongoing status and chapters', () {
      const html = '''
      <html><body>
        <img class="detail-bar-img" src="//image.mangabz.com/cover/242.jpg" />
        <p class="detail-main-title"> 籃球少年王 </p>
        <p class="detail-main-subtitle">
          <span class="block">作者：<a href="/author/1/"><span>日向武史</span></a><a href="/author/2/"><span>協力者</span></a></span>
          <span class="block">題材：<span>熱血</span><span>運動</span></span>
        </p>
        <p class="detail-main-content">車谷空雖然身材矮小，卻懷抱對籃球的無限熱情。</p>
        <div class="detail-list-title">
          <span class="detail-list-left">連載中</span>
        </div>
        <div class="detail-list-item">
          <a href="/manga-list-34-0-10/">運動分類干擾連結</a>
          <a href="/m16752/">第1卷</a>
          <a href="/m16752/">第1卷重複</a>
          <a href="/m16753">第2卷</a>
          <a href="/m16754/">   </a>
        </div>
      </body></html>
      ''';

      final detail = source.parseMangaInfo(html, '242bz');
      expect(detail.id, '242bz');
      expect(detail.sourceId, 'mangabz');
      expect(detail.title, '籃球少年王');
      expect(detail.coverUrl, 'https://image.mangabz.com/cover/242.jpg');
      expect(detail.author, '日向武史, 協力者');
      expect(detail.tags, ['熱血', '運動']);
      expect(detail.description, '車谷空雖然身材矮小，卻懷抱對籃球的無限熱情。');
      expect(detail.status, MangaStatus.ongoing);
      expect(detail.headers?['Referer'], 'https://mangabz.com/');

      expect(detail.chapters, hasLength(2));
      expect(detail.chapters[0].id, 'm16752');
      expect(detail.chapters[0].mangaId, '242bz');
      expect(detail.chapters[0].title, '第1卷');
      expect(detail.chapters[0].href, 'https://mangabz.com/m16752/');
      expect(detail.chapters[1].id, 'm16753');
      expect(detail.chapters[1].title, '第2卷');
    });

    test('parseMangaInfo handles plain-text author and completed status', () {
      const html = '''
      <html><body>
        <p class="detail-main-title">鬼滅之刃</p>
        <p class="detail-main-subtitle">
          <span class="block">作者：吾峠呼世晴</span>
          <span class="block">题材：<span>奇幻</span></span>
        </p>
        <span class="detail-list-left">已完結</span>
      </body></html>
      ''';

      final detail = source.parseMangaInfo(html, '555bz');
      expect(detail.author, '吾峠呼世晴');
      expect(detail.tags, ['奇幻']);
      expect(detail.status, MangaStatus.completed);
      expect(detail.chapters, isEmpty);
    });
  });

  group('Mangabz chapter reader', () {
    test('prepareChapterFetch and getChapterWebUrl point to reader page', () {
      final config = source.prepareChapterFetch('242bz', 'm16752', 1);
      expect(config.url, 'https://mangabz.com/m16752/');
      expect(config.headers?['Referer'], 'https://mangabz.com/');
      expect(
        source.getChapterWebUrl('242bz', 'm16752'),
        'https://mangabz.com/m16752/',
      );
    });

    test('parseChapter unpacks Dean-Edwards script, deduplicates multi-page URLs and sets Referer', () {
      // Unpacked JS:
      // var newImgs=["https://image.mangabz.com/1/242/16752/1_8821.jpg?cid=16752&key=a1b2c3&uk=u1",
      //              "https://image.mangabz.com/1/242/16752/2_4192.jpg?cid=16752&key=a1b2c3&uk=u1",
      //              "https://image.mangabz.com/1/242/16752/3_9012.jpg?cid=16752&key=a1b2c3&uk=u1",
      //              "https://image.mangabz.com/1/242/16752/1_8821.jpg?cid=16752&key=a1b2c3&uk=u1"];
      const html = '''
      <html>
      <head><title>籃球少年王漫畫_第1卷_在線漫畫閱讀_漫畫bz</title></head>
      <body>
      <script type="text/javascript">
      eval(function(p,a,c,k,e,d){e=function(c){return c.toString(36)};if(!''.replace(/^/,String)){while(c--){d[c.toString(a)]=k[c]||c.toString(a)}k=[function(e){return d[e]}];e=function(){return'\\w+'};c=1};while(c--){if(k[c]){p=p.replace(new RegExp('\\b'+e(c)+'\\b','g'),k[c])}}return p}('0 1=["2://3.4.5/6/7/8/9.a?b=8&c=d&e=f","2://3.4.5/6/7/8/g.a?b=8&c=d&e=f","2://3.4.5/6/7/8/h.a?b=8&c=d&e=f","2://3.4.5/6/7/8/9.a?b=8&c=d&e=f"];',36,18,'var|newImgs|https|image|mangabz|com|1|242|16752|1_8821|jpg|cid|key|a1b2c3|uk|u1|2_4192|3_9012'.split('|'),0,{}))
      </script>
      </body>
      </html>
      ''';

      final result = source.parseChapter(html, '242bz', 'm16752', 1);
      expect(result.canLoadMore, isFalse);
      expect(result.chapter.id, 'm16752');
      expect(result.chapter.mangaId, '242bz');
      expect(result.chapter.title, '第1卷');
      expect(result.chapter.headers?['Referer'], 'https://mangabz.com/m16752/');

      expect(result.chapter.images, hasLength(3));
      expect(result.chapter.images.map((i) => i.url).toList(), [
        'https://image.mangabz.com/1/242/16752/1_8821.jpg?cid=16752&key=a1b2c3&uk=u1',
        'https://image.mangabz.com/1/242/16752/2_4192.jpg?cid=16752&key=a1b2c3&uk=u1',
        'https://image.mangabz.com/1/242/16752/3_9012.jpg?cid=16752&key=a1b2c3&uk=u1',
      ]);
      for (final img in result.chapter.images) {
        expect(img.headers?['Referer'], 'https://mangabz.com/m16752/');
        expect(img.headers?['User-Agent'], contains('iPhone'));
      }
    });

    test('parseChapter supports fallback packed script matcher and missing packed block', () {
      // Space before .split('|') bypasses JsUnpacker.findPackedScript and triggers _findPackedFallback.
      const fallbackPackedHtml = '''
      <html><head><title>無底線標題</title></head><body><script>
      eval(function(p,a,c,k,e,d){return p}('0=["1://2.3.4/5/6.7"];',10,8,'imgs|https|image|mangabz|com|99|1|jpg' .split('|'),0,{}))
      </script></body></html>
      ''';

      final res = source.parseChapter(fallbackPackedHtml, '99bz', 'm99', 1);
      expect(res.chapter.title, '');
      expect(res.chapter.images, hasLength(1));
      expect(res.chapter.images.single.url, 'https://image.mangabz.com/99/1.jpg');

      final emptyRes = source.parseChapter('<html><body>無腳本</body></html>', '99bz', 'm99', 1);
      expect(emptyRes.chapter.images, isEmpty);
    });
  });
}
