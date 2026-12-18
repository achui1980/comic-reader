import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/local/chapter_cache_service.dart';
import 'package:comic_reader/data/remote/http_client.dart';
import 'package:comic_reader/data/repositories/fetch_pipeline.dart';
import 'package:comic_reader/data/repositories/hanabi_chapter_decryptor.dart';
import 'package:comic_reader/data/repositories/hanabi_wasm_unscrambler.dart';
import 'package:comic_reader/data/sources/hanabi_manga.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mocktail/mocktail.dart';

class MockHttpClient extends Mock implements HttpClient {}

double _meanAbsDiff(Uint8List a, Uint8List b) {
  assert(a.length == b.length);
  var sum = 0;
  for (var i = 0; i < a.length; i++) {
    final diff = a[i] - b[i];
    sum += diff < 0 ? -diff : diff;
  }
  return sum / a.length;
}

void main() {
  setUpAll(() {
    registerFallbackValue(const FetchConfig(url: ''));
  });

  test(
    'decrypt downloads, unscrambles via wasm, and encodes opaque manga pages as compact JPEG (quality 90)',
    () async {
      final scrambledBytes =
          await File('test/fixtures/hanabi/scrambled_page001.webp').readAsBytes();
      final wasmBytes = await File('test/fixtures/hanabi/reader.wasm').readAsBytes();

      final mockHttpClient = MockHttpClient();
      when(() => mockHttpClient.execute(any())).thenAnswer(
        (_) async => Response(
          data: scrambledBytes,
          requestOptions: RequestOptions(path: 'https://cdn.hanabimanga.top/fake.webp'),
          statusCode: 200,
        ),
      );

      final pipeline = FetchPipeline(mockHttpClient);
      final unscrambler = HanabiWasmUnscrambler(wasmBytes: wasmBytes);
      await unscrambler.ensureLoaded();
      final decryptor = HanabiChapterDecryptor(mockHttpClient, pipeline, unscrambler);
      final source = HanabiManga();

      const input = ChapterImage(
        url: 'https://cdn.hanabimanga.top/fake.webp',
        scrambleType: ScrambleType.hanabi,
        hanabiTicket: 'Qi7trobdcZGeZuodLH1829AVM+00eSykQq83KThsKIM=',
        hanabiNonce: 'ZkfsVQTteF2Ab4Ha',
        hanabiCols: 4,
        hanabiRows: 4,
      );

      final result = await decryptor.decrypt(input, source);

      expect(result.scrambleType, ScrambleType.none);
      expect(result.url.startsWith('data:image/jpeg;base64,'), isTrue);

      final base64Data = result.url.substring('data:image/jpeg;base64,'.length);
      final jpgBytes = base64Decode(base64Data);
      expect(isValidHanabiCachedImageBytes(jpgBytes), isTrue);
      // Verify valid JPEG magic header (FF D8 FF) and ~80% size reduction vs ~1.5MB PNG.
      expect(jpgBytes[0], 0xFF);
      expect(jpgBytes[1], 0xD8);
      expect(jpgBytes[2], 0xFF);
      expect(jpgBytes.length, lessThan(400 * 1024));

      final decodedJpg = img.decodeImage(jpgBytes)!;
      expect(decodedJpg.width, 960);
      expect(decodedJpg.height, 1372);

      // Compare decoded JPEG pixels against lossless reference unscramble output.
      final srcDecoded = img.decodeImage(scrambledBytes)!;
      final referenceRgba = await unscrambler.unscramble(
        srcDecoded.getBytes(order: img.ChannelOrder.rgba),
        srcDecoded.width,
        srcDecoded.height,
        base64Decode('Qi7trobdcZGeZuodLH1829AVM+00eSykQq83KThsKIM='),
        base64Decode('ZkfsVQTteF2Ab4Ha'),
        4,
        4,
      );
      final jpgRgba = decodedJpg.getBytes(order: img.ChannelOrder.rgba);
      expect(_meanAbsDiff(jpgRgba, referenceRgba), lessThan(3.0));
    },
  );

  test(
    'decrypt falls back to PNG when unscrambled image contains semi-transparent pixels',
    () async {
      final wasmBytes = await File('test/fixtures/hanabi/reader.wasm').readAsBytes();
      final transparentSrc = img.Image(width: 64, height: 64, numChannels: 4);
      for (var y = 0; y < 64; y++) {
        for (var x = 0; x < 64; x++) {
          transparentSrc.setPixelRgba(x, y, 200, 120, 60, (x + y).isEven ? 128 : 255);
        }
      }
      final pngInputBytes = Uint8List.fromList(img.encodePng(transparentSrc));

      final mockHttpClient = MockHttpClient();
      when(() => mockHttpClient.execute(any())).thenAnswer(
        (_) async => Response(
          data: pngInputBytes,
          requestOptions: RequestOptions(path: 'https://cdn.hanabimanga.top/alpha.png'),
          statusCode: 200,
        ),
      );

      final pipeline = FetchPipeline(mockHttpClient);
      final unscrambler = HanabiWasmUnscrambler(wasmBytes: wasmBytes);
      final decryptor = HanabiChapterDecryptor(mockHttpClient, pipeline, unscrambler);

      const input = ChapterImage(
        url: 'https://cdn.hanabimanga.top/alpha.png',
        scrambleType: ScrambleType.hanabi,
        hanabiTicket: 'Qi7trobdcZGeZuodLH1829AVM+00eSykQq83KThsKIM=',
        hanabiNonce: 'ZkfsVQTteF2Ab4Ha',
        hanabiCols: 4,
        hanabiRows: 4,
      );

      final result = await decryptor.decrypt(input, HanabiManga());
      expect(result.scrambleType, ScrambleType.none);
      expect(result.url.startsWith('data:image/png;base64,'), isTrue);

      final outBytes = base64Decode(result.url.substring('data:image/png;base64,'.length));
      expect(isValidHanabiCachedImageBytes(outBytes), isTrue);
      expect(outBytes.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);
    },
  );

  test(
    'decrypt persists the decrypted page to the chapter cache as .jpg, returns a '
    'file:// URI, and serves a repeat request from disk without re-fetching',
    () async {
      final scrambledBytes =
          await File('test/fixtures/hanabi/scrambled_page001.webp').readAsBytes();
      final wasmBytes = await File('test/fixtures/hanabi/reader.wasm').readAsBytes();

      final tempDir = await Directory.systemTemp.createTemp('hanabi_cache_test');
      ChapterCacheService.customDownloadDirectory = tempDir.path;
      addTearDown(() {
        ChapterCacheService.customDownloadDirectory = null;
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      final mockHttpClient = MockHttpClient();
      when(() => mockHttpClient.execute(any())).thenAnswer(
        (_) async => Response(
          data: scrambledBytes,
          requestOptions: RequestOptions(path: 'https://cdn.hanabimanga.top/fake.webp'),
          statusCode: 200,
        ),
      );

      final pipeline = FetchPipeline(mockHttpClient);
      final unscrambler = HanabiWasmUnscrambler(wasmBytes: wasmBytes);
      await unscrambler.ensureLoaded();
      final decryptor = HanabiChapterDecryptor(
        mockHttpClient,
        pipeline,
        unscrambler,
        ChapterCacheService(),
      );
      final source = HanabiManga();

      const input = ChapterImage(
        url: 'https://cdn.hanabimanga.top/fake.webp',
        scrambleType: ScrambleType.hanabi,
        hanabiTicket: 'Qi7trobdcZGeZuodLH1829AVM+00eSykQq83KThsKIM=',
        hanabiNonce: 'ZkfsVQTteF2Ab4Ha',
        hanabiCols: 4,
        hanabiRows: 4,
      );

      final first = await decryptor.decrypt(
        input,
        source,
        mangaId: '3361',
        chapterId: 'chapter-1',
        imageIndex: 0,
      );

      expect(first.scrambleType, ScrambleType.none);
      expect(first.url.startsWith('file://'), isTrue);
      final cachedFile = File(Uri.parse(first.url).toFilePath());
      expect(cachedFile.existsSync(), isTrue);
      expect(cachedFile.path.endsWith('.jpg'), isTrue);
      expect(await validateOrPurgeHanabiCachedFile(cachedFile), isTrue);

      verify(() => mockHttpClient.execute(any())).called(1);

      final second = await decryptor.decrypt(
        input,
        source,
        mangaId: '3361',
        chapterId: 'chapter-1',
        imageIndex: 0,
      );

      expect(second.url, first.url);
      expect(second.scrambleType, ScrambleType.none);
      verifyNever(() => mockHttpClient.execute(any()));
    },
  );

  test(
    'decrypt serves valid legacy .png cache files and automatically purges & re-downloads 0-byte or corrupted cache files',
    () async {
      final scrambledBytes =
          await File('test/fixtures/hanabi/scrambled_page001.webp').readAsBytes();
      final wasmBytes = await File('test/fixtures/hanabi/reader.wasm').readAsBytes();

      final tempDir = await Directory.systemTemp.createTemp('hanabi_self_heal_test');
      ChapterCacheService.customDownloadDirectory = tempDir.path;
      addTearDown(() {
        ChapterCacheService.customDownloadDirectory = null;
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      final mockHttpClient = MockHttpClient();
      when(() => mockHttpClient.execute(any())).thenAnswer(
        (_) async => Response(
          data: scrambledBytes,
          requestOptions: RequestOptions(path: 'https://cdn.hanabimanga.top/fake.webp'),
          statusCode: 200,
        ),
      );

      final pipeline = FetchPipeline(mockHttpClient);
      final unscrambler = HanabiWasmUnscrambler(wasmBytes: wasmBytes);
      final cache = ChapterCacheService();
      final decryptor = HanabiChapterDecryptor(
        mockHttpClient,
        pipeline,
        unscrambler,
        cache,
      );
      final source = HanabiManga();

      const input = ChapterImage(
        url: 'https://cdn.hanabimanga.top/fake.webp',
        scrambleType: ScrambleType.hanabi,
        hanabiTicket: 'Qi7trobdcZGeZuodLH1829AVM+00eSykQq83KThsKIM=',
        hanabiNonce: 'ZkfsVQTteF2Ab4Ha',
        hanabiCols: 4,
        hanabiRows: 4,
      );

      final chapterDir = Directory('${tempDir.path}/hanabi_manga/3361/chapter-1');
      await chapterDir.create(recursive: true);

      // 1) Valid legacy .png (> 64 bytes with valid PNG magic) must hit cache without network.
      final legacyPngImage = img.Image(width: 32, height: 32);
      img.fill(legacyPngImage, color: img.ColorRgb8(10, 20, 30));
      final validPngBytes = Uint8List.fromList(img.encodePng(legacyPngImage));
      expect(validPngBytes.length, greaterThan(64));
      final legacyPngFile = File('${chapterDir.path}/0000.png');
      await legacyPngFile.writeAsBytes(validPngBytes, flush: true);

      final hitLegacy = await decryptor.decrypt(
        input,
        source,
        mangaId: '3361',
        chapterId: 'chapter-1',
        imageIndex: 0,
      );
      expect(Uri.parse(hitLegacy.url).toFilePath(), legacyPngFile.path);
      verifyNever(() => mockHttpClient.execute(any()));

      // 2) 0-byte dirty .jpg and corrupted-magic (>64B WebP/garbage) .png on page 1 must be auto-deleted & healed.
      final zeroByteJpg = File('${chapterDir.path}/0001.jpg');
      await zeroByteJpg.writeAsBytes(const [], flush: true);
      final corruptedPng = File('${chapterDir.path}/0001.png');
      await corruptedPng.writeAsBytes(List<int>.filled(128, 0x52), flush: true);

      final healed = await decryptor.decrypt(
        input,
        source,
        mangaId: '3361',
        chapterId: 'chapter-1',
        imageIndex: 1,
      );

      verify(() => mockHttpClient.execute(any())).called(1);
      expect(corruptedPng.existsSync(), isFalse);
      final healedFile = File(Uri.parse(healed.url).toFilePath());
      expect(healedFile.path, zeroByteJpg.path);
      expect(healedFile.existsSync(), isTrue);
      expect(await healedFile.length(), greaterThan(10 * 1024));
      expect(await validateOrPurgeHanabiCachedFile(healedFile), isTrue);
    },
  );

  test('解密失败时打 decryptFailed 标记，且不在缓存里留下文件', () async {
    final mockHttpClient = MockHttpClient();
    when(() => mockHttpClient.execute(any())).thenAnswer(
      (_) async => Response<List<int>>(
        requestOptions: RequestOptions(path: 'https://cdn.example.com/x.webp'),
        data: const [0, 0, 0, 0, 0, 0, 0, 0],
      ),
    );

    final tempDir =
        await Directory.systemTemp.createTemp('hanabi_decrypt_fail');
    final previous = ChapterCacheService.customDownloadDirectory;
    ChapterCacheService.customDownloadDirectory = tempDir.path;
    addTearDown(() async {
      ChapterCacheService.customDownloadDirectory = previous;
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    final pipeline = FetchPipeline(mockHttpClient);
    final unscrambler = HanabiWasmUnscrambler();
    final source = HanabiManga();
    final cache = ChapterCacheService();
    final decryptor = HanabiChapterDecryptor(
      mockHttpClient,
      pipeline,
      unscrambler,
      cache,
    );

    const input = ChapterImage(
      url: 'https://cdn.example.com/x.webp',
      scrambleType: ScrambleType.hanabi,
      hanabiTicket: 't',
      hanabiNonce: 'n',
      hanabiCols: 4,
      hanabiRows: 4,
    );

    final result = await decryptor.decrypt(
      input,
      source,
      mangaId: 'm1',
      chapterId: 'c1',
      imageIndex: 0,
    );

    expect(result.url, input.url);
    expect(result.scrambleType, ScrambleType.hanabi);
    expect(result.decryptFailed, isTrue);
    expect(await cache.getImageFile('hanabi_manga', 'm1', 'c1', 0), isNull);
    expect(result.hanabiTicket, input.hanabiTicket);
    expect(result.hanabiNonce, input.hanabiNonce);
    expect(result.hanabiCols, input.hanabiCols);
    expect(result.hanabiRows, input.hanabiRows);
  });

  test('decrypt returns the original image unchanged when scrambleType is not hanabi', () async {
    final mockHttpClient = MockHttpClient();
    final pipeline = FetchPipeline(mockHttpClient);
    final decryptor = HanabiChapterDecryptor(mockHttpClient, pipeline);
    final source = HanabiManga();

    const input = ChapterImage(url: 'https://cdn.hanabimanga.top/plain.jpg');
    final result = await decryptor.decrypt(input, source);

    expect(result, input);
    verifyNever(() => mockHttpClient.execute(any()));
  });
}
