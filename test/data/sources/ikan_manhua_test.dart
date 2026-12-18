import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/sources/ikan_manhua.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late IkanManhua source;

  setUp(() {
    source = IkanManhua();
  });

  group('IkanManhua metadata', () {
    test('exposes expected identity, flags, headers and discovery filters', () {
      expect(source.id, 'ikanmanhua');
      expect(source.name, '爱看漫画');
      expect(source.shortName, 'IKM');
      expect(source.description, '韩漫/日漫');
      expect(source.score, 4.0);
      expect(source.href, 'https://ikanmanhua.org');
      expect(source.isAdult, isTrue);
      expect(source.needsProxy, isFalse);
      expect(source.needsCloudflare, isFalse);
      expect(source.disabled, isFalse);
      expect(source.defaultHeaders?['Referer'], 'https://ikanmanhua.org/');
      expect(source.defaultHeaders?['User-Agent'], contains('iPhone'));

      expect(
        source.discoveryFilters.map((f) => f.name).toList(),
        ['mode', 'tag', 'region', 'status', 'rank_type'],
      );
      expect(source.discoveryFilters[0].defaultValue, 'books');
      expect(source.discoveryFilters[4].defaultValue, 'popular');
    });
  });

  group('IkanManhua discovery', () {
    test('prepareDiscoveryFetch builds /books query params in default books mode', () {
      final defaultCfg = source.prepareDiscoveryFetch(1, const {});
      expect(defaultCfg.url, 'https://ikanmanhua.org/books');
      expect(defaultCfg.queryParameters, {'page': '1'});
      expect(defaultCfg.method, HttpMethod.get);

      final filteredCfg = source.prepareDiscoveryFetch(3, const {
        'mode': 'books',
        'tag': '青春',
        'region': '韩国',
        'status': '0',
      });
      expect(filteredCfg.url, 'https://ikanmanhua.org/books');
      expect(filteredCfg.queryParameters, {
        'tag': '青春',
        'region': '韩国',
        'status': '0',
        'page': '3',
      });
    });

    test('prepareDiscoveryFetch targets /rank with extra metadata in rank mode', () {
      final rankCfg = source.prepareDiscoveryFetch(1, const {
        'mode': 'rank',
        'rank_type': 'new',
      });
      expect(rankCfg.url, 'https://ikanmanhua.org/rank');
      expect(rankCfg.extra, {
        'mode': 'rank',
        'rank_type': 'new',
        'page': 1,
      });
    });

    test('parseDiscovery parses /books grid cards and synthesizes fallback cover URL', () {
      const booksHtml = '''
      <div class="grid">
        <a href="/book/501">
          <img src="https://www.jjmh.cc/static/upload/book/501/cover.jpg" />
          <div class="line-clamp-1">秘密教学</div>
        </a>
        <a href="/book/501">
          <div class="line-clamp-1">秘密教学重复</div>
        </a>
        <a href="/book/502">
          <div class="line-clamp-1">女神宿舍</div>
        </a>
        <a href="/book/503">
          <div class="line-clamp-1">   </div>
        </a>
      </div>
      ''';

      final list = source.parseDiscovery(booksHtml);
      expect(list, hasLength(2));
      expect(list[0].id, '501');
      expect(list[0].sourceId, 'ikanmanhua');
      expect(list[0].title, '秘密教学');
      expect(list[0].coverUrl, 'https://www.jjmh.cc/static/upload/book/501/cover.jpg');
      expect(list[0].headers?['Referer'], 'https://ikanmanhua.org/');

      expect(list[1].id, '502');
      expect(list[1].title, '女神宿舍');
      expect(list[1].coverUrl, 'https://www.jjmh.cc/static/upload/book/502/cover.jpg');
    });

    test('parseDiscovery detects [role="tablist"] and parses rank cards with author', () {
      const rankHtml = '''
      <div>
        <div role="tablist"><button role="tab">人气榜</button></div>
        <div role="tabpanel">
          <a href="/book/601">
            <img src="https://www.jjmh.cc/static/upload/book/601/cover.jpg" />
            <div>
              <h3>继母的朋友们</h3>
              <p>作者：Rana</p>
              <p>人气：99999</p>
            </div>
          </a>
        </div>
      </div>
      ''';

      final list = source.parseDiscovery(rankHtml);
      expect(list, hasLength(1));
      expect(list.single.id, '601');
      expect(list.single.title, '继母的朋友们');
      expect(list.single.author, 'Rana');
      expect(list.single.coverUrl, 'https://www.jjmh.cc/static/upload/book/601/cover.jpg');

      expect(source.parseDiscovery(''), isEmpty);
    });
  });

  group('IkanManhua search', () {
    test('prepareSearchFetch targets /search with keyword query parameter', () {
      final config = source.prepareSearchFetch('秘密教学', 1, const {});
      expect(config.url, 'https://ikanmanhua.org/search');
      expect(config.queryParameters, {'keyword': '秘密教学'});
      expect(config.headers?['Referer'], 'https://ikanmanhua.org/');
    });

    test('parseSearch parses grid cards and handles empty results', () {
      const html = '''
      <div class="search-grid">
        <a href="/book/501">
          <img src="https://www.jjmh.cc/static/upload/book/501/cover.jpg" />
          <p class="line-clamp-1">秘密教学</p>
        </a>
      </div>
      ''';

      final results = source.parseSearch(html);
      expect(results, hasLength(1));
      expect(results.single.id, '501');
      expect(results.single.title, '秘密教学');

      expect(source.parseSearch('<html><body>暂无结果</body></html>'), isEmpty);
    });
  });

  group('IkanManhua manga info & chapter list', () {
    test('prepareMangaInfoFetch targets /book/{id} and prepareChapterListFetch is null', () {
      expect(source.prepareMangaInfoFetch('501').url, 'https://ikanmanhua.org/book/501');
      expect(source.prepareChapterListFetch('501', 1), isNull);
      expect(source.parseChapterList('', '501').chapters, isEmpty);
    });

    test('parseMangaInfo extracts metadata paragraphs, long description and deduplicated chapters', () {
      const html = '''
      <html><body>
        <h1>秘密教学</h1>
        <p class="text-sm text-gray-700">作者：ミナちゃん & 王钢蛋</p>
        <p class="text-sm text-gray-700">状态：连载中</p>
        <p class="text-sm text-gray-700">地区：韩国</p>
        <p class="text-sm text-gray-700">标签：青春, 同居、御姐 暧昧</p>
        <p class="text-sm text-gray-700">从小失去父母的子豪被父亲好友收养，一段无人知晓的青春成长故事就此展开。</p>
        <div class="chapter-grid">
          <a href="/chapter/9001">第1话 初次课堂</a>
          <a href="/chapter/9001">开始阅读</a>
          <a href="/chapter/9002">第2话 深夜辅导</a>
          <a href="/chapter/9003">   </a>
        </div>
      </body></html>
      ''';

      final detail = source.parseMangaInfo(html, '501');
      expect(detail.id, '501');
      expect(detail.sourceId, 'ikanmanhua');
      expect(detail.title, '秘密教学');
      expect(detail.coverUrl, 'https://www.jjmh.cc/static/upload/book/501/cover.jpg');
      expect(detail.author, 'ミナちゃん & 王钢蛋');
      expect(detail.status, MangaStatus.ongoing);
      expect(detail.tags, ['青春', '同居', '御姐', '暧昧']);
      expect(
        detail.description,
        '从小失去父母的子豪被父亲好友收养，一段无人知晓的青春成长故事就此展开。',
      );
      expect(detail.headers?['Referer'], 'https://ikanmanhua.org/');

      expect(detail.chapters, hasLength(2));
      expect(detail.chapters[0].id, '9001');
      expect(detail.chapters[0].mangaId, '501');
      expect(detail.chapters[0].title, '第1话 初次课堂');
      expect(detail.chapters[1].id, '9002');
      expect(detail.chapters[1].title, '第2话 深夜辅导');
    });

    test('parseMangaInfo handles completed status and .mt-4 short description fallback', () {
      const html = '''
      <html><body>
        <h1>完结短篇</h1>
        <p class="text-sm text-gray-700">狀態:已完結</p>
        <p class="text-sm text-gray-700">標籤:少妇，新婚</p>
        <div class="mt-4"><p class="text-sm text-gray-700">简短介绍。</p></div>
      </body></html>
      ''';

      final detail = source.parseMangaInfo(html, '777');
      expect(detail.status, MangaStatus.completed);
      expect(detail.tags, ['少妇', '新婚']);
      expect(detail.description, '简短介绍。');
      expect(detail.chapters, isEmpty);
    });
  });

  group('IkanManhua chapter reader', () {
    test('prepareChapterFetch and getChapterWebUrl point to /chapter/{chapterId}', () {
      final config = source.prepareChapterFetch('501', '9001', 1);
      expect(config.url, 'https://ikanmanhua.org/chapter/9001');
      expect(config.headers?['Referer'], 'https://ikanmanhua.org/');
      expect(source.getChapterWebUrl('501', '9001'), 'https://ikanmanhua.org/chapter/9001');
    });

    test('parseChapter extracts jjmh.cc chapter images, skips /cover.jpg and sets Referer', () {
      const html = '''
      <html><body>
        <h1>秘密教学</h1>
        <p class="text-lg text-gray-700">第1话 初次课堂</p>
        <img src="https://www.jjmh.cc/static/upload/book/501/cover.jpg" />
        <img src="https://www.jjmh.cc/static/upload/book/501/9001/001.jpg" />
        <img src="https://www.jjmh.cc/static/upload/book/501/9001/002.jpg" />
        <img src="https://other.example.com/logo.png" />
      </body></html>
      ''';

      final result = source.parseChapter(html, '501', '9001', 1);
      expect(result.canLoadMore, isFalse);
      expect(result.chapter.id, '9001');
      expect(result.chapter.mangaId, '501');
      expect(result.chapter.title, '第1话 初次课堂');
      expect(result.chapter.images.map((i) => i.url).toList(), [
        'https://www.jjmh.cc/static/upload/book/501/9001/001.jpg',
        'https://www.jjmh.cc/static/upload/book/501/9001/002.jpg',
      ]);
      for (final img in result.chapter.images) {
        expect(img.headers?['Referer'], 'https://ikanmanhua.org/');
      }
    });

    test('parseChapter falls back to h1 or placeholder title when subtitle is missing', () {
      final h1Fallback = source.parseChapter('<html><body><h1>第2话</h1></body></html>', '501', '9002', 1);
      expect(h1Fallback.chapter.title, '第2话');
      expect(h1Fallback.chapter.images, isEmpty);

      final defaultFallback = source.parseChapter('<html><body></body></html>', '501', '9002', 1);
      expect(defaultFallback.chapter.title, '第?話');
    });
  });
}
