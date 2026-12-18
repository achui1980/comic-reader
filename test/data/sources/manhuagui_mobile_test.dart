import 'dart:convert';

import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/core/utils/lz_string.dart';
import 'package:comic_reader/data/sources/manhuagui_mobile.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:flutter_test/flutter_test.dart';

/// Encodes [input] into a valid LZ-String Base64 stream compatible with
/// [LZString.decompressFromBase64] for deterministic offline test fixtures.
String _lzCompressToBase64(String input) {
  const keyStr =
      'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=';
  final out = StringBuffer();
  var dataVal = 0;
  var dataPos = 0;

  void writeBit(int bit) {
    dataVal = (dataVal << 1) | (bit & 1);
    if (dataPos == 5) {
      dataPos = 0;
      out.write(keyStr[dataVal]);
      dataVal = 0;
    } else {
      dataPos++;
    }
  }

  void writeBits(int numBits, int value) {
    var v = value;
    for (var i = 0; i < numBits; i++) {
      writeBit(v & 1);
      v >>= 1;
    }
  }

  if (input.isEmpty) {
    writeBits(2, 2);
    while (dataPos != 0) {
      writeBit(0);
    }
    return out.toString();
  }

  var enlargeIn = 4;
  var numBits = 3;

  final u0 = input.codeUnitAt(0);
  if (u0 < 256) {
    writeBits(2, 0);
    writeBits(8, u0);
  } else {
    writeBits(2, 1);
    writeBits(16, u0);
  }

  for (var i = 1; i < input.length; i++) {
    final u = input.codeUnitAt(i);
    if (u < 256) {
      writeBits(numBits, 0);
      writeBits(8, u);
    } else {
      writeBits(numBits, 1);
      writeBits(16, u);
    }
    enlargeIn--;
    if (enlargeIn == 0) {
      enlargeIn = 1 << numBits;
      numBits++;
    }
    enlargeIn--;
    if (enlargeIn == 0) {
      enlargeIn = 1 << numBits;
      numBits++;
    }
  }

  writeBits(numBits, 2);
  while (dataPos != 0) {
    writeBit(0);
  }
  while (out.length % 4 != 0) {
    out.write('=');
  }
  return out.toString();
}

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

/// Packs [js] into Dean Edwards base-62 format, optionally using ManhuaGui's
/// `window["\x65\x76\x61\x6c"]` + LZ-compressed keyword table wrapper.
String _packScript(String js, {required bool manhuaguiHex}) {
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

  if (manhuaguiHex) {
    final lzKeywords = _lzCompressToBase64(keywords.join('|'));
    return r'window["\x65\x76\x61\x6c"]('
        'function(p,a,c,k,e,d){return p}('
        "'$payload',62,${keywords.length},'$lzKeywords'"
        r"['\x73\x70\x6c\x69\x63']('\x7c'),0,{}))"
        '\n';
  }

  return 'eval(function(p,a,c,k,e,d){return p}('
      "'$payload',62,${keywords.length},'${keywords.join('|')}'.split('|'),0,{}))";
}

void main() {
  late ManhuaGuiMobile source;

  setUp(() {
    source = ManhuaGuiMobile();
  });

  group('ManhuaGuiMobile metadata', () {
    test('exposes adult/proxy flags, mobile headers, and filter options', () {
      expect(source.id, 'mhgm');
      expect(source.name, '漫画柜mobile');
      expect(source.shortName, 'MHGM');
      expect(source.href, 'https://m.manhuagui.com');
      expect(source.isAdult, isTrue);
      expect(source.needsProxy, isTrue);
      expect(source.needsCloudflare, isFalse);
      expect(source.defaultHeaders?['Referer'], 'https://m.manhuagui.com');
      expect(source.defaultHeaders?['User-Agent'], source.userAgent);

      expect(
        source.discoveryFilters.map((f) => f.name).toList(),
        ['type', 'sort'],
      );
      expect(source.searchFilters.map((f) => f.name).toList(), ['sort']);
    });
  });

  group('ManhuaGuiMobile discovery', () {
    test('prepareDiscoveryFetch builds default AJAX list request', () {
      final config = source.prepareDiscoveryFetch(1, {});

      expect(config.url, 'https://m.manhuagui.com/list/');
      expect(config.method, HttpMethod.get);
      expect(config.queryParameters, {
        'page': '1',
        'catid': '0',
        'ajax': '1',
      });
    });

    test('prepareDiscoveryFetch maps category path and sort parameter', () {
      final config = source.prepareDiscoveryFetch(2, {
        'type': 'rexue',
        'sort': 'update',
      });

      expect(config.url, 'https://m.manhuagui.com/list/rexue/');
      expect(config.queryParameters, {
        'page': '2',
        'catid': '0',
        'ajax': '1',
        'order': 'update',
      });
    });

    test('parseDiscovery parses HTML fragment items and resolves cover URLs', () {
      const htmlFragment = '''
        <li>
          <a href="/comic/1128/">
            <div class="thumb"><img data-src="//cf.hamreus.com/cpic/m/1128.jpg" src="/images/blank.gif" /></div>
            <h3>航海王</h3>
            <dl>
              <dd>尾田荣一郎</dd>
              <dd>热血,冒险</dd>
              <dd>第1110话</dd>
              <dd>2026-04-01</dd>
            </dl>
          </a>
        </li>
        <li>
          <a href="/rank/"><h3>无效条目</h3></a>
        </li>
      ''';

      final list = source.parseDiscovery(htmlFragment);
      expect(list, hasLength(1));
      expect(list.single.id, '1128');
      expect(list.single.sourceId, 'mhgm');
      expect(list.single.title, '航海王');
      expect(list.single.coverUrl, 'https://cf.hamreus.com/cpic/m/1128.jpg');
      expect(list.single.author, '尾田荣一郎');
      expect(list.single.latestChapter, '第1110话');
      expect(list.single.updateTime, '2026-04-01');

      expect(source.parseDiscovery(''), isEmpty);
    });
  });

  group('ManhuaGuiMobile search', () {
    test('prepareSearchFetch uses GET for page 1 and POST for page > 1', () {
      final page1 = source.prepareSearchFetch('海贼王', 1, {});
      expect(
        page1.url,
        'https://m.manhuagui.com/s/%E6%B5%B7%E8%B4%BC%E7%8E%8B.html',
      );
      expect(page1.method, HttpMethod.get);

      final page2 = source.prepareSearchFetch('海贼王', 2, {'sort': '1'});
      expect(
        page2.url,
        'https://m.manhuagui.com/s/%E6%B5%B7%E8%B4%BC%E7%8E%8B_o1.html',
      );
      expect(page2.method, HttpMethod.post);
      expect(
        page2.headers?['Content-Type'],
        'application/x-www-form-urlencoded',
      );
      expect(page2.body, 'page=2&ajax=1&order=1');
    });

    test('parseSearch parses detail list items and tolerates empty markup', () {
      const html = '''
        <ul id="detail">
          <li>
            <a href="/comic/28004/">
              <div class="thumb"><img src="/cpic/m/28004.jpg" /></div>
              <h3>咒术回战</h3>
              <dl>
                <dd>芥见下下</dd>
                <dd>魔幻</dd>
                <dd>第271话</dd>
                <dd>2025-09-30</dd>
              </dl>
            </a>
          </li>
        </ul>
      ''';

      final results = source.parseSearch(html);
      expect(results, hasLength(1));
      expect(results.single.id, '28004');
      expect(results.single.title, '咒术回战');
      expect(
        results.single.coverUrl,
        'https://m.manhuagui.com/cpic/m/28004.jpg',
      );
      expect(results.single.author, '芥见下下');
      expect(results.single.latestChapter, '第271话');

      expect(source.parseSearch('<div>无搜索结果</div>'), isEmpty);
    });
  });

  group('ManhuaGuiMobile manga info & chapter list', () {
    test('prepareMangaInfoFetch builds detail URL', () {
      final config = source.prepareMangaInfoFetch('1128');
      expect(config.url, 'https://m.manhuagui.com/comic/1128/');
    });

    test('parseMangaInfo parses normal #chapterList and metadata', () {
      const html = '''
        <html><body>
          <div class="main-bar"><h1>航海王</h1></div>
          <div class="book-detail">
            <div class="thumb">
              <img data-src="//cf.hamreus.com/cpic/b/1128.jpg" />
              <i>连载中</i>
            </div>
            <div class="cont-list">
              <dl><dt>作者：</dt><dd><a href="/author/1/">尾田荣一郎</a></dd></dl>
              <dl><dt>类型：</dt><dd><a href="/list/rexue/">热血</a><a href="/list/maoxian/">冒险</a></dd></dl>
              <dl><dt>更新：</dt><dd>2026-04-10</dd></dl>
            </div>
          </div>
          <div id="chapterList">
            <ul>
              <li><a href="/comic/1128/1001.html">第1话</a></li>
              <li><a href="/comic/1128/1002.html">第2话</a></li>
            </ul>
          </div>
          <script>var bookInfo = { bid:1128, bname:"航海王" };</script>
        </body></html>
      ''';

      final detail = source.parseMangaInfo(html, '1128');
      expect(detail.id, '1128');
      expect(detail.sourceId, 'mhgm');
      expect(detail.title, '航海王');
      expect(detail.coverUrl, 'https://cf.hamreus.com/cpic/b/1128.jpg');
      expect(detail.author, '尾田荣一郎');
      expect(detail.tags, ['热血', '冒险']);
      expect(detail.status, MangaStatus.ongoing);
      expect(detail.updateTime, '2026-04-10');
      expect(detail.chapters, hasLength(2));
      expect(detail.chapters[0].id, '1001');
      expect(detail.chapters[0].title, '第1话');
      expect(
        detail.chapters[0].href,
        'https://m.manhuagui.com/comic/1128/1001.html',
      );
    });

    test('parseMangaInfo decompresses #__VIEWSTATE when #erroraudit_show is present',
        () {
      const hiddenChaptersHtml = '''
        <ul>
          <li><a href="/comic/9999/5001.html">第1话 秘藏</a></li>
          <li><a href="/comic/9999/5002.html">第2话 解禁</a></li>
        </ul>
      ''';
      final compressed = _lzCompressToBase64(hiddenChaptersHtml);
      expect(LZString.decompressFromBase64(compressed), hiddenChaptersHtml);

      final html = '''
        <html><body>
          <div class="book-title"><h1>受限漫画</h1></div>
          <div class="book-detail">
            <div class="thumb">
              <img src="//cf.hamreus.com/cpic/b/9999.jpg" />
              <i>已完结</i>
            </div>
          </div>
          <div id="erroraudit_show">版权或审核限制</div>
          <input type="hidden" id="__VIEWSTATE" value="$compressed" />
        </body></html>
      ''';

      final detail = source.parseMangaInfo(html, '9999');
      expect(detail.status, MangaStatus.completed);
      expect(detail.chapters, hasLength(2));
      expect(detail.chapters[0].id, '5001');
      expect(detail.chapters[0].title, '第1话 秘藏');
      expect(detail.chapters[1].id, '5002');
      expect(detail.chapters[1].title, '第2话 解禁');
    });

    test('prepareChapterListFetch is null and parseChapterList is empty', () {
      expect(source.prepareChapterListFetch('1128', 1), isNull);
      expect(source.parseChapterList('', '1128').chapters, isEmpty);
    });
  });

  group('ManhuaGuiMobile chapter content & SMH.reader unpacking', () {
    test('prepareChapterFetch builds chapter HTML URL', () {
      final config = source.prepareChapterFetch('1128', '1001', 1);
      expect(config.url, 'https://m.manhuagui.com/comic/1128/1001.html');
      expect(
        source.getChapterWebUrl('1128', '1001'),
        'https://m.manhuagui.com/comic/1128/1001.html',
      );
    });

    test('parseChapter unpacks hex-escaped LZ-String script with SMH.reader and sl params',
        () {
      final readerPayload = jsonEncode({
        'bookId': 1128,
        'chapterId': 1001,
        'chapterTitle': '第1话 浪漫黎明',
        'images': ['/ps1/op/1001/01.jpg.webp', '/ps1/op/1001/02.jpg.webp'],
        'sl': {'e': 1710000000, 'm': 'sigtoken'},
      });
      final packed = _packScript(
        'SMH.reader($readerPayload).preInit();',
        manhuaguiHex: true,
      );
      final html = '<html><body><script>$packed</script></body></html>';

      final result = source.parseChapter(html, '1128', '1001', 1);

      expect(result.chapter.id, '1001');
      expect(result.chapter.mangaId, '1128');
      expect(result.chapter.title, '第1话 浪漫黎明');
      expect(result.chapter.images, hasLength(2));
      expect(
        result.chapter.images[0].url,
        matches(
          RegExp(
            r'^https://(eu|eu1|us|us1|us2|us3|i)\.hamreus\.com/ps1/op/1001/01\.jpg\.webp\?e=1710000000&m=sigtoken$',
          ),
        ),
      );
      expect(
        result.chapter.images[0].headers?['Referer'],
        'https://m.manhuagui.com',
      );
      expect(result.canLoadMore, isFalse);
    });

    test('parseChapter unpacks standard eval(function(p,a,c,k,e,d)...) fallback without sl',
        () {
      final readerPayload = jsonEncode({
        'chapterTitle': '番外篇',
        'images': ['/ps2/op/extra/01.jpg'],
      });
      final packed = _packScript(
        'SMH.reader($readerPayload).preInit();',
        manhuaguiHex: false,
      );
      final html = '<html><body><script>$packed</script></body></html>';

      final result = source.parseChapter(html, '1128', '2001', 1);

      expect(result.chapter.title, '番外篇');
      expect(result.chapter.images, hasLength(1));
      expect(
        result.chapter.images.single.url,
        matches(
          RegExp(
            r'^https://(eu|eu1|us|us1|us2|us3|i)\.hamreus\.com/ps2/op/extra/01\.jpg$',
          ),
        ),
      );
    });

    test('parseChapter returns empty images when script or reader JSON is missing',
        () {
      final noScript = source.parseChapter('<html></html>', '1128', '1001', 1);
      expect(noScript.chapter.images, isEmpty);

      final noReader = _packScript('var x = 1;', manhuaguiHex: false);
      final result = source.parseChapter(
        '<script>$noReader</script>',
        '1128',
        '1001',
        1,
      );
      expect(result.chapter.images, isEmpty);
    });
  });
}
