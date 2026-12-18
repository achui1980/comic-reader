import 'package:comic_reader/data/sources/hot_manga.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:encrypt/encrypt.dart' as encrypt;
import 'package:flutter_test/flutter_test.dart';

void main() {
  late HotManga source;

  setUp(() {
    source = HotManga();
  });

  group('HotManga metadata & domain switching', () {
    test('exposes expected identity, flags, headers and discovery filters', () {
      expect(source.id, 'hot_manga');
      expect(source.name, '热辣漫画');
      expect(source.shortName, 'HOT');
      expect(source.description, 'manga2026.com');
      expect(source.score, 4.5);
      expect(source.href, 'https://www.manga2026.com');
      expect(source.activeDomain, 'www.manga2026.com');
      expect(source.isAdult, isTrue);
      expect(source.needsProxy, isTrue);
      expect(source.needsCloudflare, isTrue);
      expect(source.disabled, isFalse);
      expect(source.defaultHeaders?['Referer'], 'https://www.manga2026.com');
      expect(source.defaultHeaders?['Cookie'], 'age=18; webp=1');
      expect(source.defaultHeaders?['Accept-Encoding'], 'gzip, deflate');

      expect(source.discoveryFilters.map((f) => f.name).toList(), ['type', 'sort']);
      expect(source.discoveryFilters[0].defaultValue, '');
      expect(source.discoveryFilters[1].defaultValue, '-datetime_updated');
    });

    test('switches between international and mainland domains and ignores unknown domains', () {
      source.useMasilandDomain();
      expect(source.activeDomain, 'www.manga2026.xyz');
      expect(source.href, 'https://www.manga2026.xyz');
      expect(
        source.prepareDiscoveryFetch(1, const {}).url,
        'https://www.manga2026.xyz/api/v3/comics',
      );

      source.activeDomain = 'evil.example.com';
      expect(source.activeDomain, 'www.manga2026.xyz');

      source.useInternationalDomain();
      expect(source.activeDomain, 'www.manga2026.com');
    });
  });

  group('HotManga discovery', () {
    test('prepareDiscoveryFetch maps pagination offset and optional theme filter', () {
      final defaultCfg = source.prepareDiscoveryFetch(1, const {});
      expect(defaultCfg.url, 'https://www.manga2026.com/api/v3/comics');
      expect(defaultCfg.queryParameters, {
        'limit': '21',
        'offset': '0',
        'ordering': '-datetime_updated',
        '_update': 'true',
      });
      expect(defaultCfg.headers?['User-Agent'], 'COPY/3.0.0');
      expect(defaultCfg.headers?['Cookie'], 'age=18; webp=1');

      final page2Cfg = source.prepareDiscoveryFetch(2, const {
        'type': 'Uncensored',
        'sort': '-popular',
      });
      expect(page2Cfg.queryParameters, {
        'limit': '21',
        'offset': '21',
        'ordering': '-popular',
        '_update': 'true',
        'theme': 'Uncensored',
      });
    });

    test('parseDiscovery parses API JSON list and returns empty on non-200 code', () {
      final list = source.parseDiscovery({
        'code': 200,
        'results': {
          'total': 1,
          'list': [
            {
              'path_word': 'test-hot-comic',
              'name': '热辣测试作',
              'cover': 'https://hi77-overseas.mangafuna.xyz/cover.jpg',
              'datetime_updated': '2026-10-01',
              'author': [
                {'name': '作者甲'},
                {'name': '作者乙'},
              ],
            },
          ],
        },
      });

      expect(list, hasLength(1));
      expect(list.single.id, 'test-hot-comic');
      expect(list.single.sourceId, 'hot_manga');
      expect(list.single.title, '热辣测试作');
      expect(list.single.coverUrl, 'https://hi77-overseas.mangafuna.xyz/cover.jpg');
      expect(list.single.author, '作者甲, 作者乙');
      expect(list.single.updateTime, '2026-10-01');

      expect(source.parseDiscovery({'code': 500, 'message': 'server error'}), isEmpty);
      expect(
        source.parseDiscovery({
          'code': 200,
          'results': {'list': <dynamic>[]},
        }),
        isEmpty,
      );
    });
  });

  group('HotManga search', () {
    test('prepareSearchFetch builds search API request with keyword and offset', () {
      final config = source.prepareSearchFetch('異世界', 3, const {});
      expect(config.url, 'https://www.manga2026.com/api/v3/search/comic');
      expect(config.headers?['platform'], '2');
      expect(config.queryParameters, {
        'platform': '2',
        'q': '異世界',
        'limit': '12',
        'offset': '24',
        'q_type': '',
        '_update': 'true',
      });
    });

    test('parseSearch parses results and returns empty on error code', () {
      final list = source.parseSearch({
        'code': 200,
        'results': {
          'list': [
            {
              'path_word': 'isekai-ojisan',
              'name': '異世界歸來的舅舅',
              'cover': 'https://hi77-overseas.mangafuna.xyz/ojisan.jpg',
              'author': [
                {'name': '殆ど死んでいる'},
              ],
            },
          ],
        },
      });

      expect(list, hasLength(1));
      expect(list.single.id, 'isekai-ojisan');
      expect(list.single.title, '異世界歸來的舅舅');
      expect(list.single.author, '殆ど死んでいる');

      expect(source.parseSearch({'code': 210}), isEmpty);
    });
  });

  group('HotManga manga info & encrypted chapter list', () {
    const customMangaKey = '1234567890abcdef';

    const detailHtml = '''
    <html><body>
      <div class="disposablePass" disposable="$customMangaKey"></div>
      <div class="comicParticulars-left-img">
        <img data-src="https://hi77-overseas.mangafuna.xyz/cover_detail.jpg" />
      </div>
      <div class="comicParticulars-title-right">
        <h6>热辣物语</h6>
      </div>
      <ul>
        <li>作者：<span class="comicParticulars-right-txt"><a href="/author/a">作家A</a></span><span class="comicParticulars-right-txt"><a href="/author/b">作家B</a></span></li>
        <li>狀態：<span class="comicParticulars-right-txt">連載中</span></li>
        <li>最後更新：<span class="comicParticulars-right-txt">2026-11-12</span></li>
        <li>題材：<span class="comicParticulars-tag"><a href="/comics?theme=aiqing">#愛情</a></span><span class="comicParticulars-tag"><a href="/comics?theme=qihuan">#奇幻</a></span></li>
      </ul>
      <p class="intro">一段奇幻的热辣冒险简介。</p>
    </body></html>
    ''';

    test('prepareMangaInfoFetch targets web detail page', () {
      final config = source.prepareMangaInfoFetch('rela-wuyu');
      expect(config.url, 'https://www.manga2026.com/comic/rela-wuyu');
      expect(config.headers?['Cookie'], 'age=18; webp=1');
    });

    test('parseMangaInfo parses HTML fields and Completed status variant', () {
      final detail = source.parseMangaInfo(detailHtml, 'rela-wuyu');
      expect(detail.id, 'rela-wuyu');
      expect(detail.sourceId, 'hot_manga');
      expect(detail.title, '热辣物语');
      expect(detail.coverUrl, 'https://hi77-overseas.mangafuna.xyz/cover_detail.jpg');
      expect(detail.author, '作家A, 作家B');
      expect(detail.tags, ['#愛情', '#奇幻']);
      expect(detail.status, MangaStatus.ongoing);
      expect(detail.updateTime, '2026-11-12');
      expect(detail.description, '一段奇幻的热辣冒险简介。');
      expect(detail.headers?['Referer'], 'https://www.manga2026.com');

      final completedDetail = source.parseMangaInfo(
        detailHtml.replaceFirst('連載中', '已完結'),
        'rela-wuyu',
      );
      expect(completedDetail.status, MangaStatus.completed);
    });

    test('prepareChapterListFetch and parseChapterList decrypt chapters using disposablePass key', () {
      // Populate _mangaKey from detail HTML first.
      source.parseMangaInfo(detailHtml, 'rela-wuyu');

      final fetchCfg = source.prepareChapterListFetch('rela-wuyu', 1);
      expect(fetchCfg?.url, 'https://www.manga2026.com/comicdetail/rela-wuyu/chapters');
      expect(fetchCfg?.headers?['Referer'], 'https://www.manga2026.com/comic/rela-wuyu');

      final encryptedResults = _encryptPayload('''
      {
        "build": {"path_word": "rela-wuyu"},
        "groups": {
          "default": {
            "chapters": [
              {"id": "uuid-1", "name": "第1話"},
              {"id": "uuid-2", "name": "第2話"}
            ]
          },
          "tankobon": {
            "chapters": [
              {"id": "uuid-v1", "name": "單行本1"}
            ]
          }
        }
      }
      ''', customMangaKey);

      final result = source.parseChapterList({
        'code': 200,
        'results': encryptedResults,
      }, 'rela-wuyu');

      expect(result.canLoadMore, isFalse);
      expect(result.chapters.map((c) => c.id).toList(), ['uuid-v1', 'uuid-2', 'uuid-1']);
      expect(result.chapters.first.mangaId, 'rela-wuyu');
      expect(
        result.chapters.first.href,
        'https://www.manga2026.com/comic/rela-wuyu/chapter/uuid-v1',
      );

      final errResult = source.parseChapterList({'code': 404}, 'rela-wuyu');
      expect(errResult.chapters, isEmpty);
    });
  });

  group('HotManga chapter content (App API + HTML AES fallback)', () {
    test('prepareChapterFetch attaches CopyAppSigner HMAC headers and getChapterWebUrl returns web URL', () {
      final config = source.prepareChapterFetch('rela-wuyu', 'uuid-1', 1);
      expect(
        config.url,
        'https://www.manga2026.com/api/v3/comic/rela-wuyu/chapter/uuid-1',
      );
      expect(config.queryParameters, {'in_mainland': 'true', 'request_id': ''});
      expect(config.headers?['version'], '3.0.6');
      expect(config.headers?['User-Agent'], 'COPY/3.0.6');
      expect(config.headers?['source'], 'copyApp');
      expect(config.headers?['x-auth-timestamp'], isNotEmpty);
      expect(config.headers?['x-auth-signature'], hasLength(64));

      expect(
        source.getChapterWebUrl('rela-wuyu', 'uuid-1'),
        'https://www.manga2026.com/comic/rela-wuyu/chapter/uuid-1',
      );
    });

    test('parseChapter reorders API images via words index, upgrades to .c1500x. and sets Referer', () {
      final result = source.parseChapter({
        'code': 200,
        'results': {
          'chapter': {
            'name': '第1話 開端',
            'contents': [
              {'url': 'https://hi77-overseas.mangafuna.xyz/p3.c800x.webp'},
              {'url': 'https://hi77-overseas.mangafuna.xyz/p1.c800x.webp'},
              {'url': 'https://hi77-overseas.mangafuna.xyz/p2.c800x.webp'},
            ],
            'words': [2, 0, 1],
          },
        },
      }, 'rela-wuyu', 'uuid-1', 1);

      expect(result.canLoadMore, isFalse);
      expect(result.chapter.id, 'uuid-1');
      expect(result.chapter.title, '第1話 開端');
      expect(result.chapter.images.map((i) => i.url).toList(), [
        'https://hi77-overseas.mangafuna.xyz/p1.c1500x.webp',
        'https://hi77-overseas.mangafuna.xyz/p2.c1500x.webp',
        'https://hi77-overseas.mangafuna.xyz/p3.c1500x.webp',
      ]);
      for (final img in result.chapter.images) {
        expect(img.headers?['Referer'], 'https://www.manga2026.com');
      }
    });

    test('parseChapter throws on non-200 API response or missing chapter payload', () {
      expect(
        () => source.parseChapter({'code': 210, 'message': 'invalid sign'}, 'm', 'c', 1),
        throwsException,
      );
      expect(
        () => source.parseChapter({'code': 200, 'results': <String, dynamic>{}}, 'm', 'c', 1),
        throwsException,
      );
    });

    test('parseChapter HTML fallback decrypts disPass + disData / script contentKey', () {
      const htmlKey = 'abcdef0123456789';
      final encryptedImages = _encryptPayload('''
      [
        {"url": "https://hi77-overseas.mangafuna.xyz/h1.c800x.jpg"},
        {"url": "https://hi77-overseas.mangafuna.xyz/h2.c1200x.jpg"}
      ]
      ''', htmlKey);

      final html = '''
      <h4 class="header">热辣物语/第2話 轉折</h4>
      <div class="disPass" contentKey="$htmlKey"></div>
      <div class="disData" contentKey="$encryptedImages"></div>
      ''';

      final result = source.parseChapter(html, 'rela-wuyu', 'uuid-2', 1);
      expect(result.chapter.title, '第2話 轉折');
      expect(result.chapter.images.map((i) => i.url).toList(), [
        'https://hi77-overseas.mangafuna.xyz/h1.c1500x.jpg',
        'https://hi77-overseas.mangafuna.xyz/h2.c1500x.jpg',
      ]);
      expect(result.chapter.images.first.headers?['Referer'], 'https://www.manga2026.com');

      final emptyHtmlRes = source.parseChapter('<h4 class="header">單標題</h4>', 'm', 'c', 1);
      expect(emptyHtmlRes.chapter.title, '單標題');
      expect(emptyHtmlRes.chapter.images, isEmpty);

      final corruptedHtmlRes = source.parseChapter('''
      <h4 class="header">热辣物语/损坏章节</h4>
      <div class="disPass" contentKey="0123456789abcdef"></div>
      <div class="disData" contentKey="00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"></div>
      ''', 'rela-wuyu', 'uuid-bad', 1);
      expect(corruptedHtmlRes.chapter.title, '损坏章节');
      expect(corruptedHtmlRes.chapter.images, isEmpty);
    });
  });
}

String _encryptPayload(String plaintext, String keyStr) {
  const ivStr = '0123456789abcdef';
  final key = encrypt.Key.fromUtf8(keyStr);
  final iv = encrypt.IV.fromUtf8(ivStr);
  final encrypter = encrypt.Encrypter(
    encrypt.AES(key, mode: encrypt.AESMode.cbc, padding: 'PKCS7'),
  );
  final encrypted = encrypter.encrypt(plaintext, iv: iv);
  final hexCiphertext =
      encrypted.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return '$ivStr$hexCiphertext';
}
