import 'package:equatable/equatable.dart';

/// 单个数据源的网络代理策略。
enum SourceProxyMode {
  /// 跟随全局代理开关与地址（默认）。
  followGlobal,

  /// 强制直连（忽略全局代理）。
  direct,

  /// 强制走全局代理地址（即使全局代理开关处于关闭状态）。
  useGlobalProxy,

  /// 走该源独立配置的自定义 HTTP 代理地址。
  customProxy,
}

/// 单个数据源的网络与自定义主域名持久化配置。
class SourceNetworkConfig extends Equatable {
  final SourceProxyMode proxyMode;

  /// 当 [proxyMode] 为 [SourceProxyMode.customProxy] 时使用的 `host:port`。
  final String customProxy;

  /// 用户手动覆盖的主域名（如 `https://www.manwacs.cc`），空串表示使用默认域名。
  final String customBaseUrl;

  const SourceNetworkConfig({
    this.proxyMode = SourceProxyMode.followGlobal,
    this.customProxy = '',
    this.customBaseUrl = '',
  });

  bool get isDefault =>
      proxyMode == SourceProxyMode.followGlobal &&
      customProxy.trim().isEmpty &&
      customBaseUrl.trim().isEmpty;

  /// 规范化代理地址为 `host:port`（剥离可选的 `http://`/`https://` 与末尾 `/`）。
  static String normalizeProxyAddress(String raw) {
    var trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    trimmed = trimmed.replaceFirst(RegExp(r'^https?://', caseSensitive: false), '');
    while (trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    return trimmed.trim();
  }

  /// 规范化基础 URL（剥离首尾空白与末尾 `/`）。
  static String normalizeBaseUrl(String raw) {
    var trimmed = raw.trim();
    while (trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    return trimmed;
  }

  /// 校验非空字符串是否为合法的 `http://` 或 `https://` 基础域名。
  static bool isValidBaseUrl(String raw) {
    final normalized = normalizeBaseUrl(raw);
    if (normalized.isEmpty) return false;
    final uri = Uri.tryParse(normalized);
    if (uri == null || !uri.hasAuthority || uri.host.isEmpty) return false;
    return uri.scheme == 'http' || uri.scheme == 'https';
  }

  SourceNetworkConfig copyWith({
    SourceProxyMode? proxyMode,
    String? customProxy,
    String? customBaseUrl,
  }) {
    return SourceNetworkConfig(
      proxyMode: proxyMode ?? this.proxyMode,
      customProxy: customProxy != null
          ? normalizeProxyAddress(customProxy)
          : this.customProxy,
      customBaseUrl: customBaseUrl != null
          ? normalizeBaseUrl(customBaseUrl)
          : this.customBaseUrl,
    );
  }

  Map<String, dynamic> toJson() => {
        'proxyMode': proxyMode.name,
        if (customProxy.trim().isNotEmpty)
          'customProxy': normalizeProxyAddress(customProxy),
        if (customBaseUrl.trim().isNotEmpty)
          'customBaseUrl': normalizeBaseUrl(customBaseUrl),
      };

  factory SourceNetworkConfig.fromJson(Map<String, dynamic> json) {
    final rawMode = json['proxyMode'] as String?;
    final mode = SourceProxyMode.values.firstWhere(
      (m) => m.name == rawMode,
      orElse: () => SourceProxyMode.followGlobal,
    );
    return SourceNetworkConfig(
      proxyMode: mode,
      customProxy: normalizeProxyAddress(json['customProxy'] as String? ?? ''),
      customBaseUrl: normalizeBaseUrl(json['customBaseUrl'] as String? ?? ''),
    );
  }

  @override
  List<Object?> get props => [proxyMode, customProxy, customBaseUrl];
}
