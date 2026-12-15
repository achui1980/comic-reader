import 'package:flutter_test/flutter_test.dart';
import 'package:comic_reader/data/remote/webview_fetcher_native.dart';

void main() {
  group('rewriteToPageOrigin', () {
    const cf = 'https://www.wu55comic.website/';
    const page = 'https://www.wu55comic.world';

    test('页面跳转到新域名后，旧域名请求改写到新域名', () {
      expect(
        rewriteToPageOrigin(
            'https://www.wu55comic.website/book/123?t=1', cf, page),
        'https://www.wu55comic.world/book/123?t=1',
      );
    });

    test('其他主机（图片 CDN）不改写', () {
      const img = 'https://img.example.com/a/1.jpg';
      expect(rewriteToPageOrigin(img, cf, page), img);
    });

    test('未跳转时不改写', () {
      const url = 'https://www.wu55comic.website/index';
      expect(
          rewriteToPageOrigin(url, cf, 'https://www.wu55comic.website'), url);
    });

    test('页面 origin 异常（about:blank 等）时不改写', () {
      const url = 'https://www.wu55comic.website/index';
      expect(rewriteToPageOrigin(url, cf, 'null'), url);
    });
  });
}
