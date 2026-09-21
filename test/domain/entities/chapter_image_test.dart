import 'package:comic_reader/domain/entities/entities.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
