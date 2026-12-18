import 'dart:typed_data';
import 'dart:io';

import 'package:comic_reader/data/hongguo/hongguo_chapter.dart';
import 'package:comic_reader/data/hongguo/hongguo_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:pointycastle/export.dart';

void main() {
  test('loads chapter metadata through the read-only helper', () async {
    final root = await Directory.systemTemp.createTemp('hongguo-helper-test-');
    addTearDown(() => root.delete(recursive: true));
    final helper = File('${root.path}/helper');
    await helper.writeAsString('''#!/bin/sh
[ "\$1" = "--chapter" ] && [ "\$2" = "123" ] && [ "\$3" = "456" ] || exit 1
printf '%s' '{"itemId":"456","encrypt":true,"encrypt_key":"00112233445566778899aabbccddeeff","picInfos":[{"picUrl":"https://p3-novel1-sign.byteimg.com/p","width":10,"height":20}]}'
''');
    await Process.run('chmod', ['700', helper.path]);
    await File('${root.path}/runtime.json').writeAsString('{}');
    final client = HongguoLocalClient(
      chapterHelperPath: helper.path,
      runtimeRoot: root.path,
    );
    addTearDown(client.close);
    final chapter = await client.loadChapter('123', '456');
    expect(chapter.pages, hasLength(1));
    expect(chapter.pages.single.width, 10);
    expect(chapter.pages.single.height, 20);
  }, skip: !Platform.isMacOS);

  test('rejects an empty chapter helper response', () async {
    final root = await Directory.systemTemp.createTemp('hongguo-helper-empty-');
    addTearDown(() => root.delete(recursive: true));
    final helper = File('${root.path}/helper');
    await helper.writeAsString('#!/bin/sh\nexit 0\n');
    await Process.run('chmod', ['700', helper.path]);
    final client = HongguoLocalClient(chapterHelperPath: helper.path);
    addTearDown(client.close);
    await expectLater(client.loadChapter('123', '456'), throwsFormatException);
  }, skip: !Platform.isMacOS);

  test(
    'closing the client terminates an active chapter helper',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'hongguo-helper-close-',
      );
      final helper = File('${root.path}/helper');
      final marker = File('${root.path}/started');
      await helper.writeAsString(
        '#!/bin/sh\nprintf "%s" "\$\$" > "${marker.path}"\nexec sleep 30\n',
      );
      await Process.run('chmod', ['700', helper.path]);
      addTearDown(() async {
        if (await marker.exists()) {
          await Process.run('kill', [
            '-KILL',
            (await marker.readAsString()).trim(),
          ]);
        }
        await root.delete(recursive: true);
      });
      final started = root.watch().firstWhere(
        (event) => event.path == marker.path,
      );
      final client = HongguoLocalClient(chapterHelperPath: helper.path);
      addTearDown(client.close);
      final expectation = expectLater(
        client.loadChapter('123', '456'),
        throwsStateError,
      );
      await started.timeout(const Duration(seconds: 5));
      client.close();
      await expectation.timeout(const Duration(seconds: 3));
    },
    skip: !Platform.isMacOS,
  );

  test(
    'rejects failed, malformed and oversized helper responses',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'hongguo-helper-invalid-',
      );
      addTearDown(() => root.delete(recursive: true));
      final helper = File('${root.path}/helper');
      for (final entry in [
        ("printf '配置无效' >&2\nexit 1", throwsStateError),
        ("printf '{}'", throwsFormatException),
        ('head -c 4194305 /dev/zero', throwsFormatException),
      ]) {
        await helper.writeAsString('#!/bin/sh\n${entry.$1}\n');
        await Process.run('chmod', ['700', helper.path]);
        final client = HongguoLocalClient(chapterHelperPath: helper.path);
        try {
          await expectLater(client.loadChapter('123', '456'), entry.$2);
        } finally {
          client.close();
        }
      }
    },
    skip: !Platform.isMacOS,
  );

  test('accepts numeric IDs and rejects invalid values before networking', () {
    HongguoLocalClient.validateIds(
      '7012224788982664228',
      '7012259784548155917',
    );
    for (final id in ['', '../1', '1?x=2', '1' * 25]) {
      expect(
        () => HongguoLocalClient.validateIds(id, '123'),
        throwsFormatException,
      );
      expect(
        () => HongguoLocalClient.validateIds('123', id),
        throwsFormatException,
      );
    }
  });

  test(
    'a failed image request does not permanently close the client',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'hongguo-helper-retry-',
      );
      addTearDown(() => root.delete(recursive: true));
      final helper = File('${root.path}/helper');
      await helper.writeAsString('''#!/bin/sh
printf '%s' '{"itemId":"456","encrypt":true,"encrypt_key":"00112233445566778899aabbccddeeff","picInfos":[{"picUrl":"https://p3-novel1-sign.byteimg.com/p","width":10,"height":20}]}'
''');
      await Process.run('chmod', ['700', helper.path]);
      await File(
        '${root.path}/runtime.json',
      ).writeAsString('{"HG_CA_CERT":"/etc/ssl/cert.pem"}');
      final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => proxy.close(force: true));
      proxy.listen((request) async {
        request.response.statusCode = HttpStatus.badGateway;
        await request.response.close();
      });
      final client = HongguoLocalClient(
        chapterHelperPath: helper.path,
        runtimeRoot: root.path,
        proxyAddress: '127.0.0.1:${proxy.port}',
      );
      addTearDown(client.close);
      final chapter = await client.loadChapter('123', '456');
      await expectLater(
        client.loadPage(chapter, 0),
        throwsA(isA<HttpException>()),
      );
      // A fresh network attempt should reach the proxy, not fail as "client closed".
      await expectLater(
        client.loadPage(chapter, 0),
        throwsA(isA<HttpException>()),
      );
      expect((await client.loadChapter('123', '456')).pages, hasLength(1));
    },
    skip: !Platform.isMacOS || !File('/etc/ssl/cert.pem').existsSync(),
  );

  test(
    'validates the optional proxy without accepting credentials or URL paths',
    () {
      HongguoLocalClient.validateProxy('127.0.0.1:2222');
      HongguoLocalClient.validateProxy('');
      for (final value in [
        'https://proxy:123',
        'user:pass@proxy:123',
        'proxy:0',
        'proxy:123/path',
      ]) {
        expect(
          () => HongguoLocalClient.validateProxy(value),
          throwsFormatException,
        );
      }
    },
  );

  test('authenticates and checks image dimensions', () {
    final chapter = HongguoChapter.fromJson({
      'itemId': '123',
      'encrypt': true,
      'encrypt_key': '000102030405060708090a0b0c0d0e0f',
      'picInfos': [
        {
          'picUrl': 'https://p3-novel1-sign.byteimg.com/p',
          'width': 2,
          'height': 3,
        },
      ],
    }, '123');
    final key = Uint8List.fromList(List.generate(16, (i) => i));
    final nonce = Uint8List(12);
    Uint8List encrypt(image.Image value) {
      final cipher = GCMBlockCipher(AESEngine())
        ..init(
          true,
          AEADParameters(KeyParameter(key), 128, nonce, Uint8List(0)),
        );
      return Uint8List.fromList([
        ...nonce,
        ...cipher.process(Uint8List.fromList(image.encodePng(value))),
      ]);
    }

    expect(
      HongguoLocalClient.decodePage(
        encrypt(image.Image(width: 2, height: 3)),
        chapter,
        0,
      ),
      isNotEmpty,
    );
    expect(
      () => HongguoLocalClient.decodePage(
        encrypt(image.Image(width: 3, height: 2)),
        chapter,
        0,
      ),
      throwsFormatException,
    );
    expect(
      HongguoLocalClient.readImageSize(
        Uint8List.fromList(image.encodeJpg(image.Image(width: 5, height: 7))),
      ),
      (5, 7),
    );
    expect(
      HongguoLocalClient.readImageSize(Uint8List.fromList([1, 2, 3])),
      isNull,
    );
  });
}
