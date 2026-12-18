import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/sources/jestful.dart';
import 'package:comic_reader/domain/entities/entities.dart';

void main() {
  late Jestful source;

  setUp(() {
    source = Jestful();
  });

  group('Jestful metadata', () {
    test('exposes expected identity and flags', () {
      expect(source.id, 'jestful');
      expect(source.name, 'JestFul');
      expect(source.shortName, 'JF');
      expect(source.description, '日语生肉 raw 漫画');
      expect(source.score, 4.0);
      expect(source.href, 'https://jestful.net');
      expect(source.isAdult, true);
      expect(source.disabled, false);
      expect(source.needsProxy, false);
      expect(source.needsCloudflare, false);
      expect(source.usesWebViewFetch, false);
      expect(source.cloudflareUrl, isNull);
      expect(source.requiresLogin, false);
    });

    test('uses mobile Safari User-Agent and Referer header', () {
      expect(source.userAgent, contains('iPhone'));
      expect(source.defaultHeaders?['User-Agent'], source.userAgent);
      expect(source.defaultHeaders?['Referer'], 'https://jestful.net/');
    });

    test('exposes genre and sort discovery filters', () {
      final filters = source.discoveryFilters;
      expect(filters.map((f) => f.name).toList(), <String>['genre', 'sort']);
      final genre = filters.firstWhere((f) => f.name == 'genre');
      expect(genre.defaultValue, '');
      expect(genre.choices.map((c) => c.value), containsAll(<String>['', 'Action', 'Seinen', 'Isekai']));

      final sort = filters.firstWhere((f) => f.name == 'sort');
      expect(sort.defaultValue, 'last_update');
      expect(sort.choices.map((c) => c.value), <String>['last_update', 'views']);
    });
  });

  group('Jestful discovery', () {
    test('prepareDiscoveryFetch builds default manga-list pagination request', () {
      final config = source.prepareDiscoveryFetch(1, const {});
      expect(config.url, 'https://jestful.net/manga-list.html');
      expect(config.method, HttpMethod.get);
      expect(config.queryParameters, <String, dynamic>{
        'listType': 'pagination',
        'sort': 'last_update',
        'sort_type': 'DESC',
        'page': '1',
      });
      expect(config.headers?['Referer'], 'https://jestful.net/');
    });

    test('prepareDiscoveryFetch applies sort and genre filters', () {
      final sorted = source.prepareDiscoveryFetch(2, const {'sort': 'views'});
      expect(sorted.url, 'https://jestful.net/manga-list.html');
      expect(sorted.queryParameters?['sort'], 'views');
      expect(sorted.queryParameters?['page'], '2');

      final byGenre = source.prepareDiscoveryFetch(3, const {'genre': 'Action'});
      expect(byGenre.url, 'https://jestful.net/manga-list-genre-Action.html');
      expect(byGenre.queryParameters, <String, dynamic>{
        'listType': 'pagination',
        'page': '3',
      });
    });

    test('parseDiscovery extracts cards from data-bg/parent title and deduplicates slugs', () {
      const html = '''
        <div class="list-wrap">
          <div class="thumb-item-flow">
            <div class="thumb-wrapper">
              <a href="hwms-chainsaw-raw.html" title="Fallback Title">
                <div class="img-in-ratio" data-bg="https://cdn.jestful.net/covers/csm.jpg"></div>
              </a>
              <a href="bsaq-chainsaw-raw-chapter-180.html">第180話</a>
            </div>
            <div class="series-title"><h3 class="title-thumb">チェンソーマン</h3></div>
          </div>
          <div class="thumb-item-flow">
            <div class="thumb-wrapper">
              <a href="/hwms-chainsaw-raw.html" title="Duplicate"></a>
            </div>
          </div>
          <div class="thumb-item-flow">
            <div class="thumb-wrapper">
              <a href="hwms-dandadan-raw.html" title="ダンダダン">
                <div class="img-in-ratio" data-src="https://cdn.jestful.net/covers/ddd.jpg"></div>
              </a>
            </div>
          </div>
        </div>
      ''';

      final items = source.parseDiscovery(html);
      expect(items, hasLength(2));

      expect(items[0].id, 'chainsaw-raw');
      expect(items[0].sourceId, 'jestful');
      expect(items[0].title, 'チェンソーマン');
      expect(items[0].coverUrl, 'https://cdn.jestful.net/covers/csm.jpg');
      expect(items[0].latestChapter, '第180話');
      expect(items[0].headers?['Referer'], 'https://jestful.net/');

      expect(items[1].id, 'dandadan-raw');
      expect(items[1].title, 'ダンダダン');
      expect(items[1].coverUrl, 'https://cdn.jestful.net/covers/ddd.jpg');
      expect(items[1].latestChapter, isNull);
    });

    test('parseDiscovery tolerates empty or unrelated HTML', () {
      expect(source.parseDiscovery(''), isEmpty);
      expect(source.parseDiscovery('<div class="thumb-wrapper"></div>'), isEmpty);
    });
  });

  group('Jestful search', () {
    test('prepareSearchFetch passes name query parameter', () {
      final config = source.prepareSearchFetch('呪術廻戦', 1, const {});
      expect(config.url, 'https://jestful.net/manga-list.html');
      expect(config.queryParameters, <String, dynamic>{'name': '呪術廻戦'});
      expect(config.headers?['Referer'], 'https://jestful.net/');
    });

    test('parseSearch parses card markup', () {
      const html = '''
        <div class="thumb-wrapper">
          <a href="hwms-jjk-raw.html">
            <div class="img-in-ratio" data-bg="https://cdn.jestful.net/jjk.jpg"></div>
          </a>
          <h3 class="title-thumb">呪術廻戦</h3>
        </div>
      ''';
      final results = source.parseSearch(html);
      expect(results, hasLength(1));
      expect(results.single.id, 'jjk-raw');
      expect(results.single.title, '呪術廻戦');
    });
  });

  group('Jestful manga info & AJAX chapter list', () {
    test('prepareMangaInfoFetch builds hwms slug URL', () {
      final config = source.prepareMangaInfoFetch('chainsaw-raw');
      expect(config.url, 'https://jestful.net/hwms-chainsaw-raw.html');
    });

    test('parseMangaInfo extracts lazy cover, genres, status, and description', () {
      const ongoingHtml = '''
        <html><body>
          <div class="info-cover">
            <img class="thumbnail"
                 src="https://jestful.net/placeholder.gif"
                 data-pagespeed-lazy-src="https://cdn.jestful.net/real-cover.jpg" />
          </div>
          <ul class="manga-info">
            <h3>チェンソーマン</h3>
            <li><a href="manga-list-genre-Action.html">Action</a></li>
            <li><a href="manga-list-genre-Horror.html">Horror</a></li>
            <li><a href="manga-incomplete.html">Ongoing</a></li>
          </ul>
          <h3>Description</h3>
          <hr />
          <p>悪魔の心臓を持つ少年デンジの物語。</p>
        </body></html>
      ''';

      final detail = source.parseMangaInfo(ongoingHtml, 'chainsaw-raw');
      expect(detail.id, 'chainsaw-raw');
      expect(detail.sourceId, 'jestful');
      expect(detail.title, 'チェンソーマン');
      expect(detail.coverUrl, 'https://cdn.jestful.net/real-cover.jpg');
      expect(detail.tags, <String>['Action', 'Horror']);
      expect(detail.status, MangaStatus.ongoing);
      expect(detail.description, '悪魔の心臓を持つ少年デンジの物語。');
      expect(detail.chapters, isEmpty);

      const completedHtml = '''
        <ul class="manga-info">
          <h3>完結作品</h3>
          <li><a href="manga-completed.html">Completed</a></li>
        </ul>
        <div class="info-cover"><img class="thumbnail" src="https://cdn.jestful.net/c.jpg" /></div>
      ''';
      expect(
        source.parseMangaInfo(completedHtml, 'done-slug').status,
        MangaStatus.completed,
      );
    });

    test('prepareChapterListFetch builds random .lstc AJAX request with XHR headers', () {
      final config = source.prepareChapterListFetch('chainsaw-raw', 1);
      expect(config, isNotNull);
      expect(
        config!.url,
        matches(RegExp(r'^https://jestful\.net/[a-z0-9]{25}\.lstc$')),
      );
      expect(config.queryParameters, <String, dynamic>{'slug': 'chainsaw-raw'});
      expect(config.headers?['Referer'], 'https://jestful.net/hwms-chainsaw-raw.html');
      expect(config.headers?['X-Requested-With'], 'XMLHttpRequest');
    });

    test('parseChapterList extracts bsaq chapter IDs and deduplicates', () {
      const lstcHtml = '''
        <a class="chapter" href="/bsaq-chainsaw-raw-chapter-2.html" title="第2話">Ch 2</a>
        <a class="chapter" href="bsaq-chainsaw-raw-chapter-2.html" title="第2話">Duplicate</a>
        <a class="chapter" href="bsaq-chainsaw-raw-chapter-1.html">第1話</a>
        <a class="chapter" href="other-link.html">Ignored</a>
      ''';

      final res = source.parseChapterList(lstcHtml, 'chainsaw-raw');
      expect(res.canLoadMore, false);
      expect(res.chapters, hasLength(2));
      expect(res.chapters[0].id, 'bsaq-chainsaw-raw-chapter-2');
      expect(res.chapters[0].title, '第2話');
      expect(res.chapters[1].id, 'bsaq-chainsaw-raw-chapter-1');
      expect(res.chapters[1].title, '第1話');
    });
  });

  group('Jestful chapter content & .iog indirection', () {
    test('prepareChapterFetch and getChapterWebUrl build chapter HTML URL', () {
      final cfg = source.prepareChapterFetch(
        'chainsaw-raw',
        'bsaq-chainsaw-raw-chapter-12.5',
        1,
      );
      expect(cfg.url, 'https://jestful.net/bsaq-chainsaw-raw-chapter-12.5.html');
      expect(
        source.getChapterWebUrl('chainsaw-raw', 'bsaq-chainsaw-raw-chapter-12.5'),
        'https://jestful.net/bsaq-chainsaw-raw-chapter-12.5.html',
      );
    });

    test('parseChapter extracts cid into nextExtra .iog URL for two-step resolution', () {
      const html = '''
        <html><body>
          <script>
            document.addEventListener("DOMContentLoaded", function() {
              load_image(94821, 'chap');
            });
          </script>
        </body></html>
      ''';

      final result = source.parseChapter(
        html,
        'chainsaw-raw',
        'bsaq-chainsaw-raw-chapter-12.5',
        1,
      );
      expect(result.chapter.title, 'Chapter 12.5');
      expect(result.chapter.images, isEmpty);
      expect(result.nextExtra, isNotNull);

      final urls = (jsonDecode(result.nextExtra as String) as List).cast<String>();
      expect(urls, hasLength(1));
      expect(
        urls.single,
        matches(RegExp(r'^https://jestful\.net/[a-z0-9]{25}\.iog\?cid=94821$')),
      );
    });

    test('parseChapter returns empty images without nextExtra when cid is absent', () {
      final result = source.parseChapter(
        '<html><body>No script</body></html>',
        'chainsaw-raw',
        'bsaq-custom-oneshot',
        1,
      );
      expect(result.chapter.title, 'bsaq-custom-oneshot');
      expect(result.chapter.images, isEmpty);
      expect(result.nextExtra, isNull);
    });

    test('parseChapterImagePage extracts all img.chapter-img URLs from .iog response', () {
      const iogHtml = '''
        <img class="chapter-img" src="https://img.jestful.net/94821/001.jpg" />
        <img class="chapter-img" data-src="https://img.jestful.net/94821/002.jpg" />
        <img class="chapter-img" src="   " />
      ''';

      final images = source.parseChapterImagePage(iogHtml);
      expect(images, isNotNull);
      expect(images, hasLength(2));
      expect(images![0].url, 'https://img.jestful.net/94821/001.jpg');
      expect(images[1].url, 'https://img.jestful.net/94821/002.jpg');
      expect(images[0].headers?['Referer'], 'https://jestful.net/');
    });
  });
}
