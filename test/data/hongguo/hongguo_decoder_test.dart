import 'dart:convert';
import 'dart:typed_data';

import 'package:comic_reader/data/hongguo/hongguo_decoder.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/export.dart';

void main() {
  final wrappingKey = Uint8List.fromList(List.generate(16, (i) => i));
  final chapterKey = Uint8List.fromList(List.generate(16, (i) => i + 16));
  final iv = Uint8List(16);

  String encrypt(Uint8List data, Uint8List key) {
    final cipher =
        PaddedBlockCipherImpl(PKCS7Padding(), CBCBlockCipher(AESEngine()))
          ..init(
            true,
            PaddedBlockCipherParameters<ParametersWithIV<KeyParameter>, Null>(
              ParametersWithIV<KeyParameter>(KeyParameter(key), iv),
              null,
            ),
          );
    return base64Encode([...iv, ...cipher.process(data)]);
  }

  Map<String, dynamic> response() => {
    'code': 0,
    'data': {
      'crypt_status': 0,
      'compress_status': 0,
      'key_version': 42,
      'content': encrypt(
        Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'itemId': '123',
              'encrypt': true,
              'encrypt_key': '00112233445566778899aabbccddeeff',
              'picInfos': [
                {
                  'picUrl': 'https://p3-novel1-sign.byteimg.com/p',
                  'width': 10,
                  'height': 20,
                },
              ],
            }),
          ),
        ),
        chapterKey,
      ),
    },
  };
  Map<String, dynamic> wrapped() => {
    'key_version': 42,
    'legacy_key': encrypt(chapterKey, wrappingKey),
  };

  test('unwraps the key and decrypts chapter metadata', () {
    final chapter = HongguoDecoder.decode(
      response(),
      '123',
      wrappingKey,
      wrapped(),
    );
    expect(chapter.pages.length, 1);
    expect(chapter.pages.first.height, 20);
  });

  test('rejects upstream errors and mismatched key versions', () {
    final bad = response()..['code'] = 101104;
    expect(
      () => HongguoDecoder.decode(bad, '123', wrappingKey, wrapped()),
      throwsFormatException,
    );
    final key = wrapped()..['key_version'] = 43;
    expect(
      () => HongguoDecoder.decode(response(), '123', wrappingKey, key),
      throwsFormatException,
    );
  });
}
