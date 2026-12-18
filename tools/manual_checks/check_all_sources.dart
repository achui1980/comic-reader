// ignore_for_file: avoid_print
// 全量数据源连通性巡检脚本（手动触发，不在 `test/` 目录下，CI 默认 `flutter test` 不会误跑）。
//
// 用法示例：
//   # 1. 指定代理巡检全部启用源（默认并发 6，单请求超时 12s）
//   flutter test --no-pub --reporter expanded tools/manual_checks/check_all_sources.dart \
//     --dart-define=PROXY=127.0.0.1:7890
//
//   # 2. 仅抽样指定源（逗号分隔 sourceId）
//   flutter test --no-pub --reporter expanded tools/manual_checks/check_all_sources.dart \
//     --dart-define=PROXY=127.0.0.1:7890 \
//     --dart-define=SOURCES=mhgm,manwaye
//
//   # 3. 包含已禁用源 / 调整并发与超时 / 开启严格门禁模式
//   flutter test --no-pub --reporter expanded tools/manual_checks/check_all_sources.dart \
//     --dart-define=PROXY=127.0.0.1:7890 \
//     --dart-define=INCLUDE_DISABLED=true \
//     --dart-define=CONCURRENCY=6 \
//     --dart-define=TIMEOUT_SEC=15 \
//     --dart-define=STRICT=true

import 'dart:async';
import 'dart:io';

import 'package:comic_reader/app/di/injection.dart';
import 'package:comic_reader/core/models/source_network_config.dart';
import 'package:comic_reader/data/remote/cloudflare_interceptor.dart';
import 'package:comic_reader/data/remote/http_client.dart';
import 'package:comic_reader/data/remote/source_interceptor.dart';
import 'package:comic_reader/data/remote/source_network_router.dart';
import 'package:comic_reader/data/repositories/manga_repository_impl.dart';
import 'package:comic_reader/data/sources/hongguo_manga.dart';
import 'package:comic_reader/data/sources/manga_source.dart';
import 'package:comic_reader/data/sources/source_registry.dart';
import 'package:comic_reader/domain/repositories/manga_repository.dart';
import 'package:comic_reader/main.dart' show MyHttpOverrides;
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

const String _rawProxy = String.fromEnvironment('PROXY', defaultValue: '');
const String _rawSources = String.fromEnvironment('SOURCES', defaultValue: '');
const bool _includeDisabled = bool.fromEnvironment(
  'INCLUDE_DISABLED',
  defaultValue: false,
);
const int _timeoutSec = int.fromEnvironment(
  'TIMEOUT_SEC',
  defaultValue: int.fromEnvironment('TIMEOUT', defaultValue: 12),
);
const int _concurrency = int.fromEnvironment('CONCURRENCY', defaultValue: 6);
const bool _strictMode = bool.fromEnvironment('STRICT', defaultValue: false);
const bool _skipWebView = bool.fromEnvironment(
  'SKIP_WEBVIEW',
  defaultValue: false,
);
const bool _verbose = bool.fromEnvironment('VERBOSE', defaultValue: false);

enum _ProbeCategory {
  ok,
  empty,
  cfChallenge,
  authRequired,
  skipped,
  timeout,
  httpError,
  parseError,
}

class _ProbeResult {
  final String sourceId;
  final String sourceName;
  final _ProbeCategory category;
  final String statusLabel;
  final int itemCount;
  final int elapsedMs;
  final String effectiveHost;
  final String detail;

  const _ProbeResult({
    required this.sourceId,
    required this.sourceName,
    required this.category,
    required this.statusLabel,
    required this.itemCount,
    required this.elapsedMs,
    required this.effectiveHost,
    required this.detail,
  });

  bool get isStrictFailure => switch (category) {
        _ProbeCategory.empty ||
        _ProbeCategory.timeout ||
        _ProbeCategory.httpError ||
        _ProbeCategory.parseError =>
          true,
        _ProbeCategory.ok ||
        _ProbeCategory.cfChallenge ||
        _ProbeCategory.authRequired ||
        _ProbeCategory.skipped =>
          false,
      };
}

/// 纯内存态自动登录辅助（用于 PicaComic 等内置演示凭据源，不依赖 SecureStore / LocalStorage）。
Future<bool> _autoLoginInMemory(
  MangaSource source,
  HttpClient httpClient,
) async {
  if (!source.supportsAutoLogin) return false;
  if (source.isAuthenticated) return true;
  final email = source.autoLoginEmail;
  final password = source.autoLoginPassword;
  if (email == null || password == null) return false;

  try {
    source.invalidateSession();
    final config = source.buildSignInRequest(email, password);
    final response = await httpClient.execute(config);
    final data = source.parseSignIn(response.data);
    if (data == null) return false;
    source.syncExtraData(data);
    return true;
  } catch (_) {
    return false;
  }
}

bool _hasHongguoLocalRuntime() {
  if (!Platform.isMacOS) return false;
  final home = Platform.environment['HOME'];
  if (home == null || home.isEmpty) return false;
  final root = '$home/Library/Application Support/hongguo-reader-demo';
  return File('$root/runtime.json').existsSync() &&
      File('$root/identity.json').existsSync();
}

bool _isCloudflareResponse(Response<dynamic>? response) {
  if (response == null) return false;
  final cfMitigated =
      response.headers.value('cf-mitigated')?.toLowerCase() ?? '';
  if (cfMitigated.contains('challenge')) return true;

  final body = (response.data?.toString() ?? '').toLowerCase();
  if (body.contains('challenges.cloudflare.com') ||
      body.contains('cf_chl_opt') ||
      body.contains('cf-browser-verification') ||
      body.contains('attention required! | cloudflare') ||
      body.contains('<title>just a moment...</title>')) {
    return true;
  }
  return false;
}

String _hostOf(String url) {
  if (url.trim().isEmpty) return '-';
  return Uri.tryParse(url.trim())?.host ?? url;
}

String _compactDetail(String text, {int maxLen = 56}) {
  final singleLine = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (singleLine.length <= maxLen) return singleLine;
  return '${singleLine.substring(0, maxLen - 3)}...';
}

Future<_ProbeResult> _probeSingleSource({
  required MangaSource source,
  required MangaRepository repository,
  required HttpClient httpClient,
  required Duration perRequestTimeout,
}) async {
  final sw = Stopwatch()..start();
  final initialBaseUrl = source.effectiveBaseUrl;

  String resolveHostNote([String baseDetail = '']) {
    final currentBaseUrl = source.effectiveBaseUrl;
    final switched = initialBaseUrl.isNotEmpty &&
        currentBaseUrl.isNotEmpty &&
        currentBaseUrl != initialBaseUrl;
    final prefix = switched
        ? 'fallback ${_hostOf(initialBaseUrl)} -> ${_hostOf(currentBaseUrl)}'
        : '';
    if (prefix.isEmpty) return _compactDetail(baseDetail);
    if (baseDetail.isEmpty) return _compactDetail(prefix);
    return _compactDetail('$prefix; $baseDetail');
  }

  // 1. 需用户自备账号登录且无自动登录凭据的源（如花火漫画）直接归类为 AUTH_REQUIRED
  if (source.requiresLogin &&
      !source.supportsAutoLogin &&
      !source.isAuthenticated) {
    sw.stop();
    return _ProbeResult(
      sourceId: source.id,
      sourceName: source.name,
      category: _ProbeCategory.authRequired,
      statusLabel: 'AUTH_REQUIRED',
      itemCount: 0,
      elapsedMs: sw.elapsedMilliseconds,
      effectiveHost: _hostOf(source.effectiveBaseUrl),
      detail: 'requires user account login',
    );
  }

  // 2. 可选跳过 WebView-fetch 专属源
  if (_skipWebView && source.usesWebViewFetch) {
    sw.stop();
    return _ProbeResult(
      sourceId: source.id,
      sourceName: source.name,
      category: _ProbeCategory.skipped,
      statusLabel: 'SKIPPED',
      itemCount: 0,
      elapsedMs: sw.elapsedMilliseconds,
      effectiveHost: _hostOf(source.effectiveBaseUrl),
      detail: 'usesWebViewFetch (SKIP_WEBVIEW=true)',
    );
  }

  // 3. 红果漫画依赖本机 macOS runtime.json / identity.json
  if (source is HongguoManga && !_hasHongguoLocalRuntime()) {
    sw.stop();
    return _ProbeResult(
      sourceId: source.id,
      sourceName: source.name,
      category: _ProbeCategory.skipped,
      statusLabel: 'SKIPPED',
      itemCount: 0,
      elapsedMs: sw.elapsedMilliseconds,
      effectiveHost: _hostOf(source.effectiveBaseUrl),
      detail: 'local hongguo runtime unavailable',
    );
  }

  final maxAttempts = source.maxDomainRetries + 1;
  final outerBudgetSeconds =
      (perRequestTimeout.inSeconds * maxAttempts.clamp(1, 3)) + 5;
  final defaultFilters = <String, String>{
    for (final f in source.discoveryFilters) f.name: f.defaultValue,
  };

  try {
    if (source.supportsAutoLogin && !source.isAuthenticated) {
      final loggedIn = await _autoLoginInMemory(
        source,
        httpClient,
      ).timeout(perRequestTimeout);
      if (!loggedIn && !source.isAuthenticated) {
        sw.stop();
        return _ProbeResult(
          sourceId: source.id,
          sourceName: source.name,
          category: _ProbeCategory.authRequired,
          statusLabel: 'AUTH_REQUIRED',
          itemCount: 0,
          elapsedMs: sw.elapsedMilliseconds,
          effectiveHost: _hostOf(source.effectiveBaseUrl),
          detail: 'auto-login failed',
        );
      }
    }

    final items = await repository
        .getDiscovery(source.id, source.firstPage, defaultFilters)
        .timeout(Duration(seconds: outerBudgetSeconds));
    sw.stop();

    if (items.isEmpty) {
      return _ProbeResult(
        sourceId: source.id,
        sourceName: source.name,
        category: _ProbeCategory.empty,
        statusLabel: 'EMPTY',
        itemCount: 0,
        elapsedMs: sw.elapsedMilliseconds,
        effectiveHost: _hostOf(source.effectiveBaseUrl),
        detail: resolveHostNote('0 items parsed'),
      );
    }

    return _ProbeResult(
      sourceId: source.id,
      sourceName: source.name,
      category: _ProbeCategory.ok,
      statusLabel: 'OK (${items.length} items)',
      itemCount: items.length,
      elapsedMs: sw.elapsedMilliseconds,
      effectiveHost: _hostOf(source.effectiveBaseUrl),
      detail: resolveHostNote(
        'first="${items.first.title}" (${items.first.id})',
      ),
    );
  } on TimeoutException {
    sw.stop();
    return _ProbeResult(
      sourceId: source.id,
      sourceName: source.name,
      category: _ProbeCategory.timeout,
      statusLabel: 'TIMEOUT',
      itemCount: 0,
      elapsedMs: sw.elapsedMilliseconds,
      effectiveHost: _hostOf(source.effectiveBaseUrl),
      detail: resolveHostNote('exceeded ${outerBudgetSeconds}s'),
    );
  } on CloudflareException catch (e) {
    sw.stop();
    return _ProbeResult(
      sourceId: source.id,
      sourceName: source.name,
      category: _ProbeCategory.cfChallenge,
      statusLabel: 'CF_CHALLENGE',
      itemCount: 0,
      elapsedMs: sw.elapsedMilliseconds,
      effectiveHost: _hostOf(source.effectiveBaseUrl),
      detail: resolveHostNote(e.message),
    );
  } on DioException catch (e) {
    sw.stop();
    final status = e.response?.statusCode;

    if (e.error is CloudflareException || _isCloudflareResponse(e.response)) {
      return _ProbeResult(
        sourceId: source.id,
        sourceName: source.name,
        category: _ProbeCategory.cfChallenge,
        statusLabel: 'CF_CHALLENGE',
        itemCount: 0,
        elapsedMs: sw.elapsedMilliseconds,
        effectiveHost: _hostOf(source.effectiveBaseUrl),
        detail: resolveHostNote(
          source.usesWebViewFetch
              ? 'CF / usesWebViewFetch (HTTP ${status ?? '-'})'
              : 'Cloudflare challenge (HTTP ${status ?? '-'})',
        ),
      );
    }

    if (status == 403 && (source.needsCloudflare || source.usesWebViewFetch)) {
      return _ProbeResult(
        sourceId: source.id,
        sourceName: source.name,
        category: _ProbeCategory.cfChallenge,
        statusLabel: 'CF_CHALLENGE',
        itemCount: 0,
        elapsedMs: sw.elapsedMilliseconds,
        effectiveHost: _hostOf(source.effectiveBaseUrl),
        detail: resolveHostNote(
          source.usesWebViewFetch
              ? 'HTTP 403 (WebView JA3 required)'
              : 'HTTP 403 (needsCloudflare)',
        ),
      );
    }

    if (status == 401) {
      return _ProbeResult(
        sourceId: source.id,
        sourceName: source.name,
        category: _ProbeCategory.authRequired,
        statusLabel: 'AUTH_REQUIRED',
        itemCount: 0,
        elapsedMs: sw.elapsedMilliseconds,
        effectiveHost: _hostOf(source.effectiveBaseUrl),
        detail: resolveHostNote('HTTP 401 Unauthorized'),
      );
    }

    final lowerMsg = '${e.message ?? ''} ${e.error ?? ''}'.toLowerCase();
    if (e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.sendTimeout ||
        e.type == DioExceptionType.receiveTimeout ||
        lowerMsg.contains('timed out')) {
      return _ProbeResult(
        sourceId: source.id,
        sourceName: source.name,
        category: _ProbeCategory.timeout,
        statusLabel: 'TIMEOUT',
        itemCount: 0,
        elapsedMs: sw.elapsedMilliseconds,
        effectiveHost: _hostOf(source.effectiveBaseUrl),
        detail: resolveHostNote(e.type.name),
      );
    }

    if (status != null) {
      return _ProbeResult(
        sourceId: source.id,
        sourceName: source.name,
        category: _ProbeCategory.httpError,
        statusLabel: 'HTTP_$status',
        itemCount: 0,
        elapsedMs: sw.elapsedMilliseconds,
        effectiveHost: _hostOf(source.effectiveBaseUrl),
        detail: resolveHostNote('HTTP $status'),
      );
    }

    return _ProbeResult(
      sourceId: source.id,
      sourceName: source.name,
      category: _ProbeCategory.httpError,
      statusLabel: 'HTTP_ERR',
      itemCount: 0,
      elapsedMs: sw.elapsedMilliseconds,
      effectiveHost: _hostOf(source.effectiveBaseUrl),
      detail: resolveHostNote('${e.error ?? e.message ?? e.type.name}'),
    );
  } on UnsupportedError catch (e) {
    sw.stop();
    return _ProbeResult(
      sourceId: source.id,
      sourceName: source.name,
      category: _ProbeCategory.skipped,
      statusLabel: 'SKIPPED',
      itemCount: 0,
      elapsedMs: sw.elapsedMilliseconds,
      effectiveHost: _hostOf(source.effectiveBaseUrl),
      detail: resolveHostNote('${e.message ?? e}'),
    );
  } on FileSystemException catch (e) {
    sw.stop();
    return _ProbeResult(
      sourceId: source.id,
      sourceName: source.name,
      category: _ProbeCategory.skipped,
      statusLabel: 'SKIPPED',
      itemCount: 0,
      elapsedMs: sw.elapsedMilliseconds,
      effectiveHost: _hostOf(source.effectiveBaseUrl),
      detail: resolveHostNote(e.message),
    );
  } on SocketException catch (e) {
    sw.stop();
    final isTimeout = e.message.toLowerCase().contains('timed out');
    return _ProbeResult(
      sourceId: source.id,
      sourceName: source.name,
      category: isTimeout ? _ProbeCategory.timeout : _ProbeCategory.httpError,
      statusLabel: isTimeout ? 'TIMEOUT' : 'HTTP_ERR',
      itemCount: 0,
      elapsedMs: sw.elapsedMilliseconds,
      effectiveHost: _hostOf(source.effectiveBaseUrl),
      detail: resolveHostNote(e.message),
    );
  } on HandshakeException catch (e) {
    sw.stop();
    return _ProbeResult(
      sourceId: source.id,
      sourceName: source.name,
      category: _ProbeCategory.httpError,
      statusLabel: 'HTTP_ERR',
      itemCount: 0,
      elapsedMs: sw.elapsedMilliseconds,
      effectiveHost: _hostOf(source.effectiveBaseUrl),
      detail: resolveHostNote(e.message),
    );
  } on HttpException catch (e) {
    sw.stop();
    final statusMatch = RegExp(r'\b([1-5]\d{2})\b').firstMatch(e.message);
    final code = statusMatch != null ? int.tryParse(statusMatch.group(1)!) : null;
    if (code == 401) {
      return _ProbeResult(
        sourceId: source.id,
        sourceName: source.name,
        category: _ProbeCategory.authRequired,
        statusLabel: 'AUTH_REQUIRED',
        itemCount: 0,
        elapsedMs: sw.elapsedMilliseconds,
        effectiveHost: _hostOf(source.effectiveBaseUrl),
        detail: resolveHostNote(e.message),
      );
    }
    return _ProbeResult(
      sourceId: source.id,
      sourceName: source.name,
      category: _ProbeCategory.httpError,
      statusLabel: code != null ? 'HTTP_$code' : 'HTTP_ERR',
      itemCount: 0,
      elapsedMs: sw.elapsedMilliseconds,
      effectiveHost: _hostOf(source.effectiveBaseUrl),
      detail: resolveHostNote(e.message),
    );
  } catch (e) {
    sw.stop();
    return _ProbeResult(
      sourceId: source.id,
      sourceName: source.name,
      category: _ProbeCategory.parseError,
      statusLabel: 'PARSE_ERR',
      itemCount: 0,
      elapsedMs: sw.elapsedMilliseconds,
      effectiveHost: _hostOf(source.effectiveBaseUrl),
      detail: resolveHostNote('$e'),
    );
  }
}

Future<List<_ProbeResult>> _runPool(
  List<MangaSource> sources, {
  required int concurrency,
  required Future<_ProbeResult> Function(MangaSource source, int idx, int total)
      probe,
}) async {
  if (sources.isEmpty) return const [];
  final results = List<_ProbeResult?>.filled(sources.length, null);
  var cursor = 0;
  final workers = concurrency.clamp(1, sources.length);

  Future<void> workerLoop() async {
    while (true) {
      final index = cursor;
      if (index >= sources.length) return;
      cursor++;
      final result = await probe(sources[index], index + 1, sources.length);
      results[index] = result;
    }
  }

  await Future.wait(List.generate(workers, (_) => workerLoop()));
  return results.cast<_ProbeResult>();
}

void _printSummaryReport({
  required List<_ProbeResult> results,
  required String normalizedProxy,
  required int totalElapsedMs,
  required int skippedDisabledCount,
  required List<String> unknownSourceIds,
}) {
  print('\n================ 数据源连通性巡检汇总报告 ================');
  print(
    '代理模式: ${normalizedProxy.isEmpty ? "DIRECT (直连)" : "PROXY $normalizedProxy"} '
    '| 并发: ${_concurrency.clamp(1, 32)} '
    '| 单次超时: ${_timeoutSec}s '
    '| 总耗时: ${(totalElapsedMs / 1000).toStringAsFixed(2)}s',
  );
  if (skippedDisabledCount > 0) {
    print('已忽略内置禁用源: $skippedDisabledCount 个（可传 --dart-define=INCLUDE_DISABLED=true 纳入探测）');
  }
  if (unknownSourceIds.isNotEmpty) {
    print('未匹配到注册源 ID: ${unknownSourceIds.join(", ")}');
  }
  print('');

  if (results.isEmpty) {
    print('（本次没有待探测的数据源）');
    print('==========================================================\n');
    return;
  }

  int maxLen(Iterable<String> values, int minWidth) {
    var m = minWidth;
    for (final v in values) {
      if (v.length > m) m = v.length;
    }
    return m;
  }

  final idWidth = maxLen(results.map((r) => r.sourceId), 4);
  final statusWidth = maxLen(results.map((r) => r.statusLabel), 14);
  final timeWidth = maxLen(results.map((r) => '${r.elapsedMs}ms'), 6);
  final hostWidth = maxLen(results.map((r) => r.effectiveHost), 14);

  print(
    '| ${'ID'.padRight(idWidth)} '
    '| ${'Status'.padRight(statusWidth)} '
    '| ${'Time'.padLeft(timeWidth)} '
    '| ${'Effective Host'.padRight(hostWidth)} '
    '| Name / Detail |',
  );
  print(
    '| ${'-' * idWidth} '
    '| ${'-' * statusWidth} '
    '| ${'-' * (timeWidth - 1)}: '
    '| ${'-' * hostWidth} '
    '| --- |',
  );

  for (final r in results) {
    final timeStr = '${r.elapsedMs}ms'.padLeft(timeWidth);
    print(
      '| ${r.sourceId.padRight(idWidth)} '
      '| ${r.statusLabel.padRight(statusWidth)} '
      '| $timeStr '
      '| ${r.effectiveHost.padRight(hostWidth)} '
      '| ${r.sourceName} — ${r.detail} |',
    );
  }

  int countOf(_ProbeCategory cat) =>
      results.where((r) => r.category == cat).length;

  final okCount = countOf(_ProbeCategory.ok);
  final emptyCount = countOf(_ProbeCategory.empty);
  final cfCount = countOf(_ProbeCategory.cfChallenge);
  final authCount = countOf(_ProbeCategory.authRequired);
  final skippedCount = countOf(_ProbeCategory.skipped);
  final timeoutCount = countOf(_ProbeCategory.timeout);
  final httpErrCount = countOf(_ProbeCategory.httpError);
  final parseErrCount = countOf(_ProbeCategory.parseError);

  print('');
  print(
    '状态统计 (共 ${results.length} 源): '
    'OK=$okCount | '
    'EMPTY=$emptyCount | '
    'CF_CHALLENGE=$cfCount | '
    'AUTH_REQUIRED=$authCount | '
    'SKIPPED=$skippedCount | '
    'TIMEOUT=$timeoutCount | '
    'HTTP_ERR=$httpErrCount | '
    'PARSE_ERR=$parseErrCount',
  );
  print('==========================================================\n');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SourceNetworkRouter networkRouter;
  late MyHttpOverrides httpOverrides;
  late SourceRegistry registry;
  late HttpClient httpClient;
  late MangaRepository repository;
  late DebugPrintCallback originalDebugPrint;
  HttpOverrides? previousHttpOverrides;

  final normalizedProxy = SourceNetworkConfig.normalizeProxyAddress(_rawProxy);
  final requestTimeout = Duration(seconds: _timeoutSec.clamp(1, 120));

  setUpAll(() async {
    originalDebugPrint = debugPrint;
    if (!_verbose) {
      debugPrint = (String? message, {int? wrapWidth}) {};
    }

    previousHttpOverrides = HttpOverrides.current;

    await getIt.reset();
    networkRouter = SourceNetworkRouter();
    getIt.registerSingleton<SourceNetworkRouter>(networkRouter);

    // 复用主工程 configureDependencies() 获取完整 SourceRegistry，
    // 随后将 HttpClient / MangaRepository 替换为纯测试环境零原生插件依赖实例
    // （避免触发 flutter_inappwebview / ONNX / SecureStore 平台通道）。
    configureDependencies();

    registry = getIt<SourceRegistry>();
    registry.setAdultUnlocked(true);

    networkRouter.update(
      globalProxyEnabled: normalizedProxy.isNotEmpty,
      globalProxyAddress: normalizedProxy,
      sources: registry.all,
      configs: const {},
    );

    httpOverrides = MyHttpOverrides(router: networkRouter);
    HttpOverrides.global = httpOverrides;

    final dio = Dio(
      BaseOptions(
        connectTimeout: requestTimeout,
        receiveTimeout: requestTimeout,
        sendTimeout: requestTimeout,
      ),
    );
    httpClient = HttpClient(dio: dio);
    if (_verbose) {
      httpClient.addInterceptor(SourceInterceptor());
    }
    httpClient.addInterceptor(CloudflareDetectorInterceptor());

    if (getIt.isRegistered<HttpClient>()) {
      await getIt.unregister<HttpClient>();
    }
    getIt.registerSingleton<HttpClient>(httpClient);

    repository = MangaRepositoryImpl(
      httpClient: httpClient,
      sourceRegistry: registry,
      reauthenticate: (source) => _autoLoginInMemory(source, httpClient),
    );
    if (getIt.isRegistered<MangaRepository>()) {
      await getIt.unregister<MangaRepository>();
    }
    getIt.registerSingleton<MangaRepository>(repository);
  });

  tearDownAll(() async {
    debugPrint = originalDebugPrint;
    HttpOverrides.global = previousHttpOverrides;
    await getIt.reset();
  });

  test(
    'check_all_sources connectivity report',
    timeout: const Timeout(Duration(minutes: 10)),
    () async {
      // 确保 flutter_test 在进入 test body 后未重新覆盖 HttpOverrides.global
      HttpOverrides.global = httpOverrides;

      final requestedIds = _rawSources
          .split(',')
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList(growable: false);

      final targetSources = <MangaSource>[];
      final unknownSourceIds = <String>[];
      var skippedDisabledCount = 0;

      if (requestedIds.isNotEmpty) {
        for (final id in requestedIds) {
          final source = registry.get(id);
          if (source == null) {
            unknownSourceIds.add(id);
          } else {
            targetSources.add(source);
          }
        }
      } else if (_includeDisabled) {
        targetSources.addAll(registry.all);
      } else {
        for (final source in registry.all) {
          if (source.disabled) {
            skippedDisabledCount++;
          } else {
            targetSources.add(source);
          }
        }
      }

      print(
        '\n[check_all_sources] 开始巡检 ${targetSources.length} 个数据源 '
        '(PROXY=${normalizedProxy.isEmpty ? "DIRECT" : normalizedProxy}, '
        'CONCURRENCY=${_concurrency.clamp(1, 32)}, TIMEOUT_SEC=${requestTimeout.inSeconds}s)...',
      );

      final totalWatch = Stopwatch()..start();
      final results = await _runPool(
        targetSources,
        concurrency: _concurrency.clamp(1, 32),
        probe: (source, idx, total) async {
          final res = await _probeSingleSource(
            source: source,
            repository: repository,
            httpClient: httpClient,
            perRequestTimeout: requestTimeout,
          );
          print(
            '  [$idx/$total] ${res.sourceId.padRight(12)} -> '
            '${res.statusLabel.padRight(18)} (${res.elapsedMs}ms) [${res.effectiveHost}]',
          );
          return res;
        },
      );
      totalWatch.stop();

      _printSummaryReport(
        results: results,
        normalizedProxy: normalizedProxy,
        totalElapsedMs: totalWatch.elapsedMilliseconds,
        skippedDisabledCount: skippedDisabledCount,
        unknownSourceIds: unknownSourceIds,
      );

      if (_strictMode) {
        final failures = results.where((r) => r.isStrictFailure).toList();
        expect(
          failures,
          isEmpty,
          reason: 'STRICT 模式下存在异常数据源: '
              '${failures.map((f) => '${f.sourceId}(${f.statusLabel})').join(', ')}',
        );
      }
    },
  );
}
