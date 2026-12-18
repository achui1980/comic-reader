import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/sources/manga18_club.dart';
import 'package:comic_reader/domain/entities/entities.dart';

void main() {
  late Manga18Club source;

  setUp(() {
    source = Manga18Club();
  });

  group('Manga18Club metadata & Cloudflare/WebView flags', () {
    test('exposes expected identity and Cloudflare WebView-fetch flags', () {
      expect(source.id, 'manga18');
      expect(source.name, 'Manga18.Club');
      expect(source.shortName, 'M18');
      expect(source.description, '18+ Korean/Japanese manhwa & manga (English)');
      expect(source.score, 4.0);
      expect(source.href, 'https://manga18.club');
      expect(source.isAdult, true);
      expect(source.disabled, false);
      expect(source.needsProxy, true);
      expect(source.needsCloudflare, true);
      expect(source.usesWebViewFetch, true);
      expect(source.cloudflareUrl, 'https://manga18.club/');
      expect(source.requiresLogin, false);
    });

    test('provides Chrome User-Agent and Referer default headers', () {
      expect(source.userAgent, contains('Chrome/124.0.0.0'));
      expect(source.defaultHeaders?['User-Agent'], source.userAgent);
      expect(source.defaultHeaders?['Referer'], 'https://manga18.club/');
    });

    test('exposes sort and genre discovery filters', () {
      final filters = source.discoveryFilters;
      expect(filters.map((f) => f.name).toList(), <String>['sort', 'genre']);

      final sort = filters.firstWhere((f) => f.name == 'sort');
      expect(sort.defaultValue, 'views');
      expect(sort.choices.map((c) => c.value), <String>['views', 'latest']);

      final genre = filters.firstWhere((f) => f.name == 'genre');
      expect(genre.defaultValue, '');
      expect(
        genre.choices.map((c) => c.value),
        containsAll(<String>['', 'action', 'manhwa', 'uncensored', 'adult']),
      );
    });
  });

  group('Manga18Club discovery', () {
    test('prepareDiscoveryFetch uses list-manga with default views sort', () {
      final config = source.prepareDiscoveryFetch(1, const {});
      expect(config.url, 'https://manga18.club/list-manga/1');
      expect(config.method, HttpMethod.get);
      expect(config.queryParameters, <String, dynamic>{'order_by': 'views'});
      expect(config.headers?['Referer'], 'https://manga18.club/');
    });

    test('prepareDiscoveryFetch maps genre and latest sort across pages', () {
      final latestCfg = source.prepareDiscoveryFetch(2, const {'sort': 'latest'});
      expect(latestCfg.url, 'https://manga18.club/list-manga/2');
      expect(latestCfg.queryParameters, <String, dynamic>{'order_by': 'latest'});

      final genreCfg = source.prepareDiscoveryFetch(3, const {
        'genre': 'manhwa',
        'sort': 'views',
      });
      expect(genreCfg.url, 'https://manga18.club/manga-list/manhwa/3');
      expect(genreCfg.queryParameters, <String, dynamic>{'order_by': 'views'});
    });

    test('parseDiscovery extracts story_item cards and prioritizes data-src over src', () {
      const html = '''
        <div class="list_wrap">
          <div class="story_item">
            <a href="https://manga18.club/manhwa/secret-class/" title="Fallback">
              <img src="https://manga18.club/assets/lazy.gif"
                   data-src="https://cdn.manga18.club/covers/secret-class.jpg" />
            </a>
            <div class="mg_info">
              <div class="mg_name"><a href="/manhwa/secret-class">Secret Class</a></div>
            </div>
          </div>
          <div class="story_item">
            <a href="/manhwa/stepmother-friends" title="Stepmother Friends">
              <img src="/uploads/covers/stepmother.jpg" />
            </a>
          </div>
          <div class="story_item">
            <a href=""></a>
          </div>
        </div>
      ''';

      final items = source.parseDiscovery(html);
      expect(items, hasLength(2));

      expect(items[0].id, 'manhwa/secret-class');
      expect(items[0].sourceId, 'manga18');
      expect(items[0].title, 'Secret Class');
      expect(items[0].coverUrl, 'https://cdn.manga18.club/covers/secret-class.jpg');
      expect(items[0].headers?['Referer'], 'https://manga18.club/');

      expect(items[1].id, 'manhwa/stepmother-friends');
      expect(items[1].title, 'Stepmother Friends');
      expect(items[1].coverUrl, 'https://manga18.club/uploads/covers/stepmother.jpg');
    });

    test('parseDiscovery handles empty or invalid HTML safely', () {
      expect(source.parseDiscovery(''), isEmpty);
      expect(source.parseDiscovery('<div class="story_item"><a href="/x"></a></div>'), isEmpty);
    });
  });

  group('Manga18Club search', () {
    test('prepareSearchFetch trims keyword and builds paginated search query', () {
      final config = source.prepareSearchFetch('  secret class  ', 2, const {});
      expect(config.url, 'https://manga18.club/list-manga/2');
      expect(config.queryParameters, <String, dynamic>{'search': 'secret class'});
      expect(config.headers?['Referer'], 'https://manga18.club/');
    });

    test('parseSearch parses story_item results', () {
      const html = '''
        <div class="story_item">
          <a href="/manhwa/queen-bee" title="Queen Bee">
            <img src="//cdn.manga18.club/covers/qb.jpg" />
          </a>
        </div>
      ''';
      final results = source.parseSearch(html);
      expect(results, hasLength(1));
      expect(results.single.id, 'manhwa/queen-bee');
      expect(results.single.coverUrl, 'https://cdn.manga18.club/covers/qb.jpg');
    });
  });

  group('Manga18Club manga info & chapter list', () {
    test('prepareMangaInfoFetch reconstructs URL from raw or %2F-encoded mangaId', () {
      final raw = source.prepareMangaInfoFetch('manhwa/secret-class');
      expect(raw.url, 'https://manga18.club/manhwa/secret-class');
      expect(raw.timeout, const Duration(seconds: 60));

      final encoded = source.prepareMangaInfoFetch('manhwa%2Fsecret-class');
      expect(encoded.url, 'https://manga18.club/manhwa/secret-class');
    });

    test('parseMangaInfo extracts metadata, Autor spelling variant, and reverses chapters', () {
      const html = '''
        <html>
          <head><title>Secret Class - Manga18</title></head>
          <body>
            <div class="detail_name"><h1>Secret Class</h1></div>
            <div class="detail_avatar"><img src="/uploads/secret-class.jpg" /></div>
            <div class="detail_listInfo">
              <div class="item">
                <div class="info_label">Autor:</div>
                <div class="info_value">Wang Kang Cheol</div>
              </div>
              <div class="item">
                <div class="info_label">Status:</div>
                <div class="info_value">On Going</div>
              </div>
              <div class="item">
                <div class="info_label">Genres:</div>
                <div class="info_value">
                  <a href="/manga-list/manhwa">Manhwa</a>
                  <a href="/manga-list/adult">Adult</a>
                </div>
              </div>
            </div>
            <div class="detail_reviewContent">A story about Dae Ho.</div>
            <div class="chapter_box">
              <div class="item"><a href="https://manga18.club/manhwa/secret-class/chap-2">Chapter 2</a></div>
              <div class="item"><a href="/manhwa/secret-class/chap-2">Chapter 2 Duplicate</a></div>
              <div class="item"><a href="/manhwa/secret-class/chap-1">Chapter 1</a></div>
            </div>
          </body>
        </html>
      ''';

      final detail = source.parseMangaInfo(html, 'manhwa/secret-class');
      expect(detail.id, 'manhwa/secret-class');
      expect(detail.sourceId, 'manga18');
      expect(detail.title, 'Secret Class');
      expect(detail.coverUrl, 'https://manga18.club/uploads/secret-class.jpg');
      expect(detail.author, 'Wang Kang Cheol');
      expect(detail.description, 'A story about Dae Ho.');
      expect(detail.status, MangaStatus.ongoing);
      expect(detail.tags, <String>['Manhwa', 'Adult']);
      expect(detail.latestChapter, 'Chapter 2');
      expect(detail.chapters, hasLength(2));
      expect(detail.chapters.first.id, 'manhwa/secret-class/chap-1');
      expect(detail.chapters.first.title, 'Chapter 1');
      expect(detail.chapters.last.id, 'manhwa/secret-class/chap-2');
      expect(detail.chapters.last.title, 'Chapter 2');
    });

    test('parseMangaInfo recognizes Completed status and ignores Updating placeholders', () {
      const html = '''
        <title>Fallback Title</title>
        <div class="detail_listInfo">
          <div class="item">
            <div class="info_label">Author</div>
            <div class="info_value">Updating</div>
          </div>
          <div class="item">
            <div class="info_label">Status</div>
            <div class="info_value">Completed</div>
          </div>
        </div>
      ''';
      final detail = source.parseMangaInfo(html, 'manhwa/done');
      expect(detail.title, 'Fallback Title');
      expect(detail.author, '');
      expect(detail.status, MangaStatus.completed);
    });

    test('prepareChapterListFetch returns null because chapters are embedded', () {
      expect(source.prepareChapterListFetch('manhwa/secret-class', 1), isNull);
      expect(source.parseChapterList('', 'manhwa/secret-class').chapters, isEmpty);
    });
  });

  group('Manga18Club chapter content', () {
    test('prepareChapterFetch and getChapterWebUrl resolve chapter path', () {
      final config = source.prepareChapterFetch(
        'manhwa/secret-class',
        'manhwa/secret-class/chap-1',
        1,
      );
      expect(config.url, 'https://manga18.club/manhwa/secret-class/chap-1');
      expect(config.timeout, const Duration(seconds: 60));
      expect(
        source.getChapterWebUrl('manhwa/secret-class', 'manhwa/secret-class/chap-1'),
        'https://manga18.club/manhwa/secret-class/chap-1',
      );
    });

    test('parseChapter decodes Base64 slides_p_path entries with trailing comma', () {
      final p1 = base64.encode(utf8.encode('https://cdn.manga18.club/sc/ch1/001.jpg'));
      final p2 = base64.encode(utf8.encode('/uploads/sc/ch1/002.jpg'));
      final html = '''
        <html>
          <head><title>Secret Class Chapter 1</title></head>
          <body>
            <script>
              var slides_p_path = ["$p1", '$p2', "%%%invalid_base64%%%",];
            </script>
          </body>
        </html>
      ''';

      final result = source.parseChapter(
        html,
        'manhwa/secret-class',
        'manhwa/secret-class/chap-1',
        1,
      );
      expect(result.canLoadMore, false);
      expect(result.chapter.title, 'Secret Class Chapter 1');
      expect(
        result.chapter.images.map((i) => i.url).toList(),
        <String>[
          'https://cdn.manga18.club/sc/ch1/001.jpg',
          'https://manga18.club/uploads/sc/ch1/002.jpg',
        ],
      );
      expect(result.chapter.images.first.headers?['Referer'], 'https://manga18.club/');
    });

    test('parseChapter handles plain closing bracket or missing slides_p_path', () {
      final p1 = base64.encode(utf8.encode('https://cdn.manga18.club/sc/ch2/001.webp'));
      final plainHtml = '<script>slides_p_path = ["$p1"];</script>';
      final ok = source.parseChapter(plainHtml, 'm', 'm/c2', 1);
      expect(ok.chapter.images.single.url, 'https://cdn.manga18.club/sc/ch2/001.webp');

      final empty = source.parseChapter('<html><body>No script</body></html>', 'm', 'm/c2', 1);
      expect(empty.chapter.images, isEmpty);
      expect(empty.canLoadMore, false);
    });
  });
}
