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

  /// Storage keys included in backup export/import.
  ///
  /// Intentionally excluded:
  /// - `auth`: contains per-source login/session credentials. Exporting
  ///   these in a plaintext JSON backup would be a security risk.
  /// - `download_tasks`: the download queue is transient, device-local
  ///   state. Restoring it on another device (or after reinstall) has no
  ///   useful meaning, since the underlying cached files don't travel
  ///   with the backup.
  ///
  /// 参与备份的 storage key 清单。
  ///
  /// 公开是为了让测试能断言它的**完备性** —— 历史上 reading_timeline 漏了
  /// 半年，根因是测试只断言「某些 key 存在」而非「恰好是这些 key」。
  ///
  /// 故意排除：
  /// - `auth` — 含凭据，明文备份有安全风险
  /// - `download_tasks` — 本机瞬时状态，跨设备恢复无意义
  ///
  /// 注意 `reading_history` 与 `reading_timeline` 是 ReadingHistoryStore 里
  /// 两套完全独立的数据（前者是 per-manga 进度 + 已读章节集合，
  /// 后者是最近 200 条阅读时间线），两者都要备份。
  static const List<String> storageKeys = [
    'favorites',
    'reading_history',
    'reading_timeline',
    'settings',
    'update_status',
    'categories',
    'ai_metadata',
    'work_groups',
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

      return true;
    } catch (_) {
      return false;
    }
  }
}
