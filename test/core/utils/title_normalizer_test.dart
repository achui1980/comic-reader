import 'package:comic_reader/core/utils/title_normalizer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('normalizeTitle', () {
    test('全角字母与全角空格转半角并小写', () {
      expect(normalizeTitle('ＯＮＥ　ＰＩＥＣＥ'), 'one piece');
    });

    test('全角数字与标点转半角', () {
      expect(normalizeTitle('进击的巨人１２３！'), '进击的巨人123!');
    });

    test('合并多余空白并去掉首尾空白', () {
      expect(normalizeTitle('  Dragon   Ball \t Z  '), 'dragon ball z');
    });

    test('空串保持为空', () {
      expect(normalizeTitle(''), '');
    });

    test('中文不受影响', () {
      expect(normalizeTitle('海贼王'), '海贼王');
    });
  });
}
