import 'package:flutter_test/flutter_test.dart';
import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/sources/mgread.dart';
import 'package:comic_reader/domain/entities/entities.dart';

void main() {
  late MgRead source;

  setUp(() {
    source = MgRead();
  });

  group('MgRead metadata', () {
    test('exposes expected identity and flags', () {
      expect(source.id, 'mgread');
      expect(source.name, 'MgRead');
      expect(source.shortName, 'MGR');
      expect(source.description, 'English manga/manhwa/manhua');
      expect(source.score, 4.0);
      expect(source.href, 'https://mgread.io');
      expect(source.isAdult, true);
      expect(source.disabled, false);
      expect(source.needsProxy, false);
      expect(source.needsCloudflare, false);
      expect(source.usesWebViewFetch, false);
      expect(source.cloudflareUrl, isNull);
      expect(source.requiresLogin, false);
    });

    test('provides desktop User-Agent and Referer default headers', () {
      expect(source.userAgent, contains('Chrome/136.0.0.0'));
      expect(source.defaultHeaders?['User-Agent'], source.userAgent);
      expect(source.defaultHeaders?['Referer'], 'https://mgread.io/');
    });

    test('exposes sort, genre, type, status, and age_rating discovery filters', () {
      final names = source.discoveryFilters.map((f) => f.name).toList();
      expect(names, <String>['sort', 'genre', 'type', 'status', 'age_rating']);

      final sort = source.discoveryFilters.firstWhere((f) => f.name == 'sort');
      expect(sort.defaultValue, 'updated');
      expect(sort.choices.map((c) => c.value), containsAll(<String>['updated', 'new', 'views', 'rating']));
    });
  });

  group('MgRead discovery', () {
    test('prepareDiscoveryFetch hits lightweight home page when using default filters', () {
      final config = source.prepareDiscoveryFetch(1, const {});
      expect(config.url, 'https://mgread.io/');
      expect(config.method, HttpMethod.get);
      expect(config.queryParameters, isNull);
      expect(config.headers?['Referer'], 'https://mgread.io/');
    });

    test('prepareDiscoveryFetch hits advanced-filter endpoint when filters are active', () {
      final config = source.prepareDiscoveryFetch(2, const {
        'sort': 'views',
        'genre': 'action',
        'type': 'comic',
        'status': 'ongoing',
        'age_rating': '18+',
      });
      expect(config.url, 'https://mgread.io/advanced-filter/page/2/');
      expect(config.queryParameters, <String, dynamic>{
        'sort': 'views',
        'genre[]': 'action',
        'type': 'comic',
        'status': 'ongoing',
        'age_rating': '18+',
      });
    });

    test('parseDiscovery aggregates home and heading layouts while upgrading cover size', () {
      const html = '''
        <div class="cards">
          <a href="https://mgread.io/manga/solo-leveling/">
            <img src="https://mgread.io/wp-content/uploads/solo-212x300.webp"
                 alt="Cover image of Solo Leveling" />
          </a>
          <a href="https://mgread.io/manga/solo-leveling/chapter-1/">Chapter 1</a>

          <a href="https://mgread.io/manga/omniscient-reader/">
            <img data-src="https://mgread.io/wp-content/uploads/orv-150x150.jpg"
                 alt="Illustration: generic" />
          </a>
          <a class="uk-link-heading" href="https://mgread.io/manga/omniscient-reader/">
            Omniscient Reader&#039;s Viewpoint
          </a>

          <a href="https://mgread.io/manga/chapter/">Ignored Reserved Slug</a>
        </div>
      ''';

      final items = source.parseDiscovery(html);
      expect(items, hasLength(2));

      expect(items[0].id, 'solo-leveling');
      expect(items[0].sourceId, 'mgread');
      expect(items[0].title, 'Solo Leveling');
      expect(items[0].coverUrl, 'https://mgread.io/wp-content/uploads/solo.webp');
      expect(items[0].headers?['Referer'], 'https://mgread.io/');

      expect(items[1].id, 'omniscient-reader');
      expect(items[1].title, "Omniscient Reader's Viewpoint");
      expect(items[1].coverUrl, 'https://mgread.io/wp-content/uploads/orv.jpg');
    });

    test('parseDiscovery handles empty or malformed HTML gracefully', () {
      expect(source.parseDiscovery(''), isEmpty);
      expect(source.parseDiscovery('<div><a href="/other/">Text</a></div>'), isEmpty);
    });
  });

  group('MgRead search', () {
    test('prepareSearchFetch builds wp-manga search query', () {
      final config = source.prepareSearchFetch('solo leveling', 1, const {});
      expect(config.url, 'https://mgread.io/');
      expect(config.queryParameters, <String, dynamic>{
        's': 'solo leveling',
        'post_type': 'wp-manga',
      });
    });

    test('parseSearch extracts search result cards', () {
      const html = '''
        <a class="uk-link-heading" href="https://mgread.io/manga/nano-machine/">Nano Machine</a>
      ''';
      final results = source.parseSearch(html);
      expect(results, hasLength(1));
      expect(results.single.id, 'nano-machine');
      expect(results.single.title, 'Nano Machine');
    });
  });

  group('MgRead manga info & paginated chapter list', () {
    test('prepareMangaInfoFetch builds /manga/{slug}/ URL', () {
      final config = source.prepareMangaInfoFetch('solo-leveling');
      expect(config.url, 'https://mgread.io/manga/solo-leveling/');
    });

    test('parseMangaInfo extracts ComicSeries JSON-LD metadata and leaves chapters empty', () {
      const html = '''
        <html><head>
          <script type="application/ld+json">
            {
              "@context": "https://schema.org",
              "@graph": [
                {
                  "@type": "ComicSeries",
                  "name": "Solo Leveling",
                  "description": "Weakest hunter &amp; shadow monarch.",
                  "image": {"url": "https://mgread.io/uploads/solo-full.webp"},
                  "genre": ["Action", "Fantasy"]
                }
              ]
            }
          </script>
        </head><body></body></html>
      ''';

      final detail = source.parseMangaInfo(html, 'solo-leveling');
      expect(detail.id, 'solo-leveling');
      expect(detail.sourceId, 'mgread');
      expect(detail.title, 'Solo Leveling');
      expect(detail.coverUrl, 'https://mgread.io/uploads/solo-full.webp');
      expect(detail.description, 'Weakest hunter & shadow monarch.');
      expect(detail.tags, <String>['Action', 'Fantasy']);
      expect(detail.status, MangaStatus.unknown);
      expect(detail.chapters, isEmpty);
    });

    test('parseMangaInfo falls back to HTML selectors when JSON-LD is missing', () {
      const html = '''
        <html><body>
          <h1>Fallback Manga Title</h1>
          <img alt="Cover image of Fallback Manga Title"
               src="https://mgread.io/uploads/fallback.jpg" />
          <div id="manga-description"><p>HTML fallback summary.</p></div>
        </body></html>
      ''';

      final detail = source.parseMangaInfo(html, 'fallback-slug');
      expect(detail.title, 'Fallback Manga Title');
      expect(detail.coverUrl, 'https://mgread.io/uploads/fallback.jpg');
      expect(detail.description, 'HTML fallback summary.');
    });

    test('prepareChapterListFetch builds paginated chapter URL', () {
      final p1 = source.prepareChapterListFetch('solo-leveling', 1);
      expect(p1?.url, 'https://mgread.io/manga/solo-leveling/chapter/page/1/');

      final p3 = source.prepareChapterListFetch('solo-leveling', 3);
      expect(p3?.url, 'https://mgread.io/manga/solo-leveling/chapter/page/3/');
    });

    test('parseChapterList extracts .chapter-item entries and computes uk-pagination state', () {
      const page1Html = '''
        <div class="reading-buttons">
          <a href="https://mgread.io/manga/solo-leveling/chapter-1/">Read First</a>
        </div>
        <div id="chapter-list">
          <div class="chapter-item">
            <a href="https://mgread.io/manga/solo-leveling/chapter-50/">
              <h3>Chapter 50</h3>
            </a>
          </div>
          <div class="chapter-item">
            <a href="https://mgread.io/manga/solo-leveling/chapter-49/">Chapter 49</a>
          </div>
        </div>
        <ul class="uk-pagination">
          <li class="uk-active"><span>1</span></li>
          <li><a href="https://mgread.io/manga/solo-leveling/chapter/page/2/">2</a></li>
          <li><a href="https://mgread.io/manga/solo-leveling/chapter/page/3/">3</a></li>
        </ul>
      ''';

      final page1 = source.parseChapterList(page1Html, 'solo-leveling');
      expect(page1.chapters, hasLength(2));
      expect(page1.chapters[0].id, 'chapter-50');
      expect(page1.chapters[0].title, 'Chapter 50');
      expect(page1.chapters[1].id, 'chapter-49');
      expect(page1.canLoadMore, true);
      expect(page1.nextPage, 2);

      const lastPageHtml = '''
        <div id="chapter-list">
          <div class="chapter-item">
            <a href="https://mgread.io/manga/solo-leveling/chapter-1/"><h3>Chapter 1</h3></a>
          </div>
        </div>
        <ul class="uk-pagination">
          <li><a href="https://mgread.io/manga/solo-leveling/chapter/page/1/">1</a></li>
          <li class="uk-active"><span>3</span></li>
        </ul>
      ''';
      final lastPage = source.parseChapterList(lastPageHtml, 'solo-leveling');
      expect(lastPage.canLoadMore, false);
      expect(lastPage.nextPage, isNull);
    });
  });

  group('MgRead chapter content', () {
    test('prepareChapterFetch and getChapterWebUrl build chapter URL', () {
      final config = source.prepareChapterFetch('solo-leveling', 'chapter-10', 1);
      expect(config.url, 'https://mgread.io/manga/solo-leveling/chapter-10/');
      expect(
        source.getChapterWebUrl('solo-leveling', 'chapter-10'),
        'https://mgread.io/manga/solo-leveling/chapter-10/',
      );
    });

    test('parseChapter extracts unique mg.mgread.io images from src/data-src/data-original-src', () {
      const html = '''
        <div id="chapter-content">
          <img src="https://mgread.io/assets/banner.png" />
          <img src="https://mg.mgread.io/101/10/1.jpg" />
          <img src="https://mg.mgread.io/101/10/1.jpg" />
          <img data-src="https://mg.mgread.io/101/10/2.jpg" />
          <img data-original-src="https://mg.mgread.io/101/10/3.jpg" />
        </div>
      ''';

      final result = source.parseChapter(html, 'solo-leveling', 'chapter-10', 1);
      expect(result.canLoadMore, false);
      expect(
        result.chapter.images.map((i) => i.url).toList(),
        <String>[
          'https://mg.mgread.io/101/10/1.jpg',
          'https://mg.mgread.io/101/10/2.jpg',
          'https://mg.mgread.io/101/10/3.jpg',
        ],
      );
      expect(result.chapter.images.first.headers?['Referer'], 'https://mgread.io/');
    });
  });
}
