import 'dart:typed_data';

import 'package:dio/dio.dart' show ResponseType;
import 'package:flutter_test/flutter_test.dart';

import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/sources/hitomi.dart';
import 'package:comic_reader/domain/entities/entities.dart';

/// Encodes a list of 32-bit signed integers into Hitomi's `.nozomi`
/// big-endian binary format.
Uint8List _encodeNozomiIds(List<int> ids) {
  final bd = ByteData(ids.length * 4);
  for (var i = 0; i < ids.length; i++) {
    bd.setInt32(i * 4, ids[i], Endian.big);
  }
  return bd.buffer.asUint8List();
}

// 64-char hex hashes for deterministic routing math:
// Hash 1 ends with "12a" -> m1="12", m2="a" -> parseInt("a12", 16) = 2578
const _hashCaseHit =
    'abcdef0123456789abcdef0123456789abcdef0123456789abcdef012345612a';
// Hash 2 ends with "050" -> m1="05", m2="0" -> parseInt("005", 16) = 5
const _hashDefault =
    'fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543050';

const _sampleGgJsDefaultZero = '''
'use strict';
gg = {
  m: function(g) {
    var o = 0;
    switch (g) {
      case 1024:
      case 2578:
      case 4095:
        o = 1; break;
    }
    return o;
  },
  s: function(h) { var m = /(..)(.)\$/.exec(h); return parseInt(m[2]+m[1], 16).toString(10); },
  b: '1782457201/'
};
''';

const _sampleGgJsDefaultOne = '''
gg = {
  m: function(g) {
    var o = 1;
    switch (g) {
      case 2578:
        o = 0; break;
    }
    return o;
  },
  s: function(h) { var m = /(..)(.)\$/.exec(h); return parseInt(m[2]+m[1], 16).toString(10); },
  b: '1799999999/'
};
''';

const _sampleGalleryJs = '''
var galleryinfo = {
  "id": 3123456,
  "title": "Hitomi 中文测试本",
  "type": "doujinshi",
  "language": "chinese",
  "artists": [
    {"artist": "suzuki taro", "url": "/artist/suzuki%20taro-all.html"},
    {"artist": "yamada hanako", "url": "/artist/yamada%20hanako-all.html"}
  ],
  "tags": [
    {"tag": "full color", "female": "", "male": ""},
    {"tag": "glasses", "female": "1", "male": ""}
  ],
  "files": [
    {
      "hash": "$_hashCaseHit",
      "name": "001.jpg",
      "haswebp": 1,
      "hasavif": 1,
      "width": 1280,
      "height": 1800
    },
    {
      "hash": "$_hashDefault",
      "name": "002.png",
      "haswebp": 0,
      "hasavif": 0,
      "width": 1280,
      "height": 1800
    },
    {
      "hash": "",
      "name": "empty_hash_skipped.jpg",
      "haswebp": 1,
      "hasavif": 0
    }
  ]
};
''';

void main() {
  late Hitomi source;

  setUp(() {
    source = Hitomi();
  });

  group('Hitomi metadata', () {
    test('exposes expected metadata and capability flags', () {
      expect(source.id, 'hitomi');
      expect(source.name, 'Hitomi');
      expect(source.shortName, 'HT');
      expect(source.description, 'Hitomi.la Chinese doujinshi/manga');
      expect(source.score, 4.0);
      expect(source.href, 'https://hitomi.la');
      expect(source.isAdult, isTrue);
      expect(source.needsProxy, isTrue);
      expect(source.needsCloudflare, isFalse);
      expect(source.requiresLogin, isFalse);
      expect(source.supportsAutoLogin, isFalse);
      expect(source.firstPage, 1);
      expect(source.defaultHeaders, {'Referer': 'https://hitomi.la/'});
    });

    test('exposes type discovery filter and empty search filters', () {
      expect(source.discoveryFilters, hasLength(1));
      final typeFilter = source.discoveryFilters.single;
      expect(typeFilter.name, 'type');
      expect(typeFilter.defaultValue, '');
      expect(
        typeFilter.choices.map((c) => c.value).toList(),
        ['', 'doujinshi', 'manga', 'artistcg', 'gamecg', 'anime'],
      );
      expect(source.searchFilters, isEmpty);
    });
  });

  group('Hitomi discovery (.nozomi binary)', () {
    test('prepareDiscoveryFetch builds byte-range headers and type URLs', () {
      final page1 = source.prepareDiscoveryFetch(1, {});
      expect(
        page1.url,
        'https://ltn.gold-usergeneratedcontent.net/index-chinese.nozomi',
      );
      expect(page1.method, HttpMethod.get);
      expect(page1.headers, {'Range': 'bytes=0-99'});
      expect(page1.responseType, ResponseType.bytes);

      final page3Manga = source.prepareDiscoveryFetch(3, {'type': 'manga'});
      expect(
        page3Manga.url,
        'https://ltn.gold-usergeneratedcontent.net/type/manga-chinese.nozomi',
      );
      // page 3: start = (3 - 1) * 25 * 4 = 200, end = 299
      expect(page3Manga.headers, {'Range': 'bytes=200-299'});
    });

    test('parseDiscovery & parseNozomiIds decode big-endian Int32 binary data',
        () {
      final binary = _encodeNozomiIds([3123456, 0, 2987654, 100001]);

      final ids = source.parseNozomiIds(binary);
      expect(ids, ['3123456', '2987654', '100001']);

      // Also accepts plain List<int> and ignores trailing incomplete bytes
      final withTrailing = <int>[...binary, 0x12, 0x34];
      final summaries = source.parseDiscovery(withTrailing);
      expect(summaries, hasLength(3));
      expect(summaries[0].id, '3123456');
      expect(summaries[0].sourceId, 'hitomi');
      expect(summaries[0].title, 'Gallery #3123456');
      expect(summaries[2].id, '100001');
    });

    test('parseDiscovery tolerates empty or non-byte payloads', () {
      expect(source.parseDiscovery(Uint8List(0)), isEmpty);
      expect(source.parseDiscovery(<int>[0x01, 0x02]), isEmpty);
      expect(source.parseDiscovery('unexpected string'), isEmpty);
      expect(source.parseDiscovery(null), isEmpty);
    });
  });

  group('Hitomi search & galleryblock helpers', () {
    test('prepareSearchFetch normalizes tag keyword and sets Range header', () {
      final config =
          source.prepareSearchFetch('  Female:Big Breasts  ', 2, {});
      expect(
        config.url,
        'https://ltn.gold-usergeneratedcontent.net/tag/female:big breasts-chinese.nozomi',
      );
      expect(config.headers, {'Range': 'bytes=100-199'});
      expect(config.responseType, ResponseType.bytes);
    });

    test('parseSearch decodes .nozomi binary IDs', () {
      final bytes = _encodeNozomiIds([2500001, 2500002]);
      final results = source.parseSearch(bytes);
      expect(results.map((m) => m.id).toList(), ['2500001', '2500002']);
    });

    test('prepareGalleryBlockFetch & parseGalleryBlock parse summary HTML', () {
      final blockCfg = source.prepareGalleryBlockFetch('3123456');
      expect(
        blockCfg.url,
        'https://ltn.gold-usergeneratedcontent.net/galleryblock/3123456.html',
      );
      expect(blockCfg.responseType, ResponseType.plain);

      const blockHtml = '''
      <div class="dj">
        <h1 class="lillie"><a href="/doujinshi/test-3123456.html">Block Title</a></h1>
        <div class="artist-list"><ul><li><a href="/artist/a.html">Block Artist</a></li></ul></div>
        <img class="lazyload" data-src="//atn.gold-usergeneratedcontent.net/webpbigtn/a/12/hash.webp" />
      </div>
      ''';
      final summary = source.parseGalleryBlock(blockHtml, '3123456');
      expect(summary, isNotNull);
      expect(summary!.id, '3123456');
      expect(summary.title, 'Block Title');
      expect(summary.author, 'Block Artist');
      expect(
        summary.coverUrl,
        'https://atn.gold-usergeneratedcontent.net/webpbigtn/a/12/hash.webp',
      );
      expect(summary.headers, {'Referer': 'https://hitomi.la/'});

      // Fallback when HTML lacks expected tags
      final fallback = source.parseGalleryBlock('<div></div>', '999');
      expect(fallback!.title, 'Gallery #999');
      expect(fallback.coverUrl, '');
      expect(fallback.author, '');
    });
  });

  group('Hitomi manga info & chapter list', () {
    test('prepareMangaInfoFetch requests galleries/{id}.js as plain text', () {
      final config = source.prepareMangaInfoFetch('3123456');
      expect(
        config.url,
        'https://ltn.gold-usergeneratedcontent.net/galleries/3123456.js',
      );
      expect(config.responseType, ResponseType.plain);
    });

    test('parseMangaInfo parses galleryinfo JS and routes thumbnail subdomain',
        () {
      // With gg.js loaded, _hashCaseHit (g=2578 -> gg.m=1) routes 'tn' base to 'btn'
      source.parseGgResponse(_sampleGgJsDefaultZero);

      final detail = source.parseMangaInfo(_sampleGalleryJs, '3123456');
      expect(detail.id, '3123456');
      expect(detail.sourceId, 'hitomi');
      expect(detail.title, 'Hitomi 中文测试本');
      expect(detail.author, 'suzuki taro, yamada hanako');
      expect(detail.tags, ['full color', 'glasses']);
      expect(detail.status, MangaStatus.completed);
      expect(
        detail.coverUrl,
        'https://btn.gold-usergeneratedcontent.net/webpbigtn/a/12/$_hashCaseHit.webp',
      );
      expect(detail.headers, {'Referer': 'https://hitomi.la/'});
      expect(detail.chapters, hasLength(1));
      expect(detail.chapters.single.id, '1');
      expect(detail.chapters.single.mangaId, '3123456');
      expect(detail.chapters.single.title, '3 pages (doujinshi)');
    });

    test('parseMangaInfo degrades gracefully on malformed galleryinfo JS', () {
      final detail = source.parseMangaInfo('var galleryinfo = {invalid;', '42');
      expect(detail.id, '42');
      expect(detail.title, '');
      expect(detail.coverUrl, '');
      expect(detail.chapters.single.title, '0 pages');
    });

    test('prepareChapterListFetch returns null and parseChapterList is empty',
        () {
      expect(source.prepareChapterListFetch('3123456', 1), isNull);
      expect(source.parseChapterList('', '3123456').chapters, isEmpty);
    });
  });

  group('Hitomi chapter & gg.js subdomain calculation', () {
    test('prepareGgFetch and needsGgRefresh track gg.js state', () {
      expect(source.needsGgRefresh, isTrue);

      final ggCfg = source.prepareGgFetch();
      expect(ggCfg.url, 'https://ltn.gold-usergeneratedcontent.net/gg.js');
      expect(ggCfg.responseType, ResponseType.plain);

      source.parseGgResponse(_sampleGgJsDefaultZero);
      expect(source.needsGgRefresh, isFalse);
    });

    test('prepareChapterFetch targets galleries/{id}.js', () {
      final config = source.prepareChapterFetch('3123456', '1', 1);
      expect(
        config.url,
        'https://ltn.gold-usergeneratedcontent.net/galleries/3123456.js',
      );
      expect(config.responseType, ResponseType.plain);
    });

    test('parseChapter computes w1/w2 subdomains and gg.b paths (default o=0)',
        () {
      source.parseGgResponse(_sampleGgJsDefaultZero);

      final result =
          source.parseChapter(_sampleGalleryJs, '3123456', '1', 1);

      expect(result.canLoadMore, isFalse);
      expect(result.chapter.id, '1');
      expect(result.chapter.mangaId, '3123456');
      expect(result.chapter.title, 'Hitomi 中文测试本');
      expect(result.chapter.headers, {'Referer': 'https://hitomi.la/'});

      // Empty hash entry is skipped -> 2 valid images
      expect(result.chapter.images, hasLength(2));

      // File 1: g = 0xa12 = 2578 (in caseSet -> gg.m = 1 -> w2)
      expect(
        result.chapter.images[0].url,
        'https://w2.gold-usergeneratedcontent.net/1782457201/2578/$_hashCaseHit.webp',
      );
      expect(
        result.chapter.images[0].headers,
        {'Referer': 'https://hitomi.la/'},
      );

      // File 2: g = 0x005 = 5 (not in caseSet -> gg.m = 0 -> w1)
      expect(
        result.chapter.images[1].url,
        'https://w1.gold-usergeneratedcontent.net/1782457201/5/$_hashDefault.webp',
      );
    });

    test('parseChapter inverts w1/w2 subdomains when gg.js default o=1', () {
      source.parseGgResponse(_sampleGgJsDefaultOne);

      final result =
          source.parseChapter(_sampleGalleryJs, '3123456', '1', 1);

      // File 1: g = 2578 (in caseSet -> flips default 1 to 0 -> w1)
      expect(
        result.chapter.images[0].url,
        'https://w1.gold-usergeneratedcontent.net/1799999999/2578/$_hashCaseHit.webp',
      );

      // File 2: g = 5 (not in caseSet -> keeps default 1 -> w2)
      expect(
        result.chapter.images[1].url,
        'https://w2.gold-usergeneratedcontent.net/1799999999/5/$_hashDefault.webp',
      );
    });

    test('parseChapter returns empty images on corrupted JS response', () {
      final result = source.parseChapter('not valid js', '3123456', '1', 1);
      expect(result.chapter.images, isEmpty);
    });
  });
}
