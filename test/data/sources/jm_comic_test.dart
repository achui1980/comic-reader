import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:encrypt/encrypt.dart' as encrypt_pkg;
import 'package:flutter_test/flutter_test.dart';

import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/sources/jm_comic.dart';
import 'package:comic_reader/domain/entities/entities.dart';

String _md5Hex(String input) => md5.convert(utf8.encode(input)).toString();

/// Encrypts a JSON map using JMComic's APP API AES-256-ECB scheme:
/// key = utf8(md5("$ts" + "185Hcomic3PAPP7R")), PKCS7 padding, base64 output.
String _encryptJmData(Map<String, dynamic> payload, String ts) {
  final keyHex = _md5Hex('${ts}185Hcomic3PAPP7R');
  final keyBytes = Uint8List.fromList(utf8.encode(keyHex));
  final encrypter = encrypt_pkg.Encrypter(
    encrypt_pkg.AES(
      encrypt_pkg.Key(keyBytes),
      mode: encrypt_pkg.AESMode.ecb,
      padding: 'PKCS7',
    ),
  );
  return encrypter.encrypt(jsonEncode(payload)).base64;
}

void main() {
  late JmComic source;

  setUp(() {
    source = JmComic();
  });

  group('JmComic metadata & domain fallback', () {
    test('exposes expected metadata and capability flags', () {
      expect(source.id, 'jmc');
      expect(source.name, '禁漫天堂');
      expect(source.shortName, 'JMC');
      expect(source.description, 'APP API模式，无需CF验证');
      expect(source.score, 5.0);
      expect(source.href, 'https://18comic.vip');
      expect(source.isAdult, isTrue);
      expect(source.needsProxy, isTrue);
      expect(source.needsCloudflare, isFalse);
      expect(source.cloudflarePageTitles, isEmpty);
      expect(source.requiresLogin, isFalse);
      expect(source.supportsAutoLogin, isFalse);
      expect(source.firstPage, 1);
      expect(source.userAgent, isNotNull);
      expect(source.userAgent, contains('Android'));
      expect(source.defaultHeaders, isNull);
    });

    test('exposes discovery and search filter options', () {
      expect(
        source.discoveryFilters.map((f) => f.name).toList(),
        ['category', 'sort', 'time'],
      );
      final category =
          source.discoveryFilters.firstWhere((f) => f.name == 'category');
      expect(category.defaultValue, '0');
      expect(
        category.choices.map((c) => c.value),
        containsAll(<String>['0', 'doujin', 'single', 'short', 'hanman', '3D']),
      );

      expect(
        source.searchFilters.map((f) => f.name).toList(),
        ['time', 'sort'],
      );
    });

    test('rotates across backup API domains via switchToNextDomain', () {
      expect(source.maxDomainRetries, 3);

      final firstUrl = source.prepareMangaInfoFetch('100').url;
      expect(firstUrl, 'https://www.cdngwc.cc/album');

      expect(source.switchToNextDomain(), isTrue);
      expect(
        source.prepareMangaInfoFetch('100').url,
        'https://www.cdngwc.net/album',
      );

      expect(source.switchToNextDomain(), isTrue);
      expect(
        source.prepareMangaInfoFetch('100').url,
        'https://www.cdngwc.club/album',
      );

      expect(source.switchToNextDomain(), isTrue);
      expect(
        source.prepareMangaInfoFetch('100').url,
        'https://www.cdnhjk.net/album',
      );

      // Wraps back to primary domain
      expect(source.switchToNextDomain(), isTrue);
      expect(
        source.prepareMangaInfoFetch('100').url,
        'https://www.cdngwc.cc/album',
      );
    });
  });

  group('JmComic API signature & discovery', () {
    test('prepareDiscoveryFetch builds signed headers and default query', () {
      final config = source.prepareDiscoveryFetch(1, {});

      expect(config.url, 'https://www.cdngwc.cc/categories/filter');
      expect(config.method, HttpMethod.get);
      expect(config.queryParameters, {
        'page': '1',
        'order': '',
        'c': '0',
        'o': 'mr',
      });

      final ts = config.extra?['ts'] as String?;
      expect(ts, isNotNull);
      expect(config.extra?['isJmApi'], isTrue);
      expect(config.headers?['tokenparam'], '$ts,2.0.21');
      expect(config.headers?['token'], _md5Hex('${ts}18comicAPP'));
    });

    test('prepareDiscoveryFetch combines sort and non-all time filter', () {
      final config = source.prepareDiscoveryFetch(
        3,
        {'category': 'doujin', 'sort': 'mv', 'time': 'm'},
      );

      expect(config.queryParameters, {
        'page': '3',
        'order': '',
        'c': 'doujin',
        'o': 'mv_m',
      });
    });

    test('parseDiscovery decrypts AES-256-ECB envelope Map and JSON String',
        () {
      final config = source.prepareDiscoveryFetch(1, {});
      final ts = config.extra!['ts'] as String;

      final encrypted = _encryptJmData({
        'total': 2,
        'content': [
          {
            'id': '421926',
            'name': '测试同人本',
            'author': '测试画师',
          },
          {
            'id': '',
            'name': '无效条目应被跳过',
          },
          'not-a-map',
          {
            'id': 350001,
            'name': '第二部作品',
            'author': '画师B',
          },
        ],
      }, ts);

      // Case 1: Dio-parsed JSON Map with encrypted 'data'
      final fromMap = source.parseDiscovery({'code': 200, 'data': encrypted});
      expect(fromMap, hasLength(2));
      expect(fromMap[0].id, '421926');
      expect(fromMap[0].sourceId, 'jmc');
      expect(fromMap[0].title, '测试同人本');
      expect(fromMap[0].author, '测试画师');
      expect(fromMap[0].coverUrl, endsWith('/media/albums/421926_3x4.jpg'));
      expect(fromMap[0].headers?['Referer'], 'https://www.cdngwc.cc');
      expect(fromMap[1].id, '350001');

      // Case 2: Raw JSON String with encrypted 'data'
      final fromJsonStr = source.parseDiscovery(
        jsonEncode({'code': 200, 'data': encrypted}),
      );
      expect(fromJsonStr.map((e) => e.id), ['421926', '350001']);

      // Case 3: Raw base64 ciphertext string
      final fromRawCipher = source.parseDiscovery(encrypted);
      expect(fromRawCipher.map((e) => e.id), ['421926', '350001']);
    });

    test('parseDiscovery handles plain unencrypted Map and malformed inputs',
        () {
      final plain = source.parseDiscovery({
        'content': [
          {'id': '101', 'name': 'Plain Album', 'author': 'Author A'},
        ],
      });
      expect(plain, hasLength(1));
      expect(plain.single.id, '101');

      expect(source.parseDiscovery(null), isEmpty);
      expect(source.parseDiscovery('not-valid-base64-or-json!!!'), isEmpty);
      expect(source.parseDiscovery({'code': 200, 'data': 'bad_cipher'}), isEmpty);
      expect(source.parseDiscovery({'content': null}), isEmpty);
    });
  });

  group('JmComic search', () {
    test('prepareSearchFetch maps keyword, page, and filters', () {
      final config = source.prepareSearchFetch(
        '纯爱 汉化',
        2,
        {'sort': 'tf', 'time': 'w'},
      );

      expect(config.url, 'https://www.cdngwc.cc/search');
      expect(config.queryParameters, {
        'search_query': '纯爱 汉化',
        'page': '2',
        'main_tag': '0',
        'o': 'tf',
        't': 'w',
      });
      final ts = config.extra!['ts'] as String;
      expect(config.headers?['token'], _md5Hex('${ts}18comicAPP'));
    });

    test('parseSearch parses encrypted content list and redirect_aid', () {
      final config = source.prepareSearchFetch('123456', 1, {});
      final ts = config.extra!['ts'] as String;

      // Direct ID redirect response
      final redirectEncrypted = _encryptJmData({
        'redirect_aid': '123456',
      }, ts);
      final redirected =
          source.parseSearch({'code': 200, 'data': redirectEncrypted});
      expect(redirected, hasLength(1));
      expect(redirected.single.id, '123456');
      expect(redirected.single.title, 'JM123456');
      expect(
        redirected.single.coverUrl,
        endsWith('/media/albums/123456_3x4.jpg'),
      );

      // Normal search list response
      final listEncrypted = _encryptJmData({
        'content': [
          {'id': '999', 'name': '搜索漫画', 'author': '作者X'},
        ],
      }, ts);
      final listResult =
          source.parseSearch({'code': 200, 'data': listEncrypted});
      expect(listResult, hasLength(1));
      expect(listResult.single.id, '999');
      expect(listResult.single.title, '搜索漫画');

      // Error fallback
      expect(source.parseSearch(null), isEmpty);
    });
  });

  group('JmComic manga info & chapter list', () {
    test('prepareMangaInfoFetch targets /album endpoint', () {
      final config = source.prepareMangaInfoFetch('450000');
      expect(config.url, 'https://www.cdngwc.cc/album');
      expect(config.queryParameters, {'id': '450000'});
    });

    test('parseMangaInfo parses multi-chapter series and fallback titles', () {
      final config = source.prepareMangaInfoFetch('450000');
      final ts = config.extra!['ts'] as String;

      final encrypted = _encryptJmData({
        'name': '连载漫画标题',
        'author': ['作者甲', '作者乙'],
        'tags': ['汉化', '全彩'],
        'description': '这是一段作品简介',
        'series': [
          {'id': '450001', 'name': '序章 初遇', 'sort': '1'},
          {'id': '450002', 'name': '', 'sort': '2'},
        ],
      }, ts);

      final detail = source.parseMangaInfo(
        {'code': 200, 'data': encrypted},
        '450000',
      );

      expect(detail.id, '450000');
      expect(detail.sourceId, 'jmc');
      expect(detail.title, '连载漫画标题');
      expect(detail.author, '作者甲, 作者乙');
      expect(detail.tags, ['汉化', '全彩']);
      expect(detail.description, '这是一段作品简介');
      expect(detail.status, MangaStatus.unknown);
      expect(detail.coverUrl, endsWith('/media/albums/450000_3x4.jpg'));
      expect(detail.chapters, hasLength(2));
      expect(detail.chapters[0].id, '450001');
      expect(detail.chapters[0].title, '序章 初遇');
      expect(detail.chapters[1].id, '450002');
      expect(detail.chapters[1].title, '第2话');
    });

    test('parseMangaInfo builds single synthetic chapter when series is empty',
        () {
      final config = source.prepareMangaInfoFetch('300100');
      final ts = config.extra!['ts'] as String;

      final encrypted = _encryptJmData({
        'name': '单本作品',
        'author': ['单本作者'],
        'tags': ['单行本'],
        'series': <dynamic>[],
      }, ts);

      final detail = source.parseMangaInfo(
        {'code': 200, 'data': encrypted},
        '300100',
      );

      expect(detail.chapters, hasLength(1));
      expect(detail.chapters.single.id, '300100');
      expect(detail.chapters.single.mangaId, '300100');
      expect(detail.chapters.single.title, '开始阅读');
    });

    test('parseMangaInfo returns fallback Error detail on invalid payload', () {
      final detail = source.parseMangaInfo('corrupted_payload', '300100');
      expect(detail.id, '300100');
      expect(detail.title, 'Error');
      expect(detail.chapters, isEmpty);
    });

    test('prepareChapterListFetch returns null and parseChapterList is empty',
        () {
      expect(source.prepareChapterListFetch('450000', 1), isNull);
      final listResult = source.parseChapterList(null, '450000');
      expect(listResult.chapters, isEmpty);
      expect(listResult.canLoadMore, isFalse);
    });
  });

  group('JmComic chapter & scramble logic', () {
    test('marks images >= 220980 as ScrambleType.jmc except .gif files', () {
      final config = source.prepareChapterFetch('350000', '350001', 1);
      expect(config.url, 'https://www.cdngwc.cc/chapter');
      expect(config.queryParameters, {'id': '350001'});

      final ts = config.extra!['ts'] as String;
      final encrypted = _encryptJmData({
        'name': '第1话',
        'series_id': '350000',
        'images': ['00001.webp', '00002.gif', '00003.jpg'],
      }, ts);

      final result = source.parseChapter(
        {'code': 200, 'data': encrypted},
        '350000',
        '350001',
        1,
      );

      expect(result.canLoadMore, isFalse);
      expect(result.chapter.id, '350001');
      expect(result.chapter.mangaId, '350000');
      expect(result.chapter.title, '第1话');
      expect(result.chapter.images, hasLength(3));

      expect(
        result.chapter.images[0].url,
        endsWith('/media/photos/350001/00001.webp'),
      );
      expect(result.chapter.images[0].scrambleType, ScrambleType.jmc);
      expect(result.chapter.images[0].scrambleId, 220980);

      // GIF is never scrambled
      expect(result.chapter.images[1].scrambleType, ScrambleType.none);
      expect(result.chapter.images[1].scrambleId, isNull);

      expect(result.chapter.images[2].scrambleType, ScrambleType.jmc);
      expect(result.chapter.images[2].scrambleId, 220980);
    });

    test('marks all images as ScrambleType.none when chapterId < 220980', () {
      final config = source.prepareChapterFetch('220979', '220979', 1);
      final ts = config.extra!['ts'] as String;
      final encrypted = _encryptJmData({
        'name': '早期作品',
        'images': ['00001.webp', '00002.jpg'],
      }, ts);

      final result = source.parseChapter(
        {'code': 200, 'data': encrypted},
        '220979',
        '220979',
        1,
      );

      expect(result.chapter.images, hasLength(2));
      for (final img in result.chapter.images) {
        expect(img.scrambleType, ScrambleType.none);
        expect(img.scrambleId, isNull);
      }
    });

    test('prepareScrambleFetch and parseScrambleResponse update threshold', () {
      final scrambleCfg = source.prepareScrambleFetch('250000');
      expect(scrambleCfg.url, 'https://www.cdngwc.cc/chapter_view_template');
      expect(scrambleCfg.queryParameters?['id'], '250000');
      final scrambleTs = scrambleCfg.extra!['ts'] as String;
      expect(
        scrambleCfg.headers?['token'],
        _md5Hex('${scrambleTs}18comicAPPContent'),
      );

      // Raise scramble_id threshold to 300000
      source.parseScrambleResponse('var scramble_id = 300000;');

      final chCfg = source.prepareChapterFetch('250000', '250000', 1);
      final chTs = chCfg.extra!['ts'] as String;
      final belowNewThreshold = _encryptJmData({
        'name': '低于新阈值',
        'images': ['00001.webp'],
      }, chTs);
      final belowRes = source.parseChapter(
        {'data': belowNewThreshold},
        '250000',
        '250000',
        1,
      );
      expect(belowRes.chapter.images.single.scrambleType, ScrambleType.none);

      final chCfg2 = source.prepareChapterFetch('310000', '310000', 1);
      final chTs2 = chCfg2.extra!['ts'] as String;
      final aboveNewThreshold = _encryptJmData({
        'name': '高于新阈值',
        'images': ['00001.webp'],
      }, chTs2);
      final aboveRes = source.parseChapter(
        {'data': aboveNewThreshold},
        '310000',
        '310000',
        1,
      );
      expect(aboveRes.chapter.images.single.scrambleType, ScrambleType.jmc);
      expect(aboveRes.chapter.images.single.scrambleId, 300000);
    });

    test('calculateSegmentCount computes expected slice counts across tiers',
        () {
      // Below scrambleId -> 0
      expect(JmComic.calculateSegmentCount(220980, 220979, '00001'), 0);

      // [220980, 268850) -> fixed 10
      expect(JmComic.calculateSegmentCount(220980, 220980, '00001'), 10);
      expect(JmComic.calculateSegmentCount(220980, 268849, '00001'), 10);

      // [268850, 421926) -> (lastChar % 10) * 2 + 2
      final hashMid = _md5Hex('30000000001');
      final expectedMid =
          (hashMid.codeUnitAt(hashMid.length - 1) % 10) * 2 + 2;
      expect(
        JmComic.calculateSegmentCount(220980, 300000, '00001'),
        expectedMid,
      );

      // >= 421926 -> (lastChar % 8) * 2 + 2
      final hashHigh = _md5Hex('45000000001');
      final expectedHigh =
          (hashHigh.codeUnitAt(hashHigh.length - 1) % 8) * 2 + 2;
      expect(
        JmComic.calculateSegmentCount(220980, 450000, '00001'),
        expectedHigh,
      );
    });

    test('parseChapter returns empty images on malformed response', () {
      final result = source.parseChapter(null, '350000', '350001', 1);
      expect(result.chapter.id, '350001');
      expect(result.chapter.images, isEmpty);
    });

    test('parseChapter preserves mangaId when API returns series_id as 0', () {
      final config = source.prepareChapterFetch('300100', '300100', 1);
      final ts = config.extra!['ts'] as String;
      final encrypted = _encryptJmData({
        'name': '单本章节',
        'series_id': '0',
        'images': ['00001.jpg'],
      }, ts);

      final result = source.parseChapter(
        {'code': 200, 'data': encrypted},
        '300100',
        '300100',
        1,
      );
      expect(result.chapter.mangaId, '300100');
    });
  });
}
