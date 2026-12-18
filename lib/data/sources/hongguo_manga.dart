import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';

import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:comic_reader/data/sources/manga_source.dart';

class HongguoManga extends MangaSource {
  static const sourceId = 'hongguo';
  static const _origin = 'https://reading.snssdk.com';
  static const _mallPath =
      '/reading/bookapi/bookmall/cell/change/v1/';
  static const _readerPath = '/reading/reader/full/v/';
  static const _directoryPath =
      '/reading/bookapi/directory/all_items/v/';
  static const _fallbackLc = '101';

  @override
  String get id => sourceId;

  @override
  String get name => '红果漫画';

  @override
  String get shortName => '红果';

  @override
  String? get description => '分类、榜单与单章阅读（目录接口待验证）';

  @override
  double get score => 4.0;

  @override
  String? get href => _origin;

  @override
  bool get supportsCustomBaseUrl => false;

  @override
  List<String> get extraProxyHosts => const [
        'snssdk.com',
        'fqnovelpic.com',
        'byteimg.com',
        'novelfm.com',
        'pstatp.com',
      ];

  @override
  bool get needsProxy => true;

  @override
  Map<String, String>? get defaultHeaders => {
        'lc': _readLc(),
        'User-Agent':
            'com.phoenix.read/74332 (Linux; Android 14)',
        'Accept': '*/*',
      };

  @override
  List<FilterOption> get discoveryFilters => const [
        FilterOption(
          name: 'category_id',
          label: '分类',
          defaultValue: '784',
          choices: [
            FilterChoice(label: '都市', value: '1'),
            FilterChoice(label: '古代言情', value: '5'),
            FilterChoice(label: '妖怪', value: '784'),
            FilterChoice(label: '萌宝', value: '28'),
            FilterChoice(label: '小说漫改', value: '769'),
            FilterChoice(label: '古风', value: '182'),
            FilterChoice(label: '剧情', value: '316'),
            FilterChoice(label: '搞笑', value: '425'),
            FilterChoice(label: '恋爱', value: '527'),
            FilterChoice(label: '热血/冒险', value: '779'),
            FilterChoice(label: '职场', value: '127'),
            FilterChoice(label: '全部推荐榜', value: '159'),
          ],
        ),
      ];

  @override
  FetchConfig prepareDiscoveryFetch(
    int page,
    Map<String, String> filters,
  ) {
    final categoryId = filters['category_id'] ?? '784';
    final limit = 24;
    final offset = (page - 1) * limit;
    final isRanking = categoryId == '159';

    final query = <String, dynamic>{
      'cell_id': isRanking
          ? '7109734965792735240'
          : '7028545632419708936',
      'plan_id': '7301139578562281523',
      'tab_type': '9',
      'limit': limit,
      'offset': offset,
      if (!isRanking) 'category_id': categoryId,
      if (isRanking) ...{
        'client_req_type': 1,
        'book_type': 2,
        'change_type': 1,
        'cell_name': '排行榜',
        'algo_type': 159,
        'algo_type_ids': '159,160,161',
        'algo_type_names': '推荐榜,男生榜,女生榜',
        'tab_style': 'old',
      },
    };

    return FetchConfig(
      url: '$_origin$_mallPath',
      queryParameters: query,
      headers: {'lc': _readLc()},
      responseType: ResponseType.json,
      timeout: const Duration(seconds: 30),
    );
  }

  @override
  List<MangaSummary> parseDiscovery(dynamic response) {
    final decoded = _decodeResponse(response);
    if (decoded == null || decoded['code'] != 0) return const [];
    final books = <MangaSummary>[];
    final seen = <String>{};

    void visit(dynamic node) {
      if (node is Map) {
        final id = _stringValue(
          node,
          const ['book_id', 'bookId', 'id'],
        );
        final title = _stringValue(
          node,
          const ['book_name', 'bookName', 'title', 'name'],
        );
        if (id.isNotEmpty &&
            title.isNotEmpty &&
            !seen.contains(id) &&
            _isComic(node)) {
          seen.add(id);
          final cover = _stringValue(
            node,
            const [
              'cover_url',
              'coverUrl',
              'cover',
              'thumb_url',
              'pic',
              'thumb',
            ],
          );
          final author = _stringValue(
            node,
            const ['author', 'author_name', 'authorName'],
          );
          final latest = _stringValue(
            node,
            const [
              'latest_item_title',
              'latestChapter',
              'latest_chapter',
            ],
          );
          books.add(
            MangaSummary(
              id: id,
              sourceId: sourceId,
              title: title,
              coverUrl: cover,
              author: author,
              latestChapter: latest.isEmpty ? null : latest,
            ),
          );
        }
        for (final child in node.values) {
          visit(child);
        }
      } else if (node is List) {
        for (final child in node) {
          visit(child);
        }
      }
    }

    visit(decoded);

    return List.unmodifiable(books);
  }

  @override
  FetchConfig prepareSearchFetch(
    String keyword,
    int page,
    Map<String, String> filters,
  ) {
    return FetchConfig(
      url: '$_origin/reading/bookapi/search/page/v/',
      queryParameters: {
        'query': keyword,
        'offset': (page - 1) * 20,
        'count': 20,
      },
      headers: {'lc': _readLc()},
      timeout: const Duration(seconds: 30),
    );
  }

  @override
  List<MangaSummary> parseSearch(dynamic response) {
    return const [];
  }

  @override
  FetchConfig prepareMangaInfoFetch(String mangaId) {
    return FetchConfig(
      url: '$_origin/reading/bookapi/detail/v/',
      queryParameters: {'book_id': mangaId, 'book_type': '1'},
      headers: {'lc': _readLc()},
      responseType: ResponseType.json,
      timeout: const Duration(seconds: 30),
    );
  }

  @override
  MangaDetail parseMangaInfo(dynamic response, String mangaId) {
    final decoded = _decodeResponse(response);
    final data = _mapAt(decoded, const ['data']) ?? const {};
    final title = _stringValue(
      data,
      const ['book_name', 'bookName', 'title', 'name'],
    );
    final cover = _stringValue(
      data,
      const ['cover_url', 'coverUrl', 'cover', 'thumb_url'],
    );
    final description = _stringValue(
      data,
      const ['abstract', 'description', 'desc', 'intro'],
    );
    final author = _stringValue(
      data,
      const ['author', 'author_name', 'authorName'],
    );
    return MangaDetail(
      id: mangaId,
      sourceId: id,
      title: title.isEmpty ? mangaId : title,
      coverUrl: cover,
      description: description.isEmpty ? null : description,
      author: author,
      status: MangaStatus.unknown,
      chapters: const [],
    );
  }

  @override
  FetchConfig? prepareChapterListFetch(String mangaId, int page) {
    if (!Platform.isMacOS) return null;
    return FetchConfig(
      url: '$_origin$_directoryPath',
      queryParameters: {
        'book_id': mangaId,
        'book_type': '1',
        'directory_source': '0',
        'unlock_mode': '1',
        'need_version': 'false',
        'filter_copyright_page': 'false',
        'ug_lock_mode': '0',
      },
      headers: {'lc': _readLc()},
      responseType: ResponseType.json,
      timeout: const Duration(seconds: 30),
    );
  }

  @override
  ChapterListResult parseChapterList(dynamic response, String mangaId) {
    final decoded = _decodeResponse(response);
    if (decoded == null || decoded['code'] != 0) {
      throw FormatException('红果章节目录请求失败（code=${decoded?['code']}）');
    }
    final data = _mapAt(decoded, const ['data']) ?? const {};
    final items = data['item_data_list'];
    if (items is! List) {
      throw const FormatException('红果章节目录响应格式无效');
    }
    final chapters = <ChapterItem>[];
    for (final item in items) {
      if (item is! Map) continue;
      final id = _stringValue(
        item,
        const ['item_id', 'itemId', 'chapter_id', 'chapterId'],
      );
      final title = _stringValue(
        item,
        const ['title', 'name', 'chapter_name', 'chapterName'],
      );
      if (!RegExp(r'^[0-9]{1,24}$').hasMatch(id)) continue;
      chapters.add(
        ChapterItem(
          id: id,
          mangaId: mangaId,
          title: title.isEmpty ? '第${chapters.length + 1}话' : title,
        ),
      );
    }
    return ChapterListResult(
      chapters: List.unmodifiable(chapters),
      canLoadMore: false,
    );
  }

  @override
  FetchConfig prepareChapterFetch(
    String mangaId,
    String chapterId,
    int page, {
    dynamic extra,
  }) {
    return FetchConfig(
      url: '$_origin$_readerPath',
      queryParameters: {
        'book_id': mangaId,
        'item_id': chapterId,
        'key_register_ts': '0',
        'req_type': '1',
        'unlock_mode': '1',
      },
      headers: {'lc': _readLc()},
      responseType: ResponseType.json,
      timeout: const Duration(seconds: 30),
    );
  }

  @override
  ChapterResult parseChapter(
    dynamic response,
    String mangaId,
    String chapterId,
    int page,
  ) {
    throw UnimplementedError(
      '红果章节解密请通过已验证的 HongguoLocalClient；完整目录未验证。',
    );
  }

  static Map<String, dynamic>? _decodeResponse(dynamic response) {
    dynamic decoded = response;
    if (response is String) {
      try {
        decoded = jsonDecode(response);
      } catch (_) {
        return null;
      }
    }
    if (decoded is Map) return Map<String, dynamic>.from(decoded);
    return null;
  }

  static Map<String, dynamic>? _mapAt(
    Map<String, dynamic>? root,
    List<String> path,
  ) {
    dynamic current = root;
    for (final key in path) {
      if (current is! Map || current[key] == null) return null;
      current = current[key];
    }
    if (current is Map) return Map<String, dynamic>.from(current);
    return null;
  }

  static String _stringValue(
    Map value,
    List<String> keys,
  ) {
    for (final key in keys) {
      final candidate = value[key];
      if (candidate is String && candidate.isNotEmpty) return candidate;
      if (candidate is num) return candidate.toString();
    }
    return '';
  }

  static bool _isComic(Map value) {
    final genre = value['genre_type'] ?? value['genreType'];
    if (genre == null) return true;
    if (genre is num) return genre.toInt() == 110;
    return genre.toString() == '110';
  }

  static String _readLc() {
    if (!Platform.isMacOS) return _fallbackLc;
    final home = Platform.environment['HOME'];
    if (home == null || home.isEmpty) return _fallbackLc;
    final file = File(
      '$home/Library/Application Support/hongguo-reader-demo/comic-region.json',
    );
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) return _fallbackLc;
      final origin = decoded['origin'];
      final lc = decoded['lc'];
      if (origin != _origin ||
          lc is! String ||
          lc.trim().isEmpty ||
          lc.contains(RegExp(r'[\r\n]')) ||
          !RegExp(r'^[A-Za-z0-9._-]{1,64}$').hasMatch(lc)) {
        return _fallbackLc;
      }
      return lc;
    } catch (_) {
      return _fallbackLc;
    }
  }
}
