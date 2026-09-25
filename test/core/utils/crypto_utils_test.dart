import 'package:comic_reader/core/utils/crypto_utils.dart';
import 'package:flutter_test/flutter_test.dart';

/// 测试向量由 node crypto (aes-128-cbc, PKCS7) 生成。
void main() {
  const key = '1234567890abcdef';

  group('aesDecrypt (16 字符 IV + hex 密文)', () {
    test('解出 UTF-8 明文', () {
      expect(
        aesDecrypt('abcdefghijklmnop8be0862fcd6f4742ad8242747579f4cb', key),
        '{"a":"漫画"}',
      );
    });
  });

  group('aesDecryptBase64PrefixedIv (base64(IV16 + 密文))', () {
    test('解出 URL 明文', () {
      expect(
        aesDecryptBase64PrefixedIv(
          'MDEyMzQ1Njc4OUFCQ0RFRlwyBgCc24LsmPYQ7/FV8vf082wRzzjrlvsvwStq0ONb',
          key,
        ),
        'https://img.example.com/1.jpg',
      );
    });

    test('只有 IV 没有密文时抛 ArgumentError', () {
      // base64("0123456789ABCDEF") —— 恰好 16 字节
      expect(
        () => aesDecryptBase64PrefixedIv('MDEyMzQ1Njc4OUFCQ0RFRg==', key),
        throwsArgumentError,
      );
    });

    test('非法 base64 抛 FormatException', () {
      expect(
        () => aesDecryptBase64PrefixedIv('!!!not-base64!!!', key),
        throwsFormatException,
      );
    });
  });
}
