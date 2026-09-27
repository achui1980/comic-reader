import 'package:flutter/foundation.dart';
import 'dart:convert';

import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/core/utils/crypto_utils.dart';
import 'package:comic_reader/data/sources/manga_source.dart';
import 'package:comic_reader/domain/entities/entities.dart';

class CopyManga extends MangaSource {
  static const String sourceId = 'copy';
  static const String _baseUrl = 'https://www.mangacopy.com';
  static const String _apiUrl = 'https://api.mangacopy.com/api/v3';
  static const _defaultKey = 'xxymanga.zzl.key';

  static final _chapterKeyPattern = RegExp(r"var cc(?:y|t) = '(.*?)'");
  static final _chapterContentKeyPattern =
      RegExp(r'class="imageData"[^>]+contentkey="([^"]+)"');
  static final _chapterContentKeyScriptPattern =
      RegExp(r"var contentKey = '(.*?)'");
  static final _imageUrlPattern = RegExp(r'\.c[0-9]+x\.');

  static const Map<String, String> _fetchHeaders = {
    'webp': '1',
    'region': '1',
    'platform': '3',
    'version': '3.0.0',
    'accept': 'application/json',
    'User-Agent': 'COPY/3.0.0',
  };

  static const Map<String, String> _imageHeaders = {
    'Accept':
        'image/avif,image/webp,image/apng,image/svg+xml,image/*,*/*;q=0.8',
    'Referer': 'https://www.mangacopy.com',
  };

  static const String _userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/135.0.0.0 Safari/537.36';

  @override
  String get id => sourceId;

  @override
  String get name => '拷贝漫画';

  @override
  String get shortName => 'COPY';

  @override
  bool get isAdult => true;

  @override
  String? get description => '';

  @override
  double get score => 5.0;

  @override
  String? get href => _baseUrl;

  @override
  bool get needsProxy => true;

  @override
  String? get userAgent => _userAgent;

  @override
  Map<String, String>? get defaultHeaders => {
        'Referer': _baseUrl,
        'User-Agent': _userAgent,
        'Accept-Encoding': 'gzip, deflate, br',
        'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
      };

  @override
  List<FilterOption> get discoveryFilters => [
        const FilterOption(
          name: 'type',
          label: '分类',
          defaultValue: '',
          choices: [
            FilterChoice(label: '全部', value: ''),
            FilterChoice(label: '愛情', value: 'aiqing'),
            FilterChoice(label: '歡樂向', value: 'huanlexiang'),
            FilterChoice(label: '冒险', value: 'maoxian'),
            FilterChoice(label: '奇幻', value: 'qihuan'),
            FilterChoice(label: '百合', value: 'baihe'),
            FilterChoice(label: '校园', value: 'xiaoyuan'),
            FilterChoice(label: '科幻', value: 'kehuan'),
            FilterChoice(label: '東方', value: 'dongfang'),
            FilterChoice(label: '生活', value: 'shenghuo'),
            FilterChoice(label: '格鬥', value: 'gedou'),
            FilterChoice(label: '耽美', value: 'danmei'),
            FilterChoice(label: '悬疑', value: 'xuanyi'),
            FilterChoice(label: '其他', value: 'qita'),
            FilterChoice(label: '热血', value: 'rexue'),
            FilterChoice(label: '後宮', value: 'hougong'),
            FilterChoice(label: '都市', value: 'dushi'),
            FilterChoice(label: '武侠', value: 'wuxia'),
            FilterChoice(label: '玄幻', value: 'xuanhuan'),
          ],
        ),
        const FilterOption(
          name: 'region',
          label: '地区',
          defaultValue: '',
          choices: [
            FilterChoice(label: '全部', value: ''),
            FilterChoice(label: '日本', value: 'japan'),
            FilterChoice(label: '韩国', value: 'korea'),
            FilterChoice(label: '欧美', value: 'west'),
            FilterChoice(label: '完结', value: 'finish'),
          ],
        ),
        const FilterOption(
          name: 'sort',
          label: '排序',
          defaultValue: '-datetime_updated',
          choices: [
            FilterChoice(label: '更新时间⬇️', value: '-datetime_updated'),
            FilterChoice(label: '更新时间⬆️', value: 'datetime_updated'),
            FilterChoice(label: '热度⬇️', value: '-popular'),
            FilterChoice(label: '热度⬆️', value: 'popular'),
          ],
        ),
      ];

  @override
  FetchConfig prepareDiscoveryFetch(int page, Map<String, String> filters) {
    final type = filters['type'] ?? '';
    final region = filters['region'] ?? '';
    final sort = filters['sort'] ?? '-datetime_updated';

    final queryParams = <String, dynamic>{
      'free_type': '1',
      'limit': '21',
      'offset': '${(page - 1) * 21}',
      'ordering': sort,
      '_update': 'true',
    };
    if (type.isNotEmpty) queryParams['theme'] = type;
    if (region.isNotEmpty) queryParams['top'] = region;

    return FetchConfig(
      url: '$_apiUrl/comics',
      headers: _fetchHeaders,
      queryParameters: queryParams,
    );
  }

  @override
  List<MangaSummary> parseDiscovery(dynamic response) {
    final data = response as Map<String, dynamic>;
    if (data['code'] != 200) return [];

    final results = data['results'] as Map<String, dynamic>;
    final list = results['list'] as List;

    return list.map((item) {
      final authors = (item['author'] as List?)
              ?.map((a) => a['name'] as String)
              .join(', ') ??
          '';
      return MangaSummary(
        id: item['path_word'] as String,
        sourceId: sourceId,
        title: item['name'] as String,
        coverUrl: item['cover'] as String,
        author: authors,
        updateTime: item['datetime_updated'] as String?,
      );
    }).toList();
  }

  @override
  FetchConfig prepareSearchFetch(
      String keyword, int page, Map<String, String> filters) {
    return FetchConfig(
      url: '$_apiUrl/search/comic',
      headers: {
        ..._fetchHeaders,
        'platform': '2',
      },
      queryParameters: {
        'platform': '1',
        'q': keyword,
        'limit': '20',
        'offset': '${(page - 1) * 20}',
        'q_type': '',
        '_update': 'true',
      },
    );
  }

  @override
  List<MangaSummary> parseSearch(dynamic response) {
    final data = response as Map<String, dynamic>;
    if (data['code'] != 200) return [];

    final results = data['results'] as Map<String, dynamic>;
    final list = results['list'] as List;

    return list.map((item) {
      final authors = (item['author'] as List?)
              ?.map((a) => a['name'] as String)
              .join(', ') ??
          '';
      return MangaSummary(
        id: item['path_word'] as String,
        sourceId: sourceId,
        title: item['name'] as String,
        coverUrl: item['cover'] as String,
        author: authors,
      );
    }).toList();
  }

  /// 海外 App API 统一请求头：无需签名，关键是 `version` + `platform`。
  static const Map<String, String> _apiHeaders = {
    'User-Agent': 'COPY/3.0.0',
    'Accept': 'application/json',
    'version': '2025.08.15',
    'platform': '1',
    'webp': '1',
    'region': '1',
  };

  static const int _chapterPageSize = 100;

  /// 每部漫画的章节分组 path_word（由 comic2 接口的 `groups` 决定）。
  /// 按 mangaId 存储，避免源单例在并发打开多部漫画时互相覆盖。
  final Map<String, String> _groupByManga = {};

  /// 每部漫画所选分组的章节总数（comic2 `groups.<g>.count`）。
  /// 已知总数时章节列表按「从最后一页往前」请求并逐页倒序，
  /// 使拼接后的整体顺序为最新章节在前（与其它源一致）。
  final Map<String, int> _groupCountByManga = {};

  @override
  FetchConfig prepareMangaInfoFetch(String mangaId) {
    return FetchConfig(
      url: '$_apiUrl/comic2/$mangaId',
      headers: _apiHeaders,
      queryParameters: const {'platform': '1'},
    );
  }

  @override
  MangaDetail parseMangaInfo(dynamic response, String mangaId) {
    final data = response as Map<String, dynamic>;
    if (data['code'] != 200) {
      throw Exception('CopyManga comic2 API failed: ${data['message']}');
    }
    final results = data['results'] as Map<String, dynamic>? ?? const {};
    final comic = results['comic'] as Map<String, dynamic>? ?? const {};

    final groups = results['groups'];
    if (groups is Map && groups.isNotEmpty) {
      final group = (groups['default'] ?? groups.values.first);
      final pathWord = group is Map ? group['path_word'] as String? : null;
      _groupByManga[mangaId] = pathWord ?? 'default';
      final count = group is Map ? (group['count'] as num?)?.toInt() : null;
      if (count != null && count > 0) {
        _groupCountByManga[mangaId] = count;
      } else {
        _groupCountByManga.remove(mangaId);
      }
    }

    List<String> names(dynamic list) => (list as List? ?? const [])
        .map((e) => (e is Map ? e['name'] : null)?.toString() ?? '')
        .where((e) => e.isNotEmpty)
        .toList();

    final statusData = comic['status'];
    final statusText =
        statusData is Map ? '${statusData['display'] ?? ''}' : '';
    final statusValue = statusData is Map ? statusData['value'] : null;
    var status = MangaStatus.unknown;
    if (statusText.contains('連載') ||
        statusText.contains('连载') ||
        statusValue == 0) {
      status = MangaStatus.ongoing;
    } else if (statusText.contains('完結') ||
        statusText.contains('完结') ||
        statusValue == 1) {
      status = MangaStatus.completed;
    }

    final lastChapter = comic['last_chapter'];

    return MangaDetail(
      id: mangaId,
      sourceId: sourceId,
      title: comic['name'] as String? ?? '',
      coverUrl: comic['cover'] as String? ?? '',
      description: comic['brief'] as String?,
      author: names(comic['author']).join(', '),
      tags: names(comic['theme']),
      status: status,
      latestChapter: lastChapter is Map ? lastChapter['name'] as String? : null,
      updateTime: comic['datetime_updated'] as String?,
      headers: _imageHeaders,
    );
  }

  @override
  FetchConfig? prepareChapterListFetch(String mangaId, int page) {
    final group = _groupByManga[mangaId] ?? 'default';
    final count = _groupCountByManga[mangaId];
    var offset = (page - 1) * _chapterPageSize;
    var limit = _chapterPageSize;
    if (count != null) {
      // 倒序分页：第 1 页取最后 100 章，依次往前。
      final end = count - (page - 1) * _chapterPageSize;
      final start = end - _chapterPageSize < 0 ? 0 : end - _chapterPageSize;
      offset = start;
      limit = end - start < 1 ? 1 : end - start;
    }
    return FetchConfig(
      url: '$_apiUrl/comic/$mangaId/group/$group/chapters',
      headers: _apiHeaders,
      queryParameters: {
        'limit': '$limit',
        'offset': '$offset',
        'platform': '1',
      },
    );
  }

  @override
  ChapterListResult parseChapterList(dynamic response, String mangaId) {
    final data = response as Map<String, dynamic>;
    if (data['code'] != 200) {
      throw Exception('CopyManga chapter list API failed: ${data['message']}');
    }
    final results = data['results'] as Map<String, dynamic>? ?? const {};
    final list = results['list'] as List? ?? const [];

    final chapters = list.map((raw) {
      final ch = raw as Map<String, dynamic>;
      final pathWord = ch['comic_path_word'] as String? ?? mangaId;
      final uuid = ch['uuid'] as String;
      return ChapterItem(
        id: uuid,
        mangaId: pathWord,
        title: ch['name'] as String? ?? '',
        href: '$_baseUrl/comic/$pathWord/chapter/$uuid',
      );
    }).toList();

    final total = (results['total'] as num?)?.toInt() ?? chapters.length;
    final limit = (results['limit'] as num?)?.toInt() ?? _chapterPageSize;
    final offset = (results['offset'] as num?)?.toInt() ?? 0;

    final count = _groupCountByManga[mangaId];
    if (count != null) {
      // 倒序分页模式：本页倒序，offset 已到 0 即为最后一页。
      final canLoadMore = chapters.isNotEmpty && offset > 0;
      final page = ((count - offset - limit) / _chapterPageSize).round() + 1;
      return ChapterListResult(
        chapters: chapters.reversed.toList(),
        canLoadMore: canLoadMore,
        nextPage: canLoadMore ? page + 1 : null,
      );
    }

    final canLoadMore = chapters.isNotEmpty && offset + limit < total;

    return ChapterListResult(
      chapters: chapters,
      canLoadMore: canLoadMore,
      nextPage: canLoadMore ? (offset ~/ limit) + 2 : null,
    );
  }

  @override
  FetchConfig prepareChapterFetch(String mangaId, String chapterId, int page,
      {dynamic extra}) {
    return FetchConfig(
      url: '$_apiUrl/comic/$mangaId/chapter2/$chapterId',
      headers: _apiHeaders,
      queryParameters: const {'platform': '1'},
    );
  }

  @override
  String? getChapterWebUrl(String mangaId, String chapterId) {
    return '$_baseUrl/comic/$mangaId/chapter/$chapterId';
  }

  @override
  ChapterResult parseChapter(
      dynamic response, String mangaId, String chapterId, int page) {
    if (response is Map<String, dynamic>) {
      return _parseChapterFromApi(response, mangaId, chapterId);
    }

    final html = response as String;

    // Extract title from header
    final headerMatch =
        RegExp(r'<h4[^>]*class="header"[^>]*>(.*?)</h4>', dotAll: true)
            .firstMatch(html);
    final headerText = headerMatch?.group(1)?.trim() ?? '';
    final parts = headerText.split('/');
    final title = parts.length > 1 ? parts[1].trim() : headerText;

    // Extract encryption key
    final keyMatch = _chapterKeyPattern.firstMatch(html);
    final key = keyMatch?.group(1) ?? _defaultKey;

    // Support both the older imageData contentkey attribute and the newer
    // script-level contentKey variable used by the live site.
    final dataMatch = _chapterContentKeyPattern.firstMatch(html);
    final scriptDataMatch = _chapterContentKeyScriptPattern.firstMatch(html);
    if (dataMatch == null && scriptDataMatch == null) {
      return ChapterResult(
        chapter: Chapter(
          id: chapterId,
          mangaId: mangaId,
          title: title,
          images: const [],
          headers: _imageHeaders,
        ),
      );
    }

    final encryptedData = dataMatch?.group(1) ?? scriptDataMatch!.group(1)!;
    if (encryptedData.length < 16) {
      return ChapterResult(
        chapter: Chapter(
          id: chapterId,
          mangaId: mangaId,
          title: title,
          images: const [],
          headers: _imageHeaders,
        ),
      );
    }

    final decrypted = aesDecrypt(encryptedData, key);
    final imageList = _parseJson(decrypted) as List;

    final images = imageList.map((item) {
      final url =
          (item['url'] as String).replaceAll(_imageUrlPattern, '.c1500x.');
      return ChapterImage(url: url, headers: _imageHeaders);
    }).toList();

    return ChapterResult(
      chapter: Chapter(
        id: chapterId,
        mangaId: mangaId,
        title: title,
        images: images,
        headers: _imageHeaders,
      ),
    );
  }

  ChapterResult _parseChapterFromApi(
    Map<String, dynamic> response,
    String mangaId,
    String chapterId,
  ) {
    if (response['code'] != 200) {
      throw Exception('CopyManga chapter API failed: ${response['message']}');
    }

    final results = response['results'] as Map<String, dynamic>?;
    final chapterData = results?['chapter'] as Map<String, dynamic>?;
    if (chapterData == null) {
      throw Exception('CopyManga chapter API returned empty chapter data');
    }

    final title = chapterData['name'] as String? ?? '';
    final contents = chapterData['contents'] as List? ?? const [];
    final rawImages = contents.map((item) {
      final url = (item as Map<String, dynamic>)['url'] as String;
      return ChapterImage(
        url: url.replaceAll(_imageUrlPattern, '.c1500x.'),
        headers: _imageHeaders,
      );
    }).toList();

    final words = chapterData['words'] as List?;
    final images = (words != null && words.length == rawImages.length)
        ? _reorderImages(rawImages, words)
        : rawImages;

    return ChapterResult(
      chapter: Chapter(
        id: chapterId,
        mangaId: mangaId,
        title: title,
        images: images,
        headers: _imageHeaders,
      ),
    );
  }

  List<ChapterImage> _reorderImages(List<ChapterImage> images, List words) {
    final reordered = List<ChapterImage?>.filled(images.length, null);

    for (var i = 0; i < images.length; i++) {
      final order = int.tryParse('${words[i]}');
      if (order == null || order < 0 || order >= images.length) {
        return images;
      }
      reordered[order] = images[i];
    }

    if (reordered.any((image) => image == null)) {
      return images;
    }

    return reordered.cast<ChapterImage>();
  }

  dynamic _parseJson(String text) {
    try {
      return const JsonDecoder().convert(text);
    } catch (e) {
      debugPrint('[copy_manga] 响应 JSON 解析失败: $e');
      return {};
    }
  }
}
