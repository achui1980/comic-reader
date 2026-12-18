import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/core/models/source_network_config.dart';
import 'package:comic_reader/data/remote/source_network_router.dart';
import 'package:comic_reader/data/sources/copy_manga.dart';
import 'package:comic_reader/data/sources/hot_manga.dart';
import 'package:comic_reader/data/sources/manga51.dart';
import 'package:comic_reader/data/sources/manga_source.dart';
import 'package:comic_reader/data/sources/manhuagui_mobile.dart';
import 'package:comic_reader/data/sources/manwaye.dart';
import 'package:comic_reader/data/sources/zaimanhua.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/main.dart';
import 'package:flutter_test/flutter_test.dart';

class _SubdomainOverrideSource extends MangaSource {
  final String _id;
  final List<String> _hosts;

  _SubdomainOverrideSource(this._id, this._hosts);

  @override
  String get id => _id;
  @override
  String get name => _id;
  @override
  String get shortName => _id;
  @override
  String? get description => null;
  @override
  double get score => 4.0;
  @override
  String? get href => null;
  @override
  List<String> get extraProxyHosts => _hosts;

  @override
  FetchConfig prepareDiscoveryFetch(int page, Map<String, String> filters) =>
      throw UnimplementedError();
  @override
  List<MangaSummary> parseDiscovery(dynamic response) => const [];
  @override
  FetchConfig prepareSearchFetch(
          String keyword, int page, Map<String, String> filters) =>
      throw UnimplementedError();
  @override
  List<MangaSummary> parseSearch(dynamic response) => const [];
  @override
  FetchConfig prepareMangaInfoFetch(String mangaId) =>
      throw UnimplementedError();
  @override
  MangaDetail parseMangaInfo(dynamic response, String mangaId) =>
      throw UnimplementedError();
  @override
  FetchConfig? prepareChapterListFetch(String mangaId, int page) => null;
  @override
  ChapterListResult parseChapterList(dynamic response, String mangaId) =>
      const ChapterListResult(chapters: []);
  @override
  FetchConfig prepareChapterFetch(String mangaId, String chapterId, int page,
          {dynamic extra}) =>
      throw UnimplementedError();
  @override
  ChapterResult parseChapter(
          dynamic response, String mangaId, String chapterId, int page) =>
      throw UnimplementedError();
}

void main() {
  group('SourceNetworkRouter', () {
    test('四档策略分别对主域名与图片 CDN 子域名正确解析', () {
      final router = SourceNetworkRouter();
      router.update(
        globalProxyEnabled: true,
        globalProxyAddress: '127.0.0.1:2222',
        sources: [ManhuaGuiMobile(), Manwaye(), Manga51(), Zaimanhua()],
        configs: const {
          'mhgm': SourceNetworkConfig(
            proxyMode: SourceProxyMode.customProxy,
            customProxy: '127.0.0.1:7890',
          ),
          'manwaye': SourceNetworkConfig(
            proxyMode: SourceProxyMode.direct,
          ),
        },
      );

      // mhgm 主站与图片 CDN eu.hamreus.com 均命中自定义代理 7890
      final mhgmMain = router.resolveForHost('m.manhuagui.com');
      expect(
        mhgmMain.toFindProxyString(isAndroid: false),
        'PROXY 127.0.0.1:7890',
      );
      final mhgmCdn = router.resolveForHost('eu.hamreus.com');
      expect(
        mhgmCdn.toFindProxyString(isAndroid: false),
        'PROXY 127.0.0.1:7890',
      );

      // manwaye 强制直连（忽略全局开启的 2222）
      expect(
        router
            .resolveForHost('www.manwacs.cc')
            .toFindProxyString(isAndroid: false),
        'DIRECT',
      );
      expect(
        router.resolveForHost('tu.mwzu.cc').toFindProxyString(isAndroid: false),
        'DIRECT',
      );

      // 51manga / baipiaoguai.org / zaimanhua.com 默认命中内置直连白名单，且点号边界不误伤近似域名
      expect(
        router
            .resolveForHost('www.51manga.com')
            .toFindProxyString(isAndroid: false),
        'DIRECT',
      );
      expect(
        router
            .resolveForHost('img1.baipiaoguai.org')
            .toFindProxyString(isAndroid: false),
        'DIRECT',
      );
      expect(
        router
            .resolveForHost('zaimanhua.com')
            .toFindProxyString(isAndroid: false),
        'DIRECT',
      );
      expect(
        router
            .resolveForHost('api.zaimanhua.com')
            .toFindProxyString(isAndroid: false),
        'DIRECT',
      );
      expect(
        router
            .resolveForHost('not51manga.com')
            .toFindProxyString(isAndroid: false),
        'PROXY 127.0.0.1:2222',
      );
      expect(
        router
            .resolveForHost('fakezaimanhua.com')
            .toFindProxyString(isAndroid: false),
        'PROXY 127.0.0.1:2222',
      );
    });

    test('全局代理关闭时 useGlobalProxy 仍强制走全局代理地址，Android 重写 10.0.2.2', () {
      final router = SourceNetworkRouter()
        ..update(
          globalProxyEnabled: false,
          globalProxyAddress: '127.0.0.1:2222',
          sources: [ManhuaGuiMobile()],
          configs: const {
            'mhgm': SourceNetworkConfig(
              proxyMode: SourceProxyMode.useGlobalProxy,
            ),
          },
        );

      expect(
        router
            .resolveForHost('m.manhuagui.com')
            .toFindProxyString(isAndroid: true),
        'PROXY 10.0.2.2:2222',
      );
      expect(
        router
            .resolveForHost('other.site.org')
            .toFindProxyString(isAndroid: true),
        'DIRECT',
      );
    });

    test('用户对内置直连白名单源显式指定 customProxy 或 useGlobalProxy 时优先级高于白名单', () {
      final router = SourceNetworkRouter()
        ..update(
          globalProxyEnabled: false,
          globalProxyAddress: '127.0.0.1:2222',
          sources: [Manga51(), Zaimanhua()],
          configs: const {
            Manga51.sourceId: SourceNetworkConfig(
              proxyMode: SourceProxyMode.customProxy,
              customProxy: '127.0.0.1:7890',
            ),
            Zaimanhua.sourceId: SourceNetworkConfig(
              proxyMode: SourceProxyMode.useGlobalProxy,
            ),
          },
        );

      expect(
        router
            .resolveForHost('m.51manga.com')
            .toFindProxyString(isAndroid: false),
        'PROXY 127.0.0.1:7890',
      );
      expect(
        router
            .resolveForHost('img1.baipiaoguai.org')
            .toFindProxyString(isAndroid: false),
        'PROXY 127.0.0.1:7890',
      );
      expect(
        router
            .resolveForHost('v4api.zaimanhua.com')
            .toFindProxyString(isAndroid: false),
        'PROXY 127.0.0.1:2222',
      );
    });

    test('多条显式后缀同时命中时最长域名后缀优先且大小写不敏感', () {
      final broad = _SubdomainOverrideSource('broad', ['mangafuna.xyz']);
      final specific = _SubdomainOverrideSource(
        'specific',
        ['hi77-overseas.mangafuna.xyz'],
      );

      final router = SourceNetworkRouter()
        ..update(
          globalProxyEnabled: false,
          globalProxyAddress: '127.0.0.1:2222',
          sources: [broad, specific],
          configs: const {
            'broad': SourceNetworkConfig(
              proxyMode: SourceProxyMode.direct,
            ),
            'specific': SourceNetworkConfig(
              proxyMode: SourceProxyMode.customProxy,
              customProxy: '127.0.0.1:7890',
            ),
          },
        );

      expect(
        router
            .resolveForHost('HI77-OVERSEAS.Mangafuna.XYZ')
            .toFindProxyString(isAndroid: false),
        'PROXY 127.0.0.1:7890',
      );
      expect(
        router
            .resolveForHost('img.hi77-overseas.mangafuna.xyz')
            .toFindProxyString(isAndroid: false),
        'PROXY 127.0.0.1:7890',
      );
      expect(
        router
            .resolveForHost('other.mangafuna.xyz')
            .toFindProxyString(isAndroid: false),
        'DIRECT',
      );
    });

    test('空代理地址安全降级：useGlobalProxy 空全局地址降级直连，customProxy 空地址降级 followGlobal',
        () {
      // 1. useGlobalProxy + 空全局地址 -> DIRECT
      final emptyGlobalRouter = SourceNetworkRouter()
        ..update(
          globalProxyEnabled: true,
          globalProxyAddress: '   ',
          sources: [ManhuaGuiMobile()],
          configs: const {
            'mhgm': SourceNetworkConfig(
              proxyMode: SourceProxyMode.useGlobalProxy,
            ),
          },
        );
      expect(
        emptyGlobalRouter
            .resolveForHost('m.manhuagui.com')
            .toFindProxyString(isAndroid: false),
        'DIRECT',
      );
      expect(
        emptyGlobalRouter
            .resolveForHost('example.com')
            .toFindProxyString(isAndroid: false),
        'DIRECT',
      );

      // 2. customProxy + 空 customProxy -> 降级为 followGlobal 行为
      final emptyCustomWithGlobalOn = SourceNetworkRouter()
        ..update(
          globalProxyEnabled: true,
          globalProxyAddress: '127.0.0.1:2222',
          sources: [ManhuaGuiMobile(), Manga51()],
          configs: const {
            'mhgm': SourceNetworkConfig(
              proxyMode: SourceProxyMode.customProxy,
              customProxy: '  ',
            ),
            Manga51.sourceId: SourceNetworkConfig(
              proxyMode: SourceProxyMode.customProxy,
              customProxy: '',
            ),
          },
        );
      // mhgm 跟随已开启的全局代理 2222
      expect(
        emptyCustomWithGlobalOn
            .resolveForHost('m.manhuagui.com')
            .toFindProxyString(isAndroid: false),
        'PROXY 127.0.0.1:2222',
      );
      // 51manga 跟随全局时仍命中内置直连白名单
      expect(
        emptyCustomWithGlobalOn
            .resolveForHost('m.51manga.com')
            .toFindProxyString(isAndroid: false),
        'DIRECT',
      );
      // resolveExplicit 对降级为 followGlobal 的源返回 null
      expect(
        emptyCustomWithGlobalOn.resolveExplicit(
          sourceId: 'mhgm',
          host: 'm.manhuagui.com',
        ),
        isNull,
      );

      // 全局关闭时，空 customProxy 同样跟随全局表现为 DIRECT
      final emptyCustomWithGlobalOff = SourceNetworkRouter()
        ..update(
          globalProxyEnabled: false,
          globalProxyAddress: '127.0.0.1:2222',
          sources: [ManhuaGuiMobile()],
          configs: const {
            'mhgm': SourceNetworkConfig(
              proxyMode: SourceProxyMode.customProxy,
              customProxy: '',
            ),
          },
        );
      expect(
        emptyCustomWithGlobalOff
            .resolveForHost('m.manhuagui.com')
            .toFindProxyString(isAndroid: false),
        'DIRECT',
      );
    });

    test('resolveExplicit 优先按 sourceId 命中，否则按 host 最长后缀命中，followGlobal 返回 null',
        () {
      final router = SourceNetworkRouter()
        ..update(
          globalProxyEnabled: true,
          globalProxyAddress: '127.0.0.1:2222',
          sources: [ManhuaGuiMobile(), Manwaye(), CopyManga(), HotManga()],
          configs: const {
            'mhgm': SourceNetworkConfig(
              proxyMode: SourceProxyMode.customProxy,
              customProxy: 'http://127.0.0.1:7890/',
            ),
            'manwaye': SourceNetworkConfig(
              proxyMode: SourceProxyMode.direct,
            ),
          },
        );

      expect(
        router
            .resolveExplicit(sourceId: 'mhgm', host: 'unlisted-cdn.example.net')
            ?.toWebPolicyValue(),
        'http://127.0.0.1:7890',
      );
      expect(
        router.resolveExplicit(host: 'eu1.hamreus.com')?.toWebPolicyValue(),
        'http://127.0.0.1:7890',
      );
      expect(
        router
            .resolveExplicit(sourceId: 'manwaye', host: 'www.manwacs.cc')
            ?.toWebPolicyValue(),
        'DIRECT',
      );
      expect(
        router.resolveExplicit(sourceId: 'copy', host: 'www.mangacopy.com'),
        isNull,
      );
    });

    test('buildWebHostRules 导出供 cors_proxy.js 消费的域名后缀规则映射', () {
      final router = SourceNetworkRouter()
        ..update(
          globalProxyEnabled: false,
          globalProxyAddress: '127.0.0.1:2222',
          sources: [ManhuaGuiMobile(), Manwaye()],
          configs: const {
            'mhgm': SourceNetworkConfig(
              proxyMode: SourceProxyMode.customProxy,
              customProxy: '127.0.0.1:7890',
            ),
            'manwaye': SourceNetworkConfig(
              proxyMode: SourceProxyMode.direct,
            ),
          },
        );

      final rules = router.buildWebHostRules();
      expect(rules['hamreus.com'], 'http://127.0.0.1:7890');
      expect(rules['www.manwacs.cc'], 'DIRECT');
    });
  });

  group('MyHttpOverrides.findProxy 端到端路由与 Android 模拟器地址重写', () {
    test('全局代理、useGlobalProxy 与 customProxy 在 Android 下均将 127.0.0.1/localhost 重写为 10.0.2.2',
        () {
      final overrides = MyHttpOverrides(
        proxyEnabled: true,
        proxyAddress: 'localhost:2222',
        isAndroid: true,
      );
      overrides.updateSourceConfigs(
        sources: [ManhuaGuiMobile(), Manwaye(), CopyManga()],
        configs: const {
          'mhgm': SourceNetworkConfig(
            proxyMode: SourceProxyMode.customProxy,
            customProxy: '127.0.0.1:7890',
          ),
          'manwaye': SourceNetworkConfig(
            proxyMode: SourceProxyMode.direct,
          ),
          'copy': SourceNetworkConfig(
            proxyMode: SourceProxyMode.customProxy,
            customProxy: '192.168.1.50:8888',
          ),
        },
      );

      // followGlobal 走 localhost:2222 -> 10.0.2.2:2222
      expect(
        overrides.findProxy(Uri.parse('https://api.other.org/v1')),
        'PROXY 10.0.2.2:2222',
      );
      // customProxy 走 127.0.0.1:7890 -> 10.0.2.2:7890（含图片 CDN）
      expect(
        overrides.findProxy(Uri.parse('https://eu.hamreus.com/p/1.jpg')),
        'PROXY 10.0.2.2:7890',
      );
      // 局域网非本机回环地址保持原样不误改；localhost.example.com 也不误改
      expect(
        overrides.findProxy(Uri.parse('https://www.mangacopy.com/comic/1')),
        'PROXY 192.168.1.50:8888',
      );
      // 强制直连源与内置白名单走 DIRECT
      expect(
        overrides.findProxy(Uri.parse('https://tu.mwzu.cc/img/1.jpg')),
        'DIRECT',
      );
      expect(
        overrides.findProxy(Uri.parse('https://v4api.zaimanhua.com/api/v1')),
        'DIRECT',
      );

      // 运行时关闭全局代理并将 mhgm 切为 useGlobalProxy，验证互不丢失状态
      overrides.updateProxy(enabled: false, address: '127.0.0.1:3333');
      overrides.updateSourceConfigs(
        sources: [ManhuaGuiMobile()],
        configs: const {
          'mhgm': SourceNetworkConfig(
            proxyMode: SourceProxyMode.useGlobalProxy,
          ),
        },
      );
      expect(
        overrides.findProxy(Uri.parse('https://m.manhuagui.com/list/')),
        'PROXY 10.0.2.2:3333',
      );
      expect(
        overrides.findProxy(Uri.parse('https://api.other.org/v1')),
        'DIRECT',
      );
    });

    test('非 Android 平台保持 127.0.0.1 / localhost 原值且不误伤 localhost.example.com', () {
      final overrides = MyHttpOverrides(
        proxyEnabled: true,
        proxyAddress: 'localhost.example.com:8080',
        isAndroid: true,
      );
      expect(
        overrides.findProxy(Uri.parse('https://example.org')),
        'PROXY localhost.example.com:8080',
      );

      final desktopOverrides = MyHttpOverrides(
        proxyEnabled: true,
        proxyAddress: '127.0.0.1:2222',
        isAndroid: false,
      );
      expect(
        desktopOverrides.findProxy(Uri.parse('https://example.org')),
        'PROXY 127.0.0.1:2222',
      );
    });
  });
}
