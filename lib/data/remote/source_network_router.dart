import 'package:comic_reader/core/models/source_network_config.dart';
import 'package:comic_reader/data/sources/manga_source.dart';
import 'package:equatable/equatable.dart';

/// 单次网络请求的代理路由决策结果。
class ProxyResolution extends Equatable {
  final bool useProxy;
  final String proxyAddress;

  static final RegExp _androidLoopbackPattern = RegExp(
    r'^(?:127\.0\.0\.1|localhost)(?=$|:)',
    caseSensitive: false,
  );

  const ProxyResolution._({
    required this.useProxy,
    required this.proxyAddress,
  });

  /// 直连（不经过 HTTP 代理）。
  const ProxyResolution.direct()
      : useProxy = false,
        proxyAddress = '';

  /// 走指定的 HTTP 代理地址（若地址规范化后为空则自动降级为直连）。
  factory ProxyResolution.proxy(String address) {
    final normalized = SourceNetworkConfig.normalizeProxyAddress(address);
    if (normalized.isEmpty) {
      return const ProxyResolution.direct();
    }
    return ProxyResolution._(useProxy: true, proxyAddress: normalized);
  }

  /// 转换为 `dart:io` `HttpClient.findProxy` 所需的 PAC 指令字符串。
  ///
  /// 在 Android 模拟器环境下自动将本机回环地址 `127.0.0.1` / `localhost`
  /// 重写为宿主机别名 `10.0.2.2`。
  String toFindProxyString({required bool isAndroid}) {
    if (!useProxy || proxyAddress.isEmpty) {
      return 'DIRECT';
    }
    final addr = isAndroid
        ? proxyAddress.replaceFirst(_androidLoopbackPattern, '10.0.2.2')
        : proxyAddress;
    return 'PROXY $addr';
  }

  /// 转换为供 Web CORS 代理服务（`X-Proxy-Target-Policy` / `hostRules`）消费的策略值。
  String toWebPolicyValue() {
    if (!useProxy || proxyAddress.isEmpty) {
      return 'DIRECT';
    }
    return 'http://$proxyAddress';
  }

  @override
  List<Object?> get props => [useProxy, proxyAddress];
}

/// 纯函数式的分源网络代理路由表。
///
/// 将「全局代理开关/地址 + 各源关联域名 + 用户分源网络配置 + 内置直连白名单」
/// 编译为确定性的域名后缀路由决策，供 Native `MyHttpOverrides` 与 Web `CorsProxyInterceptor` 共用。
class SourceNetworkRouter {
  /// 默认不走全局代理的内置直连域名后缀集合（当对应源未设置显式非 `followGlobal` 策略时生效）。
  static const Set<String> defaultBypassHosts = {
    '51manga.com',
    'baipiaoguai.org',
    'zaimanhua.com',
  };

  /// 判断 [host] 是否精确匹配 [ruleHost] 或以 `.$ruleHost` 结尾（点号边界防误伤）。
  static bool matchesHostSuffix(String host, String ruleHost) {
    final normalizedHost = host.trim().toLowerCase();
    final normalizedRule = ruleHost.trim().toLowerCase();
    if (normalizedHost.isEmpty || normalizedRule.isEmpty) return false;
    return normalizedHost == normalizedRule ||
        normalizedHost.endsWith('.$normalizedRule');
  }

  /// 判断 [host] 是否命中内置直连白名单 [defaultBypassHosts]。
  static bool isDefaultBypassHost(String host) {
    return defaultBypassHosts.any((domain) => matchesHostSuffix(host, domain));
  }

  bool _globalProxyEnabled = false;
  String _globalProxyAddress = '';
  List<MangaSource> _sources = const [];
  Map<String, SourceNetworkConfig> _configs = const {};

  final Map<String, ProxyResolution> _explicitHostMap = {};
  final Map<String, ProxyResolution> _explicitSourceMap = {};

  bool get globalProxyEnabled => _globalProxyEnabled;
  String get globalProxyAddress => _globalProxyAddress;

  /// 全量更新全局代理与分源配置并重建路由表。
  void update({
    required bool globalProxyEnabled,
    required String globalProxyAddress,
    required Iterable<MangaSource> sources,
    required Map<String, SourceNetworkConfig> configs,
  }) {
    _globalProxyEnabled = globalProxyEnabled;
    _globalProxyAddress =
        SourceNetworkConfig.normalizeProxyAddress(globalProxyAddress);
    _sources = List<MangaSource>.unmodifiable(sources);
    _configs = Map<String, SourceNetworkConfig>.unmodifiable(configs);
    _rebuild();
  }

  /// 单独更新全局代理开关与地址（保留已注册的分源配置并重新求值 `useGlobalProxy`）。
  void updateGlobalProxy({
    required bool enabled,
    required String address,
  }) {
    _globalProxyEnabled = enabled;
    _globalProxyAddress = SourceNetworkConfig.normalizeProxyAddress(address);
    _rebuild();
  }

  /// 单独更新数据源列表与分源网络配置（保留当前全局代理状态）。
  void updateSourceConfigs({
    required Iterable<MangaSource> sources,
    required Map<String, SourceNetworkConfig> configs,
  }) {
    _sources = List<MangaSource>.unmodifiable(sources);
    _configs = Map<String, SourceNetworkConfig>.unmodifiable(configs);
    _rebuild();
  }

  void _rebuild() {
    _explicitHostMap.clear();
    _explicitSourceMap.clear();

    for (final source in _sources) {
      final cfg = _configs[source.id];
      if (cfg == null) continue;

      final resolution = _resolveSourcePolicy(cfg);
      if (resolution == null) continue;

      _explicitSourceMap[source.id] = resolution;

      final hosts = <String>{...source.associatedHosts};
      if (SourceNetworkConfig.isValidBaseUrl(cfg.customBaseUrl)) {
        final customHost = Uri.tryParse(
          SourceNetworkConfig.normalizeBaseUrl(cfg.customBaseUrl),
        )?.host.toLowerCase();
        if (customHost != null && customHost.isNotEmpty) {
          hosts.add(customHost);
        }
      }

      for (final rawHost in hosts) {
        final cleaned = rawHost.trim().toLowerCase();
        if (cleaned.isNotEmpty) {
          _explicitHostMap[cleaned] = resolution;
        }
      }
    }
  }

  ProxyResolution? _resolveSourcePolicy(SourceNetworkConfig cfg) {
    switch (cfg.proxyMode) {
      case SourceProxyMode.followGlobal:
        return null;
      case SourceProxyMode.direct:
        return const ProxyResolution.direct();
      case SourceProxyMode.useGlobalProxy:
        if (_globalProxyAddress.isEmpty) {
          return const ProxyResolution.direct();
        }
        return ProxyResolution.proxy(_globalProxyAddress);
      case SourceProxyMode.customProxy:
        final customAddr =
            SourceNetworkConfig.normalizeProxyAddress(cfg.customProxy);
        if (customAddr.isEmpty) {
          // 自定义代理地址为空时退化回 followGlobal 行为
          return null;
        }
        return ProxyResolution.proxy(customAddr);
    }
  }

  ProxyResolution? _matchExplicitHost(String host) {
    final normalized = host.trim().toLowerCase();
    if (normalized.isEmpty) return null;

    final exact = _explicitHostMap[normalized];
    if (exact != null) return exact;

    String? bestRule;
    ProxyResolution? bestResolution;
    for (final entry in _explicitHostMap.entries) {
      final ruleHost = entry.key;
      if (normalized.endsWith('.$ruleHost')) {
        if (bestRule == null || ruleHost.length > bestRule.length) {
          bestRule = ruleHost;
          bestResolution = entry.value;
        }
      }
    }
    return bestResolution;
  }

  /// 为目标域名 [host] 计算最终生效的代理策略（供 Native `MyHttpOverrides.findProxy` 调用）。
  ProxyResolution resolveForHost(String host) {
    final explicit = _matchExplicitHost(host);
    if (explicit != null) {
      return explicit;
    }

    if (isDefaultBypassHost(host)) {
      return const ProxyResolution.direct();
    }

    if (_globalProxyEnabled && _globalProxyAddress.isNotEmpty) {
      return ProxyResolution.proxy(_globalProxyAddress);
    }

    return const ProxyResolution.direct();
  }

  /// 查询显式单源代理覆盖策略（供 Web `CorsProxyInterceptor` 注入请求头）。
  ///
  /// 优先按 [sourceId] 匹配，其次按 [host] 最长域名后缀匹配；若处于默认 `followGlobal` 则返回 `null`。
  ProxyResolution? resolveExplicit({String? sourceId, String? host}) {
    if (sourceId != null && sourceId.isNotEmpty) {
      final bySource = _explicitSourceMap[sourceId];
      if (bySource != null) return bySource;
    }
    if (host != null && host.isNotEmpty) {
      return _matchExplicitHost(host);
    }
    return null;
  }

  /// 导出显式域名后缀规则映射表（值为 `'DIRECT'` 或 `'http://host:port'`），供 Web `cors_proxy.js` 使用。
  Map<String, String> buildWebHostRules() {
    return <String, String>{
      for (final entry in _explicitHostMap.entries)
        entry.key: entry.value.toWebPolicyValue(),
    };
  }
}
