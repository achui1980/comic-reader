import 'dart:convert';

import 'package:html/parser.dart' as html_parser;

import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/sources/manga_source.dart';
import 'package:comic_reader/domain/entities/entities.dart';

/// Supabase project this source authenticates against.
const String _hanabiSupabaseUrl = 'https://uhkvqrxmcapgtpspglrp.supabase.co';
const String _hanabiAnonKey =
    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InVoa3ZxcnhtY2FwZ3Rwc3BnbHJwIiwicm9sZSI6ImFub24iLCJpYXQiOjE3NjM5NjgzMjksImV4cCI6MjA3OTU0NDMyOX0.uuHr888lp14ObW5eWowJrHPJGgQf3sF2l7NPmFN84g4';
const String _hanabiCookieName = 'sb-uhkvqrxmcapgtpspglrp-auth-token';
const int _hanabiCookieChunkSize = 3180;

/// Builds the Supabase SSR session cookie value that hanabimanga.com's
/// server-side API routes require. The site's `/api/*` routes only read
/// the session from this Cookie header — an `Authorization: Bearer` header
/// is silently ignored by the server.
///
/// If the JSON-encoded, base64'd payload exceeds [_hanabiCookieChunkSize]
/// characters, it is split across multiple same-name cookies suffixed
/// `.0`, `.1`, etc. (matching `@supabase/ssr`'s own chunking behavior),
/// joined into a single `Cookie:` header value with `; ` separators.
String buildHanabiSessionCookie({
  required String accessToken,
  required String refreshToken,
  required int expiresIn,
  required int expiresAt,
  required Map<String, dynamic> user,
}) {
  final payload = jsonEncode({
    'access_token': accessToken,
    'token_type': 'bearer',
    'expires_in': expiresIn,
    'expires_at': expiresAt,
    'refresh_token': refreshToken,
    'user': user,
  });
  final encoded = 'base64-${base64Encode(utf8.encode(payload))}';

  if (encoded.length <= _hanabiCookieChunkSize) {
    return '$_hanabiCookieName=$encoded';
  }

  final parts = <String>[];
  for (var i = 0; i < encoded.length; i += _hanabiCookieChunkSize) {
    final end = (i + _hanabiCookieChunkSize < encoded.length)
        ? i + _hanabiCookieChunkSize
        : encoded.length;
    parts.add('$_hanabiCookieName.${parts.length}=${encoded.substring(i, end)}');
  }
  return parts.join('; ');
}

/// Extracts the `application/ld+json` block with `"@type":"Book"` from a
/// hanabimanga.com comic detail page. Returns null if not found.
Map<String, dynamic>? extractHanabiBookLdJson(String html) {
  const marker = '<script type="application/ld+json">';
  var searchStart = 0;
  while (true) {
    final start = html.indexOf(marker, searchStart);
    if (start == -1) return null;
    final contentStart = start + marker.length;
    final end = html.indexOf('</script>', contentStart);
    if (end == -1) return null;
    final jsonStr = html.substring(contentStart, end);
    searchStart = end + '</script>'.length;
    if (!jsonStr.contains('"@type":"Book"')) continue;
    return jsonDecode(jsonStr) as Map<String, dynamic>;
  }
}

/// Extracts the `chapters` JSON array embedded inside the Next.js RSC
/// flight payload (`self.__next_f.push([1,"..."])`) on a comic detail page,
/// also supporting plain unescaped `"chapters":[...]` payloads.
///
/// Tracks JSON string state (including RSC-escaped quotes `\"`, inner escaped
/// quotes `\\\"`, and escaped backslashes `\\\\`) so literal `[` or `]` inside
/// chapter titles or other string fields never corrupt bracket depth counting.
List<Map<String, dynamic>> extractHanabiChapters(String html) {
  const escapedMarker = r'\"chapters\":[';
  final escapedIndex = html.indexOf(escapedMarker);
  if (escapedIndex != -1) {
    final arrayStart = escapedIndex + escapedMarker.length - 1;
    return _scanHanabiChaptersArray(html, arrayStart, rscEscaped: true);
  }

  const plainMarker = '"chapters":[';
  final plainIndex = html.indexOf(plainMarker);
  if (plainIndex != -1) {
    final arrayStart = plainIndex + plainMarker.length - 1;
    return _scanHanabiChaptersArray(html, arrayStart, rscEscaped: false);
  }

  return const [];
}

List<Map<String, dynamic>> _scanHanabiChaptersArray(
  String source,
  int arrayStart, {
  required bool rscEscaped,
}) {
  final jsonBuf = StringBuffer();
  var depth = 0;
  var inJsonString = false;
  var jsonEscaped = false;

  for (var i = arrayStart; i < source.length; i++) {
    String decodedChar;
    final ch = source[i];

    if (rscEscaped) {
      // Unescaped quote closes the outer JS string literal in __next_f.push.
      if (ch == '"') break;
      if (ch == r'\') {
        if (i + 1 >= source.length) break;
        final next = source[++i];
        switch (next) {
          case '"':
            decodedChar = '"';
          case r'\':
            decodedChar = r'\';
          case '/':
            decodedChar = '/';
          case 'b':
            decodedChar = '\b';
          case 'f':
            decodedChar = '\f';
          case 'n':
            decodedChar = '\n';
          case 'r':
            decodedChar = '\r';
          case 't':
            decodedChar = '\t';
          case 'u':
            if (i + 4 < source.length) {
              final hex = source.substring(i + 1, i + 5);
              final codeUnit = int.tryParse(hex, radix: 16);
              if (codeUnit != null) {
                decodedChar = String.fromCharCode(codeUnit);
                i += 4;
              } else {
                decodedChar = next;
              }
            } else {
              decodedChar = next;
            }
          default:
            decodedChar = next;
        }
      } else {
        decodedChar = ch;
      }
    } else {
      decodedChar = ch;
    }

    jsonBuf.write(decodedChar);

    if (inJsonString) {
      if (jsonEscaped) {
        jsonEscaped = false;
      } else if (decodedChar == r'\') {
        jsonEscaped = true;
      } else if (decodedChar == '"') {
        inJsonString = false;
      }
      continue;
    }

    if (decodedChar == '"') {
      inJsonString = true;
    } else if (decodedChar == '[') {
      depth++;
    } else if (decodedChar == ']') {
      depth--;
      if (depth == 0) {
        break;
      }
    }
  }

  if (depth != 0) return const [];

  try {
    final decoded = jsonDecode(jsonBuf.toString());
    if (decoded is! List) return const [];
    return decoded.whereType<Map<String, dynamic>>().toList();
  } catch (_) {
    return const [];
  }
}

const Set<String> _hanabiFreeCategories = {
  'free',
  'normal',
  'volume',
  'special',
};

const Set<String> _hanabiUnlockedStatuses = {
  'free',
  'unlocked',
  'open',
  'none',
};

bool _isHanabiChapterLocked(Map<String, dynamic> chapter) {
  if (chapter['is_locked'] == true ||
      chapter['locked'] == true ||
      chapter['is_vip'] == true ||
      chapter['vip_only'] == true ||
      chapter['is_paid'] == true) {
    return true;
  }

  final lockStatus = (chapter['lock_status'] as String?)?.trim().toLowerCase();
  if (lockStatus != null &&
      lockStatus.isNotEmpty &&
      !_hanabiUnlockedStatuses.contains(lockStatus)) {
    return true;
  }

  final category = (chapter['category'] as String?)?.trim().toLowerCase();
  if (category != null &&
      category.isNotEmpty &&
      !_hanabiFreeCategories.contains(category)) {
    return true;
  }

  return false;
}

String? _formatHanabiUpdateTime(Object? raw) {
  if (raw is! String) return null;
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;

  final datePrefix = RegExp(r'^(\d{4}-\d{2}-\d{2})').firstMatch(trimmed);
  if (datePrefix != null) {
    return datePrefix.group(1);
  }

  final parsed = DateTime.tryParse(trimmed);
  if (parsed != null) {
    final y = parsed.year.toString().padLeft(4, '0');
    final m = parsed.month.toString().padLeft(2, '0');
    final d = parsed.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }
  return trimmed;
}

/// HanabiManga (花火漫画) source plugin.
///
/// - Login: direct Supabase Auth REST calls (no WebView needed).
/// - Session: the server only trusts a hand-built Supabase SSR cookie
///   (see [buildHanabiSessionCookie]), stored via the generic
///   [MangaSource.extraHeaders]/[MangaSource.syncExtraData] mechanism.
/// - Chapter list: embedded in the comic detail page HTML itself (see
///   [extractHanabiChapters]); [prepareChapterListFetch] returns null.
/// - Image descrambling: handled out-of-band by `HanabiChapterDecryptor`
///   (see hanabi_chapter_decryptor.dart), which is invoked from
///   `ChapterImagePipeline` after [parseChapter] returns
///   `ScrambleType.hanabi` images.
class HanabiManga extends MangaSource {
  static const String sourceId = 'hanabi_manga';
  static const String _defaultBaseUrl = 'https://web.hanabimanga.com';
  static const int _searchPageSize = 24;

  String get _baseUrl => effectiveBaseUrl;

  String? _accessToken;
  String? _refreshToken;
  DateTime? _expiresAt;
  int _lastSearchPage = 1;

  @override
  String get id => sourceId;

  @override
  String get name => '花火漫画';

  @override
  String get shortName => '花火';

  @override
  String? get description => '需要登录账号才能使用，仅支持免费/普通章节';

  @override
  double get score => 4.0;

  @override
  String? get href => _baseUrl;

  @override
  String? get defaultBaseUrl => _defaultBaseUrl;

  @override
  List<String> get extraProxyHosts => const [
        'hanabimanga.com',
        'hanabimanga.top',
        'cycimg.me',
        'xfmanga.top',
        'uhkvqrxmcapgtpspglrp.supabase.co',
      ];

  @override
  bool get requiresLogin => true;

  @override
  String? get loginDescription => '使用花火漫画账号登录后即可阅读免费章节';

  /// The bare path 308-redirects to the locale-prefixed URL (e.g.
  /// /zh-CN/auth/register), so let the site pick the locale from
  /// Accept-Language instead of hardcoding one here.
  @override
  String? get registerUrl => '$_baseUrl/auth/register';

  @override
  bool get isAuthenticated =>
      extraHeaders.containsKey('Cookie') &&
      _expiresAt != null &&
      DateTime.now().toUtc().isBefore(_expiresAt!);

  @override
  void syncExtraData(Map<String, dynamic> data) {
    super.syncExtraData(data);
    final accessToken = data['accessToken'] as String?;
    final refreshToken = data['refreshToken'] as String?;
    final expiresAt = data['expiresAt'] as int?;
    if (accessToken != null) _accessToken = accessToken;
    if (refreshToken != null) _refreshToken = refreshToken;
    if (expiresAt != null) {
      _expiresAt = DateTime.fromMillisecondsSinceEpoch(
        expiresAt * 1000,
        isUtc: true,
      );
    }
  }

  @override
  FetchConfig buildSignInRequest(String email, String password) {
    return FetchConfig(
      url: '$_hanabiSupabaseUrl/auth/v1/token?grant_type=password',
      method: HttpMethod.post,
      headers: const {
        'apikey': _hanabiAnonKey,
        'Content-Type': 'application/json',
      },
      body: jsonEncode({'email': email, 'password': password}),
    );
  }

  @override
  Map<String, dynamic>? parseSignIn(dynamic response) {
    final data = response is String
        ? jsonDecode(response) as Map<String, dynamic>
        : response as Map<String, dynamic>;
    final accessToken = data['access_token'] as String?;
    final refreshToken = data['refresh_token'] as String?;
    final expiresIn = data['expires_in'] as int?;
    final expiresAt = data['expires_at'] as int?;
    final user = data['user'] as Map<String, dynamic>?;
    if (accessToken == null ||
        refreshToken == null ||
        expiresAt == null ||
        user == null) {
      return null;
    }
    final cookie = buildHanabiSessionCookie(
      accessToken: accessToken,
      refreshToken: refreshToken,
      expiresIn: expiresIn ?? 3600,
      expiresAt: expiresAt,
      user: user,
    );
    return {
      'cookie': cookie,
      'accessToken': accessToken,
      'refreshToken': refreshToken,
      'expiresAt': expiresAt,
    };
  }

  @override
  bool get needsSessionRefresh {
    if (_expiresAt == null) return false;
    return DateTime.now()
        .toUtc()
        .isAfter(_expiresAt!.subtract(const Duration(minutes: 5)));
  }

  @override
  FetchConfig buildRefreshRequest() {
    return FetchConfig(
      url: '$_hanabiSupabaseUrl/auth/v1/token?grant_type=refresh_token',
      method: HttpMethod.post,
      headers: const {
        'apikey': _hanabiAnonKey,
        'Content-Type': 'application/json',
      },
      body: jsonEncode({'refresh_token': _refreshToken}),
    );
  }

  @override
  List<FilterOption> get discoveryFilters => const [
    FilterOption(
      name: 'category',
      label: '分类',
      defaultValue: 'all',
      choices: [
        FilterChoice(label: '全部', value: 'all'),
        FilterChoice(label: '推理', value: 'mystery'),
        FilterChoice(label: '后宫', value: 'harem'),
        FilterChoice(label: '科幻', value: 'scifi'),
        FilterChoice(label: '百合', value: 'yuri'),
        FilterChoice(label: '恐怖', value: 'horror'),
        FilterChoice(label: '恋爱', value: 'romance'),
        FilterChoice(label: '音乐', value: 'music'),
        FilterChoice(label: '校园', value: 'school'),
        FilterChoice(label: '穿越', value: 'isekai'),
        FilterChoice(label: '战斗', value: 'battle'),
        FilterChoice(label: '运动', value: 'sports'),
        FilterChoice(label: '武侠', value: 'wuxia'),
        FilterChoice(label: '奇幻', value: 'fantasy'),
        FilterChoice(label: '惊悚', value: 'thriller'),
        FilterChoice(label: '搞笑', value: 'comedy'),
        FilterChoice(label: '日常', value: 'slice-of-life'),
        FilterChoice(label: '悬疑', value: 'suspense'),
        FilterChoice(label: '冒险', value: 'adventure'),
        FilterChoice(label: '历史', value: 'history'),
        FilterChoice(label: '乙女', value: 'otome'),
        FilterChoice(label: '美食', value: 'gourmet'),
        FilterChoice(label: '职场', value: 'workplace'),
        FilterChoice(label: '玄幻', value: 'xuanhuan'),
        FilterChoice(label: '机战', value: 'mecha'),
        FilterChoice(label: '魔幻', value: 'magic'),
        FilterChoice(label: '伪娘', value: 'femboy'),
      ],
    ),
    FilterOption(
      name: 'sort',
      label: '排序',
      defaultValue: '',
      choices: [
        FilterChoice(label: '推荐', value: ''),
        FilterChoice(label: '评分', value: 'rating'),
        FilterChoice(label: '最近更新', value: 'updated'),
        FilterChoice(label: '最新上架', value: 'created'),
      ],
    ),
    FilterOption(
      name: 'region',
      label: '分区',
      defaultValue: 'all',
      choices: [
        FilterChoice(label: '全部', value: 'all'),
        FilterChoice(label: '日漫', value: 'jp'),
        FilterChoice(label: '韩漫', value: 'kr'),
        FilterChoice(label: '美漫', value: 'us'),
        FilterChoice(label: '其他', value: 'others'),
      ],
    ),
    FilterOption(
      name: 'status',
      label: '状态',
      defaultValue: 'all',
      choices: [
        FilterChoice(label: '全部', value: 'all'),
        FilterChoice(label: '连载中', value: 'serializing'),
        FilterChoice(label: '已完结', value: 'finished'),
      ],
    ),
  ];

  @override
  FetchConfig prepareDiscoveryFetch(int page, Map<String, String> filters) {
    final category = filters['category'] ?? 'all';
    final sort = filters['sort'] ?? '';
    final region = filters['region'] ?? 'all';
    final status = filters['status'] ?? 'all';

    final query = <String, String>{'page': '$page'};
    if (category != 'all') query['category'] = category;
    if (sort.isNotEmpty) query['sort'] = sort;
    if (region != 'all') query['region'] = region;
    if (status != 'all') query['status'] = status;

    final queryString = query.entries
        .map((e) => '${e.key}=${Uri.encodeQueryComponent(e.value)}')
        .join('&');
    return FetchConfig(url: '$_baseUrl/zh-CN/browse?$queryString');
  }

  @override
  List<MangaSummary> parseDiscovery(dynamic response) {
    final document = html_parser.parse(response as String);
    final links = document.querySelectorAll('a[href*="/comic/"]');
    final idPattern = RegExp(r'/comic/(\d+)');
    final seen = <String>{};
    final results = <MangaSummary>[];

    for (final link in links) {
      final href = link.attributes['href'] ?? '';
      final match = idPattern.firstMatch(href);
      if (match == null) continue;
      final id = match.group(1)!;
      if (!seen.add(id)) continue;

      final img = link.querySelector('img');
      final coverUrl = img?.attributes['src'] ?? img?.attributes['data-src'] ?? '';
      final title = (link.querySelector('h3')?.text.trim().isNotEmpty ?? false)
          ? link.querySelector('h3')!.text.trim()
          : (link.querySelector('h2')?.text.trim().isNotEmpty ?? false)
              ? link.querySelector('h2')!.text.trim()
              : (img?.attributes['alt'] ?? '').trim();
      if (title.isEmpty) continue;

      results.add(
        MangaSummary(id: id, sourceId: sourceId, title: title, coverUrl: coverUrl, author: ''),
      );
    }
    return results;
  }

  @override
  FetchConfig prepareSearchFetch(String keyword, int page, Map<String, String> filters) {
    final normalizedPage = page < 1 ? 1 : page;
    _lastSearchPage = normalizedPage;
    final bearerToken =
        (_accessToken != null &&
                _expiresAt != null &&
                DateTime.now().toUtc().isBefore(_expiresAt!))
            ? _accessToken!
            : _hanabiAnonKey;
    return FetchConfig(
      url: '$_hanabiSupabaseUrl/rest/v1/rpc/search_comics_pgroonga',
      method: HttpMethod.post,
      headers: {
        'apikey': _hanabiAnonKey,
        'authorization': 'Bearer $bearerToken',
        'Content-Type': 'application/json',
        'Content-Profile': 'public',
      },
      body: jsonEncode({
        'search_term': keyword,
        'page_number': normalizedPage,
        'items_per_page': _searchPageSize,
      }),
    );
  }

  @override
  List<MangaSummary> parseSearch(dynamic response) {
    if (response == null) return const [];
    final dynamic decoded;
    if (response is String) {
      final trimmed = response.trim();
      if (trimmed.isEmpty) return const [];
      decoded = jsonDecode(trimmed);
    } else {
      decoded = response;
    }
    if (decoded is! List || decoded.isEmpty) return const [];

    final firstMap = decoded.first is Map<String, dynamic>
        ? decoded.first as Map<String, dynamic>
        : null;
    final totalCount = (firstMap?['total_count'] as num?)?.toInt();
    final offset = (_lastSearchPage - 1) * _searchPageSize;
    if (totalCount != null && totalCount >= 0 && offset >= totalCount) {
      return const [];
    }

    final effectiveItems = (totalCount != null &&
            totalCount > offset &&
            offset + decoded.length > totalCount)
        ? decoded.take(totalCount - offset)
        : decoded;

    return effectiveItems.whereType<Map<String, dynamic>>().map((map) {
      return MangaSummary(
        id: '${map['id']}',
        sourceId: sourceId,
        title: map['title'] as String? ?? '',
        coverUrl: map['cover_url'] as String? ?? '',
        author: '',
        altTitles:
            (map['aliases'] as List<dynamic>?)?.map((e) => e.toString()).toList() ??
                const [],
        chapterCount: (map['chapters_count'] as num?)?.toInt(),
      );
    }).toList();
  }

  @override
  FetchConfig prepareMangaInfoFetch(String mangaId) {
    return FetchConfig(url: '$_baseUrl/zh-CN/comic/$mangaId');
  }

  @override
  MangaDetail parseMangaInfo(dynamic response, String mangaId) {
    final htmlStr = response as String;
    final book = extractHanabiBookLdJson(htmlStr) ?? const <String, dynamic>{};

    final title = book['name'] as String? ?? '';
    final altTitles =
        (book['alternateName'] as List<dynamic>?)?.map((e) => e.toString()).toList() ??
            const <String>[];
    final authors = (book['author'] as List<dynamic>?)
            ?.map((a) => (a as Map<String, dynamic>)['name'] as String? ?? '')
            .where((n) => n.isNotEmpty)
            .toList() ??
        const <String>[];
    final coverUrl = book['image'] as String? ?? '';
    final description = book['description'] as String?;
    final tags =
        (book['genre'] as List<dynamic>?)?.map((e) => e.toString()).toList() ??
            const <String>[];

    var status = MangaStatus.unknown;
    final metaMatch =
        RegExp(r'<meta name="description" content="([^"]*)"').firstMatch(htmlStr);
    final metaContent = metaMatch?.group(1) ?? '';
    if (metaContent.contains('已完结')) {
      status = MangaStatus.completed;
    } else if (metaContent.contains('连载中')) {
      status = MangaStatus.ongoing;
    }

    final rawChapters = extractHanabiChapters(htmlStr);
    final chapters = rawChapters.map((c) {
      final idx = (c['idx'] as num).toInt();
      final chapterTitle = c['title'] as String? ?? '第$idx话';
      return ChapterItem(
        id: 'chapter-$idx',
        mangaId: mangaId,
        title: chapterTitle,
        isLocked: _isHanabiChapterLocked(c),
        updateTime: _formatHanabiUpdateTime(c['updated_at'] ?? c['created_at']),
      );
    }).toList();

    return MangaDetail(
      id: mangaId,
      sourceId: sourceId,
      title: title,
      coverUrl: coverUrl,
      description: description,
      author: authors.join(', '),
      tags: tags,
      altTitles: altTitles,
      status: status,
      chapters: chapters,
    );
  }

  @override
  FetchConfig? prepareChapterListFetch(String mangaId, int page) => null;

  @override
  ChapterListResult parseChapterList(dynamic response, String mangaId) =>
      const ChapterListResult(chapters: []);

  @override
  FetchConfig prepareChapterFetch(
    String mangaId,
    String chapterId,
    int page, {
    dynamic extra,
  }) {
    return FetchConfig(url: '$_baseUrl/api/reader/comic/$mangaId/$chapterId');
  }

  @override
  ChapterResult parseChapter(
    dynamic response,
    String mangaId,
    String chapterId,
    int page,
  ) {
    final data = response is String
        ? jsonDecode(response) as Map<String, dynamic>
        : response as Map<String, dynamic>;
    final chapterMeta = data['chapter'] as Map<String, dynamic>;
    final title = chapterMeta['title'] as String? ?? chapterId;

    final scrambleInfo =
        (data['metadata'] as Map<String, dynamic>?)?['scrambleInfo'] as Map<String, dynamic>?;
    final ticket = scrambleInfo?['ticket'] as String?;
    final nonce = scrambleInfo?['nonce'] as String?;
    final cols = scrambleInfo?['cols'] as int?;
    final rows = scrambleInfo?['rows'] as int?;

    final pages = data['pages'] as List<dynamic>;
    final images = pages.map((p) {
      final pageMap = p as Map<String, dynamic>;
      final url = pageMap['url'] as String;
      if (ticket != null && nonce != null && cols != null && rows != null) {
        return ChapterImage(
          url: url,
          scrambleType: ScrambleType.hanabi,
          hanabiTicket: ticket,
          hanabiNonce: nonce,
          hanabiCols: cols,
          hanabiRows: rows,
        );
      }
      return ChapterImage(url: url);
    }).toList();

    return ChapterResult(
      chapter: Chapter(id: chapterId, mangaId: mangaId, title: title, images: images),
    );
  }
}
