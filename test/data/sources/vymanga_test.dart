import 'package:flutter_test/flutter_test.dart';
import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/sources/vymanga.dart';
import 'package:comic_reader/domain/entities/entities.dart';

void main() {
  late VyMangaSource source;

  setUp(() {
    source = VyMangaSource();
  });

  group('VyMangaSource metadata', () {
    test('exposes expected identity, disabled status, and Cloudflare/WebView flags', () {
      expect(source.id, 'vymanga');
      expect(source.name, 'VyManga');
      expect(source.shortName, 'VY');
      expect(source.description, 'English manga aggregator (vymanga.net).');
      expect(source.score, 4.0);
      expect(source.href, 'https://vymanga.net');
      expect(source.disabled, true);
      expect(source.info.disabled, true);
      expect(source.isAdult, false);
      expect(source.needsProxy, true);
      expect(source.needsCloudflare, true);
      expect(source.usesWebViewFetch, true);
      expect(source.cloudflareUrl, 'https://vymanga.net/');
      expect(source.requiresLogin, false);
      expect(source.discoveryFilters, isEmpty);
    });

    test('provides Chrome User-Agent and Referer default headers', () {
      expect(source.userAgent, contains('Chrome/136.0.0.0'));
      expect(source.defaultHeaders?['User-Agent'], source.userAgent);
      expect(source.defaultHeaders?['Referer'], 'https://vymanga.net/');
    });
  });

  group('VyMangaSource discovery & search', () {
    test('prepareDiscoveryFetch reuses /search with empty query and pagination', () {
      final p1 = source.prepareDiscoveryFetch(1, const {});
      expect(p1.url, 'https://vymanga.net/search');
      expect(p1.method, HttpMethod.get);
      expect(p1.queryParameters, <String, dynamic>{'q': '', 'page': '1'});
      expect(p1.timeout, const Duration(seconds: 60));

      final p3 = source.prepareDiscoveryFetch(3, const {});
      expect(p3.queryParameters, <String, dynamic>{'q': '', 'page': '3'});
    });

    test('prepareSearchFetch passes keyword and page to /search', () {
      final config = source.prepareSearchFetch('blue lock', 2, const {});
      expect(config.url, 'https://vymanga.net/search');
      expect(
        config.queryParameters,
        <String, dynamic>{'q': 'blue lock', 'page': '2'},
      );
      expect(config.timeout, const Duration(seconds: 60));
    });

    test('parseDiscovery and parseSearch extract .comic-item cards with data-src priority', () {
      const html = '''
        <section class="results">
          <div class="comic-item">
            <a href="https://vymanga.net/manga/blue-lock" title="Ignored Fallback">
              <img src="https://vymanga.net/images/blank.gif"
                   data-src="https://cdn.vymanga.net/covers/blue-lock.jpg" />
            </a>
            <div class="comic-title">Blue Lock</div>
            <div class="tray-item">Chapter 280 : Awakening</div>
          </div>
          <div class="comic-item">
            <a href="/manga/dandadan" title="Dandadan">
              <img src="https://cdn.vymanga.net/covers/dandadan.jpg" />
            </a>
          </div>
          <div class="comic-item">
            <a href="/other/not-a-manga" title="Invalid"></a>
          </div>
        </section>
      ''';

      final discovery = source.parseDiscovery(html);
      expect(discovery, hasLength(2));

      expect(discovery[0].id, 'blue-lock');
      expect(discovery[0].sourceId, 'vymanga');
      expect(discovery[0].title, 'Blue Lock');
      expect(discovery[0].coverUrl, 'https://cdn.vymanga.net/covers/blue-lock.jpg');
      expect(discovery[0].latestChapter, 'Chapter 280 : Awakening');

      expect(discovery[1].id, 'dandadan');
      expect(discovery[1].title, 'Dandadan');
      expect(discovery[1].coverUrl, 'https://cdn.vymanga.net/covers/dandadan.jpg');
      expect(discovery[1].latestChapter, isNull);

      expect(source.parseSearch(html), discovery);
    });

    test('parseDiscovery tolerates empty or malformed HTML', () {
      expect(source.parseDiscovery(''), isEmpty);
      expect(source.parseDiscovery('<div class="comic-item"></div>'), isEmpty);
    });
  });

  group('VyMangaSource manga info & chapter list', () {
    test('prepareMangaInfoFetch builds /manga/{slug} URL', () {
      final config = source.prepareMangaInfoFetch('blue-lock');
      expect(config.url, 'https://vymanga.net/manga/blue-lock');
      expect(config.timeout, const Duration(seconds: 60));
    });

    test('parseMangaInfo extracts metadata and reverses embedded chapters to oldest-first', () {
      const html = '''
        <html><body>
          <h1 class="title">Blue Lock</h1>
          <span class="content-thumb">
            <img src="https://vymanga.net/blank.gif"
                 data-src="https://cdn.vymanga.net/covers/blue-lock.jpg" />
          </span>
          <ul>
            <li>Author: <a href="/author/kaneshiro">Muneyuki Kaneshiro</a>, <a href="/author/nomura">Yusuke Nomura</a></li>
            <li>Status: Ongoing</li>
            <li>Genres: <a href="/genre/sports">Sports</a> <a href="/genre/shounen">Shounen</a></li>
          </ul>
          <p class="summary">Japan seeks an egoist striker.</p>
          <nav class="chapters">
            <a href="/manga/blue-lock/chapter-2">Chapter 2</a>
            <a href="/manga/blue-lock/chapter-2">Duplicate Chapter 2</a>
            <a href="/manga/blue-lock/chapter-1">Chapter 1</a>
            <a href="/manga/blue-lock">Self Link Ignored</a>
          </nav>
        </body></html>
      ''';

      final detail = source.parseMangaInfo(html, 'blue-lock');
      expect(detail.id, 'blue-lock');
      expect(detail.sourceId, 'vymanga');
      expect(detail.title, 'Blue Lock');
      expect(detail.coverUrl, 'https://cdn.vymanga.net/covers/blue-lock.jpg');
      expect(detail.author, 'Muneyuki Kaneshiro, Yusuke Nomura');
      expect(detail.description, 'Japan seeks an egoist striker.');
      expect(detail.status, MangaStatus.ongoing);
      expect(detail.tags, <String>['Sports', 'Shounen']);
      expect(detail.chapters, hasLength(2));
      expect(detail.chapters.first.id, 'chapter-1');
      expect(detail.chapters.first.title, 'Chapter 1');
      expect(detail.chapters.first.href, 'https://vymanga.net/manga/blue-lock/chapter-1');
      expect(detail.chapters.last.id, 'chapter-2');
    });

    test('parseMangaInfo supports plain-text Author and Completed status', () {
      const html = '''
        <h1>Solo One-Shot</h1>
        <p>Author: Plain Writer</p>
        <p>Status: Completed</p>
      ''';
      final detail = source.parseMangaInfo(html, 'solo-oneshot');
      expect(detail.author, 'Plain Writer');
      expect(detail.status, MangaStatus.completed);
    });

    test('prepareChapterListFetch returns null because chapters are embedded', () {
      expect(source.prepareChapterListFetch('blue-lock', 1), isNull);
      expect(source.parseChapterList('', 'blue-lock').chapters, isEmpty);
    });
  });

  group('VyMangaSource chapter content', () {
    test('prepareChapterFetch and getChapterWebUrl build /manga/{slug}/{chapter} URL', () {
      final config = source.prepareChapterFetch('blue-lock', 'chapter-1', 1);
      expect(config.url, 'https://vymanga.net/manga/blue-lock/chapter-1');
      expect(config.timeout, const Duration(seconds: 60));
      expect(
        source.getChapterWebUrl('blue-lock', 'chapter-1'),
        'https://vymanga.net/manga/blue-lock/chapter-1',
      );
    });

    test('parseChapter prefers data-src, filters blank.gif placeholders, and sets Referer', () {
      const html = '''
        <div class="reading-content">
          <img class="lozad" src="https://vymanga.net/images/blank.gif"
               data-src="https://cdn.vymanga.net/ch1/001.jpg" />
          <img class="chapter-img" src="https://cdn.vymanga.net/ch1/002.jpg" />
          <img src="https://vymanga.net/images/blank.gif" />
        </div>
      ''';

      final result = source.parseChapter(html, 'blue-lock', 'chapter-1', 1);
      expect(result.canLoadMore, false);
      expect(result.chapter.id, 'chapter-1');
      expect(result.chapter.mangaId, 'blue-lock');
      expect(
        result.chapter.images.map((i) => i.url).toList(),
        <String>[
          'https://cdn.vymanga.net/ch1/001.jpg',
          'https://cdn.vymanga.net/ch1/002.jpg',
        ],
      );
      expect(result.chapter.images.first.headers?['Referer'], 'https://vymanga.net/');
    });
  });
}
