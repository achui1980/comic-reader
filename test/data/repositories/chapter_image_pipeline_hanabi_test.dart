import 'dart:convert';
import 'dart:io';

import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/local/chapter_cache_service.dart';
import 'package:comic_reader/data/remote/http_client.dart';
import 'package:comic_reader/data/repositories/chapter_image_pipeline.dart';
import 'package:comic_reader/data/repositories/fetch_pipeline.dart';
import 'package:comic_reader/data/repositories/hanabi_chapter_decryptor.dart';
import 'package:comic_reader/data/repositories/hanabi_wasm_unscrambler.dart';
import 'package:comic_reader/data/repositories/wu55_chapter_decryptor.dart';
import 'package:comic_reader/data/sources/hanabi_manga.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockHttpClient extends Mock implements HttpClient {}

class _UnavailableAssetBundle extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async {
    throw StateError('Asset unavailable: $key');
  }
}

void main() {
  setUpAll(() {
    registerFallbackValue(const FetchConfig(url: ''));
  });

  test(
    'ChapterImagePipeline.getChapter runs a HanabiManga chapter fetch '
    'through the real decryptor+unscrambler end-to-end and outputs JPEG',
    () async {
      const readerApiUrl =
          'https://web.hanabimanga.com/api/reader/comic/3361/chapter-1';
      const cdnUrl = 'https://cdn.hanabimanga.top/a/001.webp';

      final wasmBytes = await File('test/fixtures/hanabi/reader.wasm').readAsBytes();
      final scrambledBytes =
          await File('test/fixtures/hanabi/scrambled_page001.webp').readAsBytes();

      final readerApiJson = jsonEncode({
        'chapter': {
          'comicId': 3361,
          'chapterSlug': 'chapter-1',
          'chapterId': 164145,
          'title': '第01话',
          'idx': 1,
          'totalPages': 1,
        },
        'pages': [
          {'index': 0, 'page': '001', 'url': cdnUrl},
        ],
        'metadata': {
          'expiresIn': 7200,
          'scrambleInfo': {
            'ticket': 'Qi7trobdcZGeZuodLH1829AVM+00eSykQq83KThsKIM=',
            'nonce': 'ZkfsVQTteF2Ab4Ha',
            'cols': 4,
            'rows': 4,
          },
        },
      });

      final mockHttpClient = MockHttpClient();
      when(() => mockHttpClient.execute(any())).thenAnswer((invocation) async {
        final config = invocation.positionalArguments.first as FetchConfig;
        if (config.url == readerApiUrl) {
          return Response(
            data: readerApiJson,
            requestOptions: RequestOptions(path: config.url),
            statusCode: 200,
          );
        }
        if (config.url == HanabiWasmUnscrambler.remoteWasmUrl) {
          return Response(
            data: wasmBytes,
            requestOptions: RequestOptions(path: config.url),
            statusCode: 200,
          );
        }
        return Response(
          data: scrambledBytes,
          requestOptions: RequestOptions(path: config.url),
          statusCode: 200,
        );
      });

      final pipeline = FetchPipeline(mockHttpClient);
      // Verify fallbackLoader wired via ChapterImagePipeline / HttpClient when assetBundle is unavailable.
      final unscrambler = HanabiWasmUnscrambler(
        assetBundle: _UnavailableAssetBundle(),
      );
      final hanabiDecryptor = HanabiChapterDecryptor(mockHttpClient, pipeline, unscrambler);
      final wu55Decryptor = Wu55ChapterDecryptor(mockHttpClient, pipeline);

      final chapterPipeline = ChapterImagePipeline(
        mockHttpClient,
        pipeline,
        wu55Decryptor,
        hanabiDecryptor,
      );

      final source = HanabiManga();

      final result = await chapterPipeline.getChapter('3361', 'chapter-1', 1, source);

      expect(result.chapter.title, '第01话');
      expect(result.chapter.images.length, 1);
      for (final image in result.chapter.images) {
        expect(image.scrambleType, ScrambleType.none);
        expect(image.url.startsWith('data:image/jpeg;base64,'), isTrue);
      }
    },
  );

  test(
    'ChapterImagePipeline bounds HanabiManga concurrency to 3 on desktop '
    '(and honors explicit maxConcurrent override) while yielding progressively',
    () async {
      const readerApiUrl =
          'https://web.hanabimanga.com/api/reader/comic/3361/chapter-1';
      const pageCount = 7;

      final wasmBytes = await File('test/fixtures/hanabi/reader.wasm').readAsBytes();
      final scrambledBytes =
          await File('test/fixtures/hanabi/scrambled_page001.webp').readAsBytes();

      final readerApiJson = jsonEncode({
        'chapter': {
          'comicId': 3361,
          'chapterSlug': 'chapter-1',
          'chapterId': 164145,
          'title': '第01话',
          'idx': 1,
          'totalPages': pageCount,
        },
        'pages': [
          for (var i = 0; i < pageCount; i++)
            {
              'index': i,
              'page': (i + 1).toString().padLeft(3, '0'),
              'url': 'https://cdn.hanabimanga.top/a/${i + 1}.webp',
            },
        ],
        'metadata': {
          'expiresIn': 7200,
          'scrambleInfo': {
            'ticket': 'Qi7trobdcZGeZuodLH1829AVM+00eSykQq83KThsKIM=',
            'nonce': 'ZkfsVQTteF2Ab4Ha',
            'cols': 4,
            'rows': 4,
          },
        },
      });

      var inFlightCdnRequests = 0;
      var maxConcurrentCdnRequests = 0;
      final mockHttpClient = MockHttpClient();
      when(() => mockHttpClient.execute(any())).thenAnswer((invocation) async {
        final config = invocation.positionalArguments.first as FetchConfig;
        if (config.url == readerApiUrl) {
          return Response(
            data: readerApiJson,
            requestOptions: RequestOptions(path: config.url),
            statusCode: 200,
          );
        }
        inFlightCdnRequests++;
        if (inFlightCdnRequests > maxConcurrentCdnRequests) {
          maxConcurrentCdnRequests = inFlightCdnRequests;
        }
        await Future<void>.delayed(const Duration(milliseconds: 25));
        inFlightCdnRequests--;
        return Response(
          data: scrambledBytes,
          requestOptions: RequestOptions(path: config.url),
          statusCode: 200,
        );
      });

      final pipeline = FetchPipeline(mockHttpClient);
      final unscrambler = HanabiWasmUnscrambler(wasmBytes: wasmBytes);
      await unscrambler.ensureLoaded();
      final hanabiDecryptor = HanabiChapterDecryptor(mockHttpClient, pipeline, unscrambler);
      final wu55Decryptor = Wu55ChapterDecryptor(mockHttpClient, pipeline);

      final chapterPipeline = ChapterImagePipeline(
        mockHttpClient,
        pipeline,
        wu55Decryptor,
        hanabiDecryptor,
      );

      final source = HanabiManga();

      final emittedResultLengths = <int>[];
      await for (final partial in chapterPipeline.getChapterStream(
        '3361',
        'chapter-1',
        1,
        source,
      )) {
        emittedResultLengths.add(partial.chapter.images.length);
      }

      // Desktop default concurrency must not exceed 3 (down from 4).
      expect(maxConcurrentCdnRequests, lessThanOrEqualTo(3));
      expect(emittedResultLengths.length, greaterThan(1));
      expect(emittedResultLengths.last, pageCount);

      // Verify explicit mobile-equivalent concurrency cap (2).
      maxConcurrentCdnRequests = 0;
      await chapterPipeline.getChapter(
        '3361',
        'chapter-1',
        1,
        source,
        hanabiMaxConcurrent: 2,
      );
      expect(maxConcurrentCdnRequests, lessThanOrEqualTo(2));
    },
  );

  test(
    'ChapterImagePipeline self-heals corrupted cached files during chapter resolution',
    () async {
      const readerApiUrl =
          'https://web.hanabimanga.com/api/reader/comic/3361/chapter-1';
      const cdnUrl = 'https://cdn.hanabimanga.top/a/001.webp';

      final wasmBytes = await File('test/fixtures/hanabi/reader.wasm').readAsBytes();
      final scrambledBytes =
          await File('test/fixtures/hanabi/scrambled_page001.webp').readAsBytes();

      final tempDir = await Directory.systemTemp.createTemp('pipeline_heal_test');
      ChapterCacheService.customDownloadDirectory = tempDir.path;
      addTearDown(() {
        ChapterCacheService.customDownloadDirectory = null;
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      // Pre-seed a corrupted 0-byte cached file on disk.
      final dirtyDir = Directory('${tempDir.path}/hanabi_manga/3361/chapter-1');
      await dirtyDir.create(recursive: true);
      final dirtyFile = File('${dirtyDir.path}/0000.png');
      await dirtyFile.writeAsBytes(const [], flush: true);

      final readerApiJson = jsonEncode({
        'chapter': {
          'comicId': 3361,
          'chapterSlug': 'chapter-1',
          'chapterId': 164145,
          'title': '第01话',
          'idx': 1,
          'totalPages': 1,
        },
        'pages': [
          {'index': 0, 'page': '001', 'url': cdnUrl},
        ],
        'metadata': {
          'expiresIn': 7200,
          'scrambleInfo': {
            'ticket': 'Qi7trobdcZGeZuodLH1829AVM+00eSykQq83KThsKIM=',
            'nonce': 'ZkfsVQTteF2Ab4Ha',
            'cols': 4,
            'rows': 4,
          },
        },
      });

      final mockHttpClient = MockHttpClient();
      when(() => mockHttpClient.execute(any())).thenAnswer((invocation) async {
        final config = invocation.positionalArguments.first as FetchConfig;
        if (config.url == readerApiUrl) {
          return Response(
            data: readerApiJson,
            requestOptions: RequestOptions(path: config.url),
            statusCode: 200,
          );
        }
        return Response(
          data: scrambledBytes,
          requestOptions: RequestOptions(path: config.url),
          statusCode: 200,
        );
      });

      final pipeline = FetchPipeline(mockHttpClient);
      final unscrambler = HanabiWasmUnscrambler(wasmBytes: wasmBytes);
      final hanabiDecryptor = HanabiChapterDecryptor(
        mockHttpClient,
        pipeline,
        unscrambler,
        ChapterCacheService(),
      );
      final wu55Decryptor = Wu55ChapterDecryptor(mockHttpClient, pipeline);
      final chapterPipeline = ChapterImagePipeline(
        mockHttpClient,
        pipeline,
        wu55Decryptor,
        hanabiDecryptor,
      );

      final result = await chapterPipeline.getChapter(
        '3361',
        'chapter-1',
        1,
        HanabiManga(),
      );

      expect(dirtyFile.existsSync(), isFalse);
      final resolvedImage = result.chapter.images.single;
      expect(resolvedImage.url.startsWith('file://'), isTrue);
      final healedFile = File(Uri.parse(resolvedImage.url).toFilePath());
      expect(healedFile.path.endsWith('.jpg'), isTrue);
      expect(await validateOrPurgeHanabiCachedFile(healedFile), isTrue);
    },
  );
}
