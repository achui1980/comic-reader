import 'dart:io';

import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/remote/cloudflare_interceptor.dart';
import 'package:comic_reader/data/remote/http_client.dart';
import 'package:comic_reader/data/repositories/fetch_pipeline.dart';
import 'package:comic_reader/data/repositories/manga_repository_impl.dart';
import 'package:comic_reader/data/sources/manga_source.dart';
import 'package:comic_reader/data/sources/source_registry.dart';
import 'package:comic_reader/data/sources/wu55comic.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

class _FallbackTestSource extends MangaSource {
  @override
  String get id => 'fb_src';
  @override
  String get name => 'FB';
  @override
  String get shortName => 'FB';
  @override
  String? get description => null;
  @override
  double get score => 4.0;
  @override
  String? get href => 'https://d1.example.com';
  @override
  List<String> get fallbackBaseUrls => const [
        'https://d2.example.com',
        'https://d3.example.com',
      ];

  @override
  Map<String, String>? get defaultHeaders => {
        'Referer': '$effectiveBaseUrl/',
      };

  FetchConfig buildPing() => FetchConfig(url: '$effectiveBaseUrl/ping');

  @override
  FetchConfig prepareDiscoveryFetch(int page, Map<String, String> filters) =>
      buildPing();
  @override
  List<MangaSummary> parseDiscovery(dynamic response) => const [
        MangaSummary(
          id: '1',
          sourceId: 'fb_src',
          title: 'OK',
          coverUrl: 'https://img.example.com/1.jpg',
        ),
      ];
  @override
  FetchConfig prepareSearchFetch(
          String keyword, int page, Map<String, String> filters) =>
      buildPing();
  @override
  List<MangaSummary> parseSearch(dynamic response) => const [];
  @override
  FetchConfig prepareMangaInfoFetch(String mangaId) => buildPing();
  @override
  MangaDetail parseMangaInfo(dynamic response, String mangaId) =>
      throw UnimplementedError();
  @override
  FetchConfig? prepareChapterListFetch(String mangaId, int page) => null;
  @override
  ChapterListResult parseChapterList(dynamic response, String mangaId) =>
      const ChapterListResult(chapters: []);
  @override
  FetchConfig prepareChapterFetch(String mangaId, String chapterId, int page,
          {dynamic extra}) =>
      FetchConfig(url: '$effectiveBaseUrl/read/$mangaId/$chapterId?p=$page');
  @override
  ChapterResult parseChapter(
      dynamic response, String mangaId, String chapterId, int page) {
    if (chapterId == 'paged' && page == 1) {
      return ChapterResult(
        chapter: Chapter(
          id: chapterId,
          mangaId: mangaId,
          title: 'Paged Ch',
          images: const [ChapterImage(url: 'https://img.example.com/p1.jpg')],
        ),
        canLoadMore: true,
        nextPage: 2,
      );
    }
    if (chapterId == 'paged' && page == 2) {
      return ChapterResult(
        chapter: Chapter(
          id: chapterId,
          mangaId: mangaId,
          title: 'Paged Ch',
          images: const [ChapterImage(url: 'https://img.example.com/p2.jpg')],
        ),
        canLoadMore: false,
      );
    }
    return ChapterResult(
      chapter: Chapter(
        id: chapterId,
        mangaId: mangaId,
        title: 'Ch $chapterId',
        images: const [ChapterImage(url: 'https://img.example.com/ch1.jpg')],
      ),
    );
  }
}

class _SingleDomainTestSource extends _FallbackTestSource {
  @override
  String get id => 'single_src';
  @override
  List<String> get fallbackBaseUrls => const [];
}

class _FakeHttpClient extends HttpClient {
  final Future<Response> Function(FetchConfig config) handler;
  final List<FetchConfig> capturedConfigs = [];

  List<String> get requestedUrls =>
      capturedConfigs.map((c) => c.url).toList(growable: false);

  _FakeHttpClient(this.handler);

  @override
  Future<Response> execute(FetchConfig config) {
    capturedConfigs.add(config);
    return handler(config);
  }
}

void main() {
  group('FetchPipeline generic domain fallback', () {
    test('任意声明 fallbackBaseUrls 的源在连接超时与 502 后自动切到第 3 个域名成功并更新请求头',
        () async {
      final source = _FallbackTestSource();
      final client = _FakeHttpClient((config) async {
        final reqOpts = RequestOptions(path: config.url);
        if (config.url.startsWith('https://d1.example.com')) {
          throw DioException(
            requestOptions: reqOpts,
            type: DioExceptionType.connectionTimeout,
          );
        }
        if (config.url.startsWith('https://d2.example.com')) {
          throw DioException(
            requestOptions: reqOpts,
            type: DioExceptionType.badResponse,
            response: Response(requestOptions: reqOpts, statusCode: 502),
          );
        }
        return Response(requestOptions: reqOpts, statusCode: 200, data: 'ok');
      });
      final pipeline = FetchPipeline(client);

      final initial = pipeline.mergeHeaders(source.buildPing(), source);
      final resp = await pipeline.executeWithFallback(
        initial,
        source,
        source.buildPing,
      );

      expect(resp.data, 'ok');
      expect(client.requestedUrls, [
        'https://d1.example.com/ping',
        'https://d2.example.com/ping',
        'https://d3.example.com/ping',
      ]);
      expect(
        client.capturedConfigs.last.headers?['Referer'],
        'https://d3.example.com/',
      );
      expect(source.effectiveBaseUrl, 'https://d3.example.com');
    });

    test('sendTimeout / receiveTimeout / connectionError 与非 CF 403 均触发域名轮换',
        () async {
      for (final errType in [
        DioExceptionType.sendTimeout,
        DioExceptionType.receiveTimeout,
        DioExceptionType.connectionError,
      ]) {
        final source = _FallbackTestSource();
        final client = _FakeHttpClient((config) async {
          final reqOpts = RequestOptions(path: config.url);
          if (config.url.startsWith('https://d1.example.com')) {
            throw DioException(requestOptions: reqOpts, type: errType);
          }
          return Response(requestOptions: reqOpts, statusCode: 200, data: 'ok');
        });
        final pipeline = FetchPipeline(client);

        final resp = await pipeline.executeWithFallback(
          pipeline.mergeHeaders(source.buildPing(), source),
          source,
          source.buildPing,
        );
        expect(resp.data, 'ok');
        expect(source.effectiveBaseUrl, 'https://d2.example.com');
      }

      // 非 Cloudflare 的普通 403（例如 nginx 节点封禁）应切换到备用域名
      final source = _FallbackTestSource();
      final client = _FakeHttpClient((config) async {
        final reqOpts = RequestOptions(path: config.url);
        if (config.url.startsWith('https://d1.example.com')) {
          throw DioException(
            requestOptions: reqOpts,
            type: DioExceptionType.badResponse,
            response: Response(
              requestOptions: reqOpts,
              statusCode: 403,
              data: '<html><body>403 Forbidden - nginx</body></html>',
            ),
          );
        }
        return Response(requestOptions: reqOpts, statusCode: 200, data: 'ok');
      });
      final pipeline = FetchPipeline(client);

      final resp = await pipeline.executeWithFallback(
        pipeline.mergeHeaders(source.buildPing(), source),
        source,
        source.buildPing,
      );
      expect(resp.data, 'ok');
      expect(client.requestedUrls, [
        'https://d1.example.com/ping',
        'https://d2.example.com/ping',
      ]);
    });

    test('DioExceptionType.unknown（如 HandshakeException / response 为空）触发备用域名轮换',
        () async {
      final source = _FallbackTestSource();
      final client = _FakeHttpClient((config) async {
        final reqOpts = RequestOptions(path: config.url);
        if (config.url.startsWith('https://d1.example.com')) {
          throw DioException(
            requestOptions: reqOpts,
            type: DioExceptionType.unknown,
            error: const HandshakeException('Connection terminated during handshake'),
          );
        }
        return Response(requestOptions: reqOpts, statusCode: 200, data: 'ok');
      });
      final pipeline = FetchPipeline(client);

      final resp = await pipeline.executeWithFallback(
        pipeline.mergeHeaders(source.buildPing(), source),
        source,
        source.buildPing,
      );

      expect(resp.data, 'ok');
      expect(client.requestedUrls, [
        'https://d1.example.com/ping',
        'https://d2.example.com/ping',
      ]);
      expect(source.effectiveBaseUrl, 'https://d2.example.com');
    });

    test('DioExceptionType.cancel 不触发备用域名轮换', () async {
      final source = _FallbackTestSource();
      final client = _FakeHttpClient((config) async {
        final reqOpts = RequestOptions(path: config.url);
        throw DioException(
          requestOptions: reqOpts,
          type: DioExceptionType.cancel,
        );
      });
      final pipeline = FetchPipeline(client);

      await expectLater(
        () => pipeline.executeWithFallback(
          pipeline.mergeHeaders(source.buildPing(), source),
          source,
          source.buildPing,
        ),
        throwsA(
          isA<DioException>()
              .having((e) => e.type, 'type', DioExceptionType.cancel),
        ),
      );
      expect(client.requestedUrls, ['https://d1.example.com/ping']);
      expect(source.effectiveBaseUrl, 'https://d1.example.com');
    });

    test('网关与源站不可达状态码 503 / 504 / 520..526 均触发域名轮换', () async {
      for (final code in [503, 504, 520, 521, 522, 523, 524, 525, 526]) {
        final source = _FallbackTestSource();
        final client = _FakeHttpClient((config) async {
          final reqOpts = RequestOptions(path: config.url);
          if (config.url.startsWith('https://d1.example.com')) {
            throw DioException(
              requestOptions: reqOpts,
              type: DioExceptionType.badResponse,
              response: Response(
                requestOptions: reqOpts,
                statusCode: code,
                data: 'Cloudflare 52x origin error page',
              ),
            );
          }
          return Response(requestOptions: reqOpts, statusCode: 200, data: 'ok');
        });
        final pipeline = FetchPipeline(client);

        final resp = await pipeline.executeWithFallback(
          pipeline.mergeHeaders(source.buildPing(), source),
          source,
          source.buildPing,
        );
        expect(resp.data, 'ok', reason: 'HTTP $code should switch domain');
        expect(source.effectiveBaseUrl, 'https://d2.example.com');
      }
    });

    test('遇到 CloudflareException 时不切换域名，直接上抛触发验证', () async {
      final source = _FallbackTestSource();
      final client = _FakeHttpClient((config) async {
        final reqOpts = RequestOptions(path: config.url);
        throw DioException(
          requestOptions: reqOpts,
          error: CloudflareException(
            sourceId: 'fb_src',
            url: 'https://d1.example.com/ping',
          ),
        );
      });
      final pipeline = FetchPipeline(client);

      await expectLater(
        () => pipeline.executeWithFallback(
          pipeline.mergeHeaders(source.buildPing(), source),
          source,
          source.buildPing,
        ),
        throwsA(
          isA<DioException>()
              .having((e) => e.error, 'error', isA<CloudflareException>()),
        ),
      );
      expect(client.requestedUrls, ['https://d1.example.com/ping']);
      expect(source.effectiveBaseUrl, 'https://d1.example.com');
    });

    test('遇到 Cloudflare 质询 403（cf-mitigated 头或挑战页 HTML）时不切换域名', () async {
      final cfResponses = <Response Function(RequestOptions)>[
        // 1. cf-mitigated: challenge 响应头（无 HTML 正文）
        (opts) => Response(
              requestOptions: opts,
              statusCode: 403,
              headers: Headers.fromMap({
                'cf-mitigated': ['challenge'],
              }),
              data: '',
            ),
        // 2. Just a moment... 标题（不含 cloudflare 字样）
        (opts) => Response(
              requestOptions: opts,
              statusCode: 403,
              data: '<html><head><title>Just a moment...</title></head></html>',
            ),
        // 3. Attention Required! | Cloudflare 标题
        (opts) => Response(
              requestOptions: opts,
              statusCode: 403,
              data:
                  '<html><head><title>Attention Required! | Cloudflare</title></head></html>',
            ),
        // 4. cf_chl_opt / challenges.cloudflare.com 脚本特征
        (opts) => Response(
              requestOptions: opts,
              statusCode: 403,
              data:
                  '<script>window._cf_chl_opt={};</script><script src="https://challenges.cloudflare.com/turnstile/v0/api.js"></script>',
            ),
      ];

      for (final buildResp in cfResponses) {
        final source = _FallbackTestSource();
        final client = _FakeHttpClient((config) async {
          final reqOpts = RequestOptions(path: config.url);
          throw DioException(
            requestOptions: reqOpts,
            type: DioExceptionType.badResponse,
            response: buildResp(reqOpts),
          );
        });
        final pipeline = FetchPipeline(client);

        await expectLater(
          () => pipeline.executeWithFallback(
            pipeline.mergeHeaders(source.buildPing(), source),
            source,
            source.buildPing,
          ),
          throwsA(isA<DioException>()),
        );
        expect(client.requestedUrls, ['https://d1.example.com/ping']);
        expect(source.effectiveBaseUrl, 'https://d1.example.com');
      }
    });

    test('普通 404 / 401 业务错误不触发域名轮换', () async {
      for (final statusCode in [404, 401]) {
        final source = _FallbackTestSource();
        final client = _FakeHttpClient((config) async {
          final reqOpts = RequestOptions(path: config.url);
          throw DioException(
            requestOptions: reqOpts,
            type: DioExceptionType.badResponse,
            response: Response(requestOptions: reqOpts, statusCode: statusCode),
          );
        });
        final pipeline = FetchPipeline(client);

        await expectLater(
          () => pipeline.executeWithFallback(
            pipeline.mergeHeaders(source.buildPing(), source),
            source,
            source.buildPing,
          ),
          throwsA(isA<DioException>()),
        );
        expect(client.requestedUrls, ['https://d1.example.com/ping']);
        expect(source.effectiveBaseUrl, 'https://d1.example.com');
      }
    });

    test('单域名源（maxDomainRetries == 0）失败时仅请求一次并原样抛出', () async {
      final source = _SingleDomainTestSource();
      expect(source.maxDomainRetries, 0);
      final client = _FakeHttpClient((config) async {
        final reqOpts = RequestOptions(path: config.url);
        throw DioException(
          requestOptions: reqOpts,
          type: DioExceptionType.connectionTimeout,
        );
      });
      final pipeline = FetchPipeline(client);

      await expectLater(
        () => pipeline.executeWithFallback(
          pipeline.mergeHeaders(source.buildPing(), source),
          source,
          source.buildPing,
        ),
        throwsA(isA<DioException>()),
      );
      expect(client.requestedUrls, ['https://d1.example.com/ping']);
    });

    test('所有候选域名均失败时尝试 1 + maxDomainRetries 次后上抛异常并回绕至首选域名', () async {
      final source = _FallbackTestSource();
      final client = _FakeHttpClient((config) async {
        final reqOpts = RequestOptions(path: config.url);
        throw DioException(
          requestOptions: reqOpts,
          type: DioExceptionType.connectionError,
        );
      });
      final pipeline = FetchPipeline(client);

      await expectLater(
        () => pipeline.executeWithFallback(
          pipeline.mergeHeaders(source.buildPing(), source),
          source,
          source.buildPing,
        ),
        throwsA(isA<DioException>()),
      );
      expect(client.requestedUrls, [
        'https://d1.example.com/ping',
        'https://d2.example.com/ping',
        'https://d3.example.com/ping',
      ]);
      expect(source.effectiveBaseUrl, 'https://d1.example.com');
    });

    test('设置 customBaseUrl 后锁定自定义域名，失败时不擅自轮换至内置域名', () async {
      final source = _FallbackTestSource()
        ..customBaseUrl = 'https://custom.example.com';
      expect(source.effectiveBaseUrl, 'https://custom.example.com');
      expect(source.maxDomainRetries, 0);

      final client = _FakeHttpClient((config) async {
        final reqOpts = RequestOptions(path: config.url);
        throw DioException(
          requestOptions: reqOpts,
          type: DioExceptionType.connectionTimeout,
        );
      });
      final pipeline = FetchPipeline(client);

      await expectLater(
        () => pipeline.executeWithFallback(
          pipeline.mergeHeaders(source.buildPing(), source),
          source,
          source.buildPing,
        ),
        throwsA(isA<DioException>()),
      );
      expect(client.requestedUrls, ['https://custom.example.com/ping']);
      expect(source.effectiveBaseUrl, 'https://custom.example.com');
    });

    test('保留 Wu55Comic 动态发布页域名发现重试逻辑，且遇到 CloudflareException 时不误触发', () async {
      final wu55 = Wu55Comic();
      final client = _FakeHttpClient((config) async {
        final reqOpts = RequestOptions(path: config.url);
        if (config.url.startsWith('https://www.wu55comic.website')) {
          throw DioException(
            requestOptions: reqOpts,
            type: DioExceptionType.connectionError,
          );
        }
        if (config.url.contains('bitbucket.org')) {
          return Response(
            requestOptions: reqOpts,
            statusCode: 200,
            data: '最新地址: https://www.wu55new.com\n',
          );
        }
        return Response(
            requestOptions: reqOpts, statusCode: 200, data: '<html/>');
      });
      final pipeline = FetchPipeline(client);

      FetchConfig buildReq() => wu55.prepareDiscoveryFetch(1, const {});
      final resp = await pipeline.executeWithFallback(
        pipeline.mergeHeaders(buildReq(), wu55),
        wu55,
        buildReq,
      );

      expect(resp.statusCode, 200);
      expect(wu55.baseUrl, 'https://www.wu55new.com');
      expect(client.requestedUrls.length, 3);
      expect(client.requestedUrls.last, startsWith('https://www.wu55new.com/'));

      // CloudflareException 时不应请求 Bitbucket 发布页
      final wu55Cf = Wu55Comic();
      final cfClient = _FakeHttpClient((config) async {
        final reqOpts = RequestOptions(path: config.url);
        throw DioException(
          requestOptions: reqOpts,
          error: CloudflareException(
            sourceId: Wu55Comic.sourceId,
            url: config.url,
          ),
        );
      });
      final cfPipeline = FetchPipeline(cfClient);

      await expectLater(
        () => cfPipeline.executeWithFallback(
          cfPipeline.mergeHeaders(
              wu55Cf.prepareDiscoveryFetch(1, const {}), wu55Cf),
          wu55Cf,
          () => wu55Cf.prepareDiscoveryFetch(1, const {}),
        ),
        throwsA(isA<DioException>()),
      );
      expect(cfClient.requestedUrls.length, 1);

      // 设置 customBaseUrl 时真实发往用户指定域名，且失败时不拉取发布页也不重复重试
      final wu55Pinned = Wu55Comic()..customBaseUrl = 'https://pinned.wu55.org';
      expect(wu55Pinned.baseUrl, 'https://pinned.wu55.org');
      expect(wu55Pinned.href, 'https://pinned.wu55.org');
      expect(wu55Pinned.cloudflareUrl, 'https://pinned.wu55.org/');
      expect(wu55Pinned.defaultHeaders?['Referer'], 'https://pinned.wu55.org/');

      final pinnedClient = _FakeHttpClient((config) async {
        final reqOpts = RequestOptions(path: config.url);
        throw DioException(
          requestOptions: reqOpts,
          type: DioExceptionType.connectionTimeout,
        );
      });
      final pinnedPipeline = FetchPipeline(pinnedClient);

      await expectLater(
        () => pinnedPipeline.executeWithFallback(
          pinnedPipeline.mergeHeaders(
              wu55Pinned.prepareDiscoveryFetch(1, const {}), wu55Pinned),
          wu55Pinned,
          () => wu55Pinned.prepareDiscoveryFetch(1, const {}),
        ),
        throwsA(isA<DioException>()),
      );
      expect(pinnedClient.requestedUrls.length, 1);
      expect(
        pinnedClient.requestedUrls.single,
        startsWith('https://pinned.wu55.org'),
      );
    });

    test('MangaRepositoryImpl 端到端调用多域名源在主域名失败时自动回退并返回结果', () async {
      final source = _FallbackTestSource();
      final registry = SourceRegistry()..register(source);
      final client = _FakeHttpClient((config) async {
        final reqOpts = RequestOptions(path: config.url);
        if (config.url.startsWith('https://d1.example.com')) {
          throw DioException(
            requestOptions: reqOpts,
            type: DioExceptionType.connectionTimeout,
          );
        }
        return Response(
            requestOptions: reqOpts, statusCode: 200, data: '<html/>');
      });
      final repo = MangaRepositoryImpl(
        httpClient: client,
        sourceRegistry: registry,
      );

      final items = await repo.getDiscovery('fb_src', 1, const {});
      expect(items, hasLength(1));
      expect(items.first.title, 'OK');
      expect(client.requestedUrls, [
        'https://d1.example.com/ping',
        'https://d2.example.com/ping',
      ]);
    });

    test(
      'repository.getChapterStream 在主域名 502 / 超时及分页展开时均自动回退至备用域名并产出 ChapterResult',
      () async {
        final source = _FallbackTestSource();
        final registry = SourceRegistry()..register(source);
        final client = _FakeHttpClient((config) async {
          final reqOpts = RequestOptions(path: config.url);
          if (config.url.startsWith('https://d1.example.com')) {
            throw DioException(
              requestOptions: reqOpts,
              type: DioExceptionType.badResponse,
              response: Response(requestOptions: reqOpts, statusCode: 502),
            );
          }
          if (config.url.startsWith('https://d2.example.com') &&
              config.url.contains('p=2')) {
            throw DioException(
              requestOptions: reqOpts,
              type: DioExceptionType.connectionTimeout,
            );
          }
          return Response(
            requestOptions: reqOpts,
            statusCode: 200,
            data: '<html/>',
          );
        });
        final repo = MangaRepositoryImpl(
          httpClient: client,
          sourceRegistry: registry,
        );

        final emissions =
            await repo.getChapterStream('fb_src', 'm1', 'paged', 1).toList();
        expect(emissions, hasLength(1));
        expect(
          emissions.single.chapter.images.map((i) => i.url).toList(),
          [
            'https://img.example.com/p1.jpg',
            'https://img.example.com/p2.jpg',
          ],
        );
        expect(client.requestedUrls, [
          'https://d1.example.com/read/m1/paged?p=1',
          'https://d2.example.com/read/m1/paged?p=1',
          'https://d2.example.com/read/m1/paged?p=2',
          'https://d3.example.com/read/m1/paged?p=2',
        ]);
      },
    );
  });
}
