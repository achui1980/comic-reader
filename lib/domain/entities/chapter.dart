import 'package:equatable/equatable.dart';

enum ScrambleType { none, jmc, rm5, wu55, hanabi }

/// How the image endpoint represents image bytes in its HTTP response.
enum ImageResponseEncoding { binary, base64OrBinary }

class ChapterItem extends Equatable {
  final String id;
  final String mangaId;
  final String title;
  final String? href;
  final bool isLocked;
  final String? updateTime;

  const ChapterItem({
    required this.id,
    required this.mangaId,
    required this.title,
    this.href,
    this.isLocked = false,
    this.updateTime,
  });

  @override
  List<Object?> get props => [id, mangaId, title, isLocked, updateTime];
}

class ChapterImage extends Equatable {
  final String url;
  final ScrambleType scrambleType;
  final ImageResponseEncoding responseEncoding;
  final Map<String, String>? headers;
  /// The scramble_id threshold used for JMC unscrambling.
  /// Only relevant when scrambleType == ScrambleType.jmc.
  final int? scrambleId;
  /// wu55comic book ID, used for slice count calculation.
  /// Only relevant when scrambleType == ScrambleType.wu55.
  final int? wu55BookId;
  /// wu55comic page number (1-based index), used for slice count calculation.
  /// Only relevant when scrambleType == ScrambleType.wu55.
  final int? wu55PageNumber;
  /// Base64-encoded WASM unscramble ticket, from the reader API's
  /// metadata.scrambleInfo.ticket field. Only relevant when
  /// scrambleType == ScrambleType.hanabi.
  final String? hanabiTicket;
  /// Base64-encoded WASM unscramble nonce, from metadata.scrambleInfo.nonce.
  /// Only relevant when scrambleType == ScrambleType.hanabi.
  final String? hanabiNonce;
  /// Scramble grid column count, from metadata.scrambleInfo.cols.
  /// Only relevant when scrambleType == ScrambleType.hanabi.
  final int? hanabiCols;
  /// Scramble grid row count, from metadata.scrambleInfo.rows.
  /// Only relevant when scrambleType == ScrambleType.hanabi.
  final int? hanabiRows;
  /// 解密/解扰失败的标记。
  ///
  /// 花火解密失败时会退回原始 CDN URL 且 `scrambleType` 仍是
  /// [ScrambleType.hanabi]，这种图是乱码 webp。若不打标记，
  /// `downloadChapter` 看到的是一个正常的 http URL，会成功下载并**永久落盘**；
  /// 而离线渲染只对 jmc 做重排，对 hanabi 无恢复手段（WASM 解扰所需的
  /// ticket/nonce/cols/rows 不进 manifest）→ 静默数据污染，且
  /// 「跳过已存在」会让重下也命中缓存，除非手动清缓存不可自愈。
  ///
  /// 该字段是 data 层内部信号：不进 manifest、不进备份、不影响渲染分支。
  final bool decryptFailed;

  const ChapterImage({
    required this.url,
    this.scrambleType = ScrambleType.none,
    this.responseEncoding = ImageResponseEncoding.binary,
    this.headers,
    this.scrambleId,
    this.wu55BookId,
    this.wu55PageNumber,
    this.hanabiTicket,
    this.hanabiNonce,
    this.hanabiCols,
    this.hanabiRows,
    this.decryptFailed = false,
  });

  @override
  List<Object?> get props => [
    url,
    scrambleType,
    responseEncoding,
    scrambleId,
    wu55BookId,
    wu55PageNumber,
    hanabiTicket,
    hanabiNonce,
    hanabiCols,
    hanabiRows,
    decryptFailed,
  ];

  /// 复制并覆盖部分字段，未传入的字段原样透传。
  ///
  /// 存在的理由：手写全字段重建构造调用时，漏抄任何一个可选字段
  /// **既不会编译报错、也不会有 analyze 警告**，只会静默丢字段
  /// （例如漏抄 [hanabiTicket] 会让离线渲染永久失去解扰参数）。
  /// 12 个字段里 11 个可选，这个风险是实打实的。
  ///
  /// 限制：采用 `参数 ?? this.字段` 实现，因此**无法把可空字段重置为 null**
  /// （传 null 等同于「不覆盖」）。当前所有调用方都只做「保留原值 + 覆盖少数
  /// 字段」，不需要置空；若将来确有置空需求，需改成 sentinel 写法。
  ChapterImage copyWith({
    String? url,
    ScrambleType? scrambleType,
    ImageResponseEncoding? responseEncoding,
    Map<String, String>? headers,
    int? scrambleId,
    int? wu55BookId,
    int? wu55PageNumber,
    String? hanabiTicket,
    String? hanabiNonce,
    int? hanabiCols,
    int? hanabiRows,
    bool? decryptFailed,
  }) {
    return ChapterImage(
      url: url ?? this.url,
      scrambleType: scrambleType ?? this.scrambleType,
      responseEncoding: responseEncoding ?? this.responseEncoding,
      headers: headers ?? this.headers,
      scrambleId: scrambleId ?? this.scrambleId,
      wu55BookId: wu55BookId ?? this.wu55BookId,
      wu55PageNumber: wu55PageNumber ?? this.wu55PageNumber,
      hanabiTicket: hanabiTicket ?? this.hanabiTicket,
      hanabiNonce: hanabiNonce ?? this.hanabiNonce,
      hanabiCols: hanabiCols ?? this.hanabiCols,
      hanabiRows: hanabiRows ?? this.hanabiRows,
      decryptFailed: decryptFailed ?? this.decryptFailed,
    );
  }
}

class Chapter extends Equatable {
  final String id;
  final String mangaId;
  final String title;
  final List<ChapterImage> images;
  final Map<String, String>? headers;

  const Chapter({
    required this.id,
    required this.mangaId,
    required this.title,
    required this.images,
    this.headers,
  });

  @override
  List<Object?> get props => [id, mangaId, title, images];
}

class ChapterListResult extends Equatable {
  final List<ChapterItem> chapters;
  final bool canLoadMore;
  final int? nextPage;

  const ChapterListResult({
    required this.chapters,
    this.canLoadMore = false,
    this.nextPage,
  });

  @override
  List<Object?> get props => [chapters, canLoadMore, nextPage];
}

class ChapterResult extends Equatable {
  final Chapter chapter;
  final bool canLoadMore;
  final int? nextPage;
  final dynamic nextExtra;

  const ChapterResult({
    required this.chapter,
    this.canLoadMore = false,
    this.nextPage,
    this.nextExtra,
  });

  @override
  List<Object?> get props => [chapter, canLoadMore, nextPage];
}
