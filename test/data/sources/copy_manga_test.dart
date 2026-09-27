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

    test('prepareMangaInfoFetch 使用海外 comic2 接口', () {
      final config = source.prepareMangaInfoFetch('one-piece');
      expect(config.url, 'https://api.mangacopy.com/api/v3/comic2/one-piece');
      expect(config.queryParameters?['platform'], '1');
      expect(config.headers?['version'], '2025.08.15');
      expect(config.headers?['platform'], '1');
    });

    test('prepareChapterListFetch 默认 group 并按页计算 offset', () {
      final config = source.prepareChapterListFetch('one-piece', 3);
      expect(config?.url,
          'https://api.mangacopy.com/api/v3/comic/one-piece/group/default/chapters');
      expect(config?.queryParameters?['limit'], '100');
      expect(config?.queryParameters?['offset'], '200');
    });

    test('prepareChapterFetch 使用海外 chapter2 接口且无签名头', () {
      final config = source.prepareChapterFetch('one-piece', 'ch-001', 1);
      expect(
        config.url,
        'https://api.mangacopy.com/api/v3/comic/one-piece/chapter2/ch-001',
      );
      expect(config.queryParameters?['platform'], '1');
      expect(config.queryParameters?.containsKey('in_mainland'), isFalse);
      expect(config.headers?['version'], '2025.08.15');
      expect(config.headers?.containsKey('x-auth-signature'), isFalse);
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

    test('parseMangaInfo 解析 comic2 JSON 并记住 group', () {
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

      // 没有 default 分组时取第一个分组
      expect(source.prepareChapterListFetch('haizeiwang', 1)?.url,
          contains('/group/tankobon/chapters'));
    });

    test('parseChapterList 解析分页 JSON', () {
      final result = source.parseChapterList({
        'code': 200,
        'results': {
          'total': 150,
          'limit': 100,
          'offset': 0,
          'list': [
            {
              'index': 0,
              'uuid': 'ch-001',
              'name': '第1话',
              'comic_path_word': 'haizeiwang',
            }
          ],
        },
      }, 'haizeiwang');

      expect(result.chapters, hasLength(1));
      expect(result.chapters.first.id, 'ch-001');
      expect(result.chapters.first.mangaId, 'haizeiwang');
      expect(result.chapters.first.title, '第1话');
      expect(result.canLoadMore, isTrue);
      expect(result.nextPage, 2);
    });

    test('parseChapterList 最后一页不再加载', () {
      final result = source.parseChapterList({
        'code': 200,
        'results': {
          'total': 150,
          'limit': 100,
          'offset': 100,
          'list': [
            {'uuid': 'ch-150', 'name': '第150话', 'comic_path_word': 'x'}
          ],
        },
      }, 'x');
      expect(result.canLoadMore, isFalse);
      expect(result.nextPage, isNull);
    });

    group('已知章节总数时倒序分页', () {
      late CopyManga src;

      setUp(() {
        src = CopyManga();
        src.parseMangaInfo({
          'code': 200,
          'results': {
            'comic': {'name': 'x'},
            'groups': {
              'default': {'path_word': 'default', 'count': 250},
            },
          },
        }, 'x');
      });

      test('第 1 页取最后 100 章', () {
        final config = src.prepareChapterListFetch('x', 1)!;
        expect(config.queryParameters!['offset'], '150');
        expect(config.queryParameters!['limit'], '100');
      });

      test('最后一页只取剩余章节', () {
        final config = src.prepareChapterListFetch('x', 3)!;
        expect(config.queryParameters!['offset'], '0');
        expect(config.queryParameters!['limit'], '50');
      });

      test('本页倒序且计算下一页', () {
        final result = src.parseChapterList({
          'code': 200,
          'results': {
            'total': 250,
            'limit': 100,
            'offset': 150,
            'list': [
              {'uuid': 'c151', 'name': '第151话', 'comic_path_word': 'x'},
              {'uuid': 'c152', 'name': '第152话', 'comic_path_word': 'x'},
            ],
          },
        }, 'x');
        expect(result.chapters.map((c) => c.id), ['c152', 'c151']);
        expect(result.canLoadMore, isTrue);
        expect(result.nextPage, 2);
      });

      test('offset 为 0 时不再加载', () {
        final result = src.parseChapterList({
          'code': 200,
          'results': {
            'total': 250,
            'limit': 50,
            'offset': 0,
            'list': [
              {'uuid': 'c1', 'name': '第1话', 'comic_path_word': 'x'},
            ],
          },
        }, 'x');
        expect(result.canLoadMore, isFalse);
        expect(result.nextPage, isNull);
      });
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
