import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/remote/http_client.dart';
import 'package:comic_reader/data/remote/cloudflare_interceptor.dart';
import 'package:comic_reader/data/sources/manga_source.dart';
import 'package:comic_reader/data/sources/wu55comic.dart';
import 'package:comic_reader/domain/entities/entities.dart';

/// Handles header merging, Cloudflare preflight checks, and domain
/// fallback/discovery retries for outgoing requests (was three private
/// methods on `MangaRepositoryImpl`).
class FetchPipeline {
  final HttpClient _httpClient;

  /// 支持自动登录的源遇到 401 时调用，返回是否重新登录成功。
  final Future<bool> Function(MangaSource source)? _reauthenticate;

  FetchPipeline(this._httpClient, {Future<bool> Function(MangaSource)? reauthenticate})
      : _reauthenticate = reauthenticate;

  /// Merge source auth headers (cookies from CF bypass) into config
  /// and inject source metadata into extras for interceptors.
  FetchConfig mergeHeaders(FetchConfig config, MangaSource source) {
    final extra = <String, dynamic>{
      'sourceId': source.id,
      'needsCloudflare': source.needsCloudflare,
      if (source.usesWebViewFetch && source.cloudflareUrl != null) ...{
        'useWebViewFetch': true,
        'cloudflareUrl': source.cloudflareUrl,
      },
      ...?config.extra,
    };
    final headers = <String, String>{
      ...?source.defaultHeaders,
      ...?config.headers,
      ...source.extraHeaders,
    };
    return config.copyWith(headers: headers, extra: extra);
  }

  /// Preflight check: HEAD-request the first image to detect CF on image CDN.
  /// Throws [CloudflareException] so the UI can prompt CF verification.
  Future<void> preflightImageCf(MangaSource source, ChapterImage image) async {
    try {
      final preflightConfig = FetchConfig(
        url: image.url,
        headers: {
          ...?source.defaultHeaders,
          ...source.extraHeaders,
        },
        responseType: ResponseType.plain,
      );
      final merged = mergeHeaders(preflightConfig, source);
      await _httpClient.execute(merged);
      // If we get here, image CDN is accessible — no CF block.
    } on DioException catch (e) {
      // If the interceptor already converted it to CloudflareException, rethrow
      if (e.error is CloudflareException) rethrow;
      // Manual detection for 403 without interceptor catching it
      if (_isCloudflareChallenge403(e.response)) {
        throw DioException(
          requestOptions: e.requestOptions,
          response: e.response,
          type: DioExceptionType.unknown,
          error: CloudflareException(
            sourceId: source.id,
            url: source.cloudflareUrl ?? image.url,
          ),
        );
      }
      // Non-CF error — don't block chapter loading
      debugPrint('[_preflightImageCf] Non-CF error: $e');
    } catch (e) {
      // Any non-Dio error (e.g. WebView-fetch StateError) must not crash the
      // reader. The preflight is best-effort CF detection only.
      debugPrint('[_preflightImageCf] Unexpected error (ignored): $e');
    }
  }

  /// Execute a request with automatic fallback domain rotation for any
  /// multi-domain [MangaSource] (`maxDomainRetries > 0`) and dynamic publisher
  /// domain discovery for [Wu55Comic].
  ///
  /// 支持自动登录的源（如哔咔）返回 401 时，说明本地缓存的 token 已过期：
  /// 重新登录后用新 token 重建请求并重试一次。
  Future<Response> executeWithFallback(
    FetchConfig config,
    MangaSource source,
    FetchConfig Function() rebuildConfig,
  ) async {
    final reauthenticate = _reauthenticate;
    if (reauthenticate == null || !source.supportsAutoLogin) {
      return _executeWithFallback(config, source, rebuildConfig);
    }
    try {
      return await _executeWithFallback(config, source, rebuildConfig);
    } on DioException catch (e) {
      if (e.response?.statusCode != 401) rethrow;
      debugPrint('[auth] ${source.id} 返回 401，尝试重新登录后重试');
      if (!await reauthenticate(source)) rethrow;
      return _executeWithFallback(
        mergeHeaders(rebuildConfig(), source), source, rebuildConfig,
      );
    }
  }

  Future<Response> _executeWithFallback(
    FetchConfig config,
    MangaSource source,
    FetchConfig Function() rebuildConfig,
  ) async {
    // For Wu55Comic: try execute, on failure attempt domain discovery + retry
    // (skip discovery when user explicitly pinned customBaseUrl or hit CF challenge)
    if (source is Wu55Comic) {
      if (source.customBaseUrl != null) {
        return _httpClient.execute(config);
      }
      try {
        return await _httpClient.execute(config);
      } catch (e) {
        if (e is DioException && _isCloudflareError(e)) {
          rethrow;
        }
        debugPrint('[Wu55] Request failed: $e, trying domain discovery...');
        try {
          final discoveryConfig = source.prepareDomainDiscoveryFetch();
          final discoveryResponse = await _httpClient.execute(discoveryConfig);
          final changed = source.parseDomainDiscovery(discoveryResponse.data);
          if (changed) {
            debugPrint('[Wu55] Domain updated to: ${source.baseUrl}');
            final newConfig = rebuildConfig();
            return await _httpClient.execute(mergeHeaders(newConfig, source));
          }
        } catch (de) {
          debugPrint('[Wu55] Domain discovery also failed: $de');
        }
        rethrow;
      }
    }

    final maxRetries = source.maxDomainRetries;
    if (maxRetries <= 0) {
      return _httpClient.execute(config);
    }

    for (int attempt = 0; attempt <= maxRetries; attempt++) {
      try {
        final effectiveConfig =
            attempt == 0 ? config : mergeHeaders(rebuildConfig(), source);
        return await _httpClient.execute(effectiveConfig);
      } on DioException catch (e) {
        if (!_shouldSwitchDomain(e)) {
          rethrow;
        }
        debugPrint(
          '[Domain Fallback] ${source.id} (${source.effectiveBaseUrl}) failed '
          'with ${e.response?.statusCode ?? e.type}, switching to next domain...',
        );
        source.switchToNextDomain();
        if (attempt == maxRetries) {
          rethrow;
        }
      }
    }

    throw StateError('Unreachable domain fallback exit for ${source.id}');
  }

  bool _isCloudflareChallenge403(Response? response) {
    if (response == null || response.statusCode != 403) return false;
    final cfMitigated =
        response.headers.value('cf-mitigated')?.toLowerCase() ?? '';
    if (cfMitigated.contains('challenge')) {
      return true;
    }
    final body = (response.data?.toString() ?? '').toLowerCase();
    return body.contains('cloudflare') ||
        body.contains('cf_chl_opt') ||
        body.contains('cf-browser-verification') ||
        body.contains('challenges.cloudflare.com') ||
        body.contains('just a moment...');
  }

  bool _isCloudflareError(DioException e) {
    return e.error is CloudflareException ||
        _isCloudflareChallenge403(e.response);
  }

  bool _shouldSwitchDomain(DioException e) {
    if (_isCloudflareError(e)) {
      return false;
    }
    if (e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.sendTimeout ||
        e.type == DioExceptionType.receiveTimeout ||
        e.type == DioExceptionType.connectionError) {
      return true;
    }
    if (e.type == DioExceptionType.unknown &&
        (e.response == null || (e.response!.statusCode ?? 0) < 400)) {
      return true;
    }
    final statusCode = e.response?.statusCode;
    if (statusCode == 403) {
      return true;
    }
    if (statusCode == 502 ||
        statusCode == 503 ||
        statusCode == 504 ||
        (statusCode != null && statusCode >= 520 && statusCode <= 526)) {
      return true;
    }
    return false;
  }
}
