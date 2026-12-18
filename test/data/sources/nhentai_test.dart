import 'package:flutter_test/flutter_test.dart';

import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/sources/nhentai.dart';
import 'package:comic_reader/domain/entities/entities.dart';

const _galleryListHtml = '''
<html>
<body>
<div class="container index-container">
  <div class="gallery">
    <a href="/g/512345/" class="cover">
      <img data-src="https://zrocdn.xyz/galleries/3100123/cover.jpg" src="data:image/gif;base64,R0lGODlhAQABAIAAAP///wAAACH5BAEAAAAALAAAAAABAAEAAAICRAEAOw==" />
      <div class="caption">[Circle (Artist)] First NH Gallery</div>
    </a>
  </div>
  <div class="gallery">
    <a href="/g/512346/" class="cover">
      <img src="//zrocdn.xyz/galleries/3100124/thumb.webp" alt="Fallback Alt Title" />
    </a>
  </div>
  <div class="gallery">
    <a href="/invalid/link/" class="cover">
      <div class="caption">Should Be Skipped</div>
    </a>
  </div>
</div>
</body>
</html>
''';

const _galleryDetailAndChapterHtml = '''
<html>
<body>
<div id="bigcontainer">
  <div id="cover">
    <a href="/g/512345/1/">
      <img data-src="https://zrocdn.xyz/galleries/3100123/cover.jpg" />
    </a>
  </div>
  <div id="info">
    <h1 class="title">
      <span class="before">[Circle (Artist A)]</span>
      <span class="pretty">Pretty Doujin Title</span>
      <span class="after">[English]</span>
    </h1>
    <section id="tags">
      <div class="tag-container field-name">
        Parodies:
        <span class="tags"><a href="/parody/original/"><span class="name">original</span></a></span>
      </div>
      <div class="tag-container field-name">
        Tags:
        <span class="tags">
          <a href="/tag/full-color/"><span class="name">full color</span></a>
          <a href="/tag/sole-female/"><span class="name">sole female</span></a>
        </span>
      </div>
      <div class="tag-container field-name">
        Artists:
        <span class="tags">
          <a href="/artist/artist-a/"><span class="name">artist a</span></a>
          <a href="/artist/artist-b/"><span class="name">artist b</span></a>
        </span>
      </div>
      <div class="tag-container field-name">
        Pages:
        <span class="tags"><span class="name">3</span></span>
      </div>
    </section>
  </div>
  <div id="thumbnail-container">
    <div class="thumb-container">
      <a class="gallerythumb" href="/g/512345/1/">
        <img data-src="https://zrocdn.xyz/galleries/3100123/1t.jpg" />
      </a>
    </div>
    <div class="thumb-container">
      <a class="gallerythumb" href="/g/512345/2/">
        <img data-src="https://zrocdn.xyz/galleries/3100123/2t.png" />
      </a>
    </div>
    <div class="thumb-container">
      <a class="gallerythumb" href="/g/512345/3/">
        <img data-src="https://zrocdn.xyz/galleries/3100123/3t.webp" />
      </a>
    </div>
  </div>
</div>
</body>
</html>
''';

void main() {
  late NHentai source;

  setUp(() {
    source = NHentai();
  });

  group('NHentai metadata', () {
    test('exposes expected metadata and capability flags', () {
      expect(source.id, 'nhentai');
      expect(source.name, 'NHentai');
      expect(source.shortName, 'NH');
      expect(source.description, 'English doujinshi gallery');
      expect(source.score, 4.0);
      expect(source.href, 'https://nhentai.to');
      expect(source.isAdult, isTrue);
      expect(source.needsProxy, isTrue);
      expect(source.needsCloudflare, isFalse);
      expect(source.requiresLogin, isFalse);
      expect(source.supportsAutoLogin, isFalse);
      expect(source.firstPage, 1);
    });

    test('exposes sort filters for discovery and search', () {
      expect(source.discoveryFilters, hasLength(1));
      final discSort = source.discoveryFilters.single;
      expect(discSort.name, 'sort');
      expect(discSort.defaultValue, 'popular-week');
      expect(
        discSort.choices.map((c) => c.value).toList(),
        ['', 'popular-today', 'popular-week', 'popular'],
      );

      expect(source.searchFilters, hasLength(1));
      expect(source.searchFilters.single.defaultValue, '');
    });
  });

  group('NHentai discovery', () {
    test('prepareDiscoveryFetch defaults to popular-week and honors Recent',
        () {
      // Missing 'sort' key falls back to popular-week
      final defaultCfg = source.prepareDiscoveryFetch(1, {});
      expect(defaultCfg.url, 'https://nhentai.to/search');
      expect(defaultCfg.method, HttpMethod.get);
      expect(defaultCfg.queryParameters, {
        'page': '1',
        'q': '*',
        'sort': 'popular-week',
      });

      // Explicit empty string means Recent -> omits 'sort' param
      final recentCfg = source.prepareDiscoveryFetch(2, {'sort': ''});
      expect(recentCfg.queryParameters, {
        'page': '2',
        'q': '*',
      });

      // Explicit popular-today
      final todayCfg =
          source.prepareDiscoveryFetch(3, {'sort': 'popular-today'});
      expect(todayCfg.queryParameters, {
        'page': '3',
        'q': '*',
        'sort': 'popular-today',
      });
    });

    test('parseDiscovery parses gallery cards and normalizes URLs', () {
      final list = source.parseDiscovery(_galleryListHtml);
      expect(list, hasLength(2));

      expect(list[0].id, '512345');
      expect(list[0].sourceId, 'nhentai');
      expect(list[0].title, '[Circle (Artist)] First NH Gallery');
      expect(
        list[0].coverUrl,
        'https://zrocdn.xyz/galleries/3100123/cover.jpg',
      );

      expect(list[1].id, '512346');
      expect(list[1].title, 'Fallback Alt Title');
      expect(
        list[1].coverUrl,
        'https://zrocdn.xyz/galleries/3100124/thumb.webp',
      );
    });

    test('parseDiscovery handles empty HTML and data-URI placeholders', () {
      expect(source.parseDiscovery(''), isEmpty);

      const dataUriOnly = '''
      <div class="gallery">
        <a href="/g/100/"><img src="data:image/gif;base64,AAAA" /><div class="caption">No Cover</div></a>
      </div>
      ''';
      final items = source.parseDiscovery(dataUriOnly);
      expect(items, hasLength(1));
      expect(items.single.coverUrl, '');
    });
  });

  group('NHentai search', () {
    test('prepareSearchFetch encodes query, page, and optional sort', () {
      final plain = source.prepareSearchFetch('full color', 1, {});
      expect(plain.url, 'https://nhentai.to/search');
      expect(plain.queryParameters, {
        'q': 'full color',
        'page': '1',
      });

      final sorted =
          source.prepareSearchFetch('glasses', 4, {'sort': 'popular'});
      expect(sorted.queryParameters, {
        'q': 'glasses',
        'page': '4',
        'sort': 'popular',
      });
    });

    test('parseSearch delegates to gallery list parser', () {
      final results = source.parseSearch(_galleryListHtml);
      expect(results.map((m) => m.id).toList(), ['512345', '512346']);
    });
  });

  group('NHentai manga info & chapter list', () {
    test('prepareMangaInfoFetch targets /g/{id}/', () {
      final config = source.prepareMangaInfoFetch('512345');
      expect(config.url, 'https://nhentai.to/g/512345/');
    });

    test('parseMangaInfo extracts pretty title, cover, artists, tags, and pages',
        () {
      final detail =
          source.parseMangaInfo(_galleryDetailAndChapterHtml, '512345');

      expect(detail.id, '512345');
      expect(detail.sourceId, 'nhentai');
      expect(detail.title, 'Pretty Doujin Title');
      expect(
        detail.coverUrl,
        'https://zrocdn.xyz/galleries/3100123/cover.jpg',
      );
      expect(detail.author, 'artist a, artist b');
      expect(detail.tags, ['full color', 'sole female']);
      expect(detail.status, MangaStatus.completed);
      expect(detail.chapters, hasLength(1));
      expect(detail.chapters.single.id, '1');
      expect(detail.chapters.single.mangaId, '512345');
      expect(detail.chapters.single.title, '3 pages');
    });

    test('prepareChapterListFetch returns null and parseChapterList is empty',
        () {
      expect(source.prepareChapterListFetch('512345', 1), isNull);
      expect(source.parseChapterList('', '512345').chapters, isEmpty);
    });
  });

  group('NHentai chapter image extraction', () {
    test('prepareChapterFetch targets /g/{id}/', () {
      final config = source.prepareChapterFetch('512345', '1', 1);
      expect(config.url, 'https://nhentai.to/g/512345/');
    });

    test('parseChapter maps jpg, png, and webp thumbnails to full URLs', () {
      final result = source.parseChapter(
        _galleryDetailAndChapterHtml,
        '512345',
        '1',
        1,
      );

      expect(result.canLoadMore, isFalse);
      expect(result.chapter.id, '1');
      expect(result.chapter.mangaId, '512345');
      expect(result.chapter.title, 'Pretty Doujin Title');
      expect(
        result.chapter.images.map((i) => i.url).toList(),
        [
          'https://zrocdn.xyz/galleries/3100123/1.jpg',
          'https://zrocdn.xyz/galleries/3100123/2.png',
          'https://zrocdn.xyz/galleries/3100123/3.webp',
        ],
      );
    });

    test('parseChapter supports non-lazy src thumbnails and cover fallback',
        () {
      const nonLazyHtml = '''
      <html><body>
        <h1>Non Lazy Gallery</h1>
        <img src="https://zrocdn.xyz/galleries/999/1t.webp" />
        <img src="https://zrocdn.xyz/galleries/999/2t.png" />
      </body></html>
      ''';
      final nonLazy = source.parseChapter(nonLazyHtml, '777', '1', 1);
      expect(nonLazy.chapter.title, 'Non Lazy Gallery');
      expect(nonLazy.chapter.images.map((i) => i.url).toList(), [
        'https://zrocdn.xyz/galleries/999/1.webp',
        'https://zrocdn.xyz/galleries/999/2.png',
      ]);

      const coverFallbackHtml = '''
      <html><body>
        <h1>Cover Fallback</h1>
        <div id="cover"><img src="https://zrocdn.xyz/galleries/888/cover.jpg" /></div>
        <div>2 pages</div>
      </body></html>
      ''';
      final fallback = source.parseChapter(coverFallbackHtml, '888', '1', 1);
      expect(fallback.chapter.images.map((i) => i.url).toList(), [
        'https://zrocdn.xyz/galleries/888/1.jpg',
        'https://zrocdn.xyz/galleries/888/2.jpg',
      ]);
    });

    test('parseChapter returns empty images on empty HTML', () {
      final result = source.parseChapter('<html></html>', '512345', '1', 1);
      expect(result.chapter.images, isEmpty);
    });
  });
}
