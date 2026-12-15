import 'dart:typed_data';

import 'package:comic_reader/data/hongguo/hongguo_chapter.dart';
import 'package:comic_reader/data/hongguo/hongguo_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:pointycastle/export.dart';

void main() {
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
