import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'webview_fetcher.dart';

/// Native [WebViewFetcher] backed by a headless InAppWebView per source.
///
/// The webview navigates to the source's Cloudflare URL once so the CF
/// challenge is solved with the real WebKit/Chromium TLS fingerprint. All
/// subsequent requests are issued from inside that page via `fetch()`, so they
/// reuse the same fingerprint, cookies, and origin — bypassing the Dio/JA3
/// mismatch that causes 403s.
class _NativeWebViewFetcher implements WebViewFetcher {
  final Map<String, _SourceWebView> _instances = {};

  @override
  bool get isSupported => true;

  _SourceWebView _instanceFor(String sourceId) {
    return _instances.putIfAbsent(sourceId, () => _SourceWebView(sourceId));
  }

  @override
  Future<void> warmUp({
    required String sourceId,
    required String cloudflareUrl,
    String? userAgent,
  }) async {
    final wv = _instanceFor(sourceId);
    await wv.ensureReady(cloudflareUrl, userAgent);
  }

  @override
  Future<WebViewFetchResult> fetch({
    required String sourceId,
    required String cloudflareUrl,
    required String url,
    String method = 'GET',
    Map<String, String>? headers,
    String? body,
    String? userAgent,
    bool binary = false,
    bool renderMode = false,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final wv = _instanceFor(sourceId);
    await wv.ensureReady(cloudflareUrl, userAgent);
    try {
      return renderMode
          ? await wv.fetchRendered(url: url, timeout: timeout)
          : await wv.fetch(
              url: url,
              method: method,
              headers: headers,
              body: body,
              binary: binary,
              timeout: timeout,
            );
    } catch (e) {
      // A stale/evicted page context makes the in-page fetch() hang until it
      // aborts (AbortError) or the controller rejects. Rebuild the session
      // once and retry so transient WebView invalidation self-heals.
      debugPrint('[WVFetch] $sourceId fetch failed ($e) '
          '${await wv.describePage()}; rebuilding + retrying');
      wv.invalidate();
      await wv.ensureReady(cloudflareUrl, userAgent);
      return renderMode
          ? wv.fetchRendered(url: url, timeout: timeout)
          : wv.fetch(
              url: url,
              method: method,
              headers: headers,
              body: body,
              binary: binary,
              timeout: timeout,
            );
    }
  }

  @override
  Future<void> dispose() async {
    for (final wv in _instances.values) {
      await wv.dispose();
    }
    _instances.clear();
  }
}

/// A single headless webview bound to one source, kept alive for reuse.
class _SourceWebView {
  final String sourceId;

  _SourceWebView(this.sourceId);

  HeadlessInAppWebView? _headless;
  InAppWebViewController? _controller;
  String? _navigatedUrl;
  bool _disposed = false;

  /// Most recent JS-bridge error swallowed while polling. Polling loops retry
  /// every few hundred ms, so logging each failure would flood the console;
  /// instead the last one is attached to the single timeout log line.
  Object? _lastBridgeError;

  String get _bridgeErrorSuffix =>
      _lastBridgeError == null ? '' : ' (lastBridgeError=$_lastBridgeError)';

  /// Force the next [ensureReady] to rebuild the headless webview by clearing
  /// the cached navigation state. Used to recover from a stale page context.
  void invalidate() {
    _navigatedUrl = null;
  }

  /// Ensure the webview is running and has finished loading [cloudflareUrl].
  Future<void> ensureReady(String cloudflareUrl, String? userAgent) async {
    if (_disposed) {
      throw StateError('WebViewFetcher for $sourceId already disposed');
    }
    if (_controller != null && _navigatedUrl == cloudflareUrl) {
      // Already navigated to the CF origin; assume session is warm.
      return;
    }

    // (Re)create the headless webview.
    await _teardown();

    final completer = Completer<void>();
    _navigatedUrl = cloudflareUrl;

    final headless = HeadlessInAppWebView(
      initialUrlRequest: URLRequest(url: WebUri(cloudflareUrl)),
      initialSettings: InAppWebViewSettings(
        userAgent: userAgent,
        javaScriptEnabled: true,
        domStorageEnabled: true,
        databaseEnabled: true,
        cacheEnabled: true,
        sharedCookiesEnabled: true,
        thirdPartyCookiesEnabled: true,
        clearCache: false,
        incognito: false,
      ),
      onWebViewCreated: (controller) {
        _controller = controller;
      },
      onLoadStop: (controller, url) {
        if (!completer.isCompleted) {
          completer.complete();
        }
      },
      onReceivedError: (controller, request, error) {
        if (!completer.isCompleted) {
          // Do not fail hard on subresource errors; the page may still be
          // usable for fetch(). Complete so we can proceed.
          completer.complete();
        }
      },
      onReceivedServerTrustAuthRequest: (controller, challenge) async {
        return ServerTrustAuthResponse(
          action: ServerTrustAuthResponseAction.PROCEED,
        );
      },
    );

    _headless = headless;
    final navSw = Stopwatch()..start();
    await headless.run();

    // Wait for the page context to become usable AND past any Cloudflare
    // challenge.
    //
    // We do NOT rely solely on onLoadStop: on macOS WKWebView a SPA like
    // mangadex.org (long-lived connections, background fetches, CF challenge)
    // often never fires onLoadStop, so waiting for it alone burns the full
    // timeout every time even though the DOM/JS context is ready within a
    // couple of seconds. Instead we race onLoadStop against a poll of
    // document.readyState and proceed as soon as either signals readiness.
    //
    // But readyState alone is a trap for Cloudflare-protected origins: the CF
    // "Just a moment..." interstitial is itself a fully-loaded HTML document
    // (readyState == 'complete') that only THEN runs its JS challenge and
    // redirects to the real page. Firing fetch() from that interstitial
    // context fails with "TypeError: Load failed" on WebKit. So once the DOM
    // is ready we keep polling until the page is no longer a CF challenge page
    // (detected via document.title) before declaring the session warm.
    const maxWait = Duration(seconds: 20);
    const pollInterval = Duration(milliseconds: 250);
    var domReady = false;
    var pastChallenge = false;
    _lastBridgeError = null;
    while (navSw.elapsed < maxWait) {
      final controller = _controller;
      if (!domReady) {
        if (completer.isCompleted) {
          domReady = true;
        } else if (controller != null) {
          try {
            final state = await controller.evaluateJavascript(
              source: 'document.readyState',
            );
            if (state == 'interactive' || state == 'complete') {
              domReady = true;
            }
          } catch (e) {
            // Controller not ready yet or transient bridge error; keep polling.
            _lastBridgeError = e;
          }
        }
      }
      if (domReady && controller != null) {
        if (await _isPastCloudflareChallenge(controller)) {
          pastChallenge = true;
          break;
        }
      }
      await Future<void>.delayed(pollInterval);
    }

    if (pastChallenge) {
      debugPrint(
        '[WVFetch] $sourceId warm-up ready in ${navSw.elapsedMilliseconds}ms'
        ' ${await describePage()}',
      );
    } else if (domReady) {
      debugPrint(
        '[WVFetch] $sourceId warm-up DOM ready but still on Cloudflare '
        'challenge after ${navSw.elapsedMilliseconds}ms, proceeding anyway'
        '$_bridgeErrorSuffix',
      );
    } else {
      debugPrint(
        '[WVFetch] $sourceId warm-up not ready after '
        '${navSw.elapsedMilliseconds}ms, proceeding anyway$_bridgeErrorSuffix',
      );
    }

    // Give Cloudflare's JS challenge a brief moment to settle after load.
    await Future<void>.delayed(const Duration(milliseconds: 800));
  }

  /// 当前页面的标题 / 实际地址 / UA，用于排查「预热成功但 fetch 失败」：
  /// 例如落在了非 CF 标题的拦截页，或被重定向到了别的域名。
  Future<String> describePage() async {
    final controller = _controller;
    if (controller == null) return '(no page)';
    try {
      final info = await controller.evaluateJavascript(
        source: 'JSON.stringify({title: document.title, href: location.href, '
            'ua: navigator.userAgent, body: (document.body ? '
            'document.body.innerText : "").slice(0, 160)})',
      );
      return 'page=$info';
    } catch (e) {
      return '(describePage failed: $e)';
    }
  }

  /// Cloudflare interstitial page titles across languages/variants. When the
  /// page still shows one of these, the JS challenge has not resolved yet and
  /// any in-page `fetch()` will fail at the network layer.
  static const List<String> _cfChallengeTitles = [
    'just a moment',
    'attention required',
    'checking your browser',
    'please wait',
    'один момент',
    '請稍候',
    '请稍候',
    '잠시만 기다',
    'einen moment',
    'un momento',
    'un instant',
  ];

  /// Returns true when the current page is NOT a Cloudflare challenge page.
  /// Uses document.title (cheap, works even when the DOM is otherwise empty).
  Future<bool> _isPastCloudflareChallenge(
    InAppWebViewController controller,
  ) async {
    try {
      final title = await controller.evaluateJavascript(
        source: 'document.title',
      );
      if (title == null) return false;
      final lower = title.toString().toLowerCase().trim();
      if (lower.isEmpty) {
        // A blank title early in the CF challenge; treat as not-yet-ready.
        return false;
      }
      for (final marker in _cfChallengeTitles) {
        if (lower.contains(marker)) return false;
      }
      return true;
    } catch (e) {
      // Bridge hiccup; err on the side of not-ready so we keep polling.
      _lastBridgeError = e;
      return false;
    }
  }

  Future<WebViewFetchResult> fetch({
    required String url,
    required String method,
    Map<String, String>? headers,
    String? body,
    required bool binary,
    required Duration timeout,
  }) async {
    final controller = _controller;
    if (controller == null) {
      throw StateError('WebView for $sourceId not ready');
    }

    final navigated = _navigatedUrl;
    if (navigated != null) {
      try {
        final origin = await controller.evaluateJavascript(
          source: 'location.origin',
        );
        if (origin is String) {
          final rewritten = rewriteToPageOrigin(url, navigated, origin);
          if (rewritten != url) {
            debugPrint('[WVFetch] $sourceId 页面已跳转到 $origin，'
                '请求改写为 $rewritten');
            url = rewritten;
          }
        }
      } catch (e) {
        _lastBridgeError = e;
      }
    }

    // JS runs fetch() in the page origin. For binary we read an ArrayBuffer and
    // base64-encode it; for text we read response.text(). Returns a plain
    // object so callAsyncJavaScript can serialize it.
    //
    // Forbidden request headers (User-Agent, Referer, Cookie, Host, ...) must
    // be stripped: the browser sets them itself from the page context, and on
    // WebKit attempting to set them can make fetch() reject/hang. Cookies flow
    // via credentials:'include'.
    const functionBody = r'''
      const FORBIDDEN = new Set([
        'user-agent','referer','cookie','host','origin','connection',
        'content-length','accept-encoding','accept-charset','date',
        'sec-fetch-dest','sec-fetch-mode','sec-fetch-site',
      ]);
      const safeHeaders = {};
      const src = headers || {};
      for (const k of Object.keys(src)) {
        if (!FORBIDDEN.has(k.toLowerCase())) safeHeaders[k] = src[k];
      }
      const controller = new AbortController();
      const ms = (typeof timeoutMs === 'number' && timeoutMs > 0) ? timeoutMs : 30000;
      const timer = setTimeout(() => controller.abort(), ms);
      // 带凭据的跨域请求不接受 `Access-Control-Allow-Origin: *`（图片 CDN
      // 常见），WebKit 会直接报 "Load failed"。只有同源请求才带 cookie。
      let credentials = 'include';
      try {
        if (new URL(url, location.href).origin !== location.origin) {
          credentials = 'omit';
        }
      } catch (_) {}
      try {
        const resp = await fetch(url, {
          method: method,
          headers: safeHeaders,
          body: (method === 'GET' || method === 'HEAD') ? undefined : (body || undefined),
          credentials: credentials,
          redirect: 'follow',
          signal: controller.signal,
        });
        const status = resp.status;
        const contentType = resp.headers.get('content-type') || '';
        if (binary) {
          const buf = await resp.arrayBuffer();
          let binaryStr = '';
          const bytesArr = new Uint8Array(buf);
          const chunk = 0x8000;
          for (let i = 0; i < bytesArr.length; i += chunk) {
            binaryStr += String.fromCharCode.apply(
              null, bytesArr.subarray(i, i + chunk));
          }
          const b64 = btoa(binaryStr);
          return { status: status, contentType: contentType, base64: b64 };
        } else {
          const text = await resp.text();
          return { status: status, contentType: contentType, text: text };
        }
      } catch (e) {
        return { status: 0, error: String(e) };
      } finally {
        clearTimeout(timer);
      }
    ''';

    final result = await controller.callAsyncJavaScript(
      functionBody: functionBody,
      arguments: <String, dynamic>{
        'url': url,
        'method': method,
        'headers': headers ?? <String, String>{},
        'body': body,
        'binary': binary,
        'timeoutMs': timeout.inMilliseconds,
      },
    );

    if (result == null) {
      throw StateError('WebView fetch returned null for $url');
    }
    if (result.error != null) {
      throw StateError('WebView fetch JS error for $url: ${result.error}');
    }

    final value = result.value;
    if (value is! Map) {
      throw StateError('WebView fetch unexpected result type for $url');
    }
    final map = Map<String, dynamic>.from(value);
    final jsError = map['error'];
    if (jsError != null) {
      throw StateError('WebView fetch failed for $url: $jsError');
    }

    final status = (map['status'] as num?)?.toInt() ?? 0;
    final contentType = map['contentType'] as String?;

    if (binary) {
      final b64 = map['base64'] as String? ?? '';
      final bytes = b64.isEmpty ? <int>[] : base64.decode(b64);
      return WebViewFetchResult(
        statusCode: status,
        bytes: bytes,
        contentType: contentType,
      );
    } else {
      final text = map['text'] as String? ?? '';
      return WebViewFetchResult(
        statusCode: status,
        body: text,
        contentType: contentType,
      );
    }
  }

  /// Navigate the top-level document to [url] and return the rendered HTML.
  ///
  /// Some Cloudflare deployments re-challenge in-page `fetch()` requests even
  /// from a page context that already passed the challenge (WebKit-specific),
  /// so `fetch()` returns 403 / "TypeError: Load failed". Loading [url] as a
  /// real top-level navigation lets Cloudflare treat it as a legitimate page
  /// load; once the challenge resolves we read `document.documentElement`
  /// outerHTML — the same HTML Dio would have received — and hand it back to
  /// the source's `parse*` methods unchanged.
  Future<WebViewFetchResult> fetchRendered({
    required String url,
    required Duration timeout,
  }) async {
    final controller = _controller;
    if (controller == null) {
      throw StateError('WebView for $sourceId not ready');
    }

    // A fresh top-level navigation invalidates the warm session, so drop the
    // cached CF origin — the next ensureReady will rebuild from cloudflareUrl.
    _navigatedUrl = null;

    await controller.loadUrl(urlRequest: URLRequest(url: WebUri(url)));

    // Poll until the document has loaded real content past any CF challenge.
    final maxWait = timeout.inMilliseconds > 0
        ? timeout
        : const Duration(seconds: 30);
    const pollInterval = Duration(milliseconds: 300);
    final sw = Stopwatch()..start();
    var ready = false;
    _lastBridgeError = null;
    while (sw.elapsed < maxWait) {
      await Future<void>.delayed(pollInterval);
      String? state;
      try {
        state = (await controller.evaluateJavascript(
          source: 'document.readyState',
        ))
            ?.toString();
      } catch (e) {
        _lastBridgeError = e;
        state = null;
      }
      final domReady = state == 'interactive' || state == 'complete';
      if (domReady && await _isPastCloudflareChallenge(controller)) {
        ready = true;
        break;
      }
    }

    if (!ready) {
      debugPrint(
        '[WVFetch] $sourceId render still on Cloudflare challenge after '
        '${sw.elapsedMilliseconds}ms, returning current HTML'
        '$_bridgeErrorSuffix',
      );
    }

    // Let late scripts (e.g. lazy content) settle briefly.
    await Future<void>.delayed(const Duration(milliseconds: 400));

    String html = '';
    try {
      final raw = await controller.evaluateJavascript(
        source: 'document.documentElement.outerHTML',
      );
      html = raw?.toString() ?? '';
    } catch (e) {
      throw StateError('WebView render failed to read HTML for $url: $e');
    }

    if (sourceId == 'mangago') {
      debugPrint('[WVFetch] $sourceId render result target=$url ready=$ready '
          'elapsed=${sw.elapsedMilliseconds}ms htmlLength=${html.length} '
          '${await describePage()}');
    }

    return WebViewFetchResult(
      statusCode: ready ? 200 : 403,
      body: html,
      contentType: 'text/html',
    );
  }

  Future<void> _teardown() async {
    final headless = _headless;
    _controller = null;
    _headless = null;
    if (headless != null) {
      try {
        await headless.dispose();
      } catch (e) {
        debugPrint('[WebViewFetcher] Failed to dispose headless webview: $e');
      }
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    await _teardown();
  }
}

WebViewFetcher createWebViewFetcher() => _NativeWebViewFetcher();

/// 站点把 [cloudflareUrl] 重定向到了另一个域名（如 wu55 的
/// `.website` → `.world`）时，页面运行在新域名下；再从页面内 `fetch()`
/// 旧域名就是跨域请求，WebKit 直接报 `TypeError: Load failed`。
/// 因此发往 [cloudflareUrl] 同一主机的请求要改写到页面实际的 [pageOrigin]；
/// 其他主机（如图片 CDN）原样返回。
@visibleForTesting
String rewriteToPageOrigin(String url, String cloudflareUrl, String pageOrigin) {
  final target = Uri.tryParse(url);
  final cf = Uri.tryParse(cloudflareUrl);
  final page = Uri.tryParse(pageOrigin);
  if (target == null || cf == null || page == null || page.host.isEmpty) {
    return url;
  }
  if (target.host != cf.host || target.host == page.host) return url;
  return target
      .replace(scheme: page.scheme, host: page.host, port: page.hasPort ? page.port : null)
      .toString();
}
