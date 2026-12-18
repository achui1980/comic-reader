import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:comic_reader/data/local/backup_service.dart';
import 'package:comic_reader/data/local/local_storage.dart';

class MockLocalStorage extends Mock implements LocalStorage {}

/// 目录清单：所有会声明 LocalStorage key 的地方。
///
/// 新增一个持久化 store 时若放到别的目录，这里也要加 —— 否则扫描看不见它。
/// 为了让「扫描瞎了」不至于静默通过，下面的完备性测试是**双向**断言：
/// 扫描结果既不能多出未表态的 key，也不能少于 BackupService 已声明的 key。
const _keyDeclarationDirs = <String>[
  'lib/data/local',
  'lib/core/ai',
];

/// 匹配 `static const _key = 'xxx';` 这类 key 常量声明。
final _keyConstPattern = RegExp(r"static\s+const\s+(\w+)\s*=\s*'([^']*)'\s*;");

/// 扫描 [_keyDeclarationDirs] 下所有 .dart 文件，提取 LocalStorage key 字面量。
///
/// 返回 key 字面量 → 声明位置（用于失败信息里指名道姓）。
Map<String, String> _scanLocalStorageKeys() {
  final found = <String, String>{};
  for (final dirPath in _keyDeclarationDirs) {
    final dir = Directory(dirPath);
    if (!dir.existsSync()) {
      fail('扫描目录 $dirPath 不存在，完备性扫描已失效，请更新 _keyDeclarationDirs');
    }
    for (final entity in dir.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final lines = entity.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final match = _keyConstPattern.firstMatch(lines[i]);
        if (match == null) continue;
        final ident = match.group(1)!;
        // 只认 key 常量：`_key` 或以 Key 结尾（_storeKey/_timelineKey/…）。
        if (ident != '_key' && !ident.endsWith('Key')) continue;
        // SecureStore 的 key 不落在 LocalStorage 里（例如 ai_config.dart 的
        // _apiKeySecureKey = 'ai_api_key' 走 SecureStore），不参与备份清单。
        if (ident.contains('Secure')) continue;
        found[match.group(2)!] = '${entity.path}:${i + 1} ($ident)';
      }
    }
  }
  return found;
}

void main() {
  late MockLocalStorage storage;
  late BackupService service;

  setUp(() {
    storage = MockLocalStorage();
    service = BackupService(storage: storage);
  });

  group('BackupService 备份 key 完备性', () {
    test('lib 里声明的每个 LocalStorage key 都必须表态（备份或明确排除）', () {
      // 这一条是真门禁：它不和另一份硬编码列表比，而是去扫源码里实际声明的
      // key 常量。reading_timeline 漏半年、ai_config 漏到本次修复，都是
      // 「新增 store 却没在 BackupService 表态」，只有扫描式断言抓得住。
      final scanned = _scanLocalStorageKeys();
      final declared = {
        ...BackupService.storageKeys,
        ...BackupService.intentionallyExcludedKeys,
      };

      final unaccounted = <String>[];
      scanned.forEach((key, where) {
        if (!declared.contains(key)) unaccounted.add("'$key' 声明于 $where");
      });
      expect(
        unaccounted,
        isEmpty,
        reason: '以下 LocalStorage key 既不在 BackupService.storageKeys 里，'
            '也不在 intentionallyExcludedKeys 里，请明确表态：\n'
            '${unaccounted.join('\n')}',
      );

      // 反向：扫描必须能看到 BackupService 声明的每个 key。任何一项看不见，
      // 说明扫描规则（目录/正则）已经跟不上代码，这个门禁形同虚设。
      final invisible =
          declared.where((key) => !scanned.containsKey(key)).toList();
      expect(
        invisible,
        isEmpty,
        reason: '扫描没找到这些已声明的 key：$invisible。'
            '说明 _keyDeclarationDirs 或 _keyConstPattern 已过时，'
            '完备性门禁已失效。',
      );
    });

    test('storageKeys 与 intentionallyExcludedKeys 不相交且各自无重复', () {
      final included = BackupService.storageKeys;
      final excluded = BackupService.intentionallyExcludedKeys;
      expect(included.toSet().length, included.length, reason: 'storageKeys 有重复项');
      expect(excluded.toSet().length, excluded.length,
          reason: 'intentionallyExcludedKeys 有重复项');
      expect(included.toSet().intersection(excluded.toSet()), isEmpty,
          reason: '同一个 key 不能既备份又排除');
    });
  });

  group('BackupService.exportData', () {
    test('includes all expected storage keys when present', () async {
      when(() => storage.read(any())).thenAnswer((invocation) async {
        final key = invocation.positionalArguments.first as String;
        return {'value': key};
      });

      final json = await service.exportData();
      final data = jsonDecode(json) as Map<String, dynamic>;

      expect(data['app'], 'comic-reader');
      expect(data['version'], 1);
      // 遍历 storageKeys 而不是再抄一份字面量：整个文件只留一份真相源。
      for (final key in BackupService.storageKeys) {
        expect(data[key], {'value': key}, reason: 'key "$key" 没有被导出');
      }
    });

    test('never includes intentionally excluded keys', () async {
      when(() => storage.read(any())).thenAnswer((invocation) async {
        final key = invocation.positionalArguments.first as String;
        // Even if these happened to be readable under the same
        // LocalStorage, the backup key list must not request them.
        return {'value': key};
      });

      final json = await service.exportData();
      final data = jsonDecode(json) as Map<String, dynamic>;

      for (final key in BackupService.intentionallyExcludedKeys) {
        expect(data.containsKey(key), isFalse, reason: 'key "$key" 不该被导出');
        verifyNever(() => storage.read(key));
      }
    });

    test('omits keys whose stored value is null', () async {
      when(() => storage.read(any())).thenAnswer((_) async => null);

      final json = await service.exportData();
      final data = jsonDecode(json) as Map<String, dynamic>;

      for (final key in BackupService.storageKeys) {
        expect(data.containsKey(key), isFalse, reason: 'key "$key" should be omitted');
      }
    });
  });

  group('BackupService.importData', () {
    test('restores all new fields (categories/ai_metadata/work_groups/ai_config)',
        () async {
      when(() => storage.write(any(), any())).thenAnswer((_) async {});

      final backup = jsonEncode({
        'app': 'comic-reader',
        'version': 1,
        'categories': {'ids': ['a', 'b']},
        'ai_metadata': {'foo': 'bar'},
        'work_groups': {'g1': ['m1', 'm2']},
        'ai_config': {
          'enabled': true,
          'provider': 'gemini',
          'baseUrl': 'https://example.com',
          'model': 'gemini-1.5-flash',
        },
      });

      final result = await service.importData(backup);

      expect(result, isTrue);
      verify(() => storage.write('categories', {'ids': ['a', 'b']})).called(1);
      verify(() => storage.write('ai_metadata', {'foo': 'bar'})).called(1);
      verify(() => storage.write('work_groups', {'g1': ['m1', 'm2']})).called(1);
      verify(() => storage.write('ai_config', {
            'enabled': true,
            'provider': 'gemini',
            'baseUrl': 'https://example.com',
            'model': 'gemini-1.5-flash',
          })).called(1);
    });

    test('never writes intentionally excluded keys even if present in backup JSON',
        () async {
      when(() => storage.write(any(), any())).thenAnswer((_) async {});

      final backup = jsonEncode({
        'app': 'comic-reader',
        'version': 1,
        'auth': {'token': 'secret'},
        'download_tasks': {'q': []},
      });

      final result = await service.importData(backup);

      expect(result, isTrue);
      for (final key in BackupService.intentionallyExcludedKeys) {
        verifyNever(() => storage.write(key, any()));
      }
    });

    test('rejects backups with wrong app identifier', () async {
      final backup = jsonEncode({'app': 'other-app', 'version': 1});
      final result = await service.importData(backup);
      expect(result, isFalse);
    });

    test('rejects backups with version below 1', () async {
      final backup = jsonEncode({'app': 'comic-reader', 'version': 0});
      final result = await service.importData(backup);
      expect(result, isFalse);
    });

    test('returns false on malformed JSON', () async {
      final result = await service.importData('not valid json{{{');
      expect(result, isFalse);
    });

    test('cleans up orphan categoryIds in favorites after restore', () async {
      final db = <String, Map<String, dynamic>>{};
      when(() => storage.write(any(), any())).thenAnswer((inv) async {
        final key = inv.positionalArguments[0] as String;
        final val = inv.positionalArguments[1] as Map<String, dynamic>;
        db[key] = val;
      });
      when(() => storage.read(any())).thenAnswer((inv) async {
        final key = inv.positionalArguments[0] as String;
        return db[key];
      });

      final backup = jsonEncode({
        'app': 'comic-reader',
        'version': 1,
        'categories': {
          'items': [
            {'id': 'cat_valid_1', 'name': '追更', 'order': 0},
            {'id': 'cat_valid_2', 'name': '完结', 'order': 1},
          ],
        },
        'favorites': {
          'items': [
            {
              'id': 'm1',
              'sourceId': 's1',
              'title': '混合孤儿分类漫画',
              'coverUrl': 'u1',
              'categoryIds': ['cat_valid_1', 'cat_orphan_99'],
            },
            {
              'id': 'm2',
              'sourceId': 's1',
              'title': '全是孤儿分类漫画',
              'coverUrl': 'u2',
              'categoryIds': ['cat_deleted'],
            },
            {
              'id': 'm3',
              'sourceId': 's1',
              'title': '正常分类漫画',
              'coverUrl': 'u3',
              'categoryIds': ['cat_valid_2'],
            },
          ],
        },
      });

      final result = await service.importData(backup);
      expect(result, isTrue);

      final savedItems = (db['favorites']!['items'] as List)
          .cast<Map<String, dynamic>>();
      expect(savedItems[0]['categoryIds'], ['cat_valid_1']);
      expect(savedItems[1].containsKey('categoryIds'), isFalse);
      expect(savedItems[2]['categoryIds'], ['cat_valid_2']);
    });

    test('does not rewrite favorites when all categoryIds are valid', () async {
      final db = <String, Map<String, dynamic>>{};
      when(() => storage.write(any(), any())).thenAnswer((inv) async {
        final key = inv.positionalArguments[0] as String;
        final val = inv.positionalArguments[1] as Map<String, dynamic>;
        db[key] = val;
      });
      when(() => storage.read(any())).thenAnswer((inv) async {
        final key = inv.positionalArguments[0] as String;
        return db[key];
      });

      final backup = jsonEncode({
        'app': 'comic-reader',
        'version': 1,
        'categories': {
          'items': [
            {'id': 'cat_1', 'name': '追更', 'order': 0},
          ],
        },
        'favorites': {
          'items': [
            {
              'id': 'm1',
              'sourceId': 's1',
              'title': '正常漫画',
              'coverUrl': 'u1',
              'categoryIds': ['cat_1'],
            },
          ],
        },
      });

      final result = await service.importData(backup);
      expect(result, isTrue);
      // 仅首次恢复写盘 1 次，无孤儿时不重复写盘
      verify(() => storage.write('favorites', any())).called(1);
    });
  });
}
