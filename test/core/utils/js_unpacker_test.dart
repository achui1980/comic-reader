import 'package:comic_reader/core/utils/js_unpacker.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('JsUnpacker.unpack', () {
    test('标准 split 格式：按 radix 替换 token', () {
      const packed =
          "eval(function(p,a,c,k,e,d){return p}('0 1=\"2\";',3,3,'var|img|a.jpg'.split('|'),0,{}))";
      expect(JsUnpacker.unpack(packed), 'var img="a.jpg";');
    });

    test('keywords 为空的 token 保留原词', () {
      const packed =
          "eval(function(p,a,c,k,e,d){return p}('0 1',2,2,'foo|'.split('|'),0,{}))";
      expect(JsUnpacker.unpack(packed), 'foo 1');
    });

    test('越界索引保留原词', () {
      const packed =
          "eval(function(p,a,c,k,e,d){return p}('0 9',10,1,'x'.split('|'),0,{}))";
      expect(JsUnpacker.unpack(packed), 'x 9');
    });

    test('radix 62 的高位 token 可解析', () {
      // 'A' 在 62 进制中 = 36
      final words = List.generate(37, (i) => 'w$i');
      final packed =
          "eval(function(p,a,c,k,e,d){return p}('A a',62,37,'${words.join('|')}'.split('|'),0,{}))";
      expect(JsUnpacker.unpack(packed), 'w36 w10');
    });

    test('hex 格式 + LZString 压缩的关键词表', () {
      // 'IYHwRiDGIGYK4DtIBcCWB7BIBuwBOQA=' = LZString('a|b|c|function|var')
      const packed =
          "eval(function(p,a,c,k,e,d){return p}('3 4',5,5,'IYHwRiDGIGYK4DtIBcCWB7BIBuwBOQA='['\\x73\\x70\\x6c\\x69\\x63']('\\x7c'),0,{}))";
      expect(JsUnpacker.unpack(packed), 'function var');
    });

    test('不匹配任何打包格式时返回 null', () {
      expect(JsUnpacker.unpack('var a = 1;'), isNull);
    });
  });

  group('JsUnpacker.findPackedScript', () {
    test('从 HTML 中提取 eval 块', () {
      const script =
          "eval(function(p,a,c,k,e,d){return p}('0',1,1,'x'.split('|'),0,{}))";
      const html = '<html><script>var y=1;$script</script></html>';
      expect(JsUnpacker.findPackedScript(html), script);
    });

    test('没有 eval 块时返回 null', () {
      expect(JsUnpacker.findPackedScript('<html></html>'), isNull);
    });
  });
}
