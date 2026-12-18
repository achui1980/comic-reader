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
