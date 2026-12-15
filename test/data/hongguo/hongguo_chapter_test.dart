import 'package:comic_reader/data/hongguo/hongguo_chapter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Map<String, dynamic> payload() => {
    'itemId': '123',
    'encrypt': true,
    'encrypt_key': '00112233445566778899aabbccddeeff',
    'picInfos': [
      {
        'picUrl': 'https://p3-reading-sign.fqnovelpic.com/page?sig=x',
        'width': 800,
        'height': 600,
      },
    ],
  };

  test('accepts a chapter with trusted image metadata', () {
    final chapter = HongguoChapter.fromJson(payload(), '123');
    expect(chapter.pages.length, 1);
    expect(chapter.pages.first.width, 800);
  });

  test('rejects mismatched chapter, malicious URL and invalid dimensions', () {
    expect(
      () => HongguoChapter.fromJson(payload(), '456'),
      throwsFormatException,
    );
    for (final url in [
      'http://p3-reading-sign.fqnovelpic.com/page',
      'https://p3-reading-sign.fqnovelpic.com.evil.example/page',
      'https://u@p3-reading-sign.fqnovelpic.com/page',
      'https://p3-reading-sign.fqnovelpic.com:444/page',
    ]) {
      final data = payload();
      (data['picInfos'] as List).first['picUrl'] = url;
      expect(() => HongguoChapter.fromJson(data, '123'), throwsFormatException);
    }
    final data = payload();
    (data['picInfos'] as List).first['width'] = 99999;
    expect(() => HongguoChapter.fromJson(data, '123'), throwsFormatException);
  });
}
