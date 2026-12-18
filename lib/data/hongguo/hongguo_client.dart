import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as image;

import 'hongguo_chapter.dart';
import 'hongguo_crypto.dart';

abstract class HongguoClient {
  Future<HongguoChapter> loadChapter(String bookId, String chapterId);
  Future<Uint8List> loadPage(HongguoChapter chapter, int index);
}

class HongguoLocalClient implements HongguoClient {
  static const _maxBytes = 8 * 1024 * 1024;
  static const _timeout = Duration(seconds: 45);
  static const _fallbackLc = '101';
  static const _regionOrigin = 'https://reading.snssdk.com';
  final String proxyAddress;
  final String? chapterHelperPath;
  final String? runtimeRoot;
  Map<String, dynamic>? _runtime;
  HttpClient? _httpClient;
  String? _httpClientCa;
  final _chapterProcesses = <Process>{};
  bool _closed = false;

  HongguoLocalClient({
    this.proxyAddress = '127.0.0.1:2222',
    this.chapterHelperPath,
    this.runtimeRoot,
  }) {
    validateProxy(proxyAddress);
  }

  static void validateProxy(String proxy) {
    if (proxy.isEmpty) return;
    final match = RegExp(
      r'^(?:127\.0\.0\.1|localhost):([0-9]{1,5})$',
    ).firstMatch(proxy);
    final port = match == null ? null : int.tryParse(match.group(1)!);
    if (port == null || port < 1 || port > 65535) {
      throw const FormatException('代理必须是本机地址和端口');
    }
  }

  static void validateIds(String bookId, String chapterId) {
    final pattern = RegExp(r'^[0-9]{1,24}$');
    if (!pattern.hasMatch(bookId) || !pattern.hasMatch(chapterId)) {
      throw const FormatException('作品 ID 和章节 ID 必须是数字');
    }
  }

  static String readLc() {
    if (!Platform.isMacOS) return _fallbackLc;
    final home = Platform.environment['HOME'];
    if (home == null || home.isEmpty) return _fallbackLc;
    final file = File(
      '$home/Library/Application Support/hongguo-reader-demo/comic-region.json',
    );
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) return _fallbackLc;
      final origin = decoded['origin'];
      final lc = decoded['lc'];
      if (origin != _regionOrigin ||
          lc is! String ||
          lc.trim().isEmpty ||
          lc.contains(RegExp(r'[\r\n]')) ||
          !RegExp(r'^[A-Za-z0-9._-]{1,64}$').hasMatch(lc)) {
        return _fallbackLc;
      }
      return lc;
    } catch (_) {
      return _fallbackLc;
    }
  }

  Future<Map<String, dynamic>> loadJson(Uri uri) async {
    if (!Platform.isMacOS) {
      throw UnsupportedError('红果阅读目前仅支持 macOS');
    }
    final home = Platform.environment['HOME'];
    if (home == null || home.isEmpty) {
      throw StateError('无法找到用户目录');
    }
    final root =
        runtimeRoot ?? '$home/Library/Application Support/hongguo-reader-demo';
    final runtime = await _readObject('$root/runtime.json');
    final identity = await _readObject('$root/identity.json');
    final deviceId = identity['device_id'];
    final installId = identity['install_id'];
    if (deviceId is! String ||
        installId is! String ||
        !RegExp(r'^[0-9]{1,24}$').hasMatch(deviceId) ||
        !RegExp(r'^[0-9]{1,24}$').hasMatch(installId)) {
      throw const FormatException('本机红果设备配置无效');
    }
    uri = uri.replace(
      queryParameters: {
        'device_platform': 'android',
        'os': 'android',
        'ssmix': 'a',
        '_rticket': DateTime.now().millisecondsSinceEpoch.toString(),
        'channel': 'huawei_8662_64',
        'aid': '8662',
        'app_name': 'novelread',
        'version_code': '74332',
        'version_name': '7.4.3.32',
        'device_type': 'sdk_gphone64_arm64',
        'os_api': '34',
        'os_version': '14',
        'host_abi': 'arm64-v8a',
        'device_id': deviceId,
        'iid': installId,
        ...uri.queryParameters,
      },
    );
    final headers = <String, String>{
      'User-Agent': 'com.phoenix.read/74332 (Linux; Android 14)',
      'Accept-Encoding': 'identity',
      'Accept': '*/*',
      'Host': 'reading.snssdk.com',
      'lc': readLc(),
    };
    headers.addAll(
      await _sign(uri, headers, runtime, deviceId, installId, home),
    );
    final data = await _get(uri, runtime, headers: headers);
    final decoded = jsonDecode(utf8.decode(data));
    if (decoded is! Map) {
      throw const FormatException('红果接口响应格式无效');
    }
    return Map<String, dynamic>.from(decoded);
  }

  static Uint8List decodePage(
    Uint8List bytes,
    HongguoChapter chapter,
    int index,
  ) {
    if (index < 0 || index >= chapter.pages.length) {
      throw RangeError.index(index, chapter.pages);
    }
    final page = chapter.pages[index];
    final plaintext = HongguoCrypto.decryptPage(bytes, chapter.imageKey);
    final size = readImageSize(plaintext);
    if (size == null || size.$1 != page.width || size.$2 != page.height) {
      throw const FormatException('图片格式或尺寸无效');
    }
    return plaintext;
  }

  /// 只解析图片头部获取尺寸，避免完整解码像素。
  static (int, int)? readImageSize(Uint8List bytes) {
    try {
      final info = image.findDecoderForData(bytes)?.startDecode(bytes);
      if (info == null) return null;
      return (info.width, info.height);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<HongguoChapter> loadChapter(String bookId, String chapterId) async {
    validateIds(bookId, chapterId);
    if (_closed) throw StateError('红果客户端已关闭');
    if (!Platform.isMacOS) throw UnsupportedError('红果阅读目前仅支持 macOS');
    final home = Platform.environment['HOME'];
    if (home == null || home.isEmpty) throw StateError('无法找到用户目录');
    final root =
        runtimeRoot ?? '$home/Library/Application Support/hongguo-reader-demo';
    // 正文独立使用小说新协议的身份、Cookie 和配套密钥，绝不自动注册。
    final helper =
        chapterHelperPath ?? '$root/runtime-assets/hongguo-chapter-helper';
    if (!await File(helper).exists()) {
      throw StateError('请先安装红果章节助手（参见 README.md）');
    }
    final process = await Process.start(helper, [
      '--chapter',
      bookId,
      chapterId,
    ]);
    _chapterProcesses.add(process);
    try {
      if (_closed) throw StateError('红果客户端已关闭');
      await process.stdin.close();
      final results = await Future.wait<Object>([
        _readHelperOutput(process.stdout, 4 * 1024 * 1024),
        _readHelperOutput(process.stderr, 4096),
        process.exitCode,
      ], eagerError: true).timeout(const Duration(seconds: 60));
      if (_closed) throw StateError('红果客户端已关闭');
      if (results[2] != 0) {
        final message = utf8.decode(results[1] as Uint8List).trim();
        throw StateError(message.isEmpty ? '红果章节助手执行失败' : message);
      }
      final bytes = results[0] as Uint8List;
      if (bytes.isEmpty) throw const FormatException('章节助手返回空内容');
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('章节助手响应格式无效');
      }
      final chapter = HongguoChapter.fromJson(decoded, chapterId);
      final runtime = await _readObject('$root/runtime.json');
      if (_closed) throw StateError('红果客户端已关闭');
      _runtime = runtime;
      return chapter;
    } finally {
      _chapterProcesses.remove(process);
      process.kill(ProcessSignal.sigkill);
      await process.exitCode;
    }
  }

  static Future<Uint8List> _readHelperOutput(
    Stream<List<int>> stream,
    int limit,
  ) async {
    final bytes = BytesBuilder(copy: false);
    await for (final part in stream) {
      if (bytes.length + part.length > limit) {
        throw const FormatException('章节助手响应超过大小限制');
      }
      bytes.add(part);
    }
    return bytes.takeBytes();
  }

  @override
  Future<Uint8List> loadPage(HongguoChapter chapter, int index) async {
    if (index < 0 || index >= chapter.pages.length) {
      throw RangeError.index(index, chapter.pages);
    }
    final runtime = _runtime;
    if (runtime == null) throw StateError('请先加载章节');
    final page = chapter.pages[index];
    final watch = Stopwatch()..start();
    final bytes = await _get(page.url, runtime);
    final downloadMs = watch.elapsedMilliseconds;
    final result = await Isolate.run(() => decodePage(bytes, chapter, index));
    developer.log(
      '第 ${index + 1} 页：下载 ${downloadMs}ms，解密 '
      '${watch.elapsedMilliseconds - downloadMs}ms，${bytes.length} 字节',
      name: 'hongguo',
    );
    return result;
  }

  /// 终止章节助手并释放复用的 HTTP 连接。
  void close() {
    _closed = true;
    for (final process in _chapterProcesses) {
      process.kill(ProcessSignal.sigkill);
    }
    _resetHttpClient();
  }

  void _resetHttpClient() {
    _httpClient?.close(force: true);
    _httpClient = null;
  }

  HttpClient _clientFor(String ca) {
    if (_closed) throw StateError('红果客户端已关闭');
    final cached = _httpClient;
    if (cached != null && _httpClientCa == ca) return cached;
    cached?.close(force: true);
    final context = SecurityContext(withTrustedRoots: true)
      ..setTrustedCertificates(ca);
    final client = HttpOverrides.runWithHttpOverrides(
      () => HttpClient(context: context),
      _VerifiedHttpOverrides(proxyAddress),
    );
    client.connectionTimeout = _timeout;
    client.maxConnectionsPerHost = 6;
    _httpClient = client;
    _httpClientCa = ca;
    return client;
  }

  static Future<Map<String, dynamic>> _readObject(String path) async {
    final value = jsonDecode(await File(path).readAsString());
    if (value is! Map<String, dynamic>) {
      throw const FormatException('本机红果配置格式无效');
    }
    return value;
  }

  static Future<Map<String, String>> _sign(
    Uri uri,
    Map<String, String> headers,
    Map<String, dynamic> runtime,
    String deviceId,
    String installId,
    String home,
  ) async {
    final jar = runtime['HG_SIGNER_JAR'];
    if (jar is! String || jar.isEmpty) throw const FormatException('签名器配置无效');
    final javaHome = '$home/.sdkman/candidates/java/current';
    final temporary = await Directory.systemTemp.createTemp(
      'hongguo-comic-sign-',
    );
    try {
      final environment = <String, String>{
        for (final entry in runtime.entries)
          if (entry.key.startsWith('HG_SIGNER_') && entry.value is String)
            entry.key: entry.value as String,
        'HG_SIGNER_STATE_DIR': temporary.path,
        'HG_DEVICE_ID': deviceId,
        'HG_INSTALL_ID': installId,
        'JAVA_HOME': javaHome,
      };
      final process = await Process.start('$javaHome/bin/java', [
        '-jar',
        jar,
      ], environment: environment);
      final stdout = process.stdout.transform(utf8.decoder).join();
      final stderr = process.stderr.drain<void>();
      process.stdin.writeln(
        jsonEncode({'id': 'comic', 'url': uri.toString(), 'headers': headers}),
      );
      await process.stdin.close();
      int exit;
      try {
        exit = await process.exitCode.timeout(const Duration(seconds: 60));
      } on TimeoutException {
        process.kill();
        await process.exitCode;
        throw TimeoutException('红果签名器超时');
      }
      final output = await stdout;
      await stderr;
      if (exit != 0) throw StateError('红果签名器启动失败');
      final signed = jsonDecode(output);
      if (signed is! Map ||
          signed['id'] != 'comic' ||
          signed['headers'] is! Map) {
        throw const FormatException('签名器响应无效');
      }
      final result = <String, String>{};
      for (final entry in (signed['headers'] as Map).entries) {
        if (entry.key is! String ||
            entry.value is! String ||
            (entry.key as String).contains(RegExp(r'[\r\n]')) ||
            (entry.value as String).contains(RegExp(r'[\r\n]'))) {
          throw const FormatException('签名器响应无效');
        }
        result[entry.key as String] = entry.value as String;
      }
      return result;
    } finally {
      await temporary.delete(recursive: true);
    }
  }

  Future<Uint8List> _get(
    Uri uri,
    Map<String, dynamic> runtime, {
    Map<String, String>? headers,
  }) async {
    final ca = runtime['HG_CA_CERT'];
    if (ca is! String || ca.isEmpty) throw const FormatException('证书配置无效');
    final client = _clientFor(ca);
    try {
      final request = await client.getUrl(uri).timeout(_timeout);
      request.followRedirects = false;
      headers?.forEach(request.headers.set);
      final response = await request.close().timeout(_timeout);
      if (response.statusCode != 200) {
        throw HttpException('请求失败（HTTP ${response.statusCode}）');
      }
      final builder = BytesBuilder(copy: false);
      await for (final part in response.timeout(_timeout)) {
        if (builder.length + part.length > _maxBytes) {
          throw const FormatException('响应超过大小限制');
        }
        builder.add(part);
      }
      return builder.takeBytes();
    } catch (_) {
      // 失败时丢弃整个连接池，避免残留坏连接。
      _resetHttpClient();
      rethrow;
    }
  }
}

class _VerifiedHttpOverrides extends HttpOverrides {
  final String proxyAddress;
  _VerifiedHttpOverrides(this.proxyAddress);

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.badCertificateCallback = null;
    client.findProxy = (_) =>
        proxyAddress.isEmpty ? 'DIRECT' : 'PROXY $proxyAddress';
    return client;
  }
}
