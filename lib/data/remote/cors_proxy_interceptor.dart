import 'package:comic_reader/data/remote/source_network_router.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

/// Interceptor that routes requests through a CORS proxy when running on web.
///
/// On native platforms (iOS/Android/macOS), this interceptor does nothing.
/// On web, it prepends a proxy URL to bypass CORS restrictions.
///
/// Forbidden headers (User-Agent, Host, etc.) are moved to X-Proxy-* headers
/// so the CORS proxy can restore them before forwarding the request.
class CorsProxyInterceptor extends Interceptor {
  /// The CORS proxy base URL.
  /// Default uses a local proxy at localhost:9090.
  final String proxyBaseUrl;

  /// Whether to treat this run as "web" for the purposes of proxy routing.
  /// Defaults to the real [kIsWeb] compile-time constant so production
  /// behavior is unchanged; tests can override this to exercise the web
  /// code path from a non-web (VM) test environment.
  final bool isWeb;

  /// Optional per-source network policy router used to attach explicit
  /// `X-Proxy-Target-Policy` headers on web requests.
  final SourceNetworkRouter? router;

  CorsProxyInterceptor({
    this.proxyBaseUrl = 'http://localhost:9090/',
    this.isWeb = kIsWeb,
    this.router,
  });

  /// Headers that browsers refuse to set on XMLHttpRequest/fetch.
  /// We move these to X-Proxy-* so the proxy can restore them.
  static const _forbiddenHeaders = {
    'user-agent',
    'host',
    'origin',
    'referer',
    'cookie',
    'connection',
    'content-length',
    'accept-encoding',
  };

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    if (isWeb) {
      final originalUri = options.uri;
      // Build the full original URL including query parameters
      final originalUrl = originalUri.toString();

      // Replace path with proxied URL and clear queryParameters
      // (they are already encoded in originalUrl)
      options.path = '$proxyBaseUrl$originalUrl';
      options.queryParameters = {};
      options.baseUrl = '';

      // Move forbidden headers to X-Proxy-* so the proxy can restore them.
      final toRemove = <String>[];
      final toAdd = <String, dynamic>{};
      for (final entry in options.headers.entries) {
        if (_forbiddenHeaders.contains(entry.key.toLowerCase())) {
          toRemove.add(entry.key);
          // Preserve important headers via X-Proxy-* prefix
          if (entry.key.toLowerCase() == 'user-agent') {
            toAdd['X-Proxy-User-Agent'] = entry.value;
          } else if (entry.key.toLowerCase() == 'referer') {
            toAdd['X-Proxy-Referer'] = entry.value;
          } else if (entry.key.toLowerCase() == 'cookie') {
            toAdd['X-Proxy-Cookie'] = entry.value;
          }
        }
      }

      final rawSourceId = options.extra['sourceId'];
      final resolution = router?.resolveExplicit(
        sourceId: rawSourceId is String ? rawSourceId : null,
        host: originalUri.host,
      );
      if (resolution != null) {
        toAdd['X-Proxy-Target-Policy'] = resolution.toWebPolicyValue();
      }

      for (final key in toRemove) {
        options.headers.remove(key);
      }
      options.headers.addAll(toAdd);
    }
    handler.next(options);
  }
}
