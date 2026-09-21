import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:comic_reader/core/utils/image_uri.dart';
import 'package:comic_reader/data/local/chapter_cache_service.dart';
import 'package:comic_reader/domain/entities/entities.dart';

class FakePathProviderPlatform extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  FakePathProviderPlatform(this.tempPath);
  final String tempPath;

  /// Set by tests that want to simulate Android's external storage
  /// directory being available. `null` (the default) simulates it being
  /// unavailable, matching real-world Android configurations where
  /// `getExternalStorageDirectory()` can return null.
  Directory? externalStorageDirectory;

  /// Number of times [getApplicationDocumentsPath] has been invoked. Used
  /// by tests to verify that the resolved platform path is memoized by
  /// [ChapterCacheService] instead of re-querying the platform channel on
  /// every call.
  int documentsPathCallCount = 0;

  /// Number of times [getExternalStoragePath] has been invoked. Same
  /// purpose as [documentsPathCallCount], for the Android external-storage
  /// branch.
  int externalStoragePathCallCount = 0;

  @override
  Future<String?> getApplicationDocumentsPath() async {
    documentsPathCallCount++;
    return tempPath;
  }

  @override
  Future<String?> getExternalStoragePath() async {
    externalStoragePathCallCount++;
    return externalStorageDirectory?.path;
  }
}

class MockDio extends Mock implements Dio {}

/// Builds a successful `Response<List<int>>` as returned by `Dio.get`.
Response<List<int>> _fakeImageResponse(String path, {List<int>? bytes}) {
  return Response<List<int>>(
    requestOptions: RequestOptions(path: path),
    data: bytes ?? const [1, 2, 3],
  );
}

DioException _fakeConnectionError(String path) {
  return DioException(
    requestOptions: RequestOptions(path: path),
    type: DioExceptionType.connectionError,
  );
}

DioException _fakeCancelError(String path) {
  return DioException(
    requestOptions: RequestOptions(path: path),
    type: DioExceptionType.cancel,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;
  late MockDio mockDio;
  late FakePathProviderPlatform fakePathProvider;

  setUpAll(() {
    registerFallbackValue(Options());
    registerFallbackValue(CancelToken());
  });

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('chapter_cache_test');
    fakePathProvider = FakePathProviderPlatform(tempDir.path);
    PathProviderPlatform.instance = fakePathProvider;
    mockDio = MockDio();
    when(() => mockDio.options).thenReturn(BaseOptions());
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('ChapterCacheService.downloadChapter concurrency', () {
    test('downloads all images concurrently and reports completion', () async {
      final service = ChapterCacheService();
      final images = List.generate(
        6,
        (i) => ChapterImage(url: 'https://example.invalid/img$i.jpg'),
      );
      // 网络会失败（invalid host），验证的是并发调度与结果结构，不验证真实下载成功；
      // 因此这里断言的是失败时 failedImageIndexes 长度等于图片数，且不抛异常、能拿到结果对象。
      final result = await service.downloadChapter(
        sourceId: 's1',
        mangaId: 'm1',
        chapterId: 'c1',
        images: images,
      );
      expect(result.cancelled, isFalse);
      expect(result.failedImageIndexes.length, images.length);
    });

    test('already-downloaded images are skipped (index-based resume)', () async {
      final service = ChapterCacheService();
      final dir = Directory(
        '${tempDir.path}/chapter_cache/s1/m1/c1',
      );
      await dir.create(recursive: true);
      await File('${dir.path}/0000.jpg').writeAsBytes([1, 2, 3]);

      final images = [ChapterImage(url: 'https://example.invalid/img0.jpg')];
      final result = await service.downloadChapter(
        sourceId: 's1',
        mangaId: 'm1',
        chapterId: 'c1',
        images: images,
      );
      expect(result.completedImages, 1);
      expect(result.failedImageIndexes, isEmpty);
    });
  });

  group('ChapterCacheService.downloadChapter 非 http URI', () {
    test('data: URI 直接落盘，完全不打网络', () async {
      final service = ChapterCacheService(dio: mockDio);
      final payload = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]);

      final result = await service.downloadChapter(
        sourceId: 'wu55comic',
        mangaId: 'm1',
        chapterId: 'c1',
        images: [
          ChapterImage(
            url: encodeDataUri(payload, 'image/png'),
            scrambleType: ScrambleType.wu55,
            wu55BookId: 42,
            wu55PageNumber: 1,
          ),
        ],
      );

      expect(result.cancelled, isFalse);
      expect(result.completedImages, 1);
      expect(result.failedImageIndexes, isEmpty);

      // 断言「没打网络」比断言「成功了」更重要：data: 走到 dio 也可能
      // 凑巧被包装成 DioException 而只计入 failed，看起来像正常失败。
      verifyNever(
        () => mockDio.get<List<int>>(
          any(),
          options: any(named: 'options'),
          cancelToken: any(named: 'cancelToken'),
        ),
      );

      // 扩展名由 mimeTypeFromDataUri 推出的 image/png 决定，不是默认的 .jpg
      final saved = await service.getImageFile('wu55comic', 'm1', 'c1', 0);
      expect(saved, isNotNull);
      expect(saved, endsWith('.png'));
      expect(await File(saved!).readAsBytes(), payload);
    });

    test('data: URI 落盘时原样保留 scrambleType，不硬写 none', () async {
      final service = ChapterCacheService(dio: mockDio);

      await service.downloadChapter(
        sourceId: 'wu55comic',
        mangaId: 'm1',
        chapterId: 'c1',
        images: [
          ChapterImage(
            url: encodeDataUri(Uint8List.fromList([1, 2, 3]), 'image/jpeg'),
            scrambleType: ScrambleType.wu55,
          ),
        ],
      );

      final manifest =
          await service.readScrambleManifest('wu55comic', 'm1', 'c1');
      expect(manifest, isNotNull);
      // 写 none 会让离线渲染不做切片重排 → 用户看到乱序图
      expect((manifest!['0000'] as Map)['scrambleType'], 'wu55');
    });

    test('畸形 data: URI 计入 failed 而不是让整章抛异常', () async {
      final service = ChapterCacheService(dio: mockDio);

      final result = await service.downloadChapter(
        sourceId: 'wu55comic',
        mangaId: 'm1',
        chapterId: 'c1',
        images: const [ChapterImage(url: 'data:image/png;base64')], // 无逗号
      );

      expect(result.cancelled, isFalse);
      expect(result.completedImages, 0);
      expect(result.failedImageIndexes, [0]);
    });

    test('file:// URI 源文件已在目标章节目录内时只补 manifest，不拷贝', () async {
      final service = ChapterCacheService(dio: mockDio);
      final payload = Uint8List.fromList([7, 7, 7]);

      // 先用 saveImage 造出一个「已在缓存里」的文件，模拟花火解密副作用
      await service.saveImage(
        'hanabi_manga', 'm1', 'c1', 0, payload,
        contentType: 'image/png',
        scrambleType: ScrambleType.none,
      );
      final existing =
          await service.getImageFile('hanabi_manga', 'm1', 'c1', 0);
      expect(existing, isNotNull);

      final result = await service.downloadChapter(
        sourceId: 'hanabi_manga',
        mangaId: 'm1',
        chapterId: 'c1',
        images: [ChapterImage(url: Uri.file(existing!).toString())],
      );

      expect(result.completedImages, 1);
      expect(result.failedImageIndexes, isEmpty);
      verifyNever(
        () => mockDio.get<List<int>>(
          any(),
          options: any(named: 'options'),
          cancelToken: any(named: 'cancelToken'),
        ),
      );
      expect(await File(existing).readAsBytes(), payload);
    });

    test('file:// URI 源文件在章节目录外时拷贝进来', () async {
      final service = ChapterCacheService(dio: mockDio);
      final payload = Uint8List.fromList([5, 6]);
      final outside = File('${tempDir.path}/outside.webp');
      await outside.writeAsBytes(payload);

      final result = await service.downloadChapter(
        sourceId: 'hanabi_manga',
        mangaId: 'm2',
        chapterId: 'c2',
        images: [ChapterImage(url: Uri.file(outside.path).toString())],
      );

      expect(result.completedImages, 1);
      final saved = await service.getImageFile('hanabi_manga', 'm2', 'c2', 0);
      expect(saved, isNotNull);
      // dest 扩展名沿用源文件扩展名，不按 contentType 重新推导
      expect(saved, endsWith('.webp'));
      expect(await File(saved!).readAsBytes(), payload);
      expect(await outside.exists(), isTrue, reason: '源文件不能被移动或删除');
    });

    test('file:// 源文件扩展名不在白名单内时回落成无扩展名，getImageFile 仍能找到',
        () async {
      // I-3：原实现直接沿用**任意**源扩展名，于是 0000.jpeg / 0000.avif /
      // 0000.PNG 拷进来后 completed++ 并写 manifest，但 getImageFile 的固定
      // 白名单探测不到它 → 离线阅读回落网络；skip-existing 也探测不到 →
      // 重下每次都重拷；而 isChapterCached 数目录里的文件个数会返 true →
      // UI 显示「已下载」却打不开。这条分支存在的理由就是给将来别的源产出
      // file:// 兜底，它在自己被设计来应对的场景下会坏。
      final service = ChapterCacheService(dio: mockDio);
      final payload = Uint8List.fromList([9, 9, 9, 9]);
      final outside = File('${tempDir.path}/outside_weird.jpeg');
      await outside.writeAsBytes(payload);

      final result = await service.downloadChapter(
        sourceId: 'hanabi_manga',
        mangaId: 'm_ext',
        chapterId: 'c_ext',
        images: [ChapterImage(url: Uri.file(outside.path).toString())],
      );

      expect(result.completedImages, 1);
      expect(result.failedImageIndexes, isEmpty);

      final saved =
          await service.getImageFile('hanabi_manga', 'm_ext', 'c_ext', 0);
      expect(saved, isNotNull, reason: '拷进来的文件必须能被 getImageFile 找到');
      expect(saved, endsWith('/0000'), reason: '非白名单扩展名应回落成无扩展名');
      expect(await File(saved!).readAsBytes(), payload);
      expect(await outside.exists(), isTrue, reason: '源文件不能被移动或删除');

      // skip-existing 必须命中：再下一次不应该产生第二个文件。
      final again = await service.downloadChapter(
        sourceId: 'hanabi_manga',
        mangaId: 'm_ext',
        chapterId: 'c_ext',
        images: [ChapterImage(url: Uri.file(outside.path).toString())],
      );
      expect(again.completedImages, 1);
      final dir = Directory(File(saved).parent.path);
      final pageFiles = dir
          .listSync()
          .whereType<File>()
          .where((f) => !f.path.endsWith('.manifest.json'))
          .toList();
      expect(pageFiles.length, 1,
          reason: '重下应命中 skip-existing，而不是再拷一份');
    });

    test('data: URI 的 image/avif 落盘为 .avif 而不是撒谎的 .jpg', () async {
      // M-3：wu55comic_decoder 会产出 image/avif（`_mimeTypes[4]`）。
      // 不认它就会写出一个名叫 .jpg 的 AVIF 文件，长按存图再把这个撒谎的
      // 扩展名一路带进相册。
      final service = ChapterCacheService(dio: mockDio);
      final payload = Uint8List.fromList([1, 2, 3, 4]);
      final dataUri = encodeDataUri(payload, 'image/avif');

      final result = await service.downloadChapter(
        sourceId: 'wu55comic',
        mangaId: 'm_avif',
        chapterId: 'c_avif',
        images: [ChapterImage(url: dataUri)],
      );

      expect(result.completedImages, 1);
      final saved =
          await service.getImageFile('wu55comic', 'm_avif', 'c_avif', 0);
      expect(saved, isNotNull, reason: '.avif 必须在扩展名白名单内，否则找不到');
      expect(saved, endsWith('.avif'));
      expect(await File(saved!).readAsBytes(), payload);
    });

    test('file:// 源文件不存在时计入 failed', () async {
      final service = ChapterCacheService(dio: mockDio);

      final result = await service.downloadChapter(
        sourceId: 'hanabi_manga',
        mangaId: 'm3',
        chapterId: 'c3',
        images: [
          ChapterImage(url: Uri.file('${tempDir.path}/nope.png').toString()),
        ],
      );

      expect(result.completedImages, 0);
      expect(result.failedImageIndexes, [0]);
    });

    test('空 url 计入 failed，不静默成功', () async {
      final service = ChapterCacheService(dio: mockDio);

      final result = await service.downloadChapter(
        sourceId: 'ehentai',
        mangaId: 'm1',
        chapterId: 'c1',
        images: const [ChapterImage(url: '')],
      );

      expect(result.completedImages, 0);
      expect(result.failedImageIndexes, [0]);
    });

    test('decryptFailed 的图一个字节都不落盘', () async {
      final service = ChapterCacheService(dio: mockDio);

      final result = await service.downloadChapter(
        sourceId: 'hanabi_manga',
        mangaId: 'm1',
        chapterId: 'c1',
        images: const [
          ChapterImage(
            url: 'https://cdn.example.com/scrambled.webp',
            scrambleType: ScrambleType.hanabi,
            decryptFailed: true,
          ),
        ],
      );

      expect(result.completedImages, 0);
      expect(result.failedImageIndexes, [0]);
      verifyNever(
        () => mockDio.get<List<int>>(
          any(),
          options: any(named: 'options'),
          cancelToken: any(named: 'cancelToken'),
        ),
      );
      expect(
        await service.getImageFile('hanabi_manga', 'm1', 'c1', 0),
        isNull,
        reason: '乱码图落盘后无法自愈，必须在下载前就拦住',
      );
    });

    test(
      '取消一个全是 data: URI 的章节时，未处理的图必须计入 failed —— '
      '非 http 路径不产生 DioException(cancel)，若在此静默 return，'
      'downloadChapter 会返回 cancelled:false + failedIndexes:[] ，'
      'download_manager 的 `else if (failedIndexes.isEmpty)` 会把一个'
      '图片不全的章节标成 completed 并从任务列表剔除，用户无法续传',
      () async {
        final service = ChapterCacheService(dio: mockDio);
        final cancelToken = CancelToken();
        cancelToken.cancel('test cancellation');

        final images = List.generate(
          3,
          (i) => ChapterImage(
            url: encodeDataUri(Uint8List.fromList([i, i, i]), 'image/png'),
            scrambleType: ScrambleType.wu55,
          ),
        );

        final result = await service.downloadChapter(
          sourceId: 'wu55comic',
          mangaId: 'm9',
          chapterId: 'c9',
          images: images,
          cancelToken: cancelToken,
        );

        // 核心断言：全部索引都必须落进 failed，绝不能是空列表。
        expect(result.failedImageIndexes, [0, 1, 2]);
        expect(result.completedImages, 0);
        verifyNever(
          () => mockDio.get<List<int>>(
            any(),
            options: any(named: 'options'),
            cancelToken: any(named: 'cancelToken'),
          ),
        );
        // 取消后一个字节都不该落盘。
        for (var i = 0; i < 3; i++) {
          expect(
            await service.getImageFile('wu55comic', 'm9', 'c9', i),
            isNull,
          );
        }
      },
    );
  });

  group('ChapterCacheService.downloadChapter with mocked Dio', () {
    test(
      'caps simultaneous in-flight requests at _maxConcurrentImagesPerChapter (4)',
      () async {
        final service = ChapterCacheService(dio: mockDio);
        final images = List.generate(
          8,
          (i) => ChapterImage(url: 'https://example.invalid/img$i.jpg'),
        );

        var inFlight = 0;
        var maxInFlight = 0;
        when(
          () => mockDio.get<List<int>>(
            any(),
            options: any(named: 'options'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer((invocation) async {
          inFlight++;
          if (inFlight > maxInFlight) maxInFlight = inFlight;
          // Yield so all eligible requests in a batch actually overlap
          // instead of resolving synchronously one after another.
          await Future.delayed(const Duration(milliseconds: 20));
          inFlight--;
          return _fakeImageResponse(
            invocation.positionalArguments[0] as String,
          );
        });

        final result = await service.downloadChapter(
          sourceId: 's1',
          mangaId: 'm1',
          chapterId: 'c1',
          images: images,
        );

        expect(maxInFlight, 4);
        expect(result.cancelled, isFalse);
        expect(result.completedImages, 8);
        expect(result.failedImageIndexes, isEmpty);
      },
    );

    test(
      'retries a transiently-failing image and counts it as a success once it '
      'succeeds within the retry budget (max 2 retries = 3 attempts)',
      () async {
        final service = ChapterCacheService(dio: mockDio);
        final images = [ChapterImage(url: 'https://example.invalid/img0.jpg')];

        var callCount = 0;
        when(
          () => mockDio.get<List<int>>(
            any(),
            options: any(named: 'options'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer((invocation) async {
          callCount++;
          // Fail on the first two attempts, succeed on the third (the last
          // attempt allowed by the retry budget).
          if (callCount < 3) {
            throw _fakeConnectionError(
              invocation.positionalArguments[0] as String,
            );
          }
          return _fakeImageResponse(
            invocation.positionalArguments[0] as String,
          );
        });

        final result = await service.downloadChapter(
          sourceId: 's1',
          mangaId: 'm1',
          chapterId: 'c1',
          images: images,
        );

        expect(callCount, 3);
        expect(result.cancelled, isFalse);
        expect(result.completedImages, 1);
        expect(result.failedImageIndexes, isEmpty);
      },
    );

    test(
      'an image that exhausts its retry budget is reported as failed and is '
      'NOT counted in completedImages',
      () async {
        final service = ChapterCacheService(dio: mockDio);
        final images = [ChapterImage(url: 'https://example.invalid/img0.jpg')];

        var callCount = 0;
        when(
          () => mockDio.get<List<int>>(
            any(),
            options: any(named: 'options'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer((invocation) async {
          callCount++;
          throw _fakeConnectionError(
            invocation.positionalArguments[0] as String,
          );
        });

        final result = await service.downloadChapter(
          sourceId: 's1',
          mangaId: 'm1',
          chapterId: 'c1',
          images: images,
        );

        // 1 initial attempt + 2 retries = 3 attempts total before giving up.
        expect(callCount, 3);
        expect(result.cancelled, isFalse);
        expect(result.failedImageIndexes, [0]);
        // completedImages must only count actual successes, not "processed"
        // images: since the only image failed, nothing succeeded.
        expect(result.completedImages, 0);
        expect(
          result.completedImages,
          images.length - result.failedImageIndexes.length,
        );
      },
    );

    test(
      'returns cancelled: true when the download is cancelled via a '
      'pre-cancelled CancelToken',
      () async {
        final service = ChapterCacheService(dio: mockDio);
        final images = List.generate(
          3,
          (i) => ChapterImage(url: 'https://example.invalid/img$i.jpg'),
        );
        final cancelToken = CancelToken();
        cancelToken.cancel('test cancellation');

        when(
          () => mockDio.get<List<int>>(
            any(),
            options: any(named: 'options'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer((invocation) async {
          throw _fakeCancelError(
            invocation.positionalArguments[0] as String,
          );
        });

        final result = await service.downloadChapter(
          sourceId: 's1',
          mangaId: 'm1',
          chapterId: 'c1',
          images: images,
          cancelToken: cancelToken,
        );

        expect(result.cancelled, isTrue);
      },
    );
  });

  group('ChapterCacheService Android external storage path', () {
    late Directory tempExternal;

    setUp(() async {
      tempExternal = await Directory.systemTemp.createTemp('external_');
    });

    tearDown(() async {
      if (await tempExternal.exists()) {
        await tempExternal.delete(recursive: true);
      }
    });

    test(
      'forceAndroidPathForTest + non-null getExternalStorageDirectory: '
      'files are saved under the external dir, not the documents dir',
      () async {
        fakePathProvider.externalStorageDirectory = tempExternal;
        final service = ChapterCacheService(forceAndroidPathForTest: true);

        await service.saveImage(
          's',
          'm',
          'c',
          0,
          Uint8List.fromList([1, 2, 3]),
          contentType: 'image/jpeg',
        );

        final expectedDir = Directory('${tempExternal.path}/chapter_cache/s/m/c');
        expect(await expectedDir.exists(), isTrue);

        final expectedFileInDocsDir = Directory(
          '${tempDir.path}/chapter_cache/s/m/c',
        );
        expect(await expectedFileInDocsDir.exists(), isFalse);
      },
    );

    test(
      'forceAndroidPathForTest but getExternalStorageDirectory returns null: '
      'falls back to the documents dir (unchanged behavior)',
      () async {
        fakePathProvider.externalStorageDirectory = null;
        final service = ChapterCacheService(forceAndroidPathForTest: true);

        await service.saveImage(
          's',
          'm',
          'c',
          0,
          Uint8List.fromList([1, 2, 3]),
          contentType: 'image/jpeg',
        );

        final expectedDir = Directory('${tempDir.path}/chapter_cache/s/m/c');
        expect(await expectedDir.exists(), isTrue);
      },
    );

    test(
      'without forceAndroidPathForTest, getExternalStorageDirectory is not '
      'consulted even if set (non-Android platforms keep existing behavior)',
      () async {
        fakePathProvider.externalStorageDirectory = tempExternal;
        final service = ChapterCacheService();

        await service.saveImage(
          's',
          'm',
          'c',
          0,
          Uint8List.fromList([1, 2, 3]),
          contentType: 'image/jpeg',
        );

        final expectedDir = Directory('${tempDir.path}/chapter_cache/s/m/c');
        expect(await expectedDir.exists(), isTrue);
      },
    );
  });

  group('ChapterCacheService._cachePath caching', () {
    tearDown(() {
      ChapterCacheService.customDownloadDirectory = null;
    });
    test(
      'the resolved platform path is cached: getApplicationDocumentsPath is '
      'only queried once across multiple _cachePath-consuming calls',
      () async {
        final service = ChapterCacheService();

        await service.getImageFile('s', 'm', 'c', 0);
        await service.getImageFile('s', 'm', 'c', 1);
        await service.isChapterCached('s', 'm', 'c', 1);

        expect(fakePathProvider.documentsPathCallCount, 1);
      },
    );

    test(
      'customDownloadDirectory is checked fresh on every call and is not '
      'masked by the platform-path cache populated by an earlier call',
      () async {
        final service = ChapterCacheService();

        // First call (customDownloadDirectory is null) resolves and caches
        // the platform (documents dir) path.
        await service.saveImage(
          's',
          'm',
          'c',
          0,
          Uint8List.fromList([1, 2, 3]),
        );
        final cachedPlatformFile = File(
          '${tempDir.path}/chapter_cache/s/m/c/0000.jpg',
        );
        expect(await cachedPlatformFile.exists(), isTrue);

        // Now set customDownloadDirectory *after* the platform path has
        // already been cached. If customDownloadDirectory were masked by
        // the cache, this write would still land under tempDir.path.
        final customDir = await Directory.systemTemp.createTemp('custom_dl_');
        ChapterCacheService.customDownloadDirectory = customDir.path;
        try {
          await service.saveImage(
            's',
            'm',
            'c',
            1,
            Uint8List.fromList([4, 5, 6]),
          );

          final customFile = File('${customDir.path}/s/m/c/0001.jpg');
          expect(await customFile.exists(), isTrue);

          final leakedIntoCachedPath = File(
            '${tempDir.path}/chapter_cache/s/m/c/0001.jpg',
          );
          expect(await leakedIntoCachedPath.exists(), isFalse);
        } finally {
          await customDir.delete(recursive: true);
        }
      },
    );

    test(
      'customDownloadDirectory takes priority over the memoized Android '
      'external-storage path, even when external storage is available (the '
      'branch most likely to be mistakenly cached together with the '
      'override)',
      () async {
        final tempExternal = await Directory.systemTemp.createTemp(
          'external_priority_',
        );
        try {
          fakePathProvider.externalStorageDirectory = tempExternal;
          final service = ChapterCacheService(forceAndroidPathForTest: true);

          // First call (customDownloadDirectory is null) resolves via the
          // Android/forced-Android branch and memoizes the external-storage
          // path in _resolvedPlatformPath.
          await service.saveImage(
            's',
            'm',
            'c',
            0,
            Uint8List.fromList([1, 2, 3]),
          );
          final externalFile = File(
            '${tempExternal.path}/chapter_cache/s/m/c/0000.jpg',
          );
          expect(await externalFile.exists(), isTrue);

          // Now set customDownloadDirectory *after* the Android
          // external-storage path has already been memoized. The override
          // must win immediately, not be masked by the memoized branch.
          final customDir = await Directory.systemTemp.createTemp(
            'custom_dl_priority_',
          );
          try {
            ChapterCacheService.customDownloadDirectory = customDir.path;

            await service.saveImage(
              's',
              'm',
              'c',
              1,
              Uint8List.fromList([4, 5, 6]),
            );

            final customFile = File('${customDir.path}/s/m/c/0001.jpg');
            expect(await customFile.exists(), isTrue);

            final leakedIntoExternal = File(
              '${tempExternal.path}/chapter_cache/s/m/c/0001.jpg',
            );
            expect(await leakedIntoExternal.exists(), isFalse);
          } finally {
            await customDir.delete(recursive: true);
          }
        } finally {
          await tempExternal.delete(recursive: true);
        }
      },
    );
  });

  group(
    'saveDownloadDirectoryBookmark / resolveDownloadDirectoryBookmark',
    () {
      const channel = MethodChannel(
        'com.comicreader.comicReader/download_bookmark',
      );

      tearDown(() {
        debugIsMacOSOverrideForTest = null;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      test(
        'saveDownloadDirectoryBookmark no-ops on non-macOS without touching '
        'the channel',
        () async {
          debugIsMacOSOverrideForTest = false;
          var invoked = false;
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, (call) async {
            invoked = true;
            return null;
          });

          await saveDownloadDirectoryBookmark('/tmp/whatever');

          expect(invoked, isFalse);
        },
      );

      test(
        'resolveDownloadDirectoryBookmark no-ops (returns null) on '
        'non-macOS without touching the channel',
        () async {
          debugIsMacOSOverrideForTest = false;
          var invoked = false;
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, (call) async {
            invoked = true;
            return '/should/not/be/returned';
          });

          final result = await resolveDownloadDirectoryBookmark();

          expect(invoked, isFalse);
          expect(result, isNull);
        },
      );

      test(
        'saveDownloadDirectoryBookmark invokes saveBookmark with the given '
        'path on macOS',
        () async {
          debugIsMacOSOverrideForTest = true;
          String? capturedMethod;
          dynamic capturedArgs;
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, (call) async {
            capturedMethod = call.method;
            capturedArgs = call.arguments;
            return true;
          });

          await saveDownloadDirectoryBookmark('/Users/someone/Downloads/comics');

          expect(capturedMethod, 'saveBookmark');
          expect(capturedArgs, {'path': '/Users/someone/Downloads/comics'});
        },
      );

      test(
        'resolveDownloadDirectoryBookmark invokes resolveBookmark and '
        'returns its result on macOS',
        () async {
          debugIsMacOSOverrideForTest = true;
          String? capturedMethod;
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, (call) async {
            capturedMethod = call.method;
            return '/Users/someone/Downloads/comics';
          });

          final result = await resolveDownloadDirectoryBookmark();

          expect(capturedMethod, 'resolveBookmark');
          expect(result, '/Users/someone/Downloads/comics');
        },
      );

      test(
        'resolveDownloadDirectoryBookmark returns null on macOS when the '
        'native side reports no bookmark',
        () async {
          debugIsMacOSOverrideForTest = true;
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, (call) async => null);

          final result = await resolveDownloadDirectoryBookmark();

          expect(result, isNull);
        },
      );

      test(
        'saveDownloadDirectoryBookmark catches a PlatformException thrown '
        'by the native saveBookmark call, logs it, and returns false '
        'instead of rethrowing',
        () async {
          debugIsMacOSOverrideForTest = true;
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, (call) async {
            throw PlatformException(
              code: 'BOOKMARK_ERROR',
              message: 'url.bookmarkData() failed',
            );
          });

          final result = await saveDownloadDirectoryBookmark(
            '/Users/someone/Downloads/comics',
          );

          expect(result, isFalse);
        },
      );
    },
  );

  group('ChapterCacheService scramble manifest', () {
    test(
      'downloadChapter persists per-index scrambleType/scrambleId to a '
      'manifest that readScrambleManifest can read back',
      () async {
        final service = ChapterCacheService(dio: mockDio);
        final images = [
          const ChapterImage(
            url: 'https://example.invalid/img0.jpg',
            scrambleType: ScrambleType.jmc,
            scrambleId: 220980,
          ),
          const ChapterImage(
            url: 'https://example.invalid/img1.jpg',
            scrambleType: ScrambleType.jmc,
            scrambleId: 300000,
          ),
        ];
        when(
          () => mockDio.get<List<int>>(
            any(),
            options: any(named: 'options'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer(
          (invocation) async => _fakeImageResponse(
            invocation.positionalArguments[0] as String,
          ),
        );

        final result = await service.downloadChapter(
          sourceId: 's1',
          mangaId: 'm1',
          chapterId: 'c1',
          images: images,
        );
        expect(result.failedImageIndexes, isEmpty);

        final manifest = await service.readScrambleManifest('s1', 'm1', 'c1');
        expect(manifest, isNotNull);
        expect(manifest!['0000']['scrambleType'], 'jmc');
        expect(manifest['0000']['scrambleId'], 220980);
        expect(manifest['0001']['scrambleType'], 'jmc');
        expect(manifest['0001']['scrambleId'], 300000);
      },
    );

    test(
      'downloadChapter with all ScrambleType.none images records "none" '
      'for every index in the manifest',
      () async {
        final service = ChapterCacheService(dio: mockDio);
        final images = List.generate(
          3,
          (i) => ChapterImage(url: 'https://example.invalid/img$i.jpg'),
        );
        when(
          () => mockDio.get<List<int>>(
            any(),
            options: any(named: 'options'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer(
          (invocation) async => _fakeImageResponse(
            invocation.positionalArguments[0] as String,
          ),
        );

        await service.downloadChapter(
          sourceId: 's1',
          mangaId: 'm1',
          chapterId: 'c1',
          images: images,
        );

        final manifest = await service.readScrambleManifest('s1', 'm1', 'c1');
        expect(manifest, isNotNull);
        for (var i = 0; i < 3; i++) {
          final key = i.toString().padLeft(4, '0');
          expect(manifest![key]['scrambleType'], 'none');
          expect(manifest[key].containsKey('scrambleId'), isFalse);
        }
      },
    );

    test(
      'readScrambleManifest returns null when no chapter was ever '
      'downloaded (no manifest file on disk)',
      () async {
        final service = ChapterCacheService();
        final manifest = await service.readScrambleManifest(
          'nope',
          'nope',
          'nope',
        );
        expect(manifest, isNull);
      },
    );

    test(
      'saveImage without scramble params (old call pattern) does not write '
      'or alter the manifest, preserving pre-existing behavior',
      () async {
        final service = ChapterCacheService();
        await service.saveImage(
          's1',
          'm1',
          'c1',
          0,
          Uint8List.fromList([1, 2, 3]),
        );
        final manifest = await service.readScrambleManifest('s1', 'm1', 'c1');
        expect(manifest, isNull);
      },
    );

    test(
      'saveImage with scrambleType/scrambleId writes a manifest entry for '
      'that index without disturbing entries written by earlier calls',
      () async {
        final service = ChapterCacheService();
        await service.saveImage(
          's1',
          'm1',
          'c1',
          0,
          Uint8List.fromList([1, 2, 3]),
          scrambleType: ScrambleType.jmc,
          scrambleId: 220980,
        );
        await service.saveImage(
          's1',
          'm1',
          'c1',
          1,
          Uint8List.fromList([4, 5, 6]),
          scrambleType: ScrambleType.none,
        );

        final manifest = await service.readScrambleManifest('s1', 'm1', 'c1');
        expect(manifest, isNotNull);
        expect(manifest!['0000']['scrambleType'], 'jmc');
        expect(manifest['0000']['scrambleId'], 220980);
        expect(manifest['0001']['scrambleType'], 'none');
      },
    );

    test(
      'isChapterCached does not count the manifest file itself as one of '
      'the chapter images (regression guard against an off-by-one false '
      'positive)',
      () async {
        final service = ChapterCacheService();
        // Only 1 of 2 images actually saved, but a manifest file exists
        // alongside it (simulating saveImage having written a manifest
        // entry for that one image).
        await service.saveImage(
          's1',
          'm1',
          'c1',
          0,
          Uint8List.fromList([1, 2, 3]),
          scrambleType: ScrambleType.none,
        );

        final cached = await service.isChapterCached('s1', 'm1', 'c1', 2);
        expect(cached, isFalse);
      },
    );
  });

  group('resolveScrambleFromManifest (pure function)', () {
    const original = ChapterImage(
      url: 'https://example.invalid/img.jpg',
      scrambleType: ScrambleType.none,
      scrambleId: null,
    );

    test('returns the original image unchanged when manifest is null', () {
      final result = resolveScrambleFromManifest(original, null, 0);
      expect(result, same(original));
    });

    test(
      'returns the original image unchanged when this index has no entry '
      'in the manifest',
      () {
        final manifest = {
          '0001': {'scrambleType': 'jmc', 'scrambleId': 220980},
        };
        final result = resolveScrambleFromManifest(original, manifest, 0);
        expect(result, same(original));
      },
    );

    test(
      'overrides scrambleType and scrambleId from the manifest entry when '
      'present for this index',
      () {
        final manifest = {
          '0000': {'scrambleType': 'jmc', 'scrambleId': 220980},
        };
        final result = resolveScrambleFromManifest(original, manifest, 0);
        expect(result.scrambleType, ScrambleType.jmc);
        expect(result.scrambleId, 220980);
        // Everything else about the image is preserved.
        expect(result.url, original.url);
      },
    );

    test(
      'omits scrambleId when the manifest entry does not include one (e.g. '
      'scrambleType none)',
      () {
        final manifest = {
          '0000': {'scrambleType': 'none'},
        };
        final result = resolveScrambleFromManifest(original, manifest, 0);
        expect(result.scrambleType, ScrambleType.none);
        expect(result.scrambleId, isNull);
      },
    );

    test(
      'falls back to the original scrambleType when the manifest entry has '
      'an unrecognized scrambleType string',
      () {
        final manifest = {
          '0000': {'scrambleType': 'not_a_real_type'},
        };
        const originalJmc = ChapterImage(
          url: 'https://example.invalid/img.jpg',
          scrambleType: ScrambleType.jmc,
          scrambleId: 999,
        );
        final result = resolveScrambleFromManifest(originalJmc, manifest, 0);
        expect(result.scrambleType, ScrambleType.jmc);
        expect(result.scrambleId, 999);
      },
    );
  });
}
