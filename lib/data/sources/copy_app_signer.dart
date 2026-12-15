import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// 拷贝系 App（拷贝漫画 / 热辣漫画，同一后端）的签名请求头。
///
/// 未签名或旧版本号的请求会被服务端判为「破解版」(code 210) 拒绝。
/// 设备标识在实例生命周期内保持不变。
class CopyAppSigner {
  static const String appVersion = '3.0.6';
  static const String _signatureSecret =
      'M2FmMDg1OTAzMTEwMzJlZmUwNjYwNTUwYTA1NjNhNTM=';
  static const String _umString = 'b4c89ca4104ea9a97750314d791520ac';

  final Random _random = Random();
  late final String _deviceInfo = _generateDeviceInfo();
  late final String _device = _generateDevice();
  late final String _pseudoId = _generatePseudoId();

  Map<String, String> buildHeaders() {
    final now = DateTime.now();
    final timestamp = (now.millisecondsSinceEpoch ~/ 1000).toString();
    final date =
        '${now.year}.${now.month.toString().padLeft(2, '0')}.${now.day.toString().padLeft(2, '0')}';
    final signature = Hmac(
      sha256,
      base64Decode(_signatureSecret),
    ).convert(utf8.encode(timestamp)).toString();

    return {
      'User-Agent': 'COPY/$appVersion',
      'source': 'copyApp',
      'deviceinfo': _deviceInfo,
      'dt': date,
      'platform': '3',
      'referer': 'com.copymanga.app-$appVersion',
      'version': appVersion,
      'device': _device,
      'pseudoid': _pseudoId,
      'Accept': 'application/json',
      'region': '0',
      'authorization': 'Token',
      'umstring': _umString,
      'x-auth-timestamp': timestamp,
      'x-auth-signature': signature,
      'Cookie': 'age=18; webp=1',
    };
  }

  String _generateDeviceInfo() {
    final first = 1000000 + _random.nextInt(9000000);
    final second = 1000 + _random.nextInt(9000);
    return '${first}V-$second';
  }

  String _generateDevice() {
    String randomUpper() => String.fromCharCode(65 + _random.nextInt(26));
    String randomDigit() => _random.nextInt(10).toString();

    return '${randomUpper()}${randomUpper()}${randomDigit()}${randomUpper()}.${randomDigit()}${randomDigit()}${randomDigit()}${randomDigit()}${randomDigit()}${randomDigit()}.${randomDigit()}${randomDigit()}${randomDigit()}';
  }

  String _generatePseudoId() {
    const chars =
        'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
    final buffer = StringBuffer();
    for (var i = 0; i < 16; i++) {
      buffer.write(chars[_random.nextInt(chars.length)]);
    }
    return buffer.toString();
  }
}
