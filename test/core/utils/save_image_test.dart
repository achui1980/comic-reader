import 'dart:io';

import 'package:comic_reader/core/utils/image_uri.dart';
import 'package:comic_reader/core/utils/save_image.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// 把 getTemporaryDirectory 指向测试临时目录。
class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.tempPath);
  final String tempPath;

  @override
  Future<String?> getTemporaryPath() async => tempPath;

  @override
  Future<String?> getApplicationDocumentsPath() async => tempPath;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  // Gal 走 platform channel，记录它收到的路径以便断言。
  final galCalls = <String>[];
  // putImage 被调用**当时**文件的真实内容。handler 执行的这一刻是 temp 文件
  // 唯一还存在的时刻（实现里 putImage 之后才 delete），所以这是唯一能验证
  // 「交给相册的字节确实是期望 payload」的位置；读不到就说明实现没落盘。
  final galBytes = <Uint8List>[];

  const galChannel = MethodChannel('gal');

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('save_image_test');
    PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
    galCalls.clear();
    galBytes.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(galChannel, (call) async {
      if (call.method == 'putImage') {
        final p = (call.arguments as Map)['path'] as String;
        galCalls.add(p);
        galBytes.add(await File(p).readAsBytes());
        return null;
      }
      return null;
    });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(galChannel, null);
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  group('saveImageToGallery data: URI', () {
    test('保存成功并按 MIME 决定扩展名', () async {
      final payload = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 1, 2]);

      final ok = await saveImageToGallery(encodeDataUri(payload, 'image/png'));

      expect(ok, isTrue);
      expect(galCalls, hasLength(1));
      // url.contains('.png') 对 data URI 恒为 false，原实现会存成 .jpg
      expect(galCalls.single, endsWith('.png'));
      // 核心语义：存进相册的字节必须就是解出来的 payload
      expect(galBytes.single, payload);
    });

    test('畸形 data: URI 返回 false 而不是抛异常', () async {
      final ok = await saveImageToGallery('data:image/png;base64');

      expect(ok, isFalse);
      expect(galCalls, isEmpty);
    });
  });

  group('saveImageToGallery file:// URI', () {
    test('保存成功，且源文件必须仍然存在', () async {
      final payload = Uint8List.fromList([1, 2, 3, 4, 5]);
      final src = File('${tempDir.path}/cached_0000.png');
      await src.writeAsBytes(payload);

      final ok = await saveImageToGallery(Uri.file(src.path).toString());

      expect(ok, isTrue);
      expect(galCalls, hasLength(1));
      // 核心语义：拷到 temp 的那份必须与源文件逐字节一致
      expect(galBytes.single, payload);
      // 这是整个改动里唯一可能丢用户数据的点：delete 只能作用于 temp 副本
      expect(await src.exists(), isTrue);
      expect(await src.readAsBytes(), payload);
    });

    test('沿用源文件扩展名', () async {
      final src = File('${tempDir.path}/cached_0001.webp');
      await src.writeAsBytes(Uint8List.fromList([9]));

      final ok = await saveImageToGallery(Uri.file(src.path).toString());

      expect(ok, isTrue);
      expect(galCalls.single, endsWith('.webp'));
    });

    test('源文件不存在时返回 false', () async {
      final ok = await saveImageToGallery(
          Uri.file('${tempDir.path}/nope.png').toString());

      expect(ok, isFalse);
      expect(galCalls, isEmpty);
    });

    test('putImage 之后 temp 副本被清理', () async {
      final src = File('${tempDir.path}/cached_0002.png');
      await src.writeAsBytes(Uint8List.fromList([4, 5]));

      await saveImageToGallery(Uri.file(src.path).toString());

      // 双边断言：galBytes 有记录 ⇒ putImage 当时文件确实存在（handler 读到了内容），
      // 再配合 exists() 为 false 才能证明「写了又删」，而非「从未创建」。
      expect(galBytes, hasLength(1));
      expect(await File(galCalls.single).exists(), isFalse);
    });
  });

  group('saveImageToGallery 空 url', () {
    test('返回 false', () async {
      expect(await saveImageToGallery(''), isFalse);
      expect(galCalls, isEmpty);
    });
  });
}
