import 'package:comic_reader/domain/entities/entities.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ChapterImage.copyWith', () {
    test('不传任何参数时 12 个字段全部原样保留', () {
      // copyWith 存在的**唯一理由**就是防止手写全字段重建时静默漏字段
      // （12 个参数里 11 个可选，漏抄不报编译错误也无 analyze 警告）。
      // 但它自己此前没有全字段往返用例 —— 防漏字段的工具本身没被验证不漏。
      //
      // 必须逐字段断言，不能只 `expect(copy, original)`：Equatable 的 props
      // 里**没有** headers（chapter.dart 的 props 只列了 11 项），相等性断言
      // 抓不到 headers 被丢掉。
      const headers = {'Referer': 'https://example.com/', 'Cookie': 'a=b'};
      const original = ChapterImage(
        url: 'https://example.com/page.avif',
        scrambleType: ScrambleType.hanabi,
        responseEncoding: ImageResponseEncoding.base64OrBinary,
        headers: headers,
        scrambleId: 220980,
        wu55BookId: 31415,
        wu55PageNumber: 7,
        hanabiTicket: 'ticket-b64',
        hanabiNonce: 'nonce-b64',
        hanabiCols: 5,
        hanabiRows: 6,
        decryptFailed: true,
      );

      final copy = original.copyWith();

      expect(copy.url, 'https://example.com/page.avif');
      expect(copy.scrambleType, ScrambleType.hanabi);
      expect(copy.responseEncoding, ImageResponseEncoding.base64OrBinary);
      expect(copy.headers, headers);
      expect(copy.scrambleId, 220980);
      expect(copy.wu55BookId, 31415);
      expect(copy.wu55PageNumber, 7);
      expect(copy.hanabiTicket, 'ticket-b64');
      expect(copy.hanabiNonce, 'nonce-b64');
      expect(copy.hanabiCols, 5);
      expect(copy.hanabiRows, 6);
      expect(copy.decryptFailed, isTrue);
    });

    test('只覆盖传入的字段，其余不受影响', () {
      const original = ChapterImage(
        url: 'https://example.com/page.webp',
        scrambleType: ScrambleType.hanabi,
        hanabiTicket: 'ticket-b64',
        hanabiNonce: 'nonce-b64',
        hanabiCols: 5,
        hanabiRows: 6,
      );

      final copy = original.copyWith(decryptFailed: true);

      expect(copy.decryptFailed, isTrue);
      expect(copy.url, original.url);
      expect(copy.scrambleType, ScrambleType.hanabi);
      expect(copy.hanabiTicket, 'ticket-b64');
      expect(copy.hanabiNonce, 'nonce-b64');
      expect(copy.hanabiCols, 5);
      expect(copy.hanabiRows, 6);
    });
  });

  group('ChapterImage.decryptFailed', () {
    test('默认为 false', () {
      const image = ChapterImage(url: 'https://example.com/a.jpg');
      expect(image.decryptFailed, isFalse);
    });

    test('可以显式置为 true', () {
      const image = ChapterImage(
        url: 'https://example.com/a.webp',
        scrambleType: ScrambleType.hanabi,
        decryptFailed: true,
      );
      expect(image.decryptFailed, isTrue);
    });

    test('参与相等性判定，避免 Equatable 漏字段导致状态不刷新', () {
      const a = ChapterImage(url: 'https://example.com/a.jpg');
      const b = ChapterImage(url: 'https://example.com/a.jpg', decryptFailed: true);
      expect(a, isNot(b));
    });
  });
}
