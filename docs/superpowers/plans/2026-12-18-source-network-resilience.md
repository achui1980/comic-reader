# 数据源网络韧性与分源代理策略实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 为全部漫画数据源提供四档分源代理策略（跟随全局 / 强制直连 / 强制全局代理 / 自定义代理，Native + Web 双端同步覆盖 API 与图片 CDN）、通用多域名自动回退与自定义主域名覆盖，以及全源连通性巡检脚本。

**Architecture:** 在模型层引入 `SourceNetworkConfig` 并持久化于 `AppSettings.sourceNetworkConfigs`（随备份导出/恢复）；在 `MangaSource` 基类提供 `defaultBaseUrl` / `fallbackBaseUrls` / `extraProxyHosts` / `effectiveBaseUrl` 与 `associatedHosts`，由 `FetchPipeline` 统一驱动跨源备用域名轮换；通过纯函数路由表 `SourceNetworkRouter` 将「源配置 + 全局代理」编译为域名后缀路由决策，在 Native 端接入 `MyHttpOverrides.findProxy`，在 Web 端接入 `CorsProxyInterceptor`（`X-Proxy-Target-Policy`）与 `tools/cors_proxy.js`（`/__proxy_config` `hostRules`）。

**Tech Stack:** Flutter / Dart (`^3.11.4`), `flutter_bloc`, `dio`, `dart:io` (`HttpOverrides`), Node.js (`tools/cors_proxy.js`, `https-proxy-agent`, `curl-impersonate`).

**Spec:** `docs/superpowers/specs/2026-12-18-source-network-resilience-design.md`

## Global Constraints

- 所有面向用户的 UI 文案、注释说明、提交信息均使用简体中文；代码标识符保持英文。
- `SourceNetworkConfig` 必须保持向后兼容：旧版 `settings.json` 无 `sourceNetworkConfigs` 字段时反序列化为空 Map，且仅序列化非默认配置项。
- `FetchPipeline` 遇到 `CloudflareException` 或 Cloudflare 质询页 `403` 时禁止触发备用域名轮换，必须保留原有 WebView 验证流程。
- Native 端模拟器下 `127.0.0.1` / `localhost` 重写为 `10.0.2.2` 的既有行为必须对全局代理与单源自定义代理一致生效。
- 每个 Task 严格执行红-绿 TDD（先写失败测试 -> 观测失败 -> 最小实现 -> 测试通过 -> 提交）。

---

### Task 1: 分源网络配置模型与 `AppSettings` 持久化

**Files:**
- Create: `lib/core/models/source_network_config.dart`
- Modify: `lib/data/local/settings_store.dart:24-182`
- Test: `test/core/models/source_network_config_test.dart`

**Interfaces:**
- Produces:
  - `enum SourceProxyMode { followGlobal, direct, useGlobalProxy, customProxy }`
  - `class SourceNetworkConfig` (`proxyMode`, `customProxy`, `customBaseUrl`, `isDefault`, `copyWith`, `toJson`, `fromJson`, `normalizeProxyAddress`, `normalizeBaseUrl`, `isValidBaseUrl`)
  - `AppSettings.sourceNetworkConfigs` (`Map<String, SourceNetworkConfig>`)

- [ ] **Step 1: 编写 `SourceNetworkConfig` 与 `AppSettings` 序列化失败单测**

创建 `test/core/models/source_network_config_test.dart`：

```dart
import 'package:comic_reader/core/models/source_network_config.dart';
import 'package:comic_reader/data/local/settings_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SourceNetworkConfig', () {
    test('默认实例 isDefault 为 true，非空字段时为 false', () {
      const def = SourceNetworkConfig();
      expect(def.isDefault, isTrue);
      expect(
        def.copyWith(proxyMode: SourceProxyMode.direct).isDefault,
        isFalse,
      );
      expect(
        def.copyWith(customProxy: '127.0.0.1:7890').isDefault,
        isFalse,
      );
      expect(
        def.copyWith(customBaseUrl: 'https://example.com').isDefault,
        isFalse,
      );
    });

    test('normalizeBaseUrl 去除首尾空白与末尾斜杠，isValidBaseUrl 校验 http/https', () {
      expect(
        SourceNetworkConfig.normalizeBaseUrl('  https://www.manwacs.cc/  '),
        'https://www.manwacs.cc',
      );
      expect(SourceNetworkConfig.normalizeBaseUrl('   '), '');
      expect(SourceNetworkConfig.isValidBaseUrl('https://www.manwacs.cc/'), isTrue);
      expect(SourceNetworkConfig.isValidBaseUrl('http://127.0.0.1:8080'), isTrue);
      expect(SourceNetworkConfig.isValidBaseUrl('ftp://bad.host'), isFalse);
      expect(SourceNetworkConfig.isValidBaseUrl('not a url'), isFalse);
    });

    test('normalizeProxyAddress 剥离 http:// 或 https:// 前缀与末尾斜杠', () {
      expect(
        SourceNetworkConfig.normalizeProxyAddress(' http://127.0.0.1:7890/ '),
        '127.0.0.1:7890',
      );
      expect(
        SourceNetworkConfig.normalizeProxyAddress('127.0.0.1:2222'),
        '127.0.0.1:2222',
      );
    });

    test('toJson / fromJson 往返一致且容忍未知枚举名回退 followGlobal', () {
      const cfg = SourceNetworkConfig(
        proxyMode: SourceProxyMode.customProxy,
        customProxy: '127.0.0.1:7890',
        customBaseUrl: 'https://mirror.example.com/',
      );
      final restored = SourceNetworkConfig.fromJson(cfg.toJson());
      expect(restored.proxyMode, SourceProxyMode.customProxy);
      expect(restored.customProxy, '127.0.0.1:7890');
      expect(restored.customBaseUrl, 'https://mirror.example.com');

      final unknown = SourceNetworkConfig.fromJson({'proxyMode': 'future_mode'});
      expect(unknown.proxyMode, SourceProxyMode.followGlobal);
    });
  });

  group('AppSettings.sourceNetworkConfigs', () {
    test('旧版 JSON 缺失字段时反序列化为空 Map，toJson 自动过滤默认项', () {
      final legacy = AppSettings.fromJson(const {'proxyEnabled': true});
      expect(legacy.sourceNetworkConfigs, isEmpty);

      final updated = legacy.copyWith(
        sourceNetworkConfigs: const {
          'mhgm': SourceNetworkConfig(
            proxyMode: SourceProxyMode.customProxy,
            customProxy: '127.0.0.1:7890',
          ),
          'copy': SourceNetworkConfig(), // 默认项不应落盘
        },
      );
      final json = updated.toJson();
      final rawMap = json['sourceNetworkConfigs'] as Map<String, dynamic>;
      expect(rawMap.keys, ['mhgm']);

      final roundTrip = AppSettings.fromJson(json);
      expect(
        roundTrip.sourceNetworkConfigs['mhgm']?.proxyMode,
        SourceProxyMode.customProxy,
      );
      expect(roundTrip.sourceNetworkConfigs['mhgm']?.customProxy, '127.0.0.1:7890');
      expect(roundTrip.sourceNetworkConfigs.containsKey('copy'), isFalse);
    });
  });
}
```

- [ ] **Step 2: 运行测试验证红灯失败**

运行：`rtk flutter test --no-pub test/core/models/source_network_config_test.dart`
预期：编译失败（`source_network_config.dart` 不存在、`sourceNetworkConfigs` 未定义）。

- [ ] **Step 3: 实现 `SourceNetworkConfig` 并接入 `AppSettings`**

创建 `lib/core/models/source_network_config.dart`：

```dart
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
```

在 `lib/data/local/settings_store.dart` 中导入 `package:comic_reader/core/models/source_network_config.dart`，为 `AppSettings` 增加：
- 字段 `final Map<String, SourceNetworkConfig> sourceNetworkConfigs;`（默认 `const {}`）
- `copyWith` 参数 `Map<String, SourceNetworkConfig>? sourceNetworkConfigs`
- `toJson` 增加 `'sourceNetworkConfigs'`（仅写出 `!entry.value.isDefault` 的键值）
- `fromJson` 解析 `json['sourceNetworkConfigs']`（仅保留 `Map` 值且 `!cfg.isDefault` 的项）

- [ ] **Step 4: 运行测试验证绿灯通过**

运行：`rtk flutter test --no-pub test/core/models/source_network_config_test.dart test/data/local/backup_service_test.dart`
预期：全部 PASS。

- [ ] **Step 5: 提交 Task 1**

```bash
rtk git add lib/core/models/source_network_config.dart lib/data/local/settings_store.dart test/core/models/source_network_config_test.dart
rtk git commit -m "feat(settings): 新增分源网络与自定义域名配置模型及持久化"
```

---

### Task 2: `MangaSource` 通用域名槽位、域名轮换与高频源接入

**Files:**
- Modify: `lib/domain/entities/plugin_info.dart:30-55`
- Modify: `lib/data/sources/manga_source.dart:24-220`
- Modify: `lib/data/sources/source_registry.dart`
- Modify: `lib/data/sources/jm_comic.dart:25-95`
- Modify: `lib/data/sources/manwaye.dart:28-77`
- Modify: `lib/data/sources/hot_manga.dart:14-85`
- Modify: `lib/data/sources/copy_manga.dart:10-80`
- Modify: `lib/data/sources/manhuagui_mobile.dart:14-70`
- Modify: `lib/data/sources/pica_comic.dart:13-70`
- Modify: `lib/data/sources/manga51.dart`
- Test: `test/data/sources/manga_source_domain_test.dart`

**Interfaces:**
- Consumes: `SourceNetworkConfig` from Task 1
- Produces:
  - `MangaSource.defaultBaseUrl`, `fallbackBaseUrls`, `extraProxyHosts`, `customBaseUrl` (getter/setter), `candidateBaseUrls`, `effectiveBaseUrl`, `maxDomainRetries`, `switchToNextDomain()`, `resetDomainIndex()`, `associatedHosts`
  - `SourceRegistry.applyNetworkConfigs(Map<String, SourceNetworkConfig> configs)`
  - `PluginInfo.defaultBaseUrl`, `PluginInfo.fallbackBaseUrls`

- [ ] **Step 1: 编写 `MangaSource` 域名候选链、轮换与 `associatedHosts` 失败单测**

创建 `test/data/sources/manga_source_domain_test.dart`：

```dart
import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/core/models/source_network_config.dart';
import 'package:comic_reader/data/sources/jm_comic.dart';
import 'package:comic_reader/data/sources/manhuagui_mobile.dart';
import 'package:comic_reader/data/sources/manga_source.dart';
import 'package:comic_reader/data/sources/manwaye.dart';
import 'package:comic_reader/data/sources/source_registry.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:flutter_test/flutter_test.dart';

class _DummyDomainSource extends MangaSource {
  @override
  String get id => 'dummy';
  @override
  String get name => 'Dummy';
  @override
  String get shortName => 'DM';
  @override
  String? get description => null;
  @override
  double get score => 4.0;
  @override
  String? get href => 'https://main.example.com/';
  @override
  List<String> get fallbackBaseUrls => const [
        'https://bak1.example.com/',
        'https://bak2.example.com',
      ];
  @override
  List<String> get extraProxyHosts => const ['img.example-cdn.net'];

  @override
  FetchConfig prepareDiscoveryFetch(int page, Map<String, String> filters) =>
      FetchConfig(url: '$effectiveBaseUrl/list?page=$page');
  @override
  List<MangaSummary> parseDiscovery(dynamic response) => const [];
  @override
  FetchConfig prepareSearchFetch(
          String keyword, int page, Map<String, String> filters) =>
      FetchConfig(url: '$effectiveBaseUrl/search');
  @override
  List<MangaSummary> parseSearch(dynamic response) => const [];
  @override
  FetchConfig prepareMangaInfoFetch(String mangaId) =>
      FetchConfig(url: '$effectiveBaseUrl/manga/$mangaId');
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
      FetchConfig(url: '$effectiveBaseUrl/read/$chapterId');
  @override
  ChapterResult parseChapter(
          dynamic response, String mangaId, String chapterId, int page) =>
      throw UnimplementedError();
}

void main() {
  group('MangaSource domain management', () {
    test('默认按 defaultBaseUrl -> fallbackBaseUrls 顺序轮换并去除末尾斜杠', () {
      final src = _DummyDomainSource();
      expect(src.effectiveBaseUrl, 'https://main.example.com');
      expect(src.maxDomainRetries, 2);

      expect(src.switchToNextDomain(), isTrue);
      expect(src.effectiveBaseUrl, 'https://bak1.example.com');

      expect(src.switchToNextDomain(), isTrue);
      expect(src.effectiveBaseUrl, 'https://bak2.example.com');

      expect(src.switchToNextDomain(), isTrue);
      expect(src.effectiveBaseUrl, 'https://main.example.com');
    });

    test('设置 customBaseUrl 后优先置顶，且保留默认/备用域名回退能力', () {
      final src = _DummyDomainSource();
      src.customBaseUrl = 'https://custom.mirror.org/';
      expect(src.effectiveBaseUrl, 'https://custom.mirror.org');
      expect(src.maxDomainRetries, 3);

      src.switchToNextDomain();
      expect(src.effectiveBaseUrl, 'https://main.example.com');

      src.customBaseUrl = '';
      expect(src.effectiveBaseUrl, 'https://main.example.com');
      expect(src.maxDomainRetries, 2);
    });

    test('associatedHosts 聚合主站、备用站、自定义域名及 extraProxyHosts', () {
      final src = _DummyDomainSource()
        ..customBaseUrl = 'https://custom.mirror.org';
      expect(
        src.associatedHosts,
        containsAll(<String>[
          'main.example.com',
          'bak1.example.com',
          'bak2.example.com',
          'custom.mirror.org',
          'img.example-cdn.net',
        ]),
      );
    });

    test('Manwaye、JmComic、ManhuaGuiMobile 已声明备用域名或图片 CDN 宿主', () {
      final manwaye = Manwaye();
      expect(manwaye.fallbackBaseUrls, isNotEmpty);
      expect(manwaye.associatedHosts, contains('tu.mwzu.cc'));

      final jmc = JmComic();
      expect(jmc.maxDomainRetries, greaterThanOrEqualTo(3));
      final firstUrl = jmc.prepareDiscoveryFetch(1, const {}).url;
      jmc.switchToNextDomain();
      final secondUrl = jmc.prepareDiscoveryFetch(1, const {}).url;
      expect(secondUrl, isNot(equals(firstUrl)));

      final mhgm = ManhuaGuiMobile();
      expect(mhgm.associatedHosts, contains('hamreus.com'));
      expect(mhgm.associatedHosts, contains('mhgui.com'));
    });

    test('SourceRegistry.applyNetworkConfigs 同步更新自定义域名并在清空时复原', () {
      final registry = SourceRegistry();
      final manwaye = Manwaye();
      registry.register(manwaye);

      registry.applyNetworkConfigs(const {
        'manwaye': SourceNetworkConfig(
          customBaseUrl: 'https://manwa-custom.example.com/',
        ),
      });
      expect(
        manwaye.prepareSearchFetch('a', 1, const {}).url,
        startsWith('https://manwa-custom.example.com/api/search'),
      );

      registry.applyNetworkConfigs(const {});
      expect(
        manwaye.prepareSearchFetch('a', 1, const {}).url,
        startsWith('https://www.manwacs.cc/api/search'),
      );
    });
  });
}
```

- [ ] **Step 2: 运行测试验证红灯失败**

运行：`rtk flutter test --no-pub test/data/sources/manga_source_domain_test.dart`
预期：编译失败（`effectiveBaseUrl`、`fallbackBaseUrls`、`applyNetworkConfigs` 等未定义）。

- [ ] **Step 3: 实现 `MangaSource` 通用域名管理并接入高频源**

1. 在 `lib/domain/entities/plugin_info.dart` 中为 `PluginInfo` 增加：
   - `final String? defaultBaseUrl;`
   - `final List<String> fallbackBaseUrls;`（默认 `const []`）
   并加入 `props`。
2. 在 `lib/data/sources/manga_source.dart` 中增加：
   ```dart
   /// 默认主域名（默认取 [href]）。API 域名与网页 [href] 不同的源（如 JmComic、PicaComic）可覆写。
   String? get defaultBaseUrl => href;

   /// 内置备用主域名列表（不含末尾 `/`），当主域名不可达时按顺序轮换。
   List<String> get fallbackBaseUrls => const [];

   /// 除主站/备用站外需要跟随该源代理策略的图片 CDN 或附属 API 域名后缀（如 `'hamreus.com'`）。
   List<String> get extraProxyHosts => const [];

   String? _customBaseUrl;
   int _domainIndex = 0;

   String? get customBaseUrl => _customBaseUrl;

   set customBaseUrl(String? value) {
     final normalized = value == null ? '' : _stripTrailingSlash(value.trim());
     final next = normalized.isEmpty ? null : normalized;
     if (_customBaseUrl != next) {
       _customBaseUrl = next;
       _domainIndex = 0;
     }
   }

   static String _stripTrailingSlash(String url) {
     var s = url.trim();
     while (s.endsWith('/')) {
       s = s.substring(0, s.length - 1);
     }
     return s;
   }

   /// 去重保序的候选基础域名链：自定义域名（如有） -> 默认主域名 -> 备用域名列表。
   List<String> get candidateBaseUrls {
     final result = <String>[];
     void addUrl(String? raw) {
       if (raw == null) return;
       final cleaned = _stripTrailingSlash(raw);
       if (cleaned.isNotEmpty && !result.contains(cleaned)) {
         result.add(cleaned);
       }
     }
     addUrl(_customBaseUrl);
     addUrl(defaultBaseUrl);
     for (final fb in fallbackBaseUrls) {
       addUrl(fb);
     }
     return result;
   }

   /// 当前生效的基础域名（无尾部 `/`）。
   String get effectiveBaseUrl {
     final candidates = candidateBaseUrls;
     if (candidates.isEmpty) return '';
     final safeIndex = _domainIndex.clamp(0, candidates.length - 1);
     return candidates[safeIndex];
   }

   /// 剩余可回退重试的候选域名次数。
   int get maxDomainRetries {
     final len = candidateBaseUrls.length;
     return len > 1 ? len - 1 : 0;
   }

   /// 切换到下一个候选域名。存在备选时返回 true。
   bool switchToNextDomain() {
     final candidates = candidateBaseUrls;
     if (candidates.length <= 1) return false;
     _domainIndex = (_domainIndex + 1) % candidates.length;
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
     addFromUrl(href);
     addFromUrl(cloudflareUrl);
     for (final candidate in candidateBaseUrls) {
       addFromUrl(candidate);
     }
     for (final rawHost in extraProxyHosts) {
       final cleaned = rawHost.trim().toLowerCase();
       if (cleaned.isNotEmpty) hosts.add(cleaned);
     }
     return hosts;
   }
   ```
   并在 `MangaSource.info` 中传入 `defaultBaseUrl: defaultBaseUrl, fallbackBaseUrls: fallbackBaseUrls`。
3. 在 `lib/data/sources/source_registry.dart` 增加：
   ```dart
   void applyNetworkConfigs(Map<String, SourceNetworkConfig> configs) {
     for (final source in _sources.values) {
       final cfg = configs[source.id];
       source.customBaseUrl = cfg?.customBaseUrl;
     }
   }
   ```
4. 接入高频/多域名源，使其请求 URL 与 `defaultHeaders` 改读 `effectiveBaseUrl` 并声明 `fallbackBaseUrls` 与 `extraProxyHosts`：
   - `JmComic` (`lib/data/sources/jm_comic.dart`)：覆写 `defaultBaseUrl => 'https://${_apiDomains.first}'`、`fallbackBaseUrls => _apiDomains.skip(1).map((d) => 'https://$d').toList()`、`extraProxyHosts => _imageDomains`，`_apiBaseUrl => effectiveBaseUrl`，删除旧的私有 `_currentDomain` / `_currentDomainIndex` / 专属 `switchToNextDomain` / `maxDomainRetries`（直接复用基类实现）。
   - `Manwaye` (`lib/data/sources/manwaye.dart`)：覆写 `fallbackBaseUrls => const ['https://manwauu.cc', 'https://manwari.cc']`，`extraProxyHosts => const ['mwzu.cc', 'mhttu.cc', 'mwtuwu.cc']`，所有 `$_baseUrl` 请求构建与 `Referer` 改用 `effectiveBaseUrl`。
   - `HotManga` (`lib/data/sources/hot_manga.dart`)：覆写 `defaultBaseUrl => 'https://$_domainInternational'`、`fallbackBaseUrls => const ['https://$_domainMainland']`、`extraProxyHosts => const ['mangafuna.xyz', 'mangafunb.fun']`，`_baseUrl` 优先读取 `_customBaseUrl ?? effectiveBaseUrl`（同时保留 `useMasilandDomain()`/`useInternationalDomain()` 方法兼容单测）。
   - `ManhuaGuiMobile` (`lib/data/sources/manhuagui_mobile.dart`)：覆写 `fallbackBaseUrls => const ['https://tw.manhuagui.com']`，`extraProxyHosts => const ['manhuagui.com', 'mhgui.com', 'hamreus.com']`，请求 URL 使用 `effectiveBaseUrl`。
   - `CopyManga` (`lib/data/sources/copy_manga.dart`)：覆写 `extraProxyHosts => const ['mangacopy.com', 'manga2026.com', 'mangafuna.xyz', 'mangafunb.fun']`，主站 URL 读 `effectiveBaseUrl`。
   - `PicaComic` (`lib/data/sources/pica_comic.dart`)：覆写 `defaultBaseUrl => _baseUrl`、`extraProxyHosts => const ['picacomic.com', 'manhuabika.com', 'tobeimg.com', 'wikawika.xyz']`，API URL 读 `effectiveBaseUrl`。
   - `Manga51` (`lib/data/sources/manga51.dart`)：覆写 `extraProxyHosts => const ['51manga.com', 'baipiaoguai.org']`。

- [ ] **Step 4: 运行测试验证绿灯通过**

运行：`rtk flutter test --no-pub test/data/sources/manga_source_domain_test.dart test/data/sources/jm_comic_test.dart test/data/sources/manwaye_test.dart test/data/sources/hot_manga_test.dart test/data/sources/manhuagui_mobile_test.dart test/data/sources/copy_manga_test.dart test/data/sources/pica_comic_test.dart`
预期：全部 PASS。

- [ ] **Step 5: 提交 Task 2**

```bash
rtk git add lib/domain/entities/plugin_info.dart lib/data/sources/ test/data/sources/manga_source_domain_test.dart
rtk git commit -m "feat(sources): 为 MangaSource 引入通用候选域名轮换与关联 CDN 宿主声明"
```

---

### Task 3: `FetchPipeline` 通用多域名自动回退机制

**Files:**
- Modify: `lib/data/repositories/fetch_pipeline.dart:112-172`
- Test: `test/data/repositories/fetch_pipeline_domain_fallback_test.dart`

**Interfaces:**
- Consumes: `MangaSource.maxDomainRetries`, `MangaSource.switchToNextDomain()` from Task 2
- Produces: `FetchPipeline.executeWithFallback(...)` 支持任意 `source.maxDomainRetries > 0` 的源自动在超时、连接错误、非 CF 质询 `403`、`502/503/504/520-526` 时轮换域名重试

- [ ] **Step 1: 编写通用域名回退与 Cloudflare 不误切单测**

创建 `test/data/repositories/fetch_pipeline_domain_fallback_test.dart`：

```dart
import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/remote/cloudflare_interceptor.dart';
import 'package:comic_reader/data/remote/http_client.dart';
import 'package:comic_reader/data/repositories/fetch_pipeline.dart';
import 'package:comic_reader/data/sources/manga_source.dart';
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

  FetchConfig buildPing() => FetchConfig(url: '$effectiveBaseUrl/ping');

  @override
  FetchConfig prepareDiscoveryFetch(int page, Map<String, String> filters) =>
      buildPing();
  @override
  List<MangaSummary> parseDiscovery(dynamic response) => const [];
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
      buildPing();
  @override
  ChapterResult parseChapter(
          dynamic response, String mangaId, String chapterId, int page) =>
      throw UnimplementedError();
}

class _FakeHttpClient extends HttpClient {
  final Future<Response> Function(FetchConfig config) handler;
  final List<String> requestedUrls = [];

  _FakeHttpClient(this.handler);

  @override
  Future<Response> execute(FetchConfig config) {
    requestedUrls.add(config.url);
    return handler(config);
  }
}

void main() {
  group('FetchPipeline generic domain fallback', () {
    test('任意声明 fallbackBaseUrls 的源在连接超时与 502 后自动切到第 3 个域名成功', () async {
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
      expect(source.effectiveBaseUrl, 'https://d3.example.com');
    });

    test('遇到 CloudflareException 或 CF 质询 403 时不切换域名，直接上抛触发验证', () async {
      final source = _FallbackTestSource();
      final client = _FakeHttpClient((config) async {
        final reqOpts = RequestOptions(path: config.url);
        throw DioException(
          requestOptions: reqOpts,
          error: const CloudflareException(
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
        throwsA(isA<DioException>()),
      );
      expect(client.requestedUrls, ['https://d1.example.com/ping']);
      expect(source.effectiveBaseUrl, 'https://d1.example.com');
    });

    test('普通 404 业务错误不触发域名轮换', () async {
      final source = _FallbackTestSource();
      final client = _FakeHttpClient((config) async {
        final reqOpts = RequestOptions(path: config.url);
        throw DioException(
          requestOptions: reqOpts,
          type: DioExceptionType.badResponse,
          response: Response(requestOptions: reqOpts, statusCode: 404),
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
  });
}
```

- [ ] **Step 2: 运行测试验证红灯失败**

运行：`rtk flutter test --no-pub test/data/repositories/fetch_pipeline_domain_fallback_test.dart`
预期：第 1 条测试 FAIL（当前 `_executeWithFallback` 只认 `source is JmComic`，不会切换 `_FallbackTestSource` 的域名）。

- [ ] **Step 3: 泛化 `FetchPipeline._executeWithFallback`**

修改 `lib/data/repositories/fetch_pipeline.dart`：
- 保留 `Wu55Comic` 的动态域名发现分支。
- 将 `source is JmComic` 硬编码替换为通用 `if (source.maxDomainRetries <= 0) return _httpClient.execute(config);`（移除不再需要的 `jm_comic.dart` 导入）。
- 新增私有判定 `_shouldSwitchDomain(DioException e)`：
  1. 若 `e.error is CloudflareException` 返回 `false`。
  2. 若 `e.type` 为 `connectionTimeout` / `sendTimeout` / `receiveTimeout` / `connectionError` 返回 `true`。
  3. 若 `statusCode == 403`：检查响应体若包含 `'cloudflare'` / `'cf_chl_opt'` / `'challenges.cloudflare.com'`（大小写不敏感）返回 `false`，否则返回 `true`。
  4. 若 `statusCode` 为 `502`、`503`、`504` 或 `520..526` 返回 `true`。
  5. 其余状态码返回 `false`。

- [ ] **Step 4: 运行测试验证绿灯通过**

运行：`rtk flutter test --no-pub test/data/repositories/fetch_pipeline_domain_fallback_test.dart test/data/repositories/fetch_pipeline_reauth_test.dart test/data/repositories/manga_repository_impl_test.dart`
预期：全部 PASS。

- [ ] **Step 5: 提交 Task 3**

```bash
rtk git add lib/data/repositories/fetch_pipeline.dart test/data/repositories/fetch_pipeline_domain_fallback_test.dart
rtk git commit -m "feat(network): 将备用域名回退机制从 JmComic 泛化至全部 MangaSource"
```

---

### Task 4: 纯函数网络路由表 `SourceNetworkRouter` 与 Native `MyHttpOverrides` 接线

**Files:**
- Create: `lib/data/remote/source_network_router.dart`
- Modify: `lib/main.dart:22-160`
- Test: `test/data/remote/source_network_router_test.dart`

**Interfaces:**
- Consumes: `SourceNetworkConfig`, `SourceProxyMode` (Task 1), `MangaSource.associatedHosts` (Task 2)
- Produces:
  - `class ProxyResolution { final bool useProxy; final String proxyAddress; String toFindProxyString({required bool isAndroid}); String toWebPolicyValue(); }`
  - `class SourceNetworkRouter` (`update(...)`, `resolveForHost(String host)`, `resolveExplicit({String? sourceId, String? host})`, `buildWebHostRules()`)
  - `MyHttpOverrides` 支持 `updateSourceConfigs(...)` 委托 `SourceNetworkRouter` 决策所有 HTTP 请求（含图片 CDN 与下载器）

- [ ] **Step 1: 编写 `SourceNetworkRouter` 与 `MyHttpOverrides` 路由优先级失败单测**

创建 `test/data/remote/source_network_router_test.dart`：

```dart
import 'package:comic_reader/core/models/source_network_config.dart';
import 'package:comic_reader/data/remote/source_network_router.dart';
import 'package:comic_reader/data/sources/manhuagui_mobile.dart';
import 'package:comic_reader/data/sources/manga51.dart';
import 'package:comic_reader/data/sources/manwaye.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SourceNetworkRouter', () {
    test('四档策略分别对主域名与图片 CDN 子域名正确解析', () {
      final router = SourceNetworkRouter();
      router.update(
        globalProxyEnabled: true,
        globalProxyAddress: '127.0.0.1:2222',
        sources: [ManhuaGuiMobile(), Manwaye(), Manga51()],
        configs: const {
          'mhgm': SourceNetworkConfig(
            proxyMode: SourceProxyMode.customProxy,
            customProxy: '127.0.0.1:7890',
          ),
          'manwaye': SourceNetworkConfig(
            proxyMode: SourceProxyMode.direct,
          ),
        },
      );

      // mhgm 主站与图片 CDN eu.hamreus.com 均命中自定义代理 7890
      final mhgmMain = router.resolveForHost('m.manhuagui.com');
      expect(mhgmMain.toFindProxyString(isAndroid: false), 'PROXY 127.0.0.1:7890');
      final mhgmCdn = router.resolveForHost('eu.hamreus.com');
      expect(mhgmCdn.toFindProxyString(isAndroid: false), 'PROXY 127.0.0.1:7890');

      // manwaye 强制直连（忽略全局开启的 2222）
      expect(
        router.resolveForHost('www.manwacs.cc').toFindProxyString(isAndroid: false),
        'DIRECT',
      );
      expect(
        router.resolveForHost('tu.mwzu.cc').toFindProxyString(isAndroid: false),
        'DIRECT',
      );

      // 51manga 默认命中内置直连白名单，且不会误伤 not51manga.com
      expect(
        router.resolveForHost('www.51manga.com').toFindProxyString(isAndroid: false),
        'DIRECT',
      );
      expect(
        router.resolveForHost('not51manga.com').toFindProxyString(isAndroid: false),
        'PROXY 127.0.0.1:2222',
      );
    });

    test('全局代理关闭时 useGlobalProxy 仍强制走全局代理地址，Android 重写 10.0.2.2', () {
      final router = SourceNetworkRouter()
        ..update(
          globalProxyEnabled: false,
          globalProxyAddress: '127.0.0.1:2222',
          sources: [ManhuaGuiMobile()],
          configs: const {
            'mhgm': SourceNetworkConfig(
              proxyMode: SourceProxyMode.useGlobalProxy,
            ),
          },
        );

      expect(
        router.resolveForHost('m.manhuagui.com').toFindProxyString(isAndroid: true),
        'PROXY 10.0.2.2:2222',
      );
      expect(
        router.resolveForHost('other.site.org').toFindProxyString(isAndroid: true),
        'DIRECT',
      );
    });

    test('用户对 51manga 显式指定 customProxy 时优先级高于内置直连白名单', () {
      final router = SourceNetworkRouter()
        ..update(
          globalProxyEnabled: true,
          globalProxyAddress: '127.0.0.1:2222',
          sources: [Manga51()],
          configs: const {
            '51manga': SourceNetworkConfig(
              proxyMode: SourceProxyMode.customProxy,
              customProxy: '127.0.0.1:7890',
            ),
          },
        );

      expect(
        router.resolveForHost('m.51manga.com').toFindProxyString(isAndroid: false),
        'PROXY 127.0.0.1:7890',
      );
    });

    test('buildWebHostRules 导出供 cors_proxy.js 消费的域名后缀规则映射', () {
      final router = SourceNetworkRouter()
        ..update(
          globalProxyEnabled: false,
          globalProxyAddress: '127.0.0.1:2222',
          sources: [ManhuaGuiMobile(), Manwaye()],
          configs: const {
            'mhgm': SourceNetworkConfig(
              proxyMode: SourceProxyMode.customProxy,
              customProxy: '127.0.0.1:7890',
            ),
            'manwaye': SourceNetworkConfig(
              proxyMode: SourceProxyMode.direct,
            ),
          },
        );

      final rules = router.buildWebHostRules();
      expect(rules['hamreus.com'], 'http://127.0.0.1:7890');
      expect(rules['www.manwacs.cc'], 'DIRECT');
    });
  });
}
```

- [ ] **Step 2: 运行测试验证红灯失败**

运行：`rtk flutter test --no-pub test/data/remote/source_network_router_test.dart`
预期：编译失败（`source_network_router.dart` 不存在）。

- [ ] **Step 3: 实现 `SourceNetworkRouter` 并接入 `MyHttpOverrides` (`lib/main.dart`)**

1. 创建 `lib/data/remote/source_network_router.dart`：
   - 定义 `ProxyResolution`（`const ProxyResolution.direct()` / `ProxyResolution.proxy(String address)`，`toFindProxyString({required bool isAndroid})` 处理 `127.0.0.1`/`localhost` -> `10.0.2.2`，`toWebPolicyValue()` 返回 `'DIRECT'` 或 `'http://$proxyAddress'`）。
   - 定义内置直连白名单 `defaultBypassHosts = {'51manga.com', 'baipiaoguai.org'}`。
   - `update({required bool globalProxyEnabled, required String globalProxyAddress, required Iterable<MangaSource> sources, required Map<String, SourceNetworkConfig> configs})`：
     - 遍历存在非 `followGlobal` 策略的源，将其 `associatedHosts` 写入 `_explicitHostMap[host] = resolution`；同时记录 `_explicitSourceMap[source.id] = resolution`。
     - 当 `proxyMode == customProxy` 且 `customProxy` 为空，或 `proxyMode == useGlobalProxy` 且 `globalProxyAddress` 为空时，安全降级为 `ProxyResolution.direct()`。
   - `resolveForHost(String host)`：
     1. 在 `_explicitHostMap` 中查找精确匹配或 `.domain` 后缀匹配（若多条后缀同时命中，取 `domain.length` 最长者，确定性稳定）。
     2. 未命中显式单源规则时，若匹配 `defaultBypassHosts` 返回 `direct`。
     3. 否则按 `globalProxyEnabled && globalProxyAddress.isNotEmpty` 返回全局代理或 `direct`。
   - `resolveExplicit({String? sourceId, String? host})`：优先当 `sourceId` 命中 `_explicitSourceMap` 时返回该 `ProxyResolution`；否则当 `host` 命中 `_explicitHostMap`（精确或 `.domain` 最长后缀）时返回对应 `ProxyResolution`；均未命中返回 `null`（供 Web 端 `CorsProxyInterceptor` 注入请求头）。
   - `buildWebHostRules()`：把 `_explicitHostMap` 导出为 `Map<String, String>`（值为 `'DIRECT'` 或 `'http://$addr'`），供 Web 端同步至 `http://localhost:9090/__proxy_config`。

2. 更新 `lib/main.dart`：
   - `MyHttpOverrides` 内部持有 `SourceNetworkRouter router`（构造函数可注入，默认新建），保留原有 `proxyBypassHosts`、`shouldBypassProxy`、`updateProxy` 兼容外部测试与调用，并新增 `updateSourceConfigs({required Iterable<MangaSource> sources, required Map<String, SourceNetworkConfig> configs})`。
   - `client.findProxy` 统一调用 `router.resolveForHost(uri.host).toFindProxyString(isAndroid: Platform.isAndroid)`。
   - `main()` 启动加载 `appSettings` 后：
     - 调用 `registry.applyNetworkConfigs(appSettings.sourceNetworkConfigs)` 恢复自定义主域名。
     - 更新 `GetIt.instance<SourceNetworkRouter>()`；Native 端同步至 `httpOverrides`，Web 端异步推送一次 `hostRules` 到 `http://localhost:9090/__proxy_config`（失败静默记录日志，不阻塞启动）。

- [ ] **Step 4: 运行测试验证绿灯通过**

运行：`rtk flutter test --no-pub test/data/remote/source_network_router_test.dart`
预期：全部 PASS。

- [ ] **Step 5: 提交 Task 4**

```bash
rtk git add lib/data/remote/source_network_router.dart lib/main.dart test/data/remote/source_network_router_test.dart
rtk git commit -m "feat(network): 实现 SourceNetworkRouter 并接入 Native 全局 HttpOverrides"
```

---

### Task 5: Web 端 `CorsProxyInterceptor` 与 `tools/cors_proxy.js` 分源代理同步

**Files:**
- Modify: `lib/data/remote/cors_proxy_interceptor.dart:11-75`
- Modify: `tools/cors_proxy.js:18-485`
- Test: `test/data/remote/cors_proxy_interceptor_test.dart`
- Test: `tools/cors_proxy.test.js`

**Interfaces:**
- Consumes: `SourceNetworkRouter` from Task 4
- Produces:
  - `CorsProxyInterceptor` 支持可选 `SourceNetworkRouter? router`，在 Web 模式下当请求所属 `sourceId` 或目标 URL 命中显式单源策略时附加 `X-Proxy-Target-Policy: DIRECT | http://host:port`
  - `tools/cors_proxy.js` 支持 `GET/POST /__proxy_config` 读写 `hostRules`，支持 `x-proxy-target-policy` 请求头覆盖，且在普通 `doRequest` 与 `doImpersonatedRequest`（`curl-impersonate`）两条链路上均按分源策略路由

- [ ] **Step 1: 编写 `CorsProxyInterceptor` 与 `cors_proxy.js` 失败单测**

1. 在 `test/data/remote/cors_proxy_interceptor_test.dart` 新增测试：当注入 `SourceNetworkRouter` 且 `mhgm` 配置为 `customProxy('127.0.0.1:7890')`、`manwaye` 配置为 `direct`、`copy` 为默认 `followGlobal` 时，`CorsProxyInterceptor(isWeb: true, router: router)` 分别为 `mhgm` 写入 `X-Proxy-Target-Policy: http://127.0.0.1:7890`、为 `manwaye` 写入 `X-Proxy-Target-Policy: DIRECT`、为 `copy` 不写入该请求头。
2. 在 `tools/cors_proxy.test.js` 新增 2 条测试：
   - 启动本地模拟 HTTP 上游代理（记录收到的目标 URL 并转发至本地目标服务）与目标服务，通过 `POST /__proxy_config` 设置 `{ hostRules: { '127.0.0.1': 'http://127.0.0.1:<mockProxyPort>' } }`（全局 `proxy: ''`），验证目标请求经由模拟上游代理转发，且 `GET /__proxy_config` 返回 `hostRules`。
   - 全局代理指向模拟上游代理时，携带请求头 `X-Proxy-Target-Policy: DIRECT` 请求目标服务，验证绕过模拟上游代理直接命中目标服务，且目标服务收到的请求头中不含 `x-proxy-target-policy`。

- [ ] **Step 2: 运行测试验证红灯失败**

运行：
- `rtk flutter test --no-pub test/data/remote/cors_proxy_interceptor_test.dart`
- `node --test tools/cors_proxy.test.js`
预期：两条新增测试均 FAIL。

- [ ] **Step 3: 实现 `CorsProxyInterceptor` 策略头与 `tools/cors_proxy.js` 域名规则路由**

1. 修改 `lib/data/remote/cors_proxy_interceptor.dart`：
   - 构造函数新增可选 `this.router`（`final SourceNetworkRouter? router;`）。
   - 在 `onRequest`（`if (isWeb)` 分支，改写 `options.path` 前先保存 `originalUri = options.uri`）：调用 `router?.resolveExplicit(sourceId: options.extra['sourceId'] as String?, host: originalUri.host)`；若返回非空 `ProxyResolution`，设置 `toAdd['X-Proxy-Target-Policy'] = resolution.toWebPolicyValue()`。
2. 修改 `tools/cors_proxy.js`：
   - 新增状态 `let currentHostRules = {};` 与 Agent 缓存池 `const proxyAgentCache = new Map();`（根据标准化代理 URL 懒创建并复用 `HttpsProxyAgent`）。
   - 新增 `normalizeProxyUrl(raw)`：空串返回 `''`，`'DIRECT'`（忽略大小写）返回 `'DIRECT'`，不含 `://` 时补 `'http://'`。
   - 新增 `matchHostRule(hostname)`：将 `hostname` 转小写，在 `currentHostRules` 中按精确匹配或 `.domain` 最长后缀匹配返回 `'DIRECT'` 或代理 URL；未命中返回 `null`。
   - 新增 `resolveEffectiveProxyUrl(hostname, targetPolicyHeader)`：
     1. 若 `targetPolicyHeader` 非空：标准化后若为 `'DIRECT'` 返回 `''`，否则返回该代理 URL。
     2. 若 `matchHostRule(hostname)` 非空：若为 `'DIRECT'` 返回 `''`，否则返回该代理 URL。
     3. 若 `hostname === 'zaimanhua.com' || hostname.endsWith('.zaimanhua.com')` 返回 `''`（保持原有默认直连）。
     4. 否则返回全局 `currentProxyUrl`。
   - 更新 `GET /__proxy_config` 返回 `{ proxy: currentProxyUrl, hostRules: currentHostRules }`；更新 `POST /__proxy_config`：当请求 JSON 含 `'proxy'` 字段时更新 `currentProxyUrl`，当含 `'hostRules'` 对象时更新 `currentHostRules`（互不误清空对方），返回 `{ status: 'ok', proxy: currentProxyUrl, hostRules: currentHostRules }`。
   - 在主请求处理入口先读取 `const targetPolicyHeader = req.headers['x-proxy-target-policy'] || '';`（随后既有 `key.startsWith('x-proxy-')` 循环会自动将其从转发头中剥离），传入 `doRequest(..., targetPolicyHeader)` 与 `doImpersonatedRequest(..., targetPolicyHeader)`：
     - `doRequest` 每跳根据 `parsedUrl.hostname` 与 `targetPolicyHeader` 计算有效代理 URL 并选用对应 `HttpsProxyAgent`。
     - `doImpersonatedRequest` 根据计算出的有效代理 URL：非空时向 `curl-impersonate` 参数追加 `'-x', effectiveProxyUrl`，为空但进程环境存在 `HTTPS_PROXY`/`HTTP_PROXY` 时追加 `'--noproxy', '*'` 强制直连！

- [ ] **Step 4: 运行测试验证绿灯通过**

运行：
- `rtk flutter test --no-pub test/data/remote/cors_proxy_interceptor_test.dart`
- `node --test tools/cors_proxy.test.js`
预期：全部 PASS。

- [ ] **Step 5: 提交 Task 5**

```bash
rtk git add lib/data/remote/cors_proxy_interceptor.dart tools/cors_proxy.js test/data/remote/cors_proxy_interceptor_test.dart tools/cors_proxy.test.js
rtk git commit -m "feat(web-proxy): 支持 Web 端 CORS 代理分源路由规则与请求级策略覆盖"
```

---

### Task 6: DI 接线、`SettingsCubit` 状态同步与插件「网络与域名设置」弹窗 UI

**Files:**
- Modify: `lib/app/di/injection.dart:118-224`
- Modify: `lib/presentation/settings/bloc/settings_cubit.dart:226-249`
- Modify: `lib/presentation/settings/bloc/settings_state.dart:17-35`
- Create: `lib/presentation/settings/sections/source_network_dialog.dart`
- Modify: `lib/presentation/settings/sections/plugin_section.dart:14-73`
- Test: `test/presentation/settings/bloc/settings_cubit_network_test.dart`
- Test: `test/presentation/settings/sections/source_network_dialog_test.dart`

**Interfaces:**
- Consumes: `SourceNetworkConfig` (Task 1), `SourceRegistry.applyNetworkConfigs` (Task 2), `SourceNetworkRouter` & `MyHttpOverrides` (Task 4), `CorsProxyInterceptor` (Task 5)
- Produces:
  - `SettingsCubit.setSourceNetworkConfig(String sourceId, SourceNetworkConfig config)`
  - `SettingsCubit.resetSourceNetworkConfig(String sourceId)`
  - `showSourceNetworkDialog(BuildContext context, {required PluginInfo plugin, required SourceNetworkConfig initialConfig, required String globalProxyAddress})`

- [ ] **Step 1: 编写 `SettingsCubit` 分源配置同步与 `SourceNetworkDialog` 组件失败单测**

1. 创建 `test/presentation/settings/bloc/settings_cubit_network_test.dart`：
   - 验证 `setSourceNetworkConfig('manwaye', SourceNetworkConfig(proxyMode: SourceProxyMode.customProxy, customProxy: '127.0.0.1:7890', customBaseUrl: 'https://custom.manwa.org/'))` 后：
     - `state.settings.sourceNetworkConfigs['manwaye']` 已持久化到 `SettingsStore`；
     - `SourceRegistry.get('manwaye')!.effectiveBaseUrl` 立即变为 `'https://custom.manwa.org'`；
     - `MyHttpOverrides` / `SourceNetworkRouter` 对 `'custom.manwa.org'` 与 `'tu.mwzu.cc'` 立即返回 `'PROXY 127.0.0.1:7890'`。
   - 验证 `resetSourceNetworkConfig('manwaye')`（或设为默认配置）后从 `sourceNetworkConfigs` 移除该键，恢复默认域名与全局代理策略。
2. 创建 `test/presentation/settings/sections/source_network_dialog_test.dart`：
   - 渲染 `SourceNetworkDialog`，验证展示四档单选（「跟随全局代理」「强制直连」「强制使用全局代理」「自定义代理」）；
   - 选中「自定义代理」并输入空地址点击保存时提示校验错误，输入 `127.0.0.1:7890` 与非法域名 `not-a-url` 时提示 URL 格式错误，输入合法 `https://mirror.example.com/` 点击保存后回调返回规范化后的 `SourceNetworkConfig`；
   - 点击「恢复默认」返回 `const SourceNetworkConfig()`。

- [ ] **Step 2: 运行测试验证红灯失败**

运行：`rtk flutter test --no-pub test/presentation/settings/bloc/settings_cubit_network_test.dart test/presentation/settings/sections/source_network_dialog_test.dart`
预期：编译失败（方法与弹窗文件尚未创建）。

- [ ] **Step 3: 实现 DI 接线、`SettingsCubit` 同步与 `SourceNetworkDialog` UI**

1. 在 `lib/app/di/injection.dart` 中：
   - 创建并注册单例 `final sourceNetworkRouter = SourceNetworkRouter(); getIt.registerSingleton<SourceNetworkRouter>(sourceNetworkRouter);`
   - `if (kIsWeb) { httpClient.addInterceptor(CorsProxyInterceptor(router: sourceNetworkRouter)); }`
2. 在 `lib/presentation/settings/bloc/settings_state.dart` 增加便捷读取：
   - `Map<String, SourceNetworkConfig> get sourceNetworkConfigs => settings.sourceNetworkConfigs;`
   - `SourceNetworkConfig networkConfigFor(String sourceId) => settings.sourceNetworkConfigs[sourceId] ?? const SourceNetworkConfig();`
3. 在 `lib/presentation/settings/bloc/settings_cubit.dart` 中：
   - 构造函数新增可选 `SourceNetworkRouter? networkRouter`、`MyHttpOverrides? httpOverrides`（测试可直接注入，生产回退 `GetIt.instance` 若已注册）。
   - 新增 `setSourceNetworkConfig(String sourceId, SourceNetworkConfig config)` 与 `resetSourceNetworkConfig(String sourceId)`：
     - 若 `config.isDefault` 则从 Map 中移除 `sourceId`，否则写入 `sourceId: config`；
     - 保存 `SettingsStore`、调用 `_sourceRegistry.applyNetworkConfigs(updated.sourceNetworkConfigs)`、调用 `_applyProxySettings(updated)`。
   - 扩充 `_applyProxySettings(AppSettings settings)`：
     - 同步更新 `SourceNetworkRouter.update(...)`；
     - Native 端同步更新 `MyHttpOverrides`；
     - Web 端异步调用 `Dio().post('http://localhost:9090/__proxy_config', data: {'hostRules': router.buildWebHostRules()})`（捕获异常打日志，不抛错）。
4. 创建 `lib/presentation/settings/sections/source_network_dialog.dart`：
   - 展示源名称、当前默认域名、内置备用域名列表（如有）；
   - 四档代理模式选择（`RadioListTile<SourceProxyMode>`），当选中 `customProxy` 时展开「自定义代理地址」输入框（`hintText: '127.0.0.1:7890'`）；
   - 「自定义主域名（可选）」输入框（`hintText: plugin.defaultBaseUrl ?? 'https://example.com'`），校验非空时必须满足 `SourceNetworkConfig.isValidBaseUrl`；
   - 底部按钮：「恢复默认」「取消」「保存」。
5. 更新 `lib/presentation/settings/sections/plugin_section.dart`：
   - 若该源配置了非默认网络策略或自定义域名，在标题行展示紧凑状态徽标（如 `直连` / `全局代理` / `代理 127.0.0.1:7890` / `自定义域名`）；
   - 在每行 `trailing` 的「验证」按钮旁增加 `IconButton(icon: const Icon(Icons.tune, size: 20), tooltip: '网络与域名设置', ...)`，点击弹出 `showSourceNetworkDialog` 并调用 `cubit.setSourceNetworkConfig(plugin.id, result)`。

- [ ] **Step 4: 运行测试验证绿灯通过**

运行：`rtk flutter test --no-pub test/presentation/settings/bloc/settings_cubit_network_test.dart test/presentation/settings/sections/source_network_dialog_test.dart test/presentation/settings/bloc/settings_cubit_test.dart`
预期：全部 PASS。

- [ ] **Step 5: 提交 Task 6**

```bash
rtk git add lib/app/di/injection.dart lib/main.dart lib/presentation/settings/ test/presentation/settings/
rtk git commit -m "feat(settings): 新增插件分源代理与自定义域名设置弹窗及实时同步"
```

---

### Task 7: 全源连通性巡检脚本 `check_all_sources.dart` 与文档收口验证

**Files:**
- Create: `tools/manual_checks/check_all_sources.dart`
- Modify: `AGENTS.md`
- Modify: `README.md`
- Modify: `ROADMAP.md`

**Interfaces:**
- Consumes: `configureDependencies()`, `SourceRegistry`, `MangaRepository`, `MyHttpOverrides`, `SourceNetworkRouter`
- Produces: 可按需运行的 CLI 巡检脚本 `flutter test --no-pub --reporter expanded tools/manual_checks/check_all_sources.dart [--dart-define=PROXY=127.0.0.1:7890] [--dart-define=SOURCES=mhgm,manwaye]`

- [ ] **Step 1: 编写全源巡检脚本 `tools/manual_checks/check_all_sources.dart`**

实现以下功能：
- 读取 `--dart-define` 参数：`PROXY`（如 `127.0.0.1:7890` 或空串直连）、`SOURCES`（逗号分隔指定源 ID，留空巡检全部启用源）、`INCLUDE_DISABLED`（默认 `false`）、`TIMEOUT_SEC`（默认 `12`）。
- 在 `setUpAll` 中将 `HttpOverrides.global` 显式替换为真实的 `MyHttpOverrides`（覆盖 `flutter test` 默认拦截外网返回 400 的 `_MockHttpOverrides`），注册 `SourceRegistry` / `HttpClient` / `MangaRepositoryImpl`（跳过 ONNX / SecureStore 等无关原生插件以便纯测试环境零依赖运行）。
- 以最大并发 6 逐源探测 `repository.getDiscovery(source.id, source.firstPage, const {})`，记录耗时并将结果归类为：
  - `OK (<N> items)`：成功返回非空漫画列表
  - `EMPTY`：HTTP 200 但解析出 0 条
  - `CF_CHALLENGE`：命中 `CloudflareException` 或 CF 403
  - `AUTH_REQUIRED`：`source.requiresLogin && !source.supportsAutoLogin` 或返回 401
  - `TIMEOUT`：连接/读写超时
  - `HTTP_<status>`：HTTP 非 200 错误
  - `PARSE_ERR`：响应解析异常
- 在终端打印对齐的汇总表与各状态计数统计（巡检脚本只输出客观诊断报告，不因外部站点偶发超时使自身进程报错退出，除非传入 `--dart-define=STRICT=true`）。

- [ ] **Step 2: 实网抽样运行巡检脚本验证可用性**

运行：
`flutter test --no-pub --reporter expanded tools/manual_checks/check_all_sources.dart --dart-define=PROXY=127.0.0.1:7890 --dart-define=SOURCES=mhgm,manwaye`
预期：终端清晰打印 `mhgm` 与 `manwaye` 的状态（`OK`）、耗时与条目数。

- [ ] **Step 3: 同步更新 `AGENTS.md`、`README.md`、`ROADMAP.md` 并刷新 `graphify`**

- `AGENTS.md`：在 `Test And Verification Quirks` 补充 `check_all_sources.dart` 用法；在 `Platform And Storage Quirks` 简要说明 `SourceNetworkRouter` 分源代理与 `fallbackBaseUrls` 机制。
- `README.md`：在「核心亮点 / 网络设置」补充单源独立代理策略与自定义/备用域名回退说明。
- `ROADMAP.md`：在新增工程改进记录中标记「通用多域名回退 + 分源网络策略 + 全源连通性巡检脚本」已完成。
- 运行 `graphify update .`。

- [ ] **Step 4: 执行全量验证门禁**

依次运行并核对输出：
1. `rtk flutter analyze` -> `No issues found!`
2. `WASM_RUN_DART_DYNAMIC_LIBRARY="$PWD/native_libs/wasm_run_dart-dynamic-aarch64-apple-darwin" rtk flutter test --no-pub` -> 全部单测通过，0 失败
3. `node --test tools/cors_proxy.test.js` -> 全部通过

- [ ] **Step 5: 提交 Task 7**

```bash
rtk git add tools/manual_checks/check_all_sources.dart AGENTS.md README.md ROADMAP.md graphify-out/
rtk git commit -m "feat(tools): 新增全源连通性巡检脚本并同步网络韧性文档"
```
