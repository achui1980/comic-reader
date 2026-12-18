import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/sources/ehentai.dart';
import 'package:comic_reader/domain/entities/entities.dart';

const _extendedListHtml = '''
<html>
<body>
<table class="itg gltc">
  <tr>
    <th>Category</th>
    <th>Name</th>
  </tr>
  <tr>
    <td class="gl1c">Manga</td>
    <td class="gl2c">
      <div class="glthumb">
        <img data-src="https://ehgt.org/t/aa/bb/aabb11_l.jpg" src="https://ehgt.org/g/blank.gif" />
      </div>
    </td>
    <td class="gl3c glname">
      <a href="https://e-hentai.org/g/2987654/1a2b3c4d5e/">
        <div class="glink">[Circle (Author)] Sample Gallery One [Chinese]</div>
      </a>
    </td>
  </tr>
  <tr>
    <td class="gl1c">Doujinshi</td>
    <td class="gl2c">
      <img src="https://ehgt.org/t/cc/dd/ccdd22_l.jpg" />
    </td>
    <td class="gl3c glname">
      <a href="https://e-hentai.org/g/2987655/abcdef0123/">
        <div class="glink">Sample Gallery Two</div>
      </a>
    </td>
  </tr>
</table>
</body>
</html>
''';

const _thumbnailListHtml = '''
<html>
<body>
<div class="itg gld">
  <div class="gl1t">
    <a href="https://e-hentai.org/g/1112223/deadbeef99/">
      <img data-src="https://ehgt.org/t/11/22/thumb.jpg" title="Thumb Mode Gallery" />
    </a>
  </div>
</div>
</body>
</html>
''';

const _galleryDetailHtml = '''
<html>
<body>
  <h1 id="gn">[Artist] Test EH Gallery</h1>
  <h1 id="gj">[アーティスト] テストギャラリー</h1>
  <div id="gd1">
    <div style="width:250px; height:356px; background:transparent url(https://ehgt.org/w/01/234/cover_main.webp) 0 0 no-repeat"></div>
  </div>
  <div id="gdn"><a href="https://e-hentai.org/uploader/TestUploader">TestUploader</a></div>
  <div id="gdd">
    <table>
      <tr><td class="gdt1">Posted:</td><td class="gdt2">2026-03-15 14:30</td></tr>
      <tr><td class="gdt1">Language:</td><td class="gdt2">Chinese</td></tr>
      <tr><td class="gdt1">Length:</td><td class="gdt2">42 pages</td></tr>
    </table>
  </div>
  <div id="taglist">
    <table>
      <tr>
        <td class="tc">language:</td>
        <td>
          <div><a href="/tag/language:chinese">chinese</a></div>
          <div><a href="/tag/language:translated">translated</a></div>
        </td>
      </tr>
      <tr>
        <td class="tc">female:</td>
        <td>
          <div><a href="/tag/female: glasses">glasses</a></div>
        </td>
      </tr>
    </table>
  </div>
</body>
</html>
''';

const _galleryThumbPage0Html = '''
<html>
<body>
  <table class="ptt">
    <tr>
      <td class="ptds"><a href="https://e-hentai.org/g/2987654/1a2b3c4d5e/?p=0">1</a></td>
      <td><a href="https://e-hentai.org/g/2987654/1a2b3c4d5e/?p=1">2</a></td>
    </tr>
  </table>
  <div id="gdt" class="gt200">
    <a href="https://e-hentai.org/s/aaaa111111/2987654-1"><img src="https://ehgt.org/t/1.jpg" /></a>
    <a href="https://e-hentai.org/s/bbbb222222/2987654-2"><img src="https://ehgt.org/t/2.jpg" /></a>
  </div>
</body>
</html>
''';

const _galleryThumbLastPageHtml = '''
<html>
<body>
  <table class="ptt">
    <tr>
      <td><a href="https://e-hentai.org/g/2987654/1a2b3c4d5e/?p=0">1</a></td>
      <td class="ptds"><a href="https://e-hentai.org/g/2987654/1a2b3c4d5e/?p=1">2</a></td>
    </tr>
  </table>
  <div id="gdt">
    <div class="gdtm">
      <div><a href="https://e-hentai.org/s/cccc333333/2987654-3"><img src="https://ehgt.org/t/3.jpg" /></a></div>
    </div>
  </div>
</body>
</html>
''';

const _singleImagePageHtml = '''
<html>
<body>
  <div id="i3">
    <a onclick="return load_image(2, 'bbbb222222')">
      <img id="img" src="https://xyz.hath.network:443/h/1234567890abcdef/keystamp=1700000000-1122/001.jpg" style="height:1400px;width:980px" />
    </a>
  </div>
</body>
</html>
''';

void main() {
  late EHentai source;

  setUp(() {
    source = EHentai();
  });

  group('EHentai metadata', () {
    test('exposes expected metadata and capability flags', () {
      expect(source.id, 'ehentai');
      expect(source.name, 'E-Hentai');
      expect(source.shortName, 'EH');
      expect(source.score, 4.0);
      expect(source.href, 'https://e-hentai.org');
      expect(source.isAdult, isTrue);
      expect(source.needsProxy, isTrue);
      expect(source.needsCloudflare, isFalse);
      expect(source.requiresLogin, isFalse);
      expect(source.supportsAutoLogin, isFalse);
      expect(source.firstPage, 0);
      expect(source.defaultHeaders, {
        'Referer': 'https://e-hentai.org',
        'Cookie': 'nw=1',
      });
      expect(source.injectedJavaScript, isNotNull);
      expect(source.injectedJavaScript, contains('flutter_inappwebview'));
    });

    test('exposes category discovery filter and empty search filters', () {
      expect(source.discoveryFilters, hasLength(1));
      final cat = source.discoveryFilters.single;
      expect(cat.name, 'category');
      expect(cat.defaultValue, '0');
      expect(
        cat.choices.map((c) => c.value).toList(),
        ['0', '2', '4', '8', '16', '32', '64', '256', '512'],
      );
      expect(source.searchFilters, isEmpty);
    });
  });

  group('EHentai discovery', () {
    test('prepareDiscoveryFetch uses 0-based page and f_cats bitmask', () {
      final defaultCfg = source.prepareDiscoveryFetch(0, {});
      expect(defaultCfg.url, 'https://e-hentai.org');
      expect(defaultCfg.method, HttpMethod.get);
      expect(defaultCfg.queryParameters, {'page': '0'});

      // Doujinshi = 2 -> excluded mask = 1023 - 2 = 1021
      final filteredCfg =
          source.prepareDiscoveryFetch(2, {'category': '2'});
      expect(filteredCfg.queryParameters, {
        'page': '2',
        'f_cats': '1021',
      });
    });

    test('parseDiscovery parses extended table and thumbnail grid layouts', () {
      final tableItems = source.parseDiscovery(_extendedListHtml);
      expect(tableItems, hasLength(2));
      expect(tableItems[0].id, '2987654_1a2b3c4d5e');
      expect(tableItems[0].sourceId, 'ehentai');
      expect(
        tableItems[0].title,
        '[Circle (Author)] Sample Gallery One [Chinese]',
      );
      // Prefers data-src over blank placeholder src
      expect(tableItems[0].coverUrl, 'https://ehgt.org/t/aa/bb/aabb11_l.jpg');
      expect(tableItems[1].id, '2987655_abcdef0123');
      expect(tableItems[1].coverUrl, 'https://ehgt.org/t/cc/dd/ccdd22_l.jpg');

      final thumbItems = source.parseDiscovery(_thumbnailListHtml);
      expect(thumbItems, hasLength(1));
      expect(thumbItems.single.id, '1112223_deadbeef99');
      expect(thumbItems.single.title, 'Thumb Mode Gallery');
      expect(thumbItems.single.coverUrl, 'https://ehgt.org/t/11/22/thumb.jpg');
    });

    test('parseDiscovery returns empty list on empty or invalid HTML', () {
      expect(source.parseDiscovery(''), isEmpty);
      expect(
        source.parseDiscovery('<html><body><p>No hits found</p></body></html>'),
        isEmpty,
      );
    });
  });

  group('EHentai search', () {
    test('prepareSearchFetch passes f_search keyword and page', () {
      final config =
          source.prepareSearchFetch('language:chinese glasses', 1, {});
      expect(config.url, 'https://e-hentai.org');
      expect(config.queryParameters, {
        'f_search': 'language:chinese glasses',
        'page': '1',
      });
    });

    test('parseSearch parses gallery list HTML', () {
      final results = source.parseSearch(_extendedListHtml);
      expect(results, hasLength(2));
      expect(results.first.id, '2987654_1a2b3c4d5e');
    });
  });

  group('EHentai manga info & chapter list', () {
    test('prepareMangaInfoFetch splits gid_token into /g/gid/token/', () {
      final config = source.prepareMangaInfoFetch('2987654_1a2b3c4d5e');
      expect(config.url, 'https://e-hentai.org/g/2987654/1a2b3c4d5e/');
    });

    test('parseMangaInfo extracts title, cover, uploader, tags, and pages', () {
      final detail =
          source.parseMangaInfo(_galleryDetailHtml, '2987654_1a2b3c4d5e');

      expect(detail.id, '2987654_1a2b3c4d5e');
      expect(detail.sourceId, 'ehentai');
      expect(detail.title, '[Artist] Test EH Gallery');
      expect(detail.coverUrl, 'https://ehgt.org/w/01/234/cover_main.webp');
      expect(detail.author, 'TestUploader');
      expect(detail.description, 'Uploader: TestUploader');
      expect(detail.tags, ['chinese', 'translated', 'glasses']);
      expect(detail.status, MangaStatus.completed);
      expect(detail.updateTime, '2026-03-15 14:30');
      expect(detail.chapters, hasLength(1));
      expect(detail.chapters.single.id, '1');
      expect(detail.chapters.single.mangaId, '2987654_1a2b3c4d5e');
      expect(detail.chapters.single.title, '42 pages');
    });

    test('parseMangaInfo falls back to #gj title and thumbnail cover', () {
      const fallbackHtml = '''
      <html><body>
        <h1 id="gj">Japanese Fallback Title</h1>
        <div class="gdtl"><img src="https://ehgt.org/t/fallback.jpg" /></div>
      </body></html>
      ''';
      final detail = source.parseMangaInfo(fallbackHtml, '100_abcdef');
      expect(detail.title, 'Japanese Fallback Title');
      expect(detail.coverUrl, 'https://ehgt.org/t/fallback.jpg');
      expect(detail.chapters.single.title, '? pages');
    });

    test('prepareChapterListFetch returns null and parseChapterList is empty',
        () {
      expect(source.prepareChapterListFetch('2987654_1a2b3c4d5e', 0), isNull);
      expect(
        source.parseChapterList('', '2987654_1a2b3c4d5e').chapters,
        isEmpty,
      );
    });
  });

  group('EHentai chapter pagination & single image page resolution', () {
    test('prepareChapterFetch requests gallery thumbnail page when extra is null',
        () {
      final config =
          source.prepareChapterFetch('2987654_1a2b3c4d5e', '1', 0);
      expect(config.url, 'https://e-hentai.org/g/2987654/1a2b3c4d5e/');
      expect(config.queryParameters, {
        'p': '0',
        'inline_set': 'ts_l',
      });
    });

    test('prepareChapterFetch resolves individual imagePageUrl from extra JSON',
        () {
      final extraJson = jsonEncode([
        'https://e-hentai.org/s/aaaa111111/2987654-1',
        'https://e-hentai.org/s/bbbb222222/2987654-2',
      ]);

      final page1Cfg = source.prepareChapterFetch(
        '2987654_1a2b3c4d5e',
        '1',
        1,
        extra: extraJson,
      );
      expect(page1Cfg.url, 'https://e-hentai.org/s/bbbb222222/2987654-2');
      expect(page1Cfg.queryParameters, isNull);

      // Out-of-range page falls back to gallery thumbnail fetch
      final fallbackCfg = source.prepareChapterFetch(
        '2987654_1a2b3c4d5e',
        '1',
        5,
        extra: extraJson,
      );
      expect(fallbackCfg.url, 'https://e-hentai.org/g/2987654/1a2b3c4d5e/');
      expect(fallbackCfg.queryParameters?['p'], '5');
    });

    test('parseChapter extracts imagePageUrls and pagination on page 0', () {
      final result = source.parseChapter(
        _galleryThumbPage0Html,
        '2987654_1a2b3c4d5e',
        '1',
        0,
      );

      expect(result.chapter.images, isEmpty);
      expect(result.canLoadMore, isTrue);
      expect(result.nextPage, 1);
      expect(result.nextExtra, isA<String>());

      final urls = (jsonDecode(result.nextExtra as String) as List).cast<String>();
      expect(urls, [
        'https://e-hentai.org/s/aaaa111111/2987654-1',
        'https://e-hentai.org/s/bbbb222222/2987654-2',
      ]);
    });

    test('parseChapter sets canLoadMore false on last gallery thumbnail page',
        () {
      final result = source.parseChapter(
        _galleryThumbLastPageHtml,
        '2987654_1a2b3c4d5e',
        '1',
        1,
      );

      expect(result.chapter.images, isEmpty);
      expect(result.canLoadMore, isFalse);
      expect(result.nextPage, isNull);

      final urls = (jsonDecode(result.nextExtra as String) as List).cast<String>();
      expect(urls, ['https://e-hentai.org/s/cccc333333/2987654-3']);
    });

    test('parseChapter extracts full image URL from single image page HTML',
        () {
      final result = source.parseChapter(
        _singleImagePageHtml,
        '2987654_1a2b3c4d5e',
        '1',
        0,
      );

      expect(result.chapter.images, hasLength(1));
      expect(
        result.chapter.images.single.url,
        'https://xyz.hath.network:443/h/1234567890abcdef/keystamp=1700000000-1122/001.jpg',
      );
      expect(result.chapter.images.single.scrambleType, ScrambleType.none);
      expect(result.canLoadMore, isTrue);
      expect(result.nextPage, 1);
      expect(source.parseChapterImagePage(_singleImagePageHtml), isNull);
    });

    test('parseChapter returns empty ChapterResult when HTML has no links', () {
      final empty = source.parseChapter('<html><body></body></html>', '1_a', '1', 0);
      expect(empty.chapter.images, isEmpty);
      expect(empty.canLoadMore, isFalse);
      expect(empty.nextExtra, isNull);
    });
  });
}
