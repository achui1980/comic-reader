# 数据源网络韧性设计：通用备用域名回退、分源网络策略与全源巡检

- **日期**：2026-12-18
- **状态**：待审阅
- **关联议题**：改进清单 `#3`（通用备用域名回退 + 全源连通性巡检脚本）与 `#5`（分源网络策略，Native + Web 双端同步）

---

## 1. 背景与目标

当前阅读器已接入 38 个漫画源，在实际跨网络环境使用中暴露出三类高频痛点：

1. **源站频繁更换主域名**：多个漫画源会不定期迁移域名（如漫蛙 `manwaye.cc -> manwari.cc -> www.manwacs.cc`、拷贝/热辣、禁漫、包子、绅士漫画等）。目前仅 `JmComic` 拥有硬编码私有轮换逻辑，其余源一旦主域名失效即彻底不可用，且用户在发版前无法自行填写新域名自救。
2. **单一全局代理无法兼顾多源出口要求**：
   - 国内源（如包子、漫画人、再漫画、51漫画）在挂代理时可能变慢或被机房出口 IP 封禁（403）；
   - 海外/港澳台源在不同代理节点下可达性不同（例如全局代理 `127.0.0.1:2222` 可访问禁漫/漫蛙，但访问漫画柜 `m.manhuagui.com` 及 `*.hamreus.com` 在 TLS 握手阶段静默丢包超时，需单独切至第二代理 `127.0.0.1:7890`）；
   - 部分用户平时全局直连，仅希望个别源走代理地址。
3. **缺少全源主动巡检工具**：源站改版、被 CF 拦截或域名失效只能依赖人工逐个点开报错发现。

### 设计目标
- 在 `MangaSource` 基类沉淀**零侵入默认兼容**的备用域名列表（`fallbackBaseUrls`）与用户**手动自定义主域名覆盖**（`customBaseUrl`），由 `FetchPipeline` 统一完成故障轮换重试。
- 提供**四档分源网络策略**（跟随全局 / 强制直连 / 强制走全局代理 / 自定义代理地址），在 **Native（macOS / Windows / Android / iOS）** 与 **Web（`tools/cors_proxy.js`）** 双端对 **API 请求、封面图、章节图、离线下载** 一致生效。
- 提供按需执行的**全源连通性与解析抽检脚本** `tools/manual_checks/check_all_sources.dart`，输出结构化终端汇总表。

### 非目标（YAGNI）
- 不引入后台定时自动测速选路守护协程（避免冷启动流量风暴与移动端耗电；故障时按序回退即可）。
- 不做 PAC 脚本解析器（四档策略 + 域名后缀关联表已完整覆盖全部使用场景）。

---

## 2. 架构总览

```text
AppSettings (globalProxy + sourceNetworkConfigs[sourceId])
        │
        ▼
applyNetworkSettings(settings, sourceRegistry, httpOverrides)
  ├─► 1. 注入各源 source.setCustomBaseUrl(cfg.customBaseUrl)
  └─► 2. 构建纯函数路由表 SourceNetworkRouter
          ├─► Native: MyHttpOverrides.findProxy(uri)
          │     └── 统一拦截 Dio API / CachedNetworkImage / 章节图片 / 下载器
          └─► Web:
                ├── POST http://localhost:9090/__proxy_config { hostRules } (覆盖 <img> 与 XHR)
                └── CorsProxyInterceptor 注入 X-Proxy-Target-Policy 请求头 (兜底未知子域)

FetchPipeline.executeWithFallback(config, source, rebuildConfig)
  ├─► Wu55Comic（未设 customBaseUrl 时保留远端 README 动态发现）
  └─► 通用多域名轮换：maxDomainRetries > 0 时遇超时/连接错误/非CF-403/502/503/504/520-526
        └── source.switchToNextDomain() -> mergeHeaders(rebuildConfig(), source) 重试
```

---

## 3. 详细设计

### 3.1 配置模型与持久化（`lib/core/network/source_network_config.dart` & `SettingsStore`）

新增单源网络策略枚举与不可变配置值对象：

```dart
enum SourceProxyMode {
  followGlobal,   // 跟随全局代理设置（默认）
  direct,         // 强制直连
  useGlobalProxy, // 强制使用全局代理地址（即使全局代理开关关闭）
  customProxy,    // 使用该源独立的自定义代理地址
}

class SourceNetworkConfig {
  final SourceProxyMode proxyMode;
  final String customProxy;   // 格式如 "127.0.0.1:7890"（自动剥离可选 http:// 前缀与首尾空白）
  final String customBaseUrl; // 规范化后的主站 Origin/URL，如 "https://www.manwacs.cc"（无末尾 /）

  const SourceNetworkConfig({
    this.proxyMode = SourceProxyMode.followGlobal,
    this.customProxy = '',
    this.customBaseUrl = '',
  });

  bool get isDefault =>
      proxyMode == SourceProxyMode.followGlobal &&
      customProxy.isEmpty &&
      customBaseUrl.isEmpty;
}
```

- **序列化稳定性**：`proxyMode` 使用枚举名字符串（`'followGlobal'` 等）序列化，未知值回退为 `SourceProxyMode.followGlobal`。
- **规范化规则**：
  - `normalizeProxyAddress(String raw)`：去除空白、剥离 `http://` 或 `https://` 前缀及末尾 `/`，保留 `host:port`（供 Native `PROXY host:port` 使用；Web 端自动补齐 `http://host:port`）。
  - `normalizeBaseUrl(String raw)`：去除空白与末尾 `/`；若非空且不含 `http://` / `https://` 协议头，默认补齐 `https://`。
- **`AppSettings` 扩展**：
  - 新增字段 `final Map<String, SourceNetworkConfig> sourceNetworkConfigs`（默认 `const {}`）。
  - `toJson()` 仅写入 `!config.isDefault` 的条目，保持 `settings.json` 紧凑；旧版无此字段的 JSON 反序列化为空 Map。
  - 因 `BackupService.storageKeys` 已整块纳入 `'settings'`，备份导出与恢复天然包含分源网络与自定义域名配置。

---

### 3.2 `MangaSource` 通用域名回退与关联域名契约（`lib/data/sources/manga_source.dart`）

在 `MangaSource` 基类新增带默认实现的属性与状态方法，保证现有 38 个源零破坏兼容：

```dart
/// 源默认主站基础 URL（不含末尾 /）。默认取 [href] 规范化结果。
String? get defaultBaseUrl => href;

/// 备用主站基础 URL 列表（按优先级排列，不含末尾 /）。
List<String> get fallbackBaseUrls => const [];

/// 除主站/备用域名外，归属该源的图片 CDN 或独立 API 域名后缀（如 'hamreus.com'）。
/// 用于让图片请求在分源代理路由中与主站走同一策略。
List<String> get extraProxyHosts => const [];
```

运行时状态与方法：
- `String? get customBaseUrl` / `void setCustomBaseUrl(String? url)`：设置或清除用户自定义主域名（规范化后存储，同时重置 `_activeDomainIndex = 0`）。
- `List<String> get candidateBaseUrls`：由 `[if (defaultBaseUrl != null) defaultBaseUrl!, ...fallbackBaseUrls]` 规范化并保序去重生成。
- `String? get effectiveBaseUrl`：
  - 若 `customBaseUrl` 非空，固定返回 `customBaseUrl`（锁定用户指定域名，不做自动轮换以免违背用户显式意图）；
  - 否则返回 `candidateBaseUrls[_activeDomainIndex]`（列表为空时返回 `null`）。
- `int get maxDomainRetries`：当设置了 `customBaseUrl` 时为 `0`；否则为 `max(0, candidateBaseUrls.length - 1)`。
- `bool switchToNextDomain()`：`maxDomainRetries == 0` 时返回 `false`；否则推进 `_activeDomainIndex = (_activeDomainIndex + 1) % candidateBaseUrls.length` 并返回 `true`。
- `void resetDomainIndex()`：将 `_activeDomainIndex` 归零。
- `Set<String> get associatedHosts`：自动提取 `defaultBaseUrl`、`href`、`cloudflareUrl`、`fallbackBaseUrls`、`customBaseUrl` 的非空小写 `host`，并合并小写规范化后的 `extraProxyHosts`。

#### 首批接入动态 `effectiveBaseUrl` / `fallbackBaseUrls` / `extraProxyHosts` 的重点源
- `JmComic` (`jmc`)：收编原有 `_apiDomains` 到 `defaultBaseUrl` (`https://www.cdngwc.cc`) + `fallbackBaseUrls` (`www.cdngwc.net`、`www.cdngwc.club`、`www.cdnhjk.net`)，删除重复私有轮换状态；`extraProxyHosts` 声明 `jmapiproxy1.cc`、`jmapiproxy2.cc`、`jmapinodeudzn.net`、`18comic.vip`、`18comic.org`。
- `Manwaye` (`manwaye`)：`defaultBaseUrl => 'https://www.manwacs.cc'`，`fallbackBaseUrls => ['https://manwauu.cc', 'https://manwari.cc']`，`extraProxyHosts => ['mwzu.cc', 'mhttu.cc', '52.128.238.250', '38.246.114.12']`。
- `ManhuaguiMobile` (`mhgm`)：`defaultBaseUrl => 'https://m.manhuagui.com'`，`fallbackBaseUrls => ['https://m.mhgui.com']`，`extraProxyHosts => ['manhuagui.com', 'mhgui.com', 'hamreus.com']`。
- `CopyManga` (`mangacopy`) & `HotManga` (`hotmanga`)：主域名改为读取 `effectiveBaseUrl!`，`CopyManga` 配置 `fallbackBaseUrls => ['https://www.mangacopy.com']`，两者声明 `extraProxyHosts => ['2025copy.com', 'mangacopy.com', 'hotmangasd.com', 'mangafuna.xyz', 'mangafunb.fun', 'mangafunc.fun']`。
- `BaoziManga` (`baozimanga`)：`defaultBaseUrl => 'https://www.baozimh.com'`，`fallbackBaseUrls => ['https://cn.baozimh.com', 'https://www.webmota.com']`，`extraProxyHosts => ['baozimh.com', 'webmota.com', 'baozicdn.com', 'bzcdn.net']`。
- `Wnacg` (`wnacg`)：`defaultBaseUrl => 'https://www.wnacg.com'`，`fallbackBaseUrls => ['https://www.wnacg.org', 'https://m.wnacg.com']`，`extraProxyHosts => ['wnacg.com', 'wnacg.org', 'qy0.ru', 'wnimg.ru']`。
- 其余前后端/图床异域源补充 `extraProxyHosts`（并将可变/常量 `_baseUrl` 对齐到 `effectiveBaseUrl` 以支持用户手动覆盖主域名）：`PicaComic` (`picacomic.com`, `tobeimg.com`, `wikawika.xyz`)、`Ehentai` (`e-hentai.org`, `ehgt.org`, `hath.network`)、`Nhentai` (`nhentai.net`, `nhentai.to`, `zrocdn.xyz`)、`Hitomi` (`hitomi.la`, `gold-usergeneratedcontent.net`)、`MangaDex` (`mangadex.org`, `mangadex.network`)、`Comick` (`comick.io`, `comick.pictures`, `meo.comick.pictures`)、`Zaimanhua` (`zaimanhua.com`)、`Manhuaren` (`manhuaren.com`, `cdndm5.com`, `dm5.com`)、`HaokanManhua` (`haokantxt.com`, `5um.net`)、`Jcomic` (`jcomic.net`)、`Webtoons` (`webtoons.com`, `pstatic.net`)、`Wu55Comic` (`wu55comic.website`)。

---

### 3.3 `FetchPipeline` 通用故障轮换（`lib/data/repositories/fetch_pipeline.dart`）

重构 `FetchPipeline._executeWithFallback`：
1. **`Wu55Comic` 特例保留**：当 `source is Wu55Comic && source.customBaseUrl == null` 时，首次失败仍尝试拉取远端 Bitbucket README 动态更新域名并重试一次（若用户已手动指定 `customBaseUrl`，尊重用户配置不覆盖）。
2. **通用备用域名循环**：对任意 `source.maxDomainRetries > 0` 的 `MangaSource`（含 `JmComic`），最多执行 `1 + source.maxDomainRetries` 次尝试：
   - 第 `0` 次发送传入的 `config`，后续尝试通过 `mergeHeaders(rebuildConfig(), source)` 重新用新域名构造 URL 与 `Referer` 等请求头；
   - **触发切换域名的可重试条件**：
     - 网络/超时类：`connectionTimeout`、`sendTimeout`、`receiveTimeout`、`connectionError`；
     - 网关/封禁状态码：`403`、`502`、`503`、`504`、`520`~`526`，**但若 `e.error is CloudflareException` 则直接立即抛出**（让交互式 Cloudflare 质询正常唤起 WebView 验证，而不是盲目切域名吞掉验证弹窗）；
   - 其它异常（如 `401` 交由外层自动重登、`404` 内容不存在、解析异常）直接透传不轮换。

---

### 3.4 双端分源网络路由（`SourceNetworkRouter` / `MyHttpOverrides` / `cors_proxy.js`）

#### 1) 纯函数路由器 `lib/core/network/source_network_router.dart`
输入：`globalProxyEnabled`、`globalProxyAddress`、`sourceConfigs`、`sourceHosts` (`Map<String, Set<String>>`)、`defaultBypassHosts`。

`ProxyDecision resolve({String? host, String? sourceId})` 优先级：
1. **查找显式单源策略**（`proxyMode != SourceProxyMode.followGlobal`）：
   - 若传入了 `sourceId` 且该源有非 `followGlobal` 配置，直接命中；
   - 否则将 `host` 转小写，在拥有非 `followGlobal` 配置的源 `associatedHosts` 中按「精确相等或 `.suffix` 结尾」匹配；若多个源共享公共后缀，取**最长匹配域名后缀**对应的配置。
2. **求值命中的单源策略**：
   - `direct` -> `ProxyDecision.direct()`
   - `useGlobalProxy` -> `globalProxyAddress` 非空则返回 `ProxyDecision.proxy(addr)`，为空则安全降级 `ProxyDecision.direct()`
   - `customProxy` -> `cfg.customProxy` 非空则返回 `ProxyDecision.proxy(cfg.customProxy)`，为空则降级 `ProxyDecision.direct()`
3. **未命中单源覆盖（`followGlobal`）**：
   - 若 `!globalProxyEnabled` 或 `globalProxyAddress` 为空 -> `ProxyDecision.direct()`
   - 若 `host` 命中内置 `defaultBypassHosts`（如 `51manga.com`、`baipiaoguai.org`） -> `ProxyDecision.direct()`
   - 否则 -> `ProxyDecision.proxy(globalProxyAddress)`

同时提供 `Map<String, String> buildWebHostRules()`：输出形如 `{'manhuagui.com': 'http://127.0.0.1:7890', 'hamreus.com': 'http://127.0.0.1:7890', 'baozimh.com': 'DIRECT', ...}` 的主机后缀映射表。

#### 2) Native 端接线（`lib/main.dart` & `SettingsCubit`）
- `MyHttpOverrides` 内部持有 `SourceNetworkRouter`，`findProxy(Uri uri)` 调用 `_router.resolve(host: uri.host)`：
  - `ProxyDecision.direct` -> `'DIRECT'`
  - `ProxyDecision.proxy(addr)` -> Android 模拟器下将 `127.0.0.1` / `localhost` 替换为 `10.0.2.2`，返回 `'PROXY $addr'`。
- 抽取共享协调函数 `applyAppNetworkSettings(...)`：在 `main.dart` 启动加载设置后，以及 `SettingsCubit` 修改 `proxyEnabled`、`proxyAddress`、`setSourceNetworkConfig` 时统一调用，一次性同步各源 `customBaseUrl` 与 `MyHttpOverrides` 路由器。

#### 3) Web 端接线（`CorsProxyInterceptor` + `tools/cors_proxy.js`）
- `CorsProxyInterceptor` 接收可选回调 `SourceNetworkRouter Function()? routerProvider`：在 Web 端拦截请求时，若 `router.resolve(host: options.uri.host, sourceId: options.extra['sourceId'])` 存在显式单源策略（或绕过规则），写入请求头 `X-Proxy-Target-Policy: DIRECT` 或 `X-Proxy-Target-Policy: http://host:port`。
- Web 端 `SettingsCubit` 在初始化及更新单源网络配置时，异步最佳努力（忽略未启动代理时的异常）向 `POST http://localhost:9090/__proxy_config` 推送 `{ hostRules: router.buildWebHostRules() }`；`WebProxySection` 保存全局上游代理时保留已有 `hostRules`。
- `tools/cors_proxy.js` 升级：
  - `POST /__proxy_config` 支持独立或同时更新 `proxy`（当请求体含 `'proxy'` 字段时）与 `hostRules`（当请求体含 `'hostRules'` 对象时）；`GET /__proxy_config` 返回 `{ proxy: currentProxyUrl, hostRules: currentHostRules }`。
  - 按代理 URL 缓存 `HttpsProxyAgent` 实例（避免每请求重复创建连接池）。
  - 单次请求上游解析优先级：
    1. 请求头 `x-proxy-target-policy`（读取后由既有 `x-proxy-*` 清理循环剥离，不透传给目标站）；
    2. `currentHostRules` 最长域名后缀匹配（精确相等或 `.suffix`）；
    3. 原有内置直连白名单（`v4api.zaimanhua.com`、`www.zaimanhua.com`） -> `DIRECT`；
    4. 全局 `currentProxyUrl`。
  - `doImpersonatedRequest`（`curl-impersonate` 路径）同步接入解析出的上游策略：若为代理 URL 则传 `-x <proxyUrl>`，若为显式 `DIRECT` 则传 `--noproxy '*'`（防止进程启动时继承的 `HTTPS_PROXY` 环境变量覆盖显式直连策略）。

---

### 3.5 插件管理交互设计（`lib/presentation/settings/sections/plugin_section.dart`）

- 在每个源列表项右侧（`验证` 按钮与启用 `Switch` 旁）新增 `IconButton(icon: Icon(Icons.tune_outlined), tooltip: '网络与域名设置')`。
- 当某源存在非默认的 `SourceNetworkConfig` 时，在副标题追加紧凑状态提示（如 `• 直连`、`• 全局代理`、`• 代理 127.0.0.1:7890`、`• 自定义域名`），一眼可见哪些源做了覆盖。
- 点击弹出 `SourceNetworkDialog`：
  1. **网络路由策略**：4 个单选项（跟随全局 / 强制直连 / 强制走全局代理 / 自定义代理地址）；选中「自定义代理地址」时展开 `host:port` 输入框并做非空校验。
  2. **主域名设置**：文本输入框，标签「自定义主域名（可选）」，占位提示展示 `source.defaultBaseUrl`；若 `source.fallbackBaseUrls.isNotEmpty`，底部辅助说明展示「留空时默认使用主域名，并在失败时自动回退 N 个内置备用域名」。
  3. **底部按钮**：「恢复默认」按钮（清空自定义域名并切回「跟随全局」）、「取消」、「保存」。

---

### 3.6 全源连通性巡检脚本（`tools/manual_checks/check_all_sources.dart`）

由于多个数据源引用了 `package:flutter/foundation.dart`，纯 `dart run` 缺少 `dart:ui` 运行时；将该脚本设计为位于 `tools/manual_checks/` 下的按需 Flutter VM 巡检入口（不在 `test/` 下，不会拖慢或污染日常 CI）：

- **运行方式**：
  ```sh
  flutter test --no-pub --reporter expanded tools/manual_checks/check_all_sources.dart \
    --dart-define=PROXY=127.0.0.1:2222 \
    --dart-define=SOURCES=mhgm,manwaye \
    --dart-define=TIMEOUT=15
  ```
  - `PROXY`：可选，全局代理地址（留空则直连；自动叠加本地 `settings.json` 或纯参数模式）；
  - `SOURCES`：可选，逗号分隔的 `sourceId` 子集，留空巡检全部未禁用源（传 `INCLUDE_DISABLED=true` 可含已停用源）；
  - `TIMEOUT`：单源超时秒数（默认 `15`）。
- **执行逻辑**：
  1. 覆盖 `HttpOverrides.global = MyHttpOverrides(...)` 恢复真实网络栈；
  2. 遍历目标源：
     - 对 `HongguoManga` 或 `usesWebViewFetch == true`（依赖真机 WebView TLS 指纹）或强制前置账密登录且无内置自动登录（如未登录态 `HanabiManga`）标注为 `SKIP (reason)`；
     - 对其余源并发（默认并发度 `4`）调用 `prepareDiscoveryFetch(source.firstPage, defaultFilters)` -> `FetchPipeline.executeWithFallback` -> `parseDiscovery`，记录是否触发了备用域名切换；
  3. 打印对齐汇总表：`SourceId | 名称 | 状态 (OK / EMPTY / CF_BLOCK / AUTH / HTTP_xxx / TIMEOUT / PARSE_ERR / SKIP) | 条数 | 耗时(ms) | 实际生效域名/备注`；
  4. 默认仅输出报告不令测试进程报错退出；当显式传入 `--dart-define=STRICT=true` 且存在硬故障时令断言失败以便脚本化监控。

---

## 4. 错误处理与边界情况

1. **自定义代理或全局代理地址为空**：当策略为 `useGlobalProxy` 但全局 `proxyAddress` 为空，或策略为 `customProxy` 但 `customProxy` 为空时，`SourceNetworkRouter` 一律安全回退 `DIRECT`，绝不生成非法的 `'PROXY '` 字符串。
2. **自定义主域名格式容错**：用户输入 `www.manwacs.cc/` 或 `https://www.manwacs.cc/` 均规范化为 `https://www.manwacs.cc`；若输入无法被 `Uri.tryParse` 解析出合法 `host`，在保存对话框直接给出表单错误提示，拒绝落盘脏数据。
3. **Cloudflare 质询与域名回退互不干扰**：若源开启 `needsCloudflare` 且拦截器识别出真实 CF 质询页（`CloudflareException`），`FetchPipeline` 立即向 UI 抛出以触发验证流程，不会误判为普通 403 而切走域名。
4. **域名后缀匹配防误伤**：`manhuagui.com` 仅匹配 `manhuagui.com` 与 `*.manhuagui.com`，绝不匹配 `notmanhuagui.com`。

---

## 5. 测试策略

1. **`test/core/network/source_network_config_test.dart`**：枚举序列化/未知值回退、`normalizeProxyAddress`、`normalizeBaseUrl`、`AppSettings` 存取及与 `BackupService` 往返一致性。
2. **`test/core/network/source_network_router_test.dart`**：四档策略优先级、空代理地址安全降级、最长后缀匹配、点号边界防误伤、内置 `proxyBypassHosts` 与用户显式配置覆盖关系、`buildWebHostRules()` 输出、`MyHttpOverrides.findProxy` 端到端断言。
3. **`test/data/sources/manga_source_domain_fallback_test.dart` & `test/data/repositories/fetch_pipeline_fallback_test.dart`**：
   - `MangaSource` 默认/备用/自定义域名优先级、`associatedHosts` 聚合、`switchToNextDomain`；
   - `FetchPipeline` 对任意声明 `fallbackBaseUrls` 的源在超时/502/非 CF 403 时自动轮换成功、遇 `CloudflareException` 立即抛出不轮换、设置 `customBaseUrl` 时锁定域名不轮换；
   - 验证 `Manwaye`、`ManhuaguiMobile`、`JmComic` 等修改 `customBaseUrl` 后 `prepare*Fetch` 生成新域名 URL。
4. **`test/data/remote/cors_proxy_interceptor_test.dart` & `tools/cors_proxy.test.js`**：
   - 拦截器按路由器注入 `X-Proxy-Target-Policy` 头；
   - `cors_proxy.js` 动态 `POST /__proxy_config` 的 `hostRules` 后缀分流、`X-Proxy-Target-Policy: DIRECT` 绕过全局代理、以及自定义上游代理转发真实本地测试服务。
5. **`test/presentation/settings/plugin_network_dialog_test.dart`**：插件管理列表状态展示、打开对话框切换四档策略与自定义域名并持久化至 `SettingsCubit`。
