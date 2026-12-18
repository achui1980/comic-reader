import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get_it/get_it.dart';
import 'package:comic_reader/app/app.dart';
import 'package:comic_reader/app/di/injection.dart';
import 'package:comic_reader/core/models/source_network_config.dart';
import 'package:comic_reader/data/local/auth_store.dart';
import 'package:comic_reader/data/local/settings_store.dart';
import 'package:comic_reader/data/local/chapter_cache_service.dart';
import 'package:comic_reader/data/local/download_manager.dart';
import 'package:comic_reader/data/local/library_update_service.dart';
import 'package:comic_reader/data/local/update_store.dart';
import 'package:comic_reader/data/remote/source_network_router.dart';
import 'package:comic_reader/data/sources/manga_source.dart';
import 'package:comic_reader/data/sources/source_registry.dart';
import 'package:comic_reader/presentation/common/login_dialog.dart';
import 'package:comic_reader/app/router/app_router.dart';
import 'package:comic_reader/core/update/app_update_service.dart';
import 'package:comic_reader/presentation/common/app_update_dialog.dart';

/// Bypass SSL certificate verification for sites with problematic certs
/// (e.g., manhuagui.com behind Cloudflare)
/// Also configures global and per-source HTTP proxy routing via [SourceNetworkRouter].
class MyHttpOverrides extends HttpOverrides {
  final SourceNetworkRouter router;
  final bool? _isAndroidOverride;

  MyHttpOverrides({
    bool? proxyEnabled,
    String? proxyAddress,
    SourceNetworkRouter? router,
    bool? isAndroid,
  })  : router = router ?? SourceNetworkRouter(),
        _isAndroidOverride = isAndroid {
    if (router == null || proxyEnabled != null || proxyAddress != null) {
      this.router.updateGlobalProxy(
            enabled: proxyEnabled ?? this.router.globalProxyEnabled,
            address: proxyAddress ??
                (router != null
                    ? this.router.globalProxyAddress
                    : '127.0.0.1:2222'),
          );
    }
  }

  bool get proxyEnabled => router.globalProxyEnabled;
  set proxyEnabled(bool value) {
    router.updateGlobalProxy(enabled: value, address: router.globalProxyAddress);
  }

  String get proxyAddress => router.globalProxyAddress;
  set proxyAddress(String value) {
    router.updateGlobalProxy(enabled: router.globalProxyEnabled, address: value);
  }

  bool get _isAndroid => _isAndroidOverride ?? (!kIsWeb && Platform.isAndroid);

  /// Hosts that bypass the global HTTP proxy by default unless overridden per source.
  static const Set<String> proxyBypassHosts =
      SourceNetworkRouter.defaultBypassHosts;

  /// Whether [host] is covered by [proxyBypassHosts].
  ///
  /// Suffix match is anchored on a dot so `not51manga.com` does not match
  /// `51manga.com`.
  static bool shouldBypassProxy(String host) =>
      SourceNetworkRouter.isDefaultBypassHost(host);

  /// Update global proxy config at runtime (called from settings).
  void updateProxy({required bool enabled, required String address}) {
    router.updateGlobalProxy(enabled: enabled, address: address);
  }

  /// Update per-source proxy rules at runtime.
  void updateSourceConfigs({
    required Iterable<MangaSource> sources,
    required Map<String, SourceNetworkConfig> configs,
  }) {
    router.updateSourceConfigs(sources: sources, configs: configs);
  }

  /// Resolve the `dart:io` `HttpClient.findProxy` directive for [uri].
  String findProxy(Uri uri) {
    return router
        .resolveForHost(uri.host)
        .toFindProxyString(isAndroid: _isAndroid);
  }

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.badCertificateCallback =
        (X509Certificate cert, String host, int port) => true;
    client.findProxy = findProxy;
    return client;
  }
}

Future<void> _syncWebProxyHostRules(SourceNetworkRouter router) async {
  try {
    await Dio().post(
      'http://localhost:9090/__proxy_config',
      data: {'hostRules': router.buildWebHostRules()},
    );
  } catch (e) {
    debugPrint('[proxy] 启动同步 Web 分源代理规则失败: $e');
  }
}

/// 初始化启动阶段的凭据恢复、网络代理与自定义域名策略，并在策略就绪后触发支持静默登录源的自动登录。
Future<void> initializeStartupNetworkAndAuth({
  required AuthStore authStore,
  required SettingsStore settingsStore,
  required SourceRegistry registry,
  required SourceNetworkRouter networkRouter,
  MyHttpOverrides? httpOverrides,
  Future<bool> Function(MangaSource source) autoLogin = tryAutoLogin,
}) async {
  await authStore.init();
  for (final source in registry.all) {
    final extra = authStore.getExtra(source.id);
    if (extra != null && extra.isNotEmpty) {
      source.syncExtraData(extra);
    }
  }

  // Load settings and apply BEFORE silent auto-login so customBaseUrl & proxy are active
  final appSettings = await settingsStore.load();
  registry.setDisabledSources(appSettings.disabledSources);
  registry.setAdultUnlocked(appSettings.adultUnlocked);
  registry.applyNetworkConfigs(appSettings.sourceNetworkConfigs);
  // On macOS, a stored custom download directory was originally granted
  // via FilePicker's NSOpenPanel, which under App Sandbox only remains
  // writable for the process lifetime. Resolve the persisted
  // security-scoped bookmark (see DownloadDirectoryBookmark.swift) to
  // restore write access after a full app relaunch, preferring it over the
  // raw stored path. Only attempted when a custom directory is actually
  // set — if the user has reset to the platform default (downloadDirectory
  // == null), a stale bookmark from a previously-chosen directory must
  // never resurrect that old path.
  if (!kIsWeb && Platform.isMacOS && appSettings.downloadDirectory != null) {
    final resolvedBookmarkPath = await resolveDownloadDirectoryBookmark();
    ChapterCacheService.customDownloadDirectory =
        resolvedBookmarkPath ?? appSettings.downloadDirectory;
  } else {
    ChapterCacheService.customDownloadDirectory = appSettings.downloadDirectory;
  }

  // Apply global and per-source proxy settings from persisted config
  networkRouter.update(
    globalProxyEnabled: appSettings.proxyEnabled,
    globalProxyAddress: appSettings.proxyAddress,
    sources: registry.all,
    configs: appSettings.sourceNetworkConfigs,
  );
  if (!kIsWeb) {
    httpOverrides?.updateProxy(
      enabled: appSettings.proxyEnabled,
      address: appSettings.proxyAddress,
    );
    httpOverrides?.updateSourceConfigs(
      sources: registry.all,
      configs: appSettings.sourceNetworkConfigs,
    );
  } else {
    unawaited(_syncWebProxyHostRules(networkRouter));
  }

  // Auto-login sources that support silent login (e.g. PicaComic) AFTER
  // network router, HttpOverrides, and customBaseUrl are active.
  for (final source in registry.all) {
    if (source.supportsAutoLogin && !source.isAuthenticated) {
      // Fire and forget - don't block app startup
      unawaited(autoLogin(source));
    }
  }
}

void main() async {
  // Install HttpOverrides early (proxy config will be updated after settings load)
  final sourceNetworkRouter = SourceNetworkRouter();
  final httpOverrides = MyHttpOverrides(router: sourceNetworkRouter);
  HttpOverrides.global = httpOverrides;
  WidgetsFlutterBinding.ensureInitialized();

  // Allow all orientations
  SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);

  // Configure dependency injection
  GetIt.instance.registerSingleton<SourceNetworkRouter>(sourceNetworkRouter);
  configureDependencies();

  // Register the HttpOverrides instance so settings can update it later
  GetIt.instance.registerSingleton<MyHttpOverrides>(httpOverrides);

  // Initialize download manager
  await GetIt.instance<DownloadManager>().init();

  await initializeStartupNetworkAndAuth(
    authStore: GetIt.instance<AuthStore>(),
    settingsStore: GetIt.instance<SettingsStore>(),
    registry: GetIt.instance<SourceRegistry>(),
    networkRouter: GetIt.instance<SourceNetworkRouter>(),
    httpOverrides: httpOverrides,
  );

  runApp(const ComicReaderApp());

  // 冷启动延迟 3 秒后执行书架自动巡检，且 30 分钟冷却期内跳过，避免抢占首屏网络与 WebView 通道。
  unawaited(scheduleStartupLibraryUpdate());

  // Fire-and-forget: silently check for a newer app release on GitHub.
  // Only shows a dialog if an update is actually found; all errors are
  // swallowed so this never affects app startup.
  WidgetsBinding.instance.addPostFrameCallback((_) async {
    try {
      final info = await GetIt.instance<AppUpdateService>().checkForUpdate();
      final ctx = AppRouter.navigatorKey.currentContext;
      if (info != null && ctx != null && ctx.mounted) {
        showAppUpdateDialog(ctx, info, GetIt.instance<AppUpdateService>());
      }
    } catch (e) {
      debugPrint('[update] 启动时检查更新失败: $e');
    }
  });
}

/// 冷启动自动更新巡检调度：延迟 [delay] 后检查上次巡检时间，不足 [cooldown] 则跳过。
Future<void> scheduleStartupLibraryUpdate({
  Duration delay = const Duration(seconds: 3),
  Duration cooldown = const Duration(minutes: 30),
  DateTime Function()? now,
}) async {
  try {
    await Future<void>.delayed(delay);
    final updateStore = GetIt.instance<UpdateStore>();
    final lastAutoUpdateAt = await updateStore.getLastAutoUpdateAt();
    final currentTime = (now ?? DateTime.now)();
    if (lastAutoUpdateAt != null &&
        currentTime.difference(lastAutoUpdateAt) < cooldown) {
      return;
    }
    await GetIt.instance<LibraryUpdateService>().runUpdate(isAuto: true);
  } catch (e) {
    debugPrint('[library-update] 启动自动巡检失败: $e');
  }
}
