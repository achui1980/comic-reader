import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/sources/h_comic.dart';
import 'package:comic_reader/domain/entities/entities.dart';

void main() {
  late HComic source;

  setUp(() {
    source = HComic();
  });

  group('HComic metadata', () {
    test('exposes expected identity and flags', () {
      expect(source.id, 'h_comic');
      expect(source.name, 'H-Comic');
      expect(source.shortName, 'HC');
      expect(source.description, '中文同人誌聚合 (h-comic.com)');
      expect(source.score, 4.0);
      expect(source.href, 'https://h-comic.com');
      expect(source.isAdult, true);
      expect(source.disabled, false);
      expect(source.needsProxy, true);
      expect(source.needsCloudflare, false);
      expect(source.usesWebViewFetch, false);
      expect(source.cloudflareUrl, isNull);
      expect(source.requiresLogin, false);
    });

    test('exposes tag discovery filter with expected choices', () {
      final filters = source.discoveryFilters;
      expect(filters, hasLength(1));
      final tagFilter = filters.single;
      expect(tagFilter.name, 'tag');
      expect(tagFilter.label, '標籤');
      expect(tagFilter.defaultValue, '');
      expect(
        tagFilter.choices.map((c) => c.value),
        containsAll(<String>['', 'full color', 'big breasts', 'netorare', 'stockings']),
      );
    });
  });

  group('HComic discovery', () {
    test('prepareDiscoveryFetch omits empty tag on default page', () {
      final config = source.prepareDiscoveryFetch(1, const {});
      expect(config.url, 'https://h-comic.com');
      expect(config.method, HttpMethod.get);
      expect(config.queryParameters, <String, dynamic>{'page': '1'});
    });

    test('prepareDiscoveryFetch includes selected tag and page', () {
      final config = source.prepareDiscoveryFetch(3, const {'tag': 'full color'});
      expect(config.url, 'https://h-comic.com');
      expect(
        config.queryParameters,
        <String, dynamic>{'page': '3', 'tag': 'full color'},
      );
    });

    test('parseDiscovery parses SvelteKit JS object literal and resolves covers/artists', () {
      const ssrHtml = '''
        <html><body>
          <script>
            __sveltekit_17t8wkb = {
              base: "",
              nodes: [
                null,
                () => ({
                  data: [null,{"type":"data","data":{comics:[
                    {
                      id:"500001",
                      media_id:"2999001",
                      comic_source:"nh",
                      thumbnail:"https://cdn.example.com/thumb/500001.webp",
                      title:{display:"[作者甲] 測試同人誌 [中國翻訳]"},
                      tags:[
                        {type:"artist",name:"artist_a",name_zh:"作者甲"},
                        {type:"artist",name:"artist_b"},
                        {type:"tag",name:"full color",name_zh:"全彩"}
                      ]
                    },
                    {
                      id:500002,
                      media_id:"88002",
                      comic_source:"mms",
                      title:{pretty:"Fallback Pretty Title"},
                      tags:[]
                    },
                    {
                      id:"",
                      title:{display:"Skipped Empty Id"}
                    }
                  ],pages:{total:20}},"uses":{}}]
                })
              ]
            };
          </script>
        </body></html>
      ''';

      final list = source.parseDiscovery(ssrHtml);
      expect(list, hasLength(2));

      expect(list[0].id, '500001');
      expect(list[0].sourceId, 'h_comic');
      expect(list[0].title, '[作者甲] 測試同人誌 [中國翻訳]');
      expect(list[0].coverUrl, 'https://cdn.example.com/thumb/500001.webp');
      expect(list[0].author, '作者甲, artist_b');

      expect(list[1].id, '500002');
      expect(list[1].title, 'Fallback Pretty Title');
      expect(list[1].coverUrl, 'https://h-comic.link/api/mms/88002');
      expect(list[1].author, '');
    });

    test('parseDiscovery returns empty list on empty or malformed SSR HTML', () {
      final originalDebugPrint = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) {};
      addTearDown(() => debugPrint = originalDebugPrint);

      expect(source.parseDiscovery(''), isEmpty);
      expect(source.parseDiscovery('<html><body>No script</body></html>'), isEmpty);
      const brokenScript =
          '<script>data: [null,{"type":"data","data":{comics:[broken!},"uses":{}}]</script>';
      expect(source.parseDiscovery(brokenScript), isEmpty);
    });
  });

  group('HComic search', () {
    test('prepareSearchFetch passes keyword and page in queryParameters', () {
      final config = source.prepareSearchFetch('純愛 全彩', 2, const {});
      expect(config.url, 'https://h-comic.com');
      expect(
        config.queryParameters,
        <String, dynamic>{'q': '純愛 全彩', 'page': '2'},
      );
    });

    test('parseSearch delegates to the same SSR comic list parser', () {
      const html = '''
        <script>
          "data":[null,{"type":"data","data":{comics:[{id:"9001",media_id:"77",comic_source:"mml",title:{japanese:"日本語タイトル"}}]},"uses":{}}]
        </script>
      ''';
      final results = source.parseSearch(html);
      expect(results, hasLength(1));
      expect(results.single.id, '9001');
      expect(results.single.title, '日本語タイトル');
      expect(results.single.coverUrl, 'https://h-comic.link/api/mml/77');
    });
  });

  group('HComic manga info & chapter list', () {
    test('prepareMangaInfoFetch targets reader SSR page', () {
      final config = source.prepareMangaInfoFetch('500001');
      expect(config.url, 'https://h-comic.com/comics/500001/reader');
    });

    test('parseMangaInfo extracts metadata, translated tags, and single gallery chapter', () {
      const html = '''
        <script>
          data: [null,{"type":"data","data":{comic:{
            id:"500001",
            media_id:"2999001",
            comic_source:"nh",
            num_pages:24,
            title:{display:"異世界本篇",english:"Isekai Book"},
            tags:[
              {type:"artist",name:"kuro",name_zh:"黑老師"},
              {type:"tag",name:"full color",name_zh:"全彩"},
              {type:"tag",name:"stockings"},
              {type:"language",name:"chinese",name_zh:"中文"}
            ]
          }},"uses":{}}]
        </script>
      ''';

      final detail = source.parseMangaInfo(html, '500001');
      expect(detail.id, '500001');
      expect(detail.sourceId, 'h_comic');
      expect(detail.title, '異世界本篇');
      expect(detail.coverUrl, 'https://h-comic.link/api/nh/2999001');
      expect(detail.author, '黑老師');
      expect(detail.tags, <String>['全彩', 'stockings']);
      expect(detail.status, MangaStatus.completed);
      expect(detail.chapters, hasLength(1));
      expect(detail.chapters.single.id, '1');
      expect(detail.chapters.single.mangaId, '500001');
      expect(detail.chapters.single.title, '24 pages');
    });

    test('parseMangaInfo returns Unknown placeholder when SSR data is missing', () {
      final detail = source.parseMangaInfo('<html></html>', '500001');
      expect(detail.id, '500001');
      expect(detail.title, 'Unknown');
      expect(detail.coverUrl, '');
      expect(detail.status, MangaStatus.completed);
      expect(detail.chapters, isEmpty);
    });

    test('prepareChapterListFetch returns null', () {
      expect(source.prepareChapterListFetch('500001', 1), isNull);
      expect(source.parseChapterList('', '500001').chapters, isEmpty);
    });
  });

  group('HComic chapter content', () {
    test('prepareChapterFetch and getChapterWebUrl return reader URL', () {
      final config = source.prepareChapterFetch('500001', '1', 1);
      expect(config.url, 'https://h-comic.com/comics/500001/reader');
      expect(
        source.getChapterWebUrl('500001', '1'),
        'https://h-comic.com/comics/500001/reader',
      );
    });

    test('parseChapter builds numbered CDN page URLs according to comic_source', () {
      const mmsHtml = '''
        <script>
          data: [null,{"type":"data","data":{comic:{
            id:"500002",
            media_id:"88002",
            comic_source:"mms",
            num_pages:3,
            title:{english:"Three Page Gallery"}
          }},"uses":{}}]
        </script>
      ''';

      final result = source.parseChapter(mmsHtml, '500002', '1', 1);
      expect(result.canLoadMore, false);
      expect(result.chapter.title, 'Three Page Gallery');
      expect(
        result.chapter.images.map((i) => i.url).toList(),
        <String>[
          'https://h-comic.link/api/mms/88002/pages/1',
          'https://h-comic.link/api/mms/88002/pages/2',
          'https://h-comic.link/api/mms/88002/pages/3',
        ],
      );
    });

    test('parseChapter defaults unknown comic_source to nh and handles missing comic', () {
      const unknownSourceHtml = '''
        <script>
          data: [null,{"type":"data","data":{comic:{
            id:"500003",
            media_id:"999",
            comic_source:"other_cdn",
            num_pages:1,
            title:"Plain String Title"
          }},"uses":{}}]
        </script>
      ''';
      final ok = source.parseChapter(unknownSourceHtml, '500003', '1', 1);
      expect(ok.chapter.title, 'Plain String Title');
      expect(ok.chapter.images.single.url, 'https://h-comic.link/api/nh/999/pages/1');

      final empty = source.parseChapter('<html></html>', '500003', '1', 1);
      expect(empty.chapter.images, isEmpty);
      expect(empty.canLoadMore, false);
    });

    test('parses SSR data node when trailing ,"uses": field is omitted', () {
      const noUsesHtml = '''
        <script>
          data: [null,{"type":"data","data":{comics:[{id:"no_uses_1",title:"No Uses Comic",media_id:"777"}]}}]
        </script>
      ''';
      final items = source.parseDiscovery(noUsesHtml);
      expect(items, hasLength(1));
      expect(items.single.id, 'no_uses_1');
      expect(items.single.title, 'No Uses Comic');
    });
  });
}
