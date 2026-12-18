import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get_it/get_it.dart';
import 'package:comic_reader/app/app.dart';
import 'package:comic_reader/app/di/injection.dart';
import 'package:comic_reader/data/local/auth_store.dart';
import 'package:comic_reader/data/local/settings_store.dart';
import 'package:comic_reader/data/local/chapter_cache_service.dart';
import 'package:comic_reader/data/local/download_manager.dart';
import 'package:comic_reader/data/local/library_update_service.dart';
import 'package:comic_reader/data/local/update_store.dart';
import 'package:comic_reader/data/sources/source_registry.dart';
import 'package:comic_reader/presentation/common/login_dialog.dart';
import 'package:comic_reader/app/router/app_router.dart';
import 'package:comic_reader/core/update/app_update_service.dart';
import 'package:comic_reader/presentation/common/app_update_dialog.dart';

/// Bypass SSL certificate verification for sites with problematic certs
/// (e.g., manhuagui.com behind Cloudflare)
/// Also configures HTTP proxy when enabled in settings.
class MyHttpOverrides extends HttpOverrides {
  bool proxyEnabled;
  String proxyAddress;

  MyHttpOverrides({this.proxyEnabled = false, this.proxyAddress = '127.0.0.1:2222'});

  /// Hosts that must never be routed through the configured HTTP proxy, even
  /// when the proxy is enabled.
  ///
  /// Some sites refuse traffic from datacentre / VPN exit IPs. 51manga's origin
  /// (openresty) IP-bans such exits and then answers every CDN cache MISS with a
  /// 159-byte `403 Forbidden` page while cached URLs still return 200 — so the
  /// failure looks intermittent rather than like a block. These sites are
  /// reachable on a normal residential connection, so they go out direct.
  ///
  /// Matched by host suffix, so `51manga.com` also covers `www.` and `m.`.
  static const Set<String> proxyBypassHosts = {
    '51manga.com',
    'baipiaoguai.org', // 51manga's image CDN — keep on the same exit IP as the pages
  };

  /// Whether [host] is covered by [proxyBypassHosts].
  ///
  /// Suffix match is anchored on a dot so `not51manga.com` does not match
  /// `51manga.com`.
  static bool shouldBypassProxy(String host) {
    final normalized = host.toLowerCase();
    return proxyBypassHosts.any(
      (domain) => normalized == domain || normalized.endsWith('.$domain'),
    );
  }

  /// Update proxy config at runtime (called from settings).
  void updateProxy({required bool enabled, required String address}) {
    proxyEnabled = enabled;
    proxyAddress = address;
  }

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.badCertificateCallback =
        (X509Certificate cert, String host, int port) => true;
    client.findProxy = (uri) {
      if (!proxyEnabled || proxyAddress.isEmpty) {
        return 'DIRECT';
      }
      // Sites that reject proxy/VPN exit IPs must use the device's own route.
      if (shouldBypassProxy(uri.host)) {
        return 'DIRECT';
      }
      // Android emulator uses 10.0.2.2 to reach host machine's localhost.
      var addr = proxyAddress;
      if (Platform.isAndroid && (addr.startsWith('127.0.0.1') || addr.startsWith('localhost'))) {
        addr = addr.replaceFirst(RegExp(r'127\.0\.0\.1|localhost'), '10.0.2.2');
      }
      return 'PROXY $addr';
    };
    return client;
  }
}

void main() async {
  // Install HttpOverrides early (proxy config will be updated after settings load)
  final httpOverrides = MyHttpOverrides();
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
  configureDependencies();

  // Register the HttpOverrides instance so settings can update it later
  GetIt.instance.registerSingleton<MyHttpOverrides>(httpOverrides);

  // Initialize download manager
  await GetIt.instance<DownloadManager>().init();

  // Initialize auth store and restore cookies to sources
  final authStore = GetIt.instance<AuthStore>();
  await authStore.init();
  final registry = GetIt.instance<SourceRegistry>();
  for (final source in registry.all) {
    final extra = authStore.getExtra(source.id);
    if (extra != null && extra.isNotEmpty) {
      source.syncExtraData(extra);
    }
  }

  // Auto-login sources that support silent login (e.g. PicaComic) if needed.
  for (final source in registry.all) {
    if (source.supportsAutoLogin && !source.isAuthenticated) {
      // Fire and forget - don't block app startup
      tryAutoLogin(source);
    }
  }

  // Load settings and apply
  final settingsStore = GetIt.instance<SettingsStore>();
  final appSettings = await settingsStore.load();
  registry.setDisabledSources(appSettings.disabledSources);
  registry.setAdultUnlocked(appSettings.adultUnlocked);
  // On macOS, a stored custom download directory was originally granted
  // via FilePicker's NSOpenPanel, which under App Sandbox only remains
  // writable for the process lifetime. Resolve the persisted
  // security-scoped bookmark (see DownloadDirectoryBookmark.swift) to
  // restore write access after a full app relaunch, preferring it over the
  // raw stored path. Only attempted when a custom directory is actually
  // set — if the user has reset to the platform default (downloadDirectory
  // == null), a stale bookmark from a previously-chosen directory must
  // never resurrect that old path.
  if (Platform.isMacOS && appSettings.downloadDirectory != null) {
    final resolvedBookmarkPath = await resolveDownloadDirectoryBookmark();
    ChapterCacheService.customDownloadDirectory =
        resolvedBookmarkPath ?? appSettings.downloadDirectory;
  } else {
    ChapterCacheService.customDownloadDirectory = appSettings.downloadDirectory;
  }

  // Apply proxy settings from persisted config
  if (!kIsWeb) {
    httpOverrides.updateProxy(
      enabled: appSettings.proxyEnabled,
      address: appSettings.proxyAddress,
    );
  }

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
