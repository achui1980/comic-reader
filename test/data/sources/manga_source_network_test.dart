import 'package:comic_reader/app/di/injection.dart';
import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/core/models/source_network_config.dart';
import 'package:comic_reader/data/sources/baozi_manga.dart';
import 'package:comic_reader/data/sources/comick.dart';
import 'package:comic_reader/data/sources/copy_manga.dart';
import 'package:comic_reader/data/sources/dongmanmanhua.dart';
import 'package:comic_reader/data/sources/ehentai.dart';
import 'package:comic_reader/data/sources/hitomi.dart';
import 'package:comic_reader/data/sources/hongguo_manga.dart';
import 'package:comic_reader/data/sources/hot_manga.dart';
import 'package:comic_reader/data/sources/jm_comic.dart';
import 'package:comic_reader/data/sources/manga51.dart';
import 'package:comic_reader/data/sources/manga_source.dart';
import 'package:comic_reader/data/sources/mangadex.dart';
import 'package:comic_reader/data/sources/manhuagui_mobile.dart';
import 'package:comic_reader/data/sources/manhuaren.dart';
import 'package:comic_reader/data/sources/manwaye.dart';
import 'package:comic_reader/data/sources/nhentai.dart';
import 'package:comic_reader/data/sources/pica_comic.dart';
import 'package:comic_reader/data/sources/source_registry.dart';
import 'package:comic_reader/data/sources/webtoons.dart';
import 'package:comic_reader/data/sources/wnacg.dart';
import 'package:comic_reader/data/sources/zaimanhua.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:flutter_test/flutter_test.dart';

class _DummyDomainSource extends MangaSource {
  @override
  String get id => 'dummy';
  @override
  String get name => 'Dummy';
  @override
  String get shortName => 'DM';
  @override
  String? get description => null;
  @override
  double get score => 4.0;
  @override
  String? get href => 'https://main.example.com/';
  @override
  String? get cloudflareUrl => 'https://cf.example.com/verify';
  @override
  List<String> get fallbackBaseUrls => const [
        'https://bak1.example.com/',
        'https://bak2.example.com',
      ];
  @override
  List<String> get extraProxyHosts => const ['IMG.Example-CDN.net'];

  @override
  FetchConfig prepareDiscoveryFetch(int page, Map<String, String> filters) =>
      FetchConfig(url: '$effectiveBaseUrl/list?page=$page');
  @override
  List<MangaSummary> parseDiscovery(dynamic response) => const [];
  @override
  FetchConfig prepareSearchFetch(
          String keyword, int page, Map<String, String> filters) =>
      FetchConfig(url: '$effectiveBaseUrl/search');
  @override
  List<MangaSummary> parseSearch(dynamic response) => const [];
  @override
  FetchConfig prepareMangaInfoFetch(String mangaId) =>
      FetchConfig(url: '$effectiveBaseUrl/manga/$mangaId');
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
      FetchConfig(url: '$effectiveBaseUrl/read/$chapterId');
  @override
  ChapterResult parseChapter(
          dynamic response, String mangaId, String chapterId, int page) =>
      throw UnimplementedError();
}

class _SingleDomainSource extends _DummyDomainSource {
  @override
  List<String> get fallbackBaseUrls => const [];
}

class _BlankHrefSource extends _DummyDomainSource {
  @override
  String? get href => '  ///  ';
}

void main() {
  group('MangaSource domain management & PluginInfo metadata', () {
    test('默认按 defaultBaseUrl -> fallbackBaseUrls 顺序轮换、去除末尾斜杠并支持重置', () {
      final src = _DummyDomainSource();
      expect(src.defaultBaseUrl, 'https://main.example.com');
      expect(_BlankHrefSource().defaultBaseUrl, isNull);
      expect(src.effectiveBaseUrl, 'https://main.example.com');
      expect(src.maxDomainRetries, 2);

      expect(src.switchToNextDomain(), isTrue);
      expect(src.effectiveBaseUrl, 'https://bak1.example.com');

      expect(src.switchToNextDomain(), isTrue);
      expect(src.effectiveBaseUrl, 'https://bak2.example.com');

      expect(src.switchToNextDomain(), isTrue);
      expect(src.effectiveBaseUrl, 'https://main.example.com');

      src.switchToNextDomain();
      expect(src.effectiveBaseUrl, 'https://bak1.example.com');
      src.resetDomainIndex();
      expect(src.effectiveBaseUrl, 'https://main.example.com');
    });

    test('仅单个候选域名时 maxDomainRetries 为 0 且 switchToNextDomain 返回 false', () {
      final single = _SingleDomainSource();
      expect(single.candidateBaseUrls, ['https://main.example.com']);
      expect(single.maxDomainRetries, 0);
      expect(single.switchToNextDomain(), isFalse);
      expect(single.effectiveBaseUrl, 'https://main.example.com');
    });

    test('设置 customBaseUrl 后锁定有效域名且 maxDomainRetries 为 0，清空时复原内置轮换链', () {
      final src = _DummyDomainSource();
      src.customBaseUrl = '  https://custom.mirror.org///  ';
      expect(src.customBaseUrl, 'https://custom.mirror.org');
      expect(src.effectiveBaseUrl, 'https://custom.mirror.org');
      expect(src.maxDomainRetries, 0);
      expect(src.switchToNextDomain(), isFalse);
      expect(src.effectiveBaseUrl, 'https://custom.mirror.org');

      // candidateBaseUrls 保持内置 [defaultBaseUrl, ...fallbackBaseUrls] 保序去重
      expect(src.candidateBaseUrls, [
        'https://main.example.com',
        'https://bak1.example.com',
        'https://bak2.example.com',
      ]);

      src.customBaseUrl = '';
      expect(src.customBaseUrl, isNull);
      expect(src.effectiveBaseUrl, 'https://main.example.com');
      expect(src.maxDomainRetries, 2);
      expect(src.switchToNextDomain(), isTrue);
      expect(src.effectiveBaseUrl, 'https://bak1.example.com');
    });

    test('非法 customBaseUrl 被拒绝并安全回退至默认主域名', () {
      final src = _DummyDomainSource();

      for (final invalid in const [
        'not-a-url',
        'ftp://bad.host',
        'www.manwacs.cc',
        'http://',
      ]) {
        src.customBaseUrl = 'https://valid.mirror.org';
        expect(src.customBaseUrl, 'https://valid.mirror.org');

        src.customBaseUrl = invalid;
        expect(src.customBaseUrl, isNull, reason: 'invalid=$invalid');
        expect(
          src.effectiveBaseUrl,
          'https://main.example.com',
          reason: 'invalid=$invalid',
        );
      }

      // 通过 SourceRegistry.applyNetworkConfigs 注入脏配置同样被拒绝
      final registry = SourceRegistry();
      final manwaye = Manwaye();
      registry.register(manwaye);
      registry.applyNetworkConfigs({
        'manwaye': SourceNetworkConfig.fromJson(const {
          'customBaseUrl': 'www.manwacs.cc',
        }),
      });
      expect(manwaye.customBaseUrl, isNull);
      expect(manwaye.effectiveBaseUrl, 'https://www.manwacs.cc');
    });

    test('associatedHosts 聚合主站、CF 域名、备用站、自定义域名及 extraProxyHosts（全小写）', () {
      final src = _DummyDomainSource()
        ..customBaseUrl = 'https://Custom.Mirror.org/';
      expect(
        src.associatedHosts,
        containsAll(<String>[
          'main.example.com',
          'cf.example.com',
          'bak1.example.com',
          'bak2.example.com',
          'custom.mirror.org',
          'img.example-cdn.net',
        ]),
      );
    });

    test('PluginInfo 兼容无参可选构造并从 MangaSource.info 暴露域名元数据', () {
      const legacy = PluginInfo(
        id: 'legacy',
        name: 'Legacy',
        shortName: 'LG',
      );
      expect(legacy.defaultBaseUrl, isNull);
      expect(legacy.fallbackBaseUrls, isEmpty);
      expect(legacy.effectiveBaseUrl, isNull);
      expect(legacy.customBaseUrl, isNull);

      final src = _DummyDomainSource()
        ..customBaseUrl = 'https://custom.mirror.org/';
      final info = src.info;
      expect(info.defaultBaseUrl, 'https://main.example.com');
      expect(info.fallbackBaseUrls, [
        'https://bak1.example.com',
        'https://bak2.example.com',
      ]);
      expect(info.effectiveBaseUrl, 'https://custom.mirror.org');
      expect(info.customBaseUrl, 'https://custom.mirror.org');
    });
  });

  group('首批 7 个高频源域名槽位与关联宿主接入', () {
    test('JmComic 继承通用域名轮换并保留全部 4 个 API 域名与关联宿主', () {
      final jmc = JmComic();
      expect(jmc.defaultBaseUrl, 'https://www.cdngwc.cc');
      expect(jmc.fallbackBaseUrls, [
        'https://www.cdngwc.net',
        'https://www.cdngwc.club',
        'https://www.cdnhjk.net',
      ]);
      expect(jmc.maxDomainRetries, 3);
      expect(
        jmc.associatedHosts,
        containsAll(<String>[
          'www.cdngwc.cc',
          'www.cdngwc.net',
          'www.cdngwc.club',
          'www.cdnhjk.net',
          'jmapiproxy1.cc',
          'jmapiproxy2.cc',
          'jmapinodeudzn.net',
          '18comic.vip',
        ]),
      );

      final firstUrl = jmc.prepareDiscoveryFetch(1, const {}).url;
      expect(firstUrl, 'https://www.cdngwc.cc/categories/filter');
      jmc.switchToNextDomain();
      expect(
        jmc.prepareDiscoveryFetch(1, const {}).url,
        'https://www.cdngwc.net/categories/filter',
      );
    });

    test('Manwaye 声明备用域名与关联宿主，请求与 Referer 跟随 effectiveBaseUrl', () {
      final manwaye = Manwaye();
      expect(manwaye.defaultBaseUrl, 'https://www.manwacs.cc');
      expect(manwaye.fallbackBaseUrls, [
        'https://manwauu.cc',
        'https://manwari.cc',
      ]);
      expect(
        manwaye.associatedHosts,
        containsAll(<String>[
          'www.manwacs.cc',
          'manwauu.cc',
          'manwari.cc',
          'mwzu.cc',
          'mhttu.cc',
          '52.128.238.250',
          '38.246.114.12',
        ]),
      );

      manwaye.switchToNextDomain();
      expect(
        manwaye.prepareSearchFetch('a', 1, const {}).url,
        'https://manwauu.cc/api/search',
      );
      expect(manwaye.defaultHeaders?['Referer'], 'https://manwauu.cc/');
    });

    test('HotManga 声明备用域名与关联宿主，API 与网页请求均路由至 effectiveBaseUrl', () {
      final hot = HotManga();
      expect(hot.defaultBaseUrl, 'https://www.manga2026.com');
      expect(hot.fallbackBaseUrls, [
        'https://www.manga2026.xyz',
        'https://www.relamanhua.com',
      ]);
      expect(
        hot.associatedHosts,
        containsAll(<String>[
          'www.manga2026.com',
          'www.manga2026.xyz',
          'www.relamanhua.com',
          'manga2026.com',
          'manga2026.xyz',
          'relamanhua.com',
          'mangafuna.xyz',
        ]),
      );

      hot.customBaseUrl = 'https://hot-custom.example.com/';
      expect(
        hot.prepareDiscoveryFetch(1, const {}).url,
        'https://hot-custom.example.com/api/v3/comics',
      );
      expect(
        hot.prepareMangaInfoFetch('demo').url,
        'https://hot-custom.example.com/comic/demo',
      );
    });

    test('ManhuaGuiMobile、CopyManga、PicaComic、Manga51 声明域名槽位并走 effectiveBaseUrl',
        () {
      final mhgm = ManhuaGuiMobile();
      expect(mhgm.defaultBaseUrl, 'https://m.manhuagui.com');
      expect(mhgm.fallbackBaseUrls, ['https://tw.manhuagui.com']);
      expect(
        mhgm.associatedHosts,
        containsAll(<String>[
          'm.manhuagui.com',
          'tw.manhuagui.com',
          'manhuagui.com',
          'mhgui.com',
          'hamreus.com',
        ]),
      );
      mhgm.switchToNextDomain();
      expect(
        mhgm.prepareDiscoveryFetch(1, const {}).url,
        'https://tw.manhuagui.com/list/',
      );

      final copy = CopyManga();
      expect(copy.defaultBaseUrl, 'https://www.mangacopy.com');
      expect(copy.fallbackBaseUrls, [
        'https://www.2026copy.com',
        'https://www.copy20.com',
      ]);
      expect(
        copy.associatedHosts,
        containsAll(<String>[
          'www.mangacopy.com',
          'www.2026copy.com',
          'www.copy20.com',
          'mangacopy.com',
          'manga2026.com',
          'mangafuna.xyz',
          'hi77-overseas.mangafuna.xyz',
        ]),
      );
      copy.customBaseUrl = 'https://copy-mirror.example.com/';
      expect(copy.href, 'https://copy-mirror.example.com');
      expect(copy.defaultHeaders?['Referer'], 'https://copy-mirror.example.com');
      expect(
        copy.getChapterWebUrl('op', 'ch1'),
        'https://copy-mirror.example.com/comic/op/chapter/ch1',
      );

      final pica = PicaComic();
      expect(pica.defaultBaseUrl, 'https://picaapi.picacomic.com');
      expect(
        pica.associatedHosts,
        containsAll(<String>[
          'picaapi.picacomic.com',
          'picacomic.com',
          'manhuabika.com',
          'wikawika.xyz',
          'picacn.xyz',
        ]),
      );
      pica.customBaseUrl = 'https://pica-mirror.example.com/';
      expect(
        pica.prepareMangaInfoFetch('abc').url,
        'https://pica-mirror.example.com/comics/abc',
      );

      final manga51 = Manga51();
      expect(manga51.defaultBaseUrl, 'https://m.51manga.com');
      expect(
        manga51.associatedHosts,
        containsAll(<String>[
          'm.51manga.com',
          'www.51manga.com',
          '51manga.com',
          'baipiaoguai.org',
        ]),
      );
      manga51.customBaseUrl = 'https://m51-mirror.example.com/';
      expect(
        manga51.prepareDiscoveryFetch(1, const {}).url,
        'https://m51-mirror.example.com/category/page/1',
      );
    });

    test('SourceRegistry.applyNetworkConfigs 同步更新自定义域名并在清空时复原', () {
      final registry = SourceRegistry();
      final manwaye = Manwaye();
      registry.register(manwaye);

      registry.applyNetworkConfigs(const {
        'manwaye': SourceNetworkConfig(
          customBaseUrl: 'https://manwa-custom.example.com/',
        ),
      });
      expect(
        manwaye.prepareSearchFetch('a', 1, const {}).url,
        'https://manwa-custom.example.com/api/search',
      );

      registry.applyNetworkConfigs(const {});
      expect(
        manwaye.prepareSearchFetch('a', 1, const {}).url,
        'https://www.manwacs.cc/api/search',
      );
    });
  });

  group('全量 38 个数据源自定义主域名契约与异域图床关联宿主校验', () {
    setUp(() async {
      await getIt.reset();
    });

    tearDown(() async {
      await getIt.reset();
    });

    test(
      '所有 supportsCustomBaseUrl == true 的源设置 customBaseUrl 后 effectiveBaseUrl 与 prepareDiscoveryFetch.url 均生效',
      () {
        configureDependencies();
        final registry = getIt<SourceRegistry>();
        expect(registry.all, hasLength(38));

        final multiEndpointIds = <String>{
          Hitomi.sourceId,
          MangaDexSource.sourceId,
          ComicKSource.sourceId,
          Zaimanhua.sourceId,
          HongguoManga.sourceId,
        };

        for (final source in registry.all) {
          if (multiEndpointIds.contains(source.id)) {
            expect(
              source.supportsCustomBaseUrl,
              isFalse,
              reason: '${source.id} uses multi-endpoint architecture',
            );
            expect(source.info.supportsCustomBaseUrl, isFalse);
            continue;
          }

          expect(
            source.supportsCustomBaseUrl,
            isTrue,
            reason: '${source.id} should support customBaseUrl',
          );
          expect(source.info.supportsCustomBaseUrl, isTrue);

          source.customBaseUrl = 'https://custom-mirror.example.org/';
          expect(
            source.effectiveBaseUrl,
            'https://custom-mirror.example.org',
            reason: '${source.id}.effectiveBaseUrl did not reflect customBaseUrl',
          );
          expect(
            source.maxDomainRetries,
            0,
            reason: '${source.id}.maxDomainRetries must be 0 when customBaseUrl is set',
          );

          final discoveryUrl =
              source.prepareDiscoveryFetch(source.firstPage, const {}).url;
          expect(
            discoveryUrl,
            contains('custom-mirror.example.org'),
            reason: '${source.id}.prepareDiscoveryFetch url=$discoveryUrl did not use customBaseUrl',
          );
        }
      },
    );

    test(
      '跨域名 API / 图床源在 associatedHosts 中完整声明 CDN 后缀及备用域名',
      () {
        final hitomi = Hitomi();
        expect(
          hitomi.associatedHosts,
          containsAll(<String>['hitomi.la', 'gold-usergeneratedcontent.net']),
        );

        final baozi = BaoziManga();
        expect(baozi.defaultBaseUrl, 'https://www.baozimh.com');
        expect(baozi.fallbackBaseUrls, [
          'https://www.twmanga.com',
          'https://cn.baozimh.com',
        ]);
        expect(
          baozi.associatedHosts,
          containsAll(<String>[
            'www.baozimh.com',
            'www.twmanga.com',
            'cn.baozimh.com',
            'baozicdn.com',
            'bzcdn.net',
            'baozimh.com',
            'twmanga.com',
          ]),
        );

        final wnacg = Wnacg();
        expect(wnacg.defaultBaseUrl, 'https://www.wnacg.com');
        expect(wnacg.fallbackBaseUrls, ['https://www.wnacg.org']);
        expect(
          wnacg.associatedHosts,
          containsAll(<String>[
            'www.wnacg.com',
            'www.wnacg.org',
            'wnacg.com',
            'wnacg.org',
            'qy0.ru',
            'wnimg.ru',
          ]),
        );

        final ehentai = EHentai();
        expect(
          ehentai.associatedHosts,
          containsAll(<String>['e-hentai.org', 'ehgt.org', 'hath.network']),
        );

        final nhentai = NHentai();
        expect(
          nhentai.associatedHosts,
          containsAll(<String>['nhentai.to', 'nhentai.net', 'zrocdn.xyz']),
        );

        final comick = ComicKSource();
        expect(
          comick.associatedHosts,
          containsAll(<String>[
            'comick.dev',
            'comick.pictures',
            'mangadex.org',
            'mangadex.network',
          ]),
        );

        final mangadex = MangaDexSource();
        expect(
          mangadex.associatedHosts,
          containsAll(<String>['mangadex.org', 'mangadex.network']),
        );

        final manhuaren = ManhuarenSource();
        expect(
          manhuaren.associatedHosts,
          containsAll(<String>['manhuaren.com', 'cdndm5.com', 'dm5.com']),
        );

        final webtoons = WebtoonsSource();
        expect(
          webtoons.associatedHosts,
          containsAll(<String>['www.webtoons.com', 'webtoons.com', 'pstatic.net']),
        );

        final dongman = Dongmanmanhua();
        expect(
          dongman.associatedHosts,
          containsAll(<String>['www.dongmanmanhua.cn', 'dongmanmanhua.cn', 'pstatic.net']),
        );

        final hongguo = HongguoManga();
        expect(
          hongguo.associatedHosts,
          containsAll(<String>['reading.snssdk.com', 'snssdk.com', 'byteimg.com']),
        );
      },
    );
  });
}
