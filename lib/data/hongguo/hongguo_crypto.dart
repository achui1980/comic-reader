import 'dart:convert';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

class HongguoCrypto {
  static Uint8List decryptCbc(String encoded, Uint8List key) {
    final bytes = base64Decode(encoded);
    if (!_validKey(key) || bytes.length < 32 || bytes.length % 16 != 0) {
      throw const FormatException('Invalid encrypted chapter');
    }
    try {
      final cipher =
          PaddedBlockCipherImpl(PKCS7Padding(), CBCBlockCipher(AESEngine()))
            ..init(
              false,
              PaddedBlockCipherParameters<ParametersWithIV<KeyParameter>, Null>(
                ParametersWithIV<KeyParameter>(
                  KeyParameter(key),
                  bytes.sublist(0, 16),
                ),
                null,
              ),
            );
      return cipher.process(bytes.sublist(16));
    } on InvalidCipherTextException {
      throw const FormatException('Chapter decryption failed');
    } on ArgumentError {
      throw const FormatException('Chapter decryption failed');
    }
  }

  static Uint8List decryptPage(Uint8List encrypted, String keyHex) {
    if (encrypted.length < 28 ||
        !RegExp(r'^(?:[0-9a-fA-F]{2})+$').hasMatch(keyHex)) {
      throw const FormatException('Invalid encrypted image');
    }
    final key = Uint8List.fromList([
      for (var i = 0; i < keyHex.length; i += 2)
        int.parse(keyHex.substring(i, i + 2), radix: 16),
    ]);
    if (!_validKey(key)) throw const FormatException('Invalid image key');
    try {
      final cipher = GCMBlockCipher(AESEngine())
        ..init(
          false,
          AEADParameters(
            KeyParameter(key),
            128,
            encrypted.sublist(0, 12),
            Uint8List(0),
          ),
        );
      return cipher.process(encrypted.sublist(12));
    } on InvalidCipherTextException {
      throw const FormatException('Image authentication failed');
    } on ArgumentError {
      throw const FormatException('Image authentication failed');
    }
  }

  static bool _validKey(Uint8List key) =>
      key.length == 16 || key.length == 24 || key.length == 32;
}
