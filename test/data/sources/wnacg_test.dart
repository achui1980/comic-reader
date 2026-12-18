import 'package:flutter_test/flutter_test.dart';

import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/sources/wnacg.dart';
import 'package:comic_reader/domain/entities/entities.dart';

const _galleryListHtml = '''
<html>
<body>
<div class="gallary_wrap">
  <ul class="cc">
    <li class="gallary_item">
      <div class="pic_box">
        <a href="/photos-index-aid-256789.html">
          <img data-original="//img4.wnacg.com/data/t/2567/89/cover.jpg" src="/themes/weitu/images/bg/blank.gif" />
        </a>
      </div>
      <div class="info">
        <div class="title">
          <a href="/photos-index-aid-256789.html">[汉化组] 绅士测试作品一</a>
        </div>
      </div>
    </li>
    <li class="gallary_item">
      <div class="pic_box">
        <a href="/photos-index-aid-256790.html">
          <img src="/data/t/2567/90/cover.png" />
        </a>
      </div>
      <div class="title">
        <a href="/photos-index-aid-256790.html">绅士测试作品二</a>
      </div>
    </li>
    <li class="gallary_item">
      <div class="pic_box"><a href="/invalid-url.html"></a></div>
    </li>
  </ul>
</div>
</body>
</html>
''';

const _mangaDetailHtml = '''
<html>
<body>
<div id="bodywrap" class="userwrap">
  <h2>[C105] 绅士详情测试本 [中国翻译]</h2>
  <div class="uwconn">
    <div class="asTBcell uwthumb">
      <img src="//img4.wnacg.com/data/t/2567/89/thumb.jpg" />
    </div>
    <div class="asTBcell uwuinfo">
      <p>分類：同人誌 / 漢化</p>
      <p>頁數：32P</p>
      <p>上傳時間：2026-02-20</p>
      <div class="tagshow">
        <a href="/albums-index-tag-纯爱.html">纯爱</a>
        <a href="/albums-index-tag-全彩.html">全彩</a>
        <a href="/albums-index-tag-单行本.html">单行本</a>
      </div>
    </div>
  </div>
</div>
</body>
</html>
''';

const _galleryScriptChapterHtml = '''
<html>
<head></head>
<body>
<script type="text/javascript">
  var fast_img_host = "";
  var imglist = [
    { url: "//img4.wnacg.com/data/2567/89/001.jpg", caption: "[001]" },
    { url: "//img4.wnacg.com/data/2567/89/002.png", caption: "[002]" },
    { url: "//img4.wnacg.com/data/2567/89/003.webp", caption: "[003]" }
  ];
</script>
</body>
</html>
''';

void main() {
  late Wnacg source;

  setUp(() {
    source = Wnacg();
  });

  group('Wnacg metadata', () {
    test('exposes expected metadata and capability flags', () {
      expect(source.id, 'wnacg');
      expect(source.name, '绅士漫画');
      expect(source.shortName, 'WN');
      expect(source.description, '绅士漫画/紳士漫畫');
      expect(source.score, 3.5);
      expect(source.href, 'https://www.wnacg.com');
      expect(source.isAdult, isTrue);
      expect(source.needsProxy, isTrue);
      expect(source.needsCloudflare, isTrue);
      expect(source.requiresLogin, isFalse);
      expect(source.supportsAutoLogin, isFalse);
      expect(source.firstPage, 1);
    });

    test('exposes category discovery filters and empty search filters', () {
      expect(source.discoveryFilters, hasLength(1));
      final cat = source.discoveryFilters.single;
      expect(cat.name, 'category');
      expect(cat.defaultValue, '');
      expect(
        cat.choices.map((c) => c.value).toList(),
        ['', '1', '2', '3', '5', '6', '7', '8'],
      );
      expect(source.searchFilters, isEmpty);
    });
  });

  group('Wnacg discovery', () {
    test('prepareDiscoveryFetch formats default, paged, and category URLs', () {
      final page1 = source.prepareDiscoveryFetch(1, {});
      expect(page1.url, 'https://www.wnacg.com/albums-index-page-1.html');
      expect(page1.method, HttpMethod.get);

      final page3 = source.prepareDiscoveryFetch(3, {'category': ''});
      expect(page3.url, 'https://www.wnacg.com/albums-index-page-3.html');

      final filtered = source.prepareDiscoveryFetch(2, {'category': '5'});
      expect(
        filtered.url,
        'https://www.wnacg.com/albums-index-cate-5-page-2.html',
      );
    });

    test('parseDiscovery parses .gallary_item cards and normalizes cover URLs',
        () {
      final list = source.parseDiscovery(_galleryListHtml);
      expect(list, hasLength(2));

      expect(list[0].id, '256789');
      expect(list[0].sourceId, 'wnacg');
      expect(list[0].title, '[汉化组] 绅士测试作品一');
      expect(
        list[0].coverUrl,
        'https://img4.wnacg.com/data/t/2567/89/cover.jpg',
      );

      expect(list[1].id, '256790');
      expect(list[1].title, '绅士测试作品二');
      expect(
        list[1].coverUrl,
        'https://www.wnacg.com/data/t/2567/90/cover.png',
      );
    });

    test('parseDiscovery returns empty list on empty or unmatched HTML', () {
      expect(source.parseDiscovery(''), isEmpty);
      expect(source.parseDiscovery('<html><body><div>无结果</div></body></html>'),
          isEmpty);
    });
  });

  group('Wnacg search', () {
    test('prepareSearchFetch builds /search/ query with q and p', () {
      final config = source.prepareSearchFetch('纯爱 汉化', 2, {});
      expect(config.url, 'https://www.wnacg.com/search/');
      expect(config.queryParameters, {
        'q': '纯爱 汉化',
        'p': '2',
      });
    });

    test('parseSearch parses gallery items from search HTML', () {
      final results = source.parseSearch(_galleryListHtml);
      expect(results.map((e) => e.id).toList(), ['256789', '256790']);
    });
  });

  group('Wnacg manga info & chapter list', () {
    test('prepareMangaInfoFetch builds photos-index-aid URL', () {
      final config = source.prepareMangaInfoFetch('256789');
      expect(
        config.url,
        'https://www.wnacg.com/photos-index-aid-256789.html',
      );
    });

    test('parseMangaInfo extracts title, cover, tags, date, and chapter', () {
      final detail = source.parseMangaInfo(_mangaDetailHtml, '256789');

      expect(detail.id, '256789');
      expect(detail.sourceId, 'wnacg');
      expect(detail.title, '[C105] 绅士详情测试本 [中国翻译]');
      expect(
        detail.coverUrl,
        'https://img4.wnacg.com/data/t/2567/89/thumb.jpg',
      );
      expect(detail.author, '');
      expect(detail.tags, ['纯爱', '全彩', '单行本']);
      expect(detail.status, MangaStatus.completed);
      expect(detail.updateTime, '2026-02-20');
      expect(detail.chapters, hasLength(1));
      expect(detail.chapters.single.id, '1');
      expect(detail.chapters.single.mangaId, '256789');
      expect(detail.chapters.single.title, '全部图片');
    });

    test('parseMangaInfo supports simplified Chinese 上传时间 and .pic_box cover',
        () {
      const simplifiedHtml = '''
      <div class="userwrap">
        <h2>简体详情页</h2>
        <div class="pic_box"><img src="/data/cover.jpg" /></div>
        <div class="uwconn"><div class="asTBcell"><p>上传时间：2025-11-08</p></div></div>
      </div>
      ''';
      final detail = source.parseMangaInfo(simplifiedHtml, '100');
      expect(detail.title, '简体详情页');
      expect(detail.coverUrl, 'https://www.wnacg.com/data/cover.jpg');
      expect(detail.updateTime, '2025-11-08');
    });

    test('prepareChapterListFetch returns null and parseChapterList is empty',
        () {
      expect(source.prepareChapterListFetch('256789', 1), isNull);
      expect(source.parseChapterList('', '256789').chapters, isEmpty);
    });
  });

  group('Wnacg chapter image extraction', () {
    test('prepareChapterFetch targets photos-gallery-aid URL', () {
      final config = source.prepareChapterFetch('256789', '1', 1);
      expect(
        config.url,
        'https://www.wnacg.com/photos-gallery-aid-256789.html',
      );
    });

    test('parseChapter extracts image array from gallery JS script', () {
      final result = source.parseChapter(
        _galleryScriptChapterHtml,
        '256789',
        '1',
        1,
      );

      expect(result.canLoadMore, isFalse);
      expect(result.chapter.id, '1');
      expect(result.chapter.mangaId, '256789');
      expect(
        result.chapter.images.map((i) => i.url).toList(),
        [
          'https://img4.wnacg.com/data/2567/89/001.jpg',
          'https://img4.wnacg.com/data/2567/89/002.png',
          'https://img4.wnacg.com/data/2567/89/003.webp',
        ],
      );
    });

    test('parseChapter extracts from .pic_box img and fallback /data/ img', () {
      const picBoxHtml = '''
      <html><body>
        <div class="pic_box"><img data-original="//img4.wnacg.com/data/1/01.jpg" /></div>
        <div class="pic_box"><img src="/data/1/02.jpg" /></div>
      </body></html>
      ''';
      final fromPicBox = source.parseChapter(picBoxHtml, '1', '1', 1);
      expect(fromPicBox.chapter.images.map((i) => i.url).toList(), [
        'https://img4.wnacg.com/data/1/01.jpg',
        'https://www.wnacg.com/data/1/02.jpg',
      ]);

      const dataImgHtml = '''
      <html><body>
        <img src="/themes/logo.png" />
        <img src="//img.wnacg.com/data/99/p1.webp" />
      </body></html>
      ''';
      final fromDataImg = source.parseChapter(dataImgHtml, '99', '1', 1);
      expect(fromDataImg.chapter.images, hasLength(1));
      expect(
        fromDataImg.chapter.images.single.url,
        'https://img.wnacg.com/data/99/p1.webp',
      );
    });

    test('parseChapter returns empty images when gallery page has none', () {
      final empty = source.parseChapter('<html><body></body></html>', '1', '1', 1);
      expect(empty.chapter.images, isEmpty);
    });
  });
}
