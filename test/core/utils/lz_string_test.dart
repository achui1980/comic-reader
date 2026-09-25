import 'package:comic_reader/core/utils/lz_string.dart';
import 'package:flutter_test/flutter_test.dart';

/// 测试向量由 lz-string 1.5.0 (JS 参考实现) 的 compressToBase64 生成。
void main() {
  group('LZString.decompressFromBase64', () {
    test('null 与空串返回空串', () {
      expect(LZString.decompressFromBase64(null), '');
      expect(LZString.decompressFromBase64(''), '');
    });

    test('解压 ASCII 文本', () {
      expect(
        LZString.decompressFromBase64('BYUwNmD2AEDukCcwBMg='),
        'hello world',
      );
    });

    test('解压含 | 分隔的关键词表', () {
      expect(
        LZString.decompressFromBase64('IYHwRiDGIGYK4DtIBcCWB7BIBuwBOQA='),
        'a|b|c|function|var',
      );
      expect(
        LZString.decompressFromBase64('JYWw5gPgzgTgxhAbgQxhADBAjBADgO0gCtcwg==='),
        'img|src|var|0|1|png|jpg',
      );
    });

    test('解压中文与混合文本', () {
      expect(
        LZString.decompressFromBase64('tT2m5XSgaY39GBZqAEDyA5AojACgSSQYSUA='),
        '漫画阅读器 ONE PIECE',
      );
    });

    test('解压高重复度长文本', () {
      expect(
        LZString.decompressFromBase64(
          'IYIwxqHpPXUNo+TUvczase33BOR+xhJ5Zlp1FNVtDVQA',
        ),
        'abcabcabcabcabcabc' * 20,
      );
    });
  });
}
