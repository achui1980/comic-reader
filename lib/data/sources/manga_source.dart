import 'dart:typed_data';

import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/core/models/source_network_config.dart';
import 'package:comic_reader/domain/entities/entities.dart';

/// Abstract base class for all manga source plugins.
/// Each plugin must implement prepare*/parse* method pairs.
abstract class MangaSource {
  /// Unique identifier for this source
  String get id;

  /// Human-readable name
  String get name;

  /// Short name for UI constraints
  String get shortName;

  /// Description of this source
  String? get description;

  /// Quality/reliability score (0-5)
  double get score;

  /// Source website URL
  String? get href;

  /// Custom user agent for requests
  String? get userAgent => null;

  /// Default headers for all requests from this source
  Map<String, String>? get defaultHeaders => null;

  /// Whether this source is disabled
  bool get disabled => false;

  /// Whether this source requires a proxy/VPN (科学上网) to access
  bool get needsProxy => false;

  /// Whether this source contains adult (18+) content.
  /// Adult sources are hidden from discovery/search pickers until the user
  /// explicitly enables the 18+ unlock switch in settings.
  bool get isAdult => false;

  /// First page number for this source (most sources use 1, some use 0)
  int get firstPage => 1;

  /// Rate limiting delay between batch requests (ms)
  int get batchDelay => 1500;

  /// Discovery page filter options
  List<FilterOption> get discoveryFilters => const [];

  /// Search page filter options
  List<FilterOption> get searchFilters => const [];

  /// JavaScript to inject in WebView after page loads.
  /// Should call window.flutter_inappwebview.callHandler('onData', data)
  /// with extracted cookie/token data.
  /// Return null if this source doesn't need WebView verification.
  String? get injectedJavaScript => null;

  /// Cloudflare challenge page title(s) to detect.
  List<String> get cloudflarePageTitles => const ['Just a moment...'];

  /// Whether this source requires Cloudflare verification.
  bool get needsCloudflare => false;

  /// Whether HTTP requests for this source must be sent through the on-device
  /// WebView engine (via a headless InAppWebView) instead of Dio.
  ///
  /// This is required for sites protected by Cloudflare's TLS/JA3 fingerprint
  /// binding: `cf_clearance` cookies are bound to the browser's TLS fingerprint,
  /// so a Dio request (Dart/BoringSSL) is rejected even with a valid cookie.
  /// Routing through the WebView reuses the real WebKit/Chromium TLS fingerprint
  /// and the already-passed CF session.
  ///
  /// Native-only. On web this flag is ignored (falls back to Dio/CORS proxy).
  bool get usesWebViewFetch => false;

  /// Whether image loading on web should bypass CORS proxy and use a raw
  /// HTML <img> element. Useful when the image CDN has Cloudflare protection
  /// that requires browser cookies (which the CORS proxy cannot provide).
  /// The user must have passed the CF challenge in the same browser session.
  bool get webDirectImage => false;

  /// URL to open for Cloudflare verification.
  /// Override when the CF-protected domain differs from [href].
  /// Returns null to use [href] as default.
  String? get cloudflareUrl => null;

  /// Whether raw image bytes downloaded from this source need a per-source
  /// transform (typically decryption) before they can be decoded or cached.
  ///
  /// Some sites store their images encrypted at rest and decrypt them in the
  /// browser with JavaScript: the HTTP response is a normal 200 with an image
  /// `Content-Type`, but the body is ciphertext, so an image decoder fails with
  /// "Invalid image data". Set this to true and override [transformImageBytes]
  /// to port that decryption step.
  ///
  /// This is orthogonal to [ChapterImage.scrambleType]: scrambling is applied
  /// to the *decoded* image (by repainting tiles), whereas this hook operates on
  /// the raw bytes before any decoding happens.
  bool get transformsImageBytes => false;

  /// Rewrites a cover URL right before it is displayed. Defaults to identity.
  ///
  /// Covers are persisted in history/favorites, so a source whose image URLs
  /// expire can repair stale stored values here, not only freshly parsed ones.
  String resolveCoverUrl(String coverUrl, String mangaId) => coverUrl;

  /// Transforms raw downloaded image bytes. Defaults to the identity function.
  ///
  /// Only called when [transformsImageBytes] is true. Applies to covers,
  /// chapter pages, downloaded chapters, and save-to-gallery alike.
  ///
  /// Implementations MUST be:
  ///  * **idempotent** — they may be handed already-transformed bytes, so they
  ///    should detect that case and return the input unchanged; and
  ///  * **total** — they must never throw. Return [bytes] unchanged when the
  ///    payload cannot be transformed, so the caller surfaces an ordinary image
  ///    error rather than crashing.
  Uint8List transformImageBytes(Uint8List bytes) => bytes;

  /// Extra headers from stored auth data (cookies, etc.)
  /// These are merged into every request's headers.
  final Map<String, String> _extraHeaders = {};

  /// Get current extra headers (includes auth cookies)
  Map<String, String> get extraHeaders => _extraHeaders;

  /// Receive auth data from WebView (cookie, token, userAgent).
  /// Override to customize how data is applied.
  void syncExtraData(Map<String, dynamic> data) {
    final cookie = data['cookie'] as String?;
    if (cookie != null && cookie.isNotEmpty) {
      _extraHeaders['Cookie'] = cookie;
    }
    final userAgent = data['userAgent'] as String?;
    if (userAgent != null && userAgent.isNotEmpty) {
      _extraHeaders['User-Agent'] = userAgent;
    }
  }

  /// Clear stored auth/extra headers
  void clearExtraData() {
    _extraHeaders.clear();
  }

  /// Whether this source requires login (email/password) instead of WebView.
  bool get requiresLogin => false;

  /// Whether this source currently has valid auth data.
  bool get isAuthenticated => false;

  /// Whether this source can silently auto-login with built-in test
  /// credentials (e.g. PicaComic). Sources requiring the user's own account
  /// (e.g. HanabiManga) must leave this false and rely on the login dialog.
  bool get supportsAutoLogin => false;

  /// Built-in credentials for [supportsAutoLogin] sources. Null when not
  /// applicable.
  String? get autoLoginEmail => null;
  String? get autoLoginPassword => null;

  /// 丢弃当前登录态（例如服务端返回 401 说明 token 已失效），
  /// 之后 [isAuthenticated] 应为 false，以便重新自动登录。
  void invalidateSession() {}

  /// Optional description shown above the email/password fields in the
  /// generic login dialog (see lib/presentation/common/login_dialog.dart).
  String? get loginDescription => null;

  /// Public sign-up page for this source. When non-null, the generic login
  /// dialog shows a "go register" entry that opens this URL in the user's
  /// external browser. Null means the source has no self-service
  /// registration to advertise.
  String? get registerUrl => null;

  /// Build the FetchConfig for signing in with email/password.
  /// Only relevant when [requiresLogin] is true.
  FetchConfig buildSignInRequest(String email, String password) {
    throw UnimplementedError('$id does not support login');
  }

  /// Parse a sign-in response into a data map to persist via
  /// [syncExtraData] and AuthStore.saveExtra. Return null on failed login.
  Map<String, dynamic>? parseSignIn(dynamic response) {
    throw UnimplementedError('$id does not support login');
  }

  /// Whether the current session needs a proactive refresh (e.g. an access
  /// token nearing expiry). Default false; override for sources with
  /// short-lived sessions (e.g. HanabiManga's Supabase session).
  bool get needsSessionRefresh => false;

  /// Build the FetchConfig for refreshing the current session.
  /// Only relevant when [needsSessionRefresh] can return true.
  FetchConfig buildRefreshRequest() {
    throw UnimplementedError('$id does not support session refresh');
  }

  /// Parse a refresh response. Defaults to [parseSignIn] since most refresh
  /// endpoints return the same shape as sign-in.
  Map<String, dynamic>? parseRefresh(dynamic response) => parseSignIn(response);

  // --- Domain Fallback & Per-Source Proxy Host Metadata ---

  /// 默认主域名（默认取规范化后的 [href]，不含末尾 `/`）。
  /// API 域名与网页 [href] 不同的源（如 JmComic、PicaComic）可覆写。
  String? get defaultBaseUrl {
    final raw = href;
    if (raw == null) return null;
    final normalized = SourceNetworkConfig.normalizeBaseUrl(raw);
    return normalized.isEmpty ? null : normalized;
  }

  /// 内置备用主域名列表（不含末尾 `/`），当主域名不可达时按顺序轮换。
  List<String> get fallbackBaseUrls => const [];

  /// 除主站/备用站外需要跟随该源代理策略的图片 CDN 或附属 API 域名后缀（如 `'hamreus.com'`）。
  List<String> get extraProxyHosts => const [];

  /// 该源是否支持通过单一自定义主域名覆盖主站/API 地址。
  /// 采用多端点架构的源可覆写为 `false`，在设置界面隐藏自定义域名输入框。
  bool get supportsCustomBaseUrl => true;

  String? _customBaseUrl;
  int _domainIndex = 0;

  String? get customBaseUrl => _customBaseUrl;

  set customBaseUrl(String? value) {
    final normalized =
        value == null ? '' : SourceNetworkConfig.normalizeBaseUrl(value);
    final next =
        SourceNetworkConfig.isValidBaseUrl(normalized) ? normalized : null;
    if (_customBaseUrl != next) {
      _customBaseUrl = next;
      _domainIndex = 0;
    }
  }

  /// 去重保序的内置候选基础域名链：默认主域名 -> 备用域名列表。
  List<String> get candidateBaseUrls {
    final result = <String>[];
    void addUrl(String? raw) {
      if (raw == null) return;
      final cleaned = SourceNetworkConfig.normalizeBaseUrl(raw);
      if (cleaned.isNotEmpty && !result.contains(cleaned)) {
        result.add(cleaned);
      }
    }

    addUrl(defaultBaseUrl);
    for (final fb in fallbackBaseUrls) {
      addUrl(fb);
    }
    return result;
  }

  /// 当前生效的基础域名（无尾部 `/`）。
  /// 当用户显式设置了 [customBaseUrl] 时固定返回该域名，不做自动轮换。
  String get effectiveBaseUrl {
    if (_customBaseUrl != null) return _customBaseUrl!;
    final candidates = candidateBaseUrls;
    if (candidates.isEmpty) return '';
    final safeIndex = _domainIndex.clamp(0, candidates.length - 1);
    return candidates[safeIndex];
  }

  /// 剩余可回退重试的候选域名次数。设置 [customBaseUrl] 时固定为 0。
  int get maxDomainRetries {
    if (_customBaseUrl != null) return 0;
    final len = candidateBaseUrls.length;
    return len > 1 ? len - 1 : 0;
  }

  /// 切换到下一个候选域名。存在备选且未锁定 [customBaseUrl] 时返回 true。
  bool switchToNextDomain() {
    if (maxDomainRetries == 0) return false;
    final candidates = candidateBaseUrls;
    final safeIndex = _domainIndex.clamp(0, candidates.length - 1);
    _domainIndex = (safeIndex + 1) % candidates.length;
    return true;
  }

  /// 重置回首选域名索引。
  void resetDomainIndex() {
    _domainIndex = 0;
  }

  /// 聚合该源关联的全部域名后缀（小写），供分源代理路由表使用。
  Set<String> get associatedHosts {
    final hosts = <String>{};
    void addFromUrl(String? url) {
      if (url == null || url.trim().isEmpty) return;
      final host = Uri.tryParse(url.trim())?.host.toLowerCase();
      if (host != null && host.isNotEmpty) {
        hosts.add(host);
      }
    }

    addFromUrl(_customBaseUrl);
    addFromUrl(defaultBaseUrl);
    addFromUrl(href);
    addFromUrl(cloudflareUrl);
    for (final candidate in candidateBaseUrls) {
      addFromUrl(candidate);
    }
    for (final rawHost in extraProxyHosts) {
      final trimmed = rawHost.trim().toLowerCase();
      if (trimmed.isEmpty) continue;
      if (trimmed.contains('://')) {
        addFromUrl(trimmed);
      } else {
        final cleaned = trimmed.split('/').first.split(':').first;
        if (cleaned.isNotEmpty) hosts.add(cleaned);
      }
    }
    return hosts;
  }

  /// Build PluginInfo from this source
  PluginInfo get info {
    final defUrl = defaultBaseUrl == null
        ? null
        : SourceNetworkConfig.normalizeBaseUrl(defaultBaseUrl!);
    final effUrl = effectiveBaseUrl;
    return PluginInfo(
      id: id,
      name: name,
      shortName: shortName,
      description: description,
      score: score,
      href: href,
      disabled: disabled,
      needsProxy: needsProxy,
      isAdult: isAdult,
      defaultBaseUrl: (defUrl == null || defUrl.isEmpty) ? null : defUrl,
      fallbackBaseUrls: fallbackBaseUrls
          .map(SourceNetworkConfig.normalizeBaseUrl)
          .where((u) => u.isNotEmpty)
          .toList(growable: false),
      effectiveBaseUrl: effUrl.isEmpty ? null : effUrl,
      customBaseUrl: customBaseUrl,
      supportsCustomBaseUrl: supportsCustomBaseUrl,
    );
  }

  // --- Discovery ---
  FetchConfig prepareDiscoveryFetch(int page, Map<String, String> filters);
  List<MangaSummary> parseDiscovery(dynamic response);

  // --- Search ---
  FetchConfig prepareSearchFetch(String keyword, int page, Map<String, String> filters);
  List<MangaSummary> parseSearch(dynamic response);

  // --- Manga Info ---
  FetchConfig prepareMangaInfoFetch(String mangaId);
  MangaDetail parseMangaInfo(dynamic response, String mangaId);

  // --- Chapter List ---
  FetchConfig? prepareChapterListFetch(String mangaId, int page);
  ChapterListResult parseChapterList(dynamic response, String mangaId);

  // --- Chapter Content ---
  FetchConfig prepareChapterFetch(String mangaId, String chapterId, int page, {dynamic extra});
  ChapterResult parseChapter(dynamic response, String mangaId, String chapterId, int page);

  /// Parse an image-resolution page (used by the E-Hentai-style indirection
  /// flow, i.e. when [parseChapter] returns empty images plus a `nextExtra`
  /// JSON list of page URLs).
  ///
  /// Default implementation returns `null`, meaning the framework falls back
  /// to extracting a single `<img id="img">` from each resolved page.
  ///
  /// Override this to return MULTIPLE images from a single resolved page
  /// (e.g. an AJAX endpoint that returns all chapter images at once).
  List<ChapterImage>? parseChapterImagePage(dynamic response) => null;

  /// Get the web URL for reading a chapter in browser.
  /// Default implementation uses the URL from prepareChapterFetch.
  /// Override in subclasses if the browser-readable URL differs from the API URL.
  String? getChapterWebUrl(String mangaId, String chapterId) {
    try {
      final config = prepareChapterFetch(mangaId, chapterId, 1);
      return config.url;
    } catch (_) {
      return null;
    }
  }
}
