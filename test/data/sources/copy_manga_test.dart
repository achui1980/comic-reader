import 'package:encrypt/encrypt.dart' as encrypt;
import 'package:flutter_test/flutter_test.dart';
import 'package:comic_reader/data/sources/copy_manga.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/core/utils/hash_utils.dart';
import 'package:comic_reader/core/utils/crypto_utils.dart';

void main() {
  late CopyManga source;

  setUp(() {
    source = CopyManga();
  });

  group('CopyManga metadata', () {
    test('has correct id', () {
      expect(source.id, 'copy');
    });
    test('has correct name', () {
      expect(source.name, '拷贝漫画');
    });
    test('has correct score', () {
      expect(source.score, 5.0);
    });
    test('is not disabled', () {
      expect(source.disabled, false);
    });
    test('has discovery filters', () {
      expect(source.discoveryFilters.length, 3);
      expect(source.discoveryFilters[0].name, 'type');
      expect(source.discoveryFilters[1].name, 'region');
      expect(source.discoveryFilters[2].name, 'sort');
    });
  });

  group('CopyManga request builders', () {
    test('prepareDiscoveryFetch builds correct URL', () {
      final config = source.prepareDiscoveryFetch(
          1, {'type': '', 'region': '', 'sort': '-datetime_updated'});
      expect(config.url, contains('api.mangacopy.com/api/v3/comics'));
      expect(config.queryParameters?['offset'], '0');
      expect(config.queryParameters?['limit'], '21');
    });

    test('prepareDiscoveryFetch page 2 has offset 21', () {
      final config = source.prepareDiscoveryFetch(
          2, {'type': '', 'region': '', 'sort': '-datetime_updated'});
      expect(config.queryParameters?['offset'], '21');
    });

    test('prepareSearchFetch builds correct URL', () {
      final config = source.prepareSearchFetch('test', 1, {});
      expect(config.url, contains('api.mangacopy.com/api/v3/search/comic'));
      expect(config.queryParameters?['q'], 'test');
      expect(config.queryParameters?['offset'], '0');
    });

    test('prepareMangaInfoFetch 走 manga2026 的 comic2 接口并带签名头', () {
      final config = source.prepareMangaInfoFetch('one-piece');
      expect(config.url, 'https://www.manga2026.com/api/v3/comic2/one-piece');
      expect(config.queryParameters?['platform'], '3');
      expect(config.headers?['version'], '3.0.6');
      expect(config.headers?['x-auth-signature'], isNotEmpty);
    });

    test('prepareChapterListFetch 走 manga2026 网页章节接口', () {
      final config = source.prepareChapterListFetch('one-piece', 1);
      expect(config?.url,
          'https://www.manga2026.com/comicdetail/one-piece/chapters');
    });

    test('prepareChapterFetch 走 manga2026 的 chapter 接口并带签名头', () {
      final config = source.prepareChapterFetch('one-piece', 'ch-001', 1);
      expect(
        config.url,
        'https://www.manga2026.com/api/v3/comic/one-piece/chapter/ch-001',
      );
      expect(config.queryParameters?['in_mainland'], 'true');
      expect(config.headers?['version'], '3.0.6');
      expect(config.headers?['x-auth-signature'], isNotEmpty);
    });
  });

  group('hash utilities', () {
    test('combineHash produces correct format', () {
      expect(combineHash('copy', 'manga1'), 'copy&manga1');
      expect(combineHash('copy', 'manga1', 'ch1'), 'copy&manga1&ch1');
    });

    test('splitHash parses correctly', () {
      final result = splitHash('copy&manga1&ch1');
      expect(result.sourceId, 'copy');
      expect(result.mangaId, 'manga1');
      expect(result.chapterId, 'ch1');
    });

    test('splitHash without chapter', () {
      final result = splitHash('copy&manga1');
      expect(result.sourceId, 'copy');
      expect(result.mangaId, 'manga1');
      expect(result.chapterId, null);
    });
  });

  group('CopyManga response parsing', () {
    test('parseDiscovery handles valid response', () {
      final response = {
        'code': 200,
        'results': {
          'total': 1,
          'list': [
            {
              'name': 'Test Manga',
              'cover': 'https://example.com/cover.jpg',
              'path_word': 'test-manga',
              'datetime_updated': '2024-01-01',
              'author': [
                {'name': 'Author1', 'path_word': 'author1'}
              ],
              'theme': [
                {'name': 'Action', 'path_word': 'action'}
              ],
            }
          ],
        },
      };

      final result = source.parseDiscovery(response);
      expect(result.length, 1);
      expect(result[0].title, 'Test Manga');
      expect(result[0].id, 'test-manga');
      expect(result[0].coverUrl, 'https://example.com/cover.jpg');
      expect(result[0].author, 'Author1');
    });

    test('parseDiscovery returns empty on error code', () {
      final response = {'code': 500, 'message': 'error'};
      final result = source.parseDiscovery(response);
      expect(result, isEmpty);
    });

    test('parseSearch handles valid response', () {
      final response = {
        'code': 200,
        'results': {
          'limit': 20,
          'list': [
            {
              'name': 'Found Manga',
              'cover': 'https://example.com/cover2.jpg',
              'path_word': 'found-manga',
              'author': [
                {'name': 'Author2', 'path_word': 'author2'}
              ],
              'theme': [
                {'name': 'Comedy', 'path_word': 'comedy'}
              ],
            }
          ],
        },
      };

      final result = source.parseSearch(response);
      expect(result.length, 1);
      expect(result[0].title, 'Found Manga');
      expect(result[0].id, 'found-manga');
    });

    test('parseMangaInfo 解析 comic2 JSON', () {
      final detail = source.parseMangaInfo({
        'code': 200,
        'results': {
          'comic': {
            'name': '海贼王',
            'cover': 'https://img.example.com/c.jpg',
            'brief': '简介',
            'author': [
              {'name': '尾田荣一郎'}
            ],
            'theme': [
              {'name': '冒险'},
              {'name': '热血'}
            ],
            'status': {'value': 0, 'display': '連載中'},
            'datetime_updated': '2026-09-01',
            'last_chapter': {'name': '第1100话'},
          },
          'groups': {
            'tankobon': {'path_word': 'tankobon', 'name': '單行本'},
          },
        },
      }, 'haizeiwang');

      expect(detail.title, '海贼王');
      expect(detail.coverUrl, 'https://img.example.com/c.jpg');
      expect(detail.description, '简介');
      expect(detail.author, '尾田荣一郎');
      expect(detail.tags, ['冒险', '热血']);
      expect(detail.status, MangaStatus.ongoing);
      expect(detail.latestChapter, '第1100话');
      expect(detail.updateTime, '2026-09-01');
    });

    test('parseChapterList 解密网页章节 JSON 并按最新在前排序', () {
      final encrypted = _encryptCopyPayload('''
        {"build": {"path_word": "haizeiwang"},
         "groups": {
           "default": {"chapters": [
             {"id": "c1", "name": "第1话"},
             {"id": "c2", "name": "第2话"}
           ]},
           "tankobon": {"chapters": [{"id": "v1", "name": "第1卷"}]}
         }}
      ''', '0p0zzpvv.nmn.oop');

      final result = source.parseChapterList(
          {'code': 200, 'results': encrypted}, 'haizeiwang');

      expect(result.chapters.map((c) => c.id), ['v1', 'c2', 'c1']);
      expect(result.chapters.first.mangaId, 'haizeiwang');
      expect(result.chapters[1].title, '第2话');
      expect(result.canLoadMore, isFalse);
    });

    test('parseChapterList 错误码抛异常', () {
      expect(
        () => source.parseChapterList({'code': 210, 'message': 'x'}, 'x'),
        throwsException,
      );
    });

    test('parseChapter supports cct and contentKey variables', () {
      const chapterKey = 'op0zzpvv.nmn.00p';
      final encryptedImages = _encryptCopyPayload('''
        [{"url":"https://img.example.com/page1.c800x.jpg"}]
      ''', chapterKey);

      final result = source.parseChapter('''
        <h4 class="header">海贼王/1卷</h4>
        <script>
          var cct = '$chapterKey';
          var contentKey = '$encryptedImages';
        </script>
      ''', 'haizeiwang', 'ch-001', 1);

      expect(result.chapter.title, '1卷');
      expect(result.chapter.images, hasLength(1));
      expect(
        result.chapter.images.first.url,
        'https://img.example.com/page1.c1500x.jpg',
      );
    });

    test('parseChapter supports app chapter2 response', () {
      final result = source.parseChapter({
        'code': 200,
        'results': {
          'chapter': {
            'name': '1卷',
            'contents': [
              {'url': 'https://img.example.com/page2.c800x.jpg'},
              {'url': 'https://img.example.com/page1.c800x.jpg'},
            ],
            'words': [1, 0],
          },
        },
      }, 'haizeiwang', 'ch-001', 1);

      expect(result.chapter.title, '1卷');
      expect(result.chapter.images, hasLength(2));
      expect(result.chapter.images[0].url, 'https://img.example.com/page1.c1500x.jpg');
      expect(result.chapter.images[1].url, 'https://img.example.com/page2.c1500x.jpg');
    });
  });

  group('crypto', () {
    test('aesDecrypt roundtrip works correctly', () {
      // Encrypt a known plaintext, then decrypt with aesDecrypt
      const plaintext = '{"test": "hello world"}';
      const keyStr = 'xxxxyyyy11112222'; // 16 bytes
      const ivStr = 'abcdefghijklmnop'; // 16 bytes

      final key = encrypt.Key.fromUtf8(keyStr);
      final iv = encrypt.IV.fromUtf8(ivStr);
      final encrypter = encrypt.Encrypter(
        encrypt.AES(key, mode: encrypt.AESMode.cbc, padding: 'PKCS7'),
      );
      final encrypted = encrypter.encrypt(plaintext, iv: iv);

      // Build contentKey: IV (16 chars) + hex-encoded ciphertext
      final hexCiphertext = encrypted.bytes
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();
      final contentKey = '$ivStr$hexCiphertext';

      // Decrypt using our utility
      final result = aesDecrypt(contentKey, keyStr);
      expect(result, plaintext);
    });
  });
}

String _encryptCopyPayload(String plaintext, String keyStr) {
  const ivStr = 'abcdefghijklmnop';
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
