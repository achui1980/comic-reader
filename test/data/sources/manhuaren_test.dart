import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/sources/manhuaren.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:flutter_test/flutter_test.dart';

String _encodeBase62(int value) {
  const alphabet =
      '0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ';
  if (value == 0) return '0';
  var v = value;
  final chars = <String>[];
  while (v > 0) {
    chars.add(alphabet[v % 62]);
    v ~/= 62;
  }
  return chars.reversed.join();
}

String _packDeanEdwards(String js) {
  final keywords = <String>[];
  final tokenIndex = <String, int>{};

  final payload = js.replaceAllMapped(RegExp(r'\b(\w+)\b'), (match) {
    final word = match.group(1)!;
    final idx = tokenIndex.putIfAbsent(word, () {
      keywords.add(word);
      return keywords.length - 1;
    });
    return _encodeBase62(idx);
  });

  return 'eval(function(p,a,c,k,e,d){return p}('
      "'$payload',62,${keywords.length},'${keywords.join('|')}'.split('|'),0,{}))";
}

void main() {
  late ManhuarenSource source;

  setUp(() {
    source = ManhuarenSource();
  });

  group('ManhuarenSource metadata', () {
    test('exposes identity, proxy requirement, headers, and filters', () {
      expect(source.id, 'manhuaren');
      expect(source.name, '漫画人');
      expect(source.shortName, 'MHR');
      expect(source.href, 'https://www.manhuaren.com');
      expect(source.isAdult, isFalse);
      expect(source.needsProxy, isTrue);
      expect(source.needsCloudflare, isFalse);
      expect(source.defaultHeaders?['Referer'], 'https://www.manhuaren.com/');
      expect(source.defaultHeaders?['User-Agent'], source.userAgent);

      expect(source.discoveryFilters, hasLength(1));
      expect(source.discoveryFilters.single.name, 'sort');
      expect(
        source.discoveryFilters.single.choices.map((c) => c.value).toList(),
        ['', 's2', 's1', 's19'],
      );
      expect(source.searchFilters, isEmpty);
    });
  });

  group('ManhuarenSource discovery', () {
    test('prepareDiscoveryFetch formats dm5 path segments for page and sort',
        () {
      expect(
        source.prepareDiscoveryFetch(1, {}).url,
        'https://www.manhuaren.com/manhua-list/',
      );
      expect(
        source.prepareDiscoveryFetch(3, {}).url,
        'https://www.manhuaren.com/manhua-list-p3/',
      );
      expect(
        source.prepareDiscoveryFetch(1, {'sort': 's2'}).url,
        'https://www.manhuaren.com/manhua-list-s2/',
      );
      final filteredPage2 = source.prepareDiscoveryFetch(2, {'sort': 's1'});
      expect(filteredPage2.url, 'https://www.manhuaren.com/manhua-list-s1-p2/');
      expect(filteredPage2.method, HttpMethod.get);
      expect(filteredPage2.headers?['Referer'], 'https://www.manhuaren.com/');
    });

    test('parseDiscovery parses ul.manga-list-2 items and deduplicates slugs',
        () {
      const html = '''
        <ul class="manga-list-2">
          <li>
            <a href="/manhua-haizeiwang/" title="航海王备用标题">
              <img class="manga-list-2-cover-img" data-src="//mhfm9.cdndm5.com/1/cover.jpg" />
            </a>
            <p class="manga-list-2-title">航海王</p>
            <p class="manga-list-2-tip">第1112话</p>
          </li>
          <li>
            <a href="/manhua-haizeiwang/" title="重复项"></a>
            <p class="manga-list-2-title">航海王重复</p>
          </li>
          <li>
            <a href="/manhua-huoyingrenzhe/" title="火影忍者">
              <img src="/uploads/naruto.jpg" />
            </a>
            <p class="manga-list-2-title"></p>
          </li>
        </ul>
      ''';

      final list = source.parseDiscovery(html);
      expect(list, hasLength(2));

      expect(list[0].id, 'haizeiwang');
      expect(list[0].sourceId, 'manhuaren');
      expect(list[0].title, '航海王');
      expect(list[0].coverUrl, 'https://mhfm9.cdndm5.com/1/cover.jpg');
      expect(list[0].latestChapter, '第1112话');
      expect(list[0].headers?['Referer'], 'https://www.manhuaren.com/');

      expect(list[1].id, 'huoyingrenzhe');
      expect(list[1].title, '火影忍者');
      expect(list[1].coverUrl, 'https://www.manhuaren.com/uploads/naruto.jpg');
      expect(list[1].latestChapter, isNull);

      expect(source.parseDiscovery('<html><body></body></html>'), isEmpty);
    });
  });

  group('ManhuarenSource search', () {
    test('prepareSearchFetch passes keyword and page as queryParameters', () {
      final config = source.prepareSearchFetch('海贼王', 2, {});

      expect(config.url, 'https://www.manhuaren.com/search');
      expect(config.method, HttpMethod.get);
      expect(config.queryParameters, {
        'title': '海贼王',
        'language': '1',
        'page': '2',
      });
    });

    test('parseSearch parses .book-list layout', () {
      const html = '''
        <div class="book-list">
          <div class="book-list-cover">
            <a href="/manhua-yiquanchaoren/">
              <img class="book-list-cover-img" data-src="https://mhfm5.cdndm5.com/opm.jpg" />
            </a>
          </div>
          <div class="book-list-info">
            <p class="book-list-info-title">一拳超人</p>
            <span class="book-list-info-bottom-right-font">第250话</span>
          </div>
        </div>
      ''';

      final results = source.parseSearch(html);
      expect(results, hasLength(1));
      expect(results.single.id, 'yiquanchaoren');
      expect(results.single.title, '一拳超人');
      expect(results.single.coverUrl, 'https://mhfm5.cdndm5.com/opm.jpg');
      expect(results.single.latestChapter, '第250话');
    });
  });

  group('ManhuarenSource manga info & chapter list', () {
    test('prepareMangaInfoFetch builds /manhua-<slug>/ URL', () {
      final config = source.prepareMangaInfoFetch('haizeiwang');
      expect(config.url, 'https://www.manhuaren.com/manhua-haizeiwang/');
    });

    test('parseMangaInfo extracts metadata, strips page counts, and deduplicates chapters',
        () {
      const html = '''
        <html><body>
          <div class="detail-main">
            <div class="detail-main-cover">
              <img data-src="//mhfm9.cdndm5.com/1/cover.jpg" />
            </div>
            <p class="detail-main-info-title">航海王</p>
            <p class="detail-main-info-author">作者：尾田荣一郎</p>
            <p class="detail-main-info-class">
              <a href="/manhua-rexue/">热血</a>
              <a href="/manhua-maoxian/">冒险</a>
            </p>
            <span>状态：连载中</span>
          </div>
          <p id="detail-desc">财富、名声、势力——拥有整个世界的海贼王。</p>
          <ul class="detail-list-1">
            <li><a class="chapteritem" href="/m1002/" title="出发">第2话（19P）</a></li>
            <li><a class="chapteritem" href="/m1001/" title="浪漫黎明">第1话 (53P)</a></li>
          </ul>
          <ul class="detail-list-1">
            <li><a class="chapteritem" href="/m1001/" title="重复">第1话</a></li>
            <li><a class="chapteritem" href="/m2001/" title="番外篇"></a></li>
          </ul>
        </body></html>
      ''';

      final detail = source.parseMangaInfo(html, 'haizeiwang');

      expect(detail.id, 'haizeiwang');
      expect(detail.sourceId, 'manhuaren');
      expect(detail.title, '航海王');
      expect(detail.coverUrl, 'https://mhfm9.cdndm5.com/1/cover.jpg');
      expect(detail.author, '尾田荣一郎');
      expect(detail.description, '财富、名声、势力——拥有整个世界的海贼王。');
      expect(detail.tags, ['热血', '冒险']);
      expect(detail.status, MangaStatus.ongoing);
      expect(detail.headers?['Referer'], 'https://www.manhuaren.com/');

      expect(detail.chapters, hasLength(3));
      expect(detail.chapters[0].id, '1002');
      expect(detail.chapters[0].title, '第2话');
      expect(detail.chapters[0].href, 'https://www.manhuaren.com/m1002/');
      expect(detail.chapters[1].id, '1001');
      expect(detail.chapters[1].title, '第1话');
      expect(detail.chapters[2].id, '2001');
      expect(detail.chapters[2].title, '番外篇');
    });

    test('parseMangaInfo detects completed status', () {
      const html = '''
        <html><body>
          <p class="detail-main-info-title">鬼灭之刃</p>
          <span>已完结</span>
        </body></html>
      ''';
      final detail = source.parseMangaInfo(html, 'guimiezhiren');
      expect(detail.status, MangaStatus.completed);
    });

    test('prepareChapterListFetch is null and parseChapterList is empty', () {
      expect(source.prepareChapterListFetch('haizeiwang', 1), isNull);
      expect(source.parseChapterList('', 'haizeiwang').chapters, isEmpty);
    });
  });

  group('ManhuarenSource chapter content & newImgs unpacking', () {
    test('prepareChapterFetch targets /m<chapterId>/ with Referer', () {
      final config = source.prepareChapterFetch('haizeiwang', '135790', 1);
      expect(config.url, 'https://www.manhuaren.com/m135790/');
      expect(config.headers?['Referer'], 'https://www.manhuaren.com/');
    });

    test('parseChapter unpacks shuffled newImgs, handles escaped quotes, and sorts numerically',
        () {
      const js = r"var newImgs=["
          r"\'https://manhua1033.cdndm5.com/1/135790/10_8811.jpg?cid=135790\',"
          r"'//manhua1033.cdndm5.com/1/135790/2_4422.jpg?cid=135790',"
          r"'https://manhua1033.cdndm5.com/1/135790/1_9933.jpg?cid=135790'"
          r"];";
      final packed = _packDeanEdwards(js);
      final html = '<html><body><script>$packed</script></body></html>';

      final result = source.parseChapter(html, 'haizeiwang', '135790', 1);

      expect(result.chapter.id, '135790');
      expect(result.chapter.mangaId, 'haizeiwang');
      expect(
        result.chapter.images.map((i) => i.url).toList(),
        [
          'https://manhua1033.cdndm5.com/1/135790/1_9933.jpg?cid=135790',
          'https://manhua1033.cdndm5.com/1/135790/2_4422.jpg?cid=135790',
          'https://manhua1033.cdndm5.com/1/135790/10_8811.jpg?cid=135790',
        ],
      );
      expect(
        result.chapter.images.first.headers?['Referer'],
        'https://www.manhuaren.com/',
      );
      expect(result.canLoadMore, isFalse);
    });

    test('parseChapter returns empty images when packed script or newImgs is missing',
        () {
      expect(
        source.parseChapter('<html></html>', 'haizeiwang', '135790', 1).chapter.images,
        isEmpty,
      );

      final packedNoImgs = _packDeanEdwards('var otherVar = [];');
      expect(
        source
            .parseChapter('<script>$packedNoImgs</script>', 'haizeiwang', '135790', 1)
            .chapter
            .images,
        isEmpty,
      );
    });
  });
}
