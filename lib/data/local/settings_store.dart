import 'package:equatable/equatable.dart';
import 'package:comic_reader/app/theme/app_theme.dart';
import 'package:comic_reader/core/models/source_network_config.dart';
import 'local_storage.dart';

/// Reading layout mode.
enum LayoutMode { horizontal, vertical }

/// Reading direction.
enum ReadingDirection { ltr, rtl }

/// Image scale/fit mode in the reader.
enum ScaleType { fitScreen, fitWidth, fitHeight, original }

/// Discovery screen layout mode.
enum DiscoveryViewMode { grid, list }

/// Dual-page spread mode in horizontal reader layout.
enum DualPageMode { single, auto, dual }

DualPageMode _parseDualPageMode(Object? raw) {
  if (raw is String) {
    for (final mode in DualPageMode.values) {
      if (mode.name == raw) return mode;
    }
  }
  return DualPageMode.single;
}

/// Sentinel used by [AppSettings.copyWith] to distinguish "argument omitted"
/// from "argument explicitly set to null" for nullable fields (needed so a
/// caller can clear [AppSettings.downloadDirectory] back to the platform
/// default). Plain `x ?? this.x` cannot express that: it would silently
/// ignore an explicit null and keep the previous value.
const _unset = Object();

/// User-configurable settings data class.
class AppSettings extends Equatable {
  final AppThemeMode themeMode;
  final LayoutMode layoutMode;
  final ReadingDirection readingDirection;
  final bool autoPageTurn;
  final int autoPageTurnInterval; // seconds
  final Set<String> disabledSources;
  final bool proxyEnabled;
  final String proxyAddress; // e.g. "127.0.0.1:2222"
  final bool adultUnlocked;
  // --- Reader enhancements (phase 2) ---
  final bool keepScreenOn; // wakelock; no-op on non-mobile
  final ScaleType scaleType; // paged image fit
  final bool showPageNumber; // show page indicator overlay
  final bool volumeKeyTurn; // volume keys turn pages (Android only)
  final bool tapZonesInvert; // invert left/right tap zones
  final bool showTapZones; // show tap-zone overlay hint
  final DiscoveryViewMode discoveryViewMode; // grid or list layout
  // --- Manga translation feature toggle ---
  /// 漫画翻译功能总开关。关闭时阅读器顶栏不显示翻译按钮，功能入口对用户隐身。
  /// 默认关闭：需要下载约 460MB 模型 + 自备 AI API Key。
  final bool mangaTranslationEnabled;
  // --- Custom download storage location (macOS/Windows only) ---
  /// Absolute path to a user-chosen download storage directory. `null`
  /// means use the platform default (see `ChapterCacheService._cachePath`).
  final String? downloadDirectory;
  /// 本地最近搜索历史记录（最新在前）。
  final List<String> searchHistory;
  /// 按数据源 ID 存储的分源网络与自定义域名配置（默认项不落盘）。
  final Map<String, SourceNetworkConfig> sourceNetworkConfigs;
  /// 双页跨页拼接模式（仅横向翻页模式生效）。
  final DualPageMode dualPageMode;
  /// 双页模式下每章首页（封面）单独成屏。
  final bool dualPageCoverAlone;
  /// 自动裁剪页面纯白/纯黑外框白边。
  final bool cropBorders;

  const AppSettings({
    this.themeMode = AppThemeMode.system,
    this.layoutMode = LayoutMode.vertical,
    this.readingDirection = ReadingDirection.ltr,
    this.autoPageTurn = false,
    this.autoPageTurnInterval = 5,
    this.disabledSources = const {},
    this.proxyEnabled = false,
    this.proxyAddress = '127.0.0.1:2222',
    this.adultUnlocked = false,
    this.keepScreenOn = false,
    this.scaleType = ScaleType.fitWidth,
    this.showPageNumber = true,
    this.volumeKeyTurn = false,
    this.tapZonesInvert = false,
    this.showTapZones = false,
    this.discoveryViewMode = DiscoveryViewMode.grid,
    this.mangaTranslationEnabled = false,
    this.downloadDirectory,
    this.searchHistory = const [],
    this.sourceNetworkConfigs = const {},
    this.dualPageMode = DualPageMode.single,
    this.dualPageCoverAlone = true,
    this.cropBorders = false,
  });

  AppSettings copyWith({
    AppThemeMode? themeMode,
    LayoutMode? layoutMode,
    ReadingDirection? readingDirection,
    bool? autoPageTurn,
    int? autoPageTurnInterval,
    Set<String>? disabledSources,
    bool? proxyEnabled,
    String? proxyAddress,
    bool? adultUnlocked,
    bool? keepScreenOn,
    ScaleType? scaleType,
    bool? showPageNumber,
    bool? volumeKeyTurn,
    bool? tapZonesInvert,
    bool? showTapZones,
    DiscoveryViewMode? discoveryViewMode,
    bool? mangaTranslationEnabled,
    Object? downloadDirectory = _unset,
    List<String>? searchHistory,
    Map<String, SourceNetworkConfig>? sourceNetworkConfigs,
    DualPageMode? dualPageMode,
    bool? dualPageCoverAlone,
    bool? cropBorders,
  }) {
    return AppSettings(
      themeMode: themeMode ?? this.themeMode,
      layoutMode: layoutMode ?? this.layoutMode,
      readingDirection: readingDirection ?? this.readingDirection,
      autoPageTurn: autoPageTurn ?? this.autoPageTurn,
      autoPageTurnInterval: autoPageTurnInterval ?? this.autoPageTurnInterval,
      disabledSources: disabledSources ?? this.disabledSources,
      proxyEnabled: proxyEnabled ?? this.proxyEnabled,
      proxyAddress: proxyAddress ?? this.proxyAddress,
      adultUnlocked: adultUnlocked ?? this.adultUnlocked,
      keepScreenOn: keepScreenOn ?? this.keepScreenOn,
      scaleType: scaleType ?? this.scaleType,
      showPageNumber: showPageNumber ?? this.showPageNumber,
      volumeKeyTurn: volumeKeyTurn ?? this.volumeKeyTurn,
      tapZonesInvert: tapZonesInvert ?? this.tapZonesInvert,
      showTapZones: showTapZones ?? this.showTapZones,
      discoveryViewMode: discoveryViewMode ?? this.discoveryViewMode,
      mangaTranslationEnabled:
          mangaTranslationEnabled ?? this.mangaTranslationEnabled,
      downloadDirectory: identical(downloadDirectory, _unset)
          ? this.downloadDirectory
          : downloadDirectory as String?,
      searchHistory: searchHistory ?? this.searchHistory,
      sourceNetworkConfigs: sourceNetworkConfigs ?? this.sourceNetworkConfigs,
      dualPageMode: dualPageMode ?? this.dualPageMode,
      dualPageCoverAlone: dualPageCoverAlone ?? this.dualPageCoverAlone,
      cropBorders: cropBorders ?? this.cropBorders,
    );
  }

  Map<String, dynamic> toJson() => {
        'themeMode': themeMode.index,
        'layoutMode': layoutMode.index,
        'readingDirection': readingDirection.index,
        'autoPageTurn': autoPageTurn,
        'autoPageTurnInterval': autoPageTurnInterval,
        'disabledSources': disabledSources.toList(),
        'proxyEnabled': proxyEnabled,
        'proxyAddress': proxyAddress,
        'adultUnlocked': adultUnlocked,
        'keepScreenOn': keepScreenOn,
        'scaleType': scaleType.index,
        'showPageNumber': showPageNumber,
        'volumeKeyTurn': volumeKeyTurn,
        'tapZonesInvert': tapZonesInvert,
        'showTapZones': showTapZones,
        'discoveryViewMode': discoveryViewMode.index,
        'mangaTranslationEnabled': mangaTranslationEnabled,
        'downloadDirectory': downloadDirectory,
        'searchHistory': searchHistory,
        'sourceNetworkConfigs': <String, dynamic>{
          for (final entry in sourceNetworkConfigs.entries)
            if (!entry.value.isDefault) entry.key: entry.value.toJson(),
        },
        'dualPageMode': dualPageMode.name,
        'dualPageCoverAlone': dualPageCoverAlone,
        'cropBorders': cropBorders,
      };

  factory AppSettings.fromJson(Map<String, dynamic> json) {
    final rawHistory = json['searchHistory'];
    final parsedHistory = rawHistory is List
        ? rawHistory
            .whereType<String>()
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList(growable: false)
        : const <String>[];

    final rawSourceConfigs = json['sourceNetworkConfigs'];
    final parsedSourceConfigs = <String, SourceNetworkConfig>{};
    if (rawSourceConfigs is Map) {
      rawSourceConfigs.forEach((key, value) {
        if (key is String && key.trim().isNotEmpty && value is Map) {
          final cfg = SourceNetworkConfig.fromJson(
            Map<String, dynamic>.from(value),
          );
          if (!cfg.isDefault) {
            parsedSourceConfigs[key] = cfg;
          }
        }
      });
    }

    return AppSettings(
      themeMode: AppThemeMode.values[json['themeMode'] as int? ?? 3],
      layoutMode: LayoutMode.values[json['layoutMode'] as int? ?? 1],
      readingDirection:
          ReadingDirection.values[json['readingDirection'] as int? ?? 0],
      autoPageTurn: json['autoPageTurn'] as bool? ?? false,
      autoPageTurnInterval: json['autoPageTurnInterval'] as int? ?? 5,
      disabledSources: (json['disabledSources'] as List<dynamic>?)
              ?.map((e) => e as String)
              .toSet() ??
          {},
      proxyEnabled: json['proxyEnabled'] as bool? ?? false,
      proxyAddress: json['proxyAddress'] as String? ?? '127.0.0.1:2222',
      adultUnlocked: json['adultUnlocked'] as bool? ?? false,
      keepScreenOn: json['keepScreenOn'] as bool? ?? false,
      scaleType: ScaleType.values[json['scaleType'] as int? ?? 1],
      showPageNumber: json['showPageNumber'] as bool? ?? true,
      volumeKeyTurn: json['volumeKeyTurn'] as bool? ?? false,
      tapZonesInvert: json['tapZonesInvert'] as bool? ?? false,
      showTapZones: json['showTapZones'] as bool? ?? false,
      discoveryViewMode:
          DiscoveryViewMode.values[json['discoveryViewMode'] as int? ?? 0],
      mangaTranslationEnabled:
          json['mangaTranslationEnabled'] as bool? ?? false,
      downloadDirectory: json['downloadDirectory'] as String?,
      searchHistory: parsedHistory,
      sourceNetworkConfigs: parsedSourceConfigs,
      dualPageMode: _parseDualPageMode(json['dualPageMode']),
      dualPageCoverAlone: json['dualPageCoverAlone'] is bool
          ? json['dualPageCoverAlone'] as bool
          : true,
      cropBorders: json['cropBorders'] is bool
          ? json['cropBorders'] as bool
          : false,
    );
  }

  @override
  List<Object?> get props => [
        themeMode,
        layoutMode,
        readingDirection,
        autoPageTurn,
        autoPageTurnInterval,
        disabledSources,
        proxyEnabled,
        proxyAddress,
        adultUnlocked,
        keepScreenOn,
        scaleType,
        showPageNumber,
        volumeKeyTurn,
        tapZonesInvert,
        showTapZones,
        discoveryViewMode,
        mangaTranslationEnabled,
        downloadDirectory,
        searchHistory,
        sourceNetworkConfigs,
        dualPageMode,
        dualPageCoverAlone,
        cropBorders,
      ];
}

/// Manages user preferences persistence.
class SettingsStore {
  final LocalStorage _storage;
  static const _key = 'settings';

  AppSettings? _cache;

  SettingsStore({required LocalStorage storage}) : _storage = storage;

  Future<AppSettings> load() async {
    if (_cache != null) return _cache!;
    final data = await _storage.read(_key);
    if (data == null) {
      _cache = const AppSettings();
      return _cache!;
    }
    _cache = AppSettings.fromJson(data);
    return _cache!;
  }

  Future<void> save(AppSettings settings) async {
    _cache = settings;
    await _storage.write(_key, settings.toJson());
  }

  /// 新增一条搜索历史记录：去除首尾空白、忽略空串、忽略大小写去重置顶，最多保留 [maxItems] 条。
  Future<List<String>> addSearchHistory(
    String query, {
    int maxItems = 20,
  }) async {
    final current = await load();
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      return List<String>.unmodifiable(current.searchHistory);
    }
    final normalized = trimmed.toLowerCase();
    final updated = <String>[
      trimmed,
      ...current.searchHistory.where((item) => item.toLowerCase() != normalized),
    ].take(maxItems).toList(growable: false);
    await save(current.copyWith(searchHistory: updated));
    return updated;
  }

  /// 删除指定搜索历史词条并保存。
  Future<List<String>> removeSearchHistory(String query) async {
    final current = await load();
    final normalized = query.trim().toLowerCase();
    final updated = current.searchHistory
        .where((item) => item != query && item.toLowerCase() != normalized)
        .toList(growable: false);
    await save(current.copyWith(searchHistory: updated));
    return updated;
  }

  /// 清空全部搜索历史记录并保存。
  Future<void> clearSearchHistory() async {
    final current = await load();
    await save(current.copyWith(searchHistory: const []));
  }
}
