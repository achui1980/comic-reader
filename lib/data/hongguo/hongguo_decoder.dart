import 'dart:convert';
import 'dart:typed_data';

import 'hongguo_chapter.dart';
import 'hongguo_crypto.dart';

class HongguoDecoder {
  static HongguoChapter decode(
    Map<String, dynamic> response,
    String chapterId,
    Uint8List wrappingKey,
    Map<String, dynamic> wrappedKey,
  ) {
    final data = response['data'];
    if (response['code'] != 0 ||
        data is! Map ||
        data['crypt_status'] != 0 ||
        data['compress_status'] != 0 ||
        data['key_version'] != wrappedKey['key_version'] ||
        data['content'] is! String ||
        wrappedKey['legacy_key'] is! String) {
      throw const FormatException('Unsupported or invalid chapter response');
    }
    final key = HongguoCrypto.decryptCbc(
      wrappedKey['legacy_key'] as String,
      wrappingKey,
    );
    final clear = HongguoCrypto.decryptCbc(data['content'] as String, key);
    final decoded = jsonDecode(utf8.decode(clear));
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Invalid chapter payload');
    }
    return HongguoChapter.fromJson(decoded, chapterId);
  }
}
