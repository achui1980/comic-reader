import 'dart:convert';
import 'dart:typed_data';

import 'package:comic_reader/data/hongguo/hongguo_crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/export.dart';

void main() {
  final key = Uint8List.fromList(List.generate(16, (i) => i));
  final nonce = Uint8List.fromList(List.generate(12, (i) => i + 1));

  test('decrypts an authenticated page and rejects tampering', () {
    final clear = Uint8List.fromList([1, 2, 3, 4, 5]);
    final cipher = GCMBlockCipher(AESEngine())
      ..init(true, AEADParameters(KeyParameter(key), 128, nonce, Uint8List(0)));
    final payload = Uint8List.fromList([...nonce, ...cipher.process(clear)]);
    final keyHex = key.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

    expect(HongguoCrypto.decryptPage(payload, keyHex), clear);
    payload[payload.length - 1] ^= 1;
    expect(
      () => HongguoCrypto.decryptPage(payload, keyHex),
      throwsFormatException,
    );
  });

  test('rejects malformed encrypted page and invalid key', () {
    expect(
      () => HongguoCrypto.decryptPage(Uint8List(27), '00'),
      throwsFormatException,
    );
    expect(
      () => HongguoCrypto.decryptPage(Uint8List(28), 'not-hex'),
      throwsFormatException,
    );
  });

  test('decrypts CBC payload with IV and PKCS7 padding', () {
    final iv = Uint8List.fromList(List.generate(16, (i) => i + 2));
    final clear = Uint8List.fromList(utf8.encode('chapter data'));
    final cipher =
        PaddedBlockCipherImpl(PKCS7Padding(), CBCBlockCipher(AESEngine()))
          ..init(
            true,
            PaddedBlockCipherParameters<ParametersWithIV<KeyParameter>, Null>(
              ParametersWithIV<KeyParameter>(KeyParameter(key), iv),
              null,
            ),
          );
    final encoded = base64Encode([...iv, ...cipher.process(clear)]);
    expect(HongguoCrypto.decryptCbc(encoded, key), clear);
    expect(
      () => HongguoCrypto.decryptCbc(base64Encode([1, 2]), key),
      throwsFormatException,
    );
  });
}
