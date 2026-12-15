import 'package:flutter/foundation.dart';
import 'dart:convert';
import 'dart:developer' as developer;
import 'package:comic_reader/data/local/chapter_cache_service.dart';
import 'package:comic_reader/data/remote/http_client.dart';
import 'package:comic_reader/data/repositories/hanabi_chapter_decryptor.dart';
import 'package:comic_reader/data/sources/hitomi.dart';
import 'package:comic_reader/data/sources/hongguo_manga.dart';
import 'package:comic_reader/data/sources/source_registry.dart';
import 'package:comic_reader/data/hongguo/hongguo_client.dart';
import 'package:comic_reader/data/hongguo/hongguo_page_loader.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/domain/repositories/manga_repository.dart';
import 'chapter_image_pipeline.dart';
import 'package:comic_reader/data/sources/manga_source.dart';
import 'fetch_pipeline.dart';
import 'hitomi_enrichment.dart';
import 'wu55_chapter_decryptor.dart';

/// Implementation of MangaRepository using HTTP client and source plugins.
class MangaRepositoryImpl implements MangaRepository {
  final HttpClient _httpClient;
  final SourceRegistry _sourceRegistry;
  final ChapterCacheService? _chapterCache;
  late final FetchPipeline _pipeline =
      FetchPipeline(_httpClient, reauthenticate: _reauthenticate);
  final Future<bool> Function(MangaSource source)? _reauthenticate;
  late final Wu55ChapterDecryptor _wu55Decryptor = Wu55ChapterDecryptor(_httpClient, _pipeline);
  late final HanabiChapterDecryptor _hanabiDecryptor = HanabiChapterDecryptor(
    _httpClient,
    _pipeline,
    null,
    _chapterCache,
  );
  late final ChapterImagePipeline _chapterPipeline = ChapterImagePipeline(
    _httpClient,
    _pipeline,
    _wu55Decryptor,
    _hanabiDecryptor,
  );

  MangaRepositoryImpl({
    required HttpClient httpClient,
    required SourceRegistry sourceRegistry,
    ChapterCacheService? chapterCache,
    Future<bool> Function(MangaSource source)? reauthenticate,
  })  : _httpClient = httpClient,
        _sourceRegistry = sourceRegistry,
        _chapterCache = chapterCache,
        _reauthenticate = reauthenticate;

  @override
  Future<List<MangaSummary>> getDiscovery(String sourceId, int page, Map<String, String> filters) async {
    final source = _sourceRegistry.get(sourceId);
    if (source == null) throw Exception('Source not found: $sourceId');

    if (source is HongguoManga) {
      if (kIsWeb) {
        throw UnsupportedError('红果漫画当前仅支持 macOS');
      }
      var config = source.prepareDiscoveryFetch(page, filters);
      final uri = Uri.parse(config.url).replace(
        queryParameters: config.queryParameters?.map(
          (key, value) => MapEntry(key, value.toString()),
        ),
      );
      final client = HongguoLocalClient(
        proxyAddress: const String.fromEnvironment(
          'HONGGUO_PROXY',
          defaultValue: '127.0.0.1:2222',
        ),
      );
      final response = await client.loadJson(uri);
      return source.parseDiscovery(response);
    }

    var config = source.prepareDiscoveryFetch(page, filters);
    config = _pipeline.mergeHeaders(config, source);
    debugPrint('[getDiscovery] Fetching page=$page url=${config.url} params=${config.queryParameters}');
    final response = await _pipeline.executeWithFallback(
      config, source, () => source.prepareDiscoveryFetch(page, filters),
    );

    // Hitomi: nozomi returns only IDs; enrich with galleryblock HTML
    if (source is Hitomi) {
      return enrichHitomiResults(_httpClient, _pipeline, source, response.data);
    }

    final results = source.parseDiscovery(response.data);
    debugPrint('[getDiscovery] page=$page returned ${results.length} items${results.isNotEmpty ? ", first: ${results.first.id}" : ""}');
    return results;
  }

  @override
  Future<List<MangaSummary>> searchManga(String sourceId, String keyword, int page, Map<String, String> filters) async {
    final source = _sourceRegistry.get(sourceId);
    if (source == null) throw Exception('Source not found: $sourceId');

    var config = source.prepareSearchFetch(keyword, page, filters);
    config = _pipeline.mergeHeaders(config, source);
    final response = await _pipeline.executeWithFallback(
      config, source, () => source.prepareSearchFetch(keyword, page, filters),
    );

    // Hitomi: nozomi returns only IDs; enrich with galleryblock HTML
    if (source is Hitomi) {
      return enrichHitomiResults(_httpClient, _pipeline, source, response.data);
    }

    return source.parseSearch(response.data);
  }

  @override
  Future<MangaDetail> getMangaInfo(String sourceId, String mangaId) async {
    final source = _sourceRegistry.get(sourceId);
    if (source == null) throw Exception('Source not found: $sourceId');

    if (source is HongguoManga) {
      if (kIsWeb) {
        throw UnsupportedError('红果漫画当前仅支持 macOS');
      }
      var config = source.prepareMangaInfoFetch(mangaId);
      final uri = Uri.parse(config.url).replace(
        queryParameters: config.queryParameters?.map(
          (key, value) => MapEntry(key, value.toString()),
        ),
      );
      final client = HongguoLocalClient(
        proxyAddress: const String.fromEnvironment(
          'HONGGUO_PROXY',
          defaultValue: '127.0.0.1:2222',
        ),
      );
      final response = await client.loadJson(uri);
      return source.parseMangaInfo(response, mangaId);
    }

    // Hitomi: ensure gg.js is loaded before parsing manga info (needed for cover URL)
    if (source is Hitomi && source.needsGgRefresh) {
      try {
        var ggConfig = source.prepareGgFetch();
        ggConfig = _pipeline.mergeHeaders(ggConfig, source);
        final ggResponse = await _httpClient.execute(ggConfig);
        source.parseGgResponse(ggResponse.data?.toString() ?? '');
      } catch (e) {
        debugPrint('[getMangaInfo] Hitomi: Failed to fetch gg.js: $e');
      }
    }

    var config = source.prepareMangaInfoFetch(mangaId);
    config = _pipeline.mergeHeaders(config, source);
    final response = await _pipeline.executeWithFallback(
      config, source, () => source.prepareMangaInfoFetch(mangaId),
    );
    return source.parseMangaInfo(response.data, mangaId);
  }

  @override
  Future<ChapterListResult> getChapterList(String sourceId, String mangaId, int page) async {
    final source = _sourceRegistry.get(sourceId);
    if (source == null) throw Exception('Source not found: $sourceId');

    if (source is HongguoManga) {
      if (kIsWeb) {
        throw UnsupportedError('红果漫画当前仅支持 macOS');
      }
      final config = source.prepareChapterListFetch(mangaId, page);
      if (config == null) return const ChapterListResult(chapters: []);
      final uri = Uri.parse(config.url).replace(
        queryParameters: config.queryParameters?.map(
          (key, value) => MapEntry(key, value.toString()),
        ),
      );
      final client = HongguoLocalClient(
        proxyAddress: const String.fromEnvironment(
          'HONGGUO_PROXY',
          defaultValue: '127.0.0.1:2222',
        ),
      );
      final response = await client.loadJson(uri);
      return source.parseChapterList(response, mangaId);
    }

    var config = source.prepareChapterListFetch(mangaId, page);
    if (config == null) {
      return const ChapterListResult(chapters: []);
    }
    config = _pipeline.mergeHeaders(config, source);
    final response = await _pipeline.executeWithFallback(
      config, source, () => source.prepareChapterListFetch(mangaId, page)!,
    );
    return source.parseChapterList(response.data, mangaId);
  }

  @override
  Future<ChapterResult> getChapter(String sourceId, String mangaId, String chapterId, int page, {dynamic extra}) async {
    final source = _sourceRegistry.get(sourceId);
    if (source == null) throw Exception('Source not found: $sourceId');
    if (source is HongguoManga) {
      ChapterResult? last;
      await for (final result in _loadHongguo(mangaId, chapterId)) {
        last = result;
      }
      return last!;
    }
    return _chapterPipeline.getChapter(mangaId, chapterId, page, source, extra: extra);
  }

  @override
  Stream<ChapterResult> getChapterStream(
    String sourceId,
    String mangaId,
    String chapterId,
    int page, {
    dynamic extra,
  }) async* {
    final source = _sourceRegistry.get(sourceId);
    if (source == null) {
      throw Exception('Source not found: $sourceId');
    }
    if (source is HongguoManga) {
      yield* _loadHongguo(mangaId, chapterId);
      return;
    }
    yield* _chapterPipeline.getChapterStream(mangaId, chapterId, page, source, extra: extra);
  }

  Stream<ChapterResult> _loadHongguo(String mangaId, String chapterId) async* {
    final client = HongguoLocalClient(
      proxyAddress: const String.fromEnvironment(
        'HONGGUO_PROXY',
        defaultValue: '127.0.0.1:2222',
      ),
    );
    final watch = Stopwatch()..start();
    try {
      final hongguoChapter = await client.loadChapter(mangaId, chapterId);
      developer.log('章节信息 ${watch.elapsedMilliseconds}ms', name: 'hongguo');
      ChapterResult build(List<ChapterImage> images) => ChapterResult(
            chapter: Chapter(
              id: chapterId,
              mangaId: mangaId,
              title: '红果章节',
              images: images,
            ),
          );
      if (hongguoChapter.pages.isEmpty) {
        yield build(const []);
        return;
      }
      final pages = loadPagesInOrder<ChapterImage>(
        count: hongguoChapter.pages.length,
        concurrency: 4,
        load: (index) async {
          final bytes = await client.loadPage(hongguoChapter, index);
          return ChapterImage(
            url: 'data:${_detectImageMime(bytes)};base64,${base64Encode(bytes)}',
          );
        },
      );
      await for (final images in pages) {
        yield build(images);
      }
      developer.log(
        '整章 ${hongguoChapter.pages.length} 页 ${watch.elapsedMilliseconds}ms',
        name: 'hongguo',
      );
    } finally {
      client.close();
    }
  }

  static String _detectImageMime(Uint8List bytes) {
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4e &&
        bytes[3] == 0x47) {
      return 'image/png';
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0xff &&
        bytes[1] == 0xd8 &&
        bytes[2] == 0xff) {
      return 'image/jpeg';
    }
    if (bytes.length >= 12 &&
        String.fromCharCodes(bytes.sublist(0, 4)) == 'RIFF' &&
        String.fromCharCodes(bytes.sublist(8, 12)) == 'WEBP') {
      return 'image/webp';
    }
    return 'application/octet-stream';
  }
}
