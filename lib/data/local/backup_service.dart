import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'local_storage.dart';

/// Handles full app data backup and restore.
class BackupService {
  final LocalStorage _storage;

  static const _version = 1;

  /// 参与备份的 LocalStorage key 清单。
  ///
  /// 公开是为了让测试能断言它的**完备性** —— 历史上 reading_timeline 漏了
  /// 半年、`ai_config` 漏到本次修复，根因都是测试只断言「某些 key 存在」，
  /// 或只断言「恰好等于另一份硬编码列表」，都抓不住「新增了一个 store 却
  /// 忘了在这里表态」。真正的门禁是扫描式的，见
  /// `test/data/local/backup_service_test.dart` 与 [intentionallyExcludedKeys]。
  ///
  /// 注意 `reading_history` 与 `reading_timeline` 是 ReadingHistoryStore 里
  /// 两套完全独立的数据（前者是 per-manga 进度 + 已读章节集合，
  /// 后者是最近 200 条阅读时间线），两者都要备份。
  ///
  /// `ai_config` 只承载非密配置（enabled/provider/baseUrl/model，见
  /// `AiConfig.toJson`），API key 走 SecureStore 的独立 key `ai_api_key`，
  /// 不在 LocalStorage 里，因此备份它没有泄密风险 —— 换机恢复后用户拿回
  /// provider/baseUrl/model，只需重新填 API key。
  static const List<String> storageKeys = [
    'favorites',
    'reading_history',
    'reading_timeline',
    'settings',
    'update_status',
    'categories',
    'ai_metadata',
    'work_groups',
    'ai_config',
    'manga_reader_prefs',
  ];

  /// **故意**不参与备份的 LocalStorage key 清单。
  ///
  /// 存在的理由：把「故意排除」从注释里的口头承诺变成可测的代码事实。
  /// 完备性测试断言「每个在 lib 里被声明的 LocalStorage key，要么在
  /// [storageKeys] 里、要么在这里」—— 于是新增一个 store 时，不表态就红。
  ///
  /// - `auth` — 含 per-source 登录/会话凭据，明文 JSON 备份有安全风险
  /// - `download_tasks` — 下载队列是本机瞬时状态，底层缓存文件不随备份
  ///   走，跨设备（或重装后）恢复它没有意义
  static const List<String> intentionallyExcludedKeys = [
    'auth',
    'download_tasks',
  ];

  BackupService({required LocalStorage storage}) : _storage = storage;

  /// Export all app data as a JSON string.
  Future<String> exportData() async {
    final data = <String, dynamic>{
      'version': _version,
      'timestamp': DateTime.now().toIso8601String(),
      'app': 'comic-reader',
    };

    for (final key in storageKeys) {
      final value = await _storage.read(key);
      if (value != null) {
        data[key] = value;
      }
    }

    return jsonEncode(data);
  }

  /// Share the backup file via system share sheet.
  Future<void> shareBackup() async {
    final json = await exportData();

    if (kIsWeb) {
      throw UnsupportedError('Backup share not supported on web');
    }

    final dir = await getTemporaryDirectory();
    final timestamp = DateTime.now().toIso8601String().replaceAll(':', '-').split('.').first;
    final file = File('${dir.path}/comic_reader_backup_$timestamp.json');
    await file.writeAsString(json);

    await Share.shareXFiles(
      [XFile(file.path)],
      subject: 'Comic Reader Backup',
    );

    // Clean up temp file after sharing
    try {
      await file.delete();
    } catch (e) {
      debugPrint('[BackupService] Failed to delete temp backup file: $e');
    }
  }

  /// Import data from a JSON string. Returns true on success.
  Future<bool> importData(String jsonString) async {
    try {
      final data = jsonDecode(jsonString) as Map<String, dynamic>;

      // Validate
      if (data['app'] != 'comic-reader') return false;
      final version = data['version'] as int? ?? 0;
      if (version < 1) return false;

      // Restore each key
      for (final key in storageKeys) {
        if (data.containsKey(key) && data[key] is Map<String, dynamic>) {
          await _storage.write(key, data[key] as Map<String, dynamic>);
        }
      }

      await _cleanupOrphanCategoryIds(data);

      return true;
    } catch (e) {
      debugPrint('[backup] 恢复备份失败: $e');
      return false;
    }
  }

  /// 清理恢复后 favorites 中引用了不存在分类的孤儿 categoryIds。
  Future<void> _cleanupOrphanCategoryIds(
    Map<String, dynamic> backupData,
  ) async {
    final favoritesData = await _readRestoredSection('favorites', backupData);
    if (favoritesData == null) return;
    final rawItems = favoritesData['items'];
    if (rawItems is! List) return;

    final categoriesData = await _readRestoredSection('categories', backupData);
    final validCategoryIds = <String>{};
    final rawCategories = categoriesData?['items'];
    if (rawCategories is List) {
      for (final entry in rawCategories) {
        if (entry is Map && entry['id'] is String) {
          validCategoryIds.add(entry['id'] as String);
        }
      }
    }

    var hasOrphans = false;
    final cleanedItems = rawItems.map((entry) {
      if (entry is! Map) return entry;
      final item = Map<String, dynamic>.from(entry);
      final rawCats = item['categoryIds'];
      if (rawCats is List) {
        final filtered = rawCats
            .whereType<String>()
            .where(validCategoryIds.contains)
            .toList();
        if (filtered.length != rawCats.length) {
          hasOrphans = true;
          if (filtered.isEmpty) {
            item.remove('categoryIds');
          } else {
            item['categoryIds'] = filtered;
          }
        }
      }
      return item;
    }).toList();

    if (hasOrphans) {
      await _storage.write('favorites', {
        ...favoritesData,
        'items': cleanedItems,
      });
    }
  }

  Future<Map<String, dynamic>?> _readRestoredSection(
    String sectionName,
    Map<String, dynamic> backupData,
  ) async {
    try {
      final stored = await _storage.read(sectionName);
      if (stored != null) return stored;
    } catch (_) {
      // 兼容仅 stub 了 write 而未 stub read 的单元测试替身
    }
    final fromBackup = backupData[sectionName];
    return fromBackup is Map<String, dynamic> ? fromBackup : null;
  }
}
