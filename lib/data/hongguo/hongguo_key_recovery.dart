import 'dart:convert';

class HongguoKeyRecovery {
  bool _registrationAttempted = false;

  Future<Map<String, dynamic>> fetch(
    Future<Map<String, dynamic>> Function() request,
    Future<int> Function() register,
  ) async {
    final response = await request();
    final data = response['data'];
    if (response['code'] != 0 ||
        data is! Map ||
        data['crypt_status'] != 2 ||
        data['compress_status'] != 0 ||
        (data['text_type'] != 1 && data['text_type'] != 2) ||
        data.containsKey('key_version') ||
        data['content'] is! String ||
        (data['content'] as String).isEmpty ||
        utf8.encode(data['content'] as String).length > 1024) {
      return response;
    }

    if (_registrationAttempted) {
      throw StateError('本次运行已尝试密钥注册，不会自动重试');
    }
    _registrationAttempted = true;
    final registeredVersion = await register();
    if (registeredVersion <= 0) {
      throw const FormatException('注册返回的密钥版本无效');
    }
    final refreshed = await request();
    final refreshedData = refreshed['data'];
    if (refreshed['code'] != 0 ||
        refreshedData is! Map ||
        refreshedData['crypt_status'] != 0 ||
        refreshedData['key_version'] != registeredVersion) {
      throw const FormatException('注册后章节密钥版本不匹配');
    }
    return refreshed;
  }
}
