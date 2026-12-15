import 'package:flutter_test/flutter_test.dart';
import 'package:comic_reader/data/sources/wu55comic.dart';

void main() {
  group('Wu55Comic 域名发现', () {
    test('解析不带协议的新域名', () {
      final source = Wu55Comic()..baseUrl = 'https://www.wu55comic.store';
      const readme = '''
大陆用户请务必CTRL+D收藏本发布页，随时查看最新地址！

本站最新網域：

大陆地區用户:
www.wu55comic.website

國際版：https://www.comicbox.xyz
''';
      expect(source.parseDomainDiscovery(readme), isTrue);
      expect(source.baseUrl, 'https://www.wu55comic.website');
      expect(source.cloudflareUrl, 'https://www.wu55comic.website/');
    });

    test('解析带协议的域名并去掉末尾标点', () {
      final source = Wu55Comic();
      expect(source.parseDomainDiscovery('新地址：https://www.wu55comic.app。'),
          isTrue);
      expect(source.baseUrl, 'https://www.wu55comic.app');
    });

    test('域名未变化时返回 false', () {
      final source = Wu55Comic();
      expect(source.parseDomainDiscovery(source.baseUrl), isFalse);
    });
  });

  test('走 Cloudflare WebView 抓取', () {
    final source = Wu55Comic();
    expect(source.needsCloudflare, isTrue);
    expect(source.usesWebViewFetch, isTrue);
  });

  test('UA 不是会被 Cloudflare 拒绝的 Safari 17，且请求头与 WebView 一致', () {
    final source = Wu55Comic();
    expect(source.userAgent, isNot(contains('Version/17')));
    expect(source.defaultHeaders?['User-Agent'], source.userAgent);
  });
}
