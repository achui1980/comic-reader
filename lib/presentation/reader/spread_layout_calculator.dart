import 'dart:ui' show Size;

import 'package:equatable/equatable.dart';
import 'package:comic_reader/data/local/settings_store.dart' show DualPageMode;
import 'package:comic_reader/presentation/reader/bloc/reader_state.dart'
    show ChapterBoundary;

/// 表示横向分页视口中的一个展示槽位（单页或左右拼接的双页跨页）。
///
/// [leftPage] 与 [rightPage] 按页码递增顺序存储（双页槽中 `leftPage < rightPage`）；
/// 视觉上的左右摆放顺序由 [SpreadLayoutCalculator.orderedPages] 根据阅读方向决定。
class SpreadSlot extends Equatable {
  final int leftPage;
  final int? rightPage;

  const SpreadSlot({
    required this.leftPage,
    this.rightPage,
  })  : assert(leftPage >= 0),
        assert(rightPage == null || rightPage >= 0);

  const SpreadSlot.single(int page)
      : assert(page >= 0),
        leftPage = page,
        rightPage = null;

  const SpreadSlot.pair(this.leftPage, int this.rightPage)
      : assert(leftPage >= 0),
        assert(rightPage >= 0);

  int get primaryPage => leftPage;

  int get lastPage => rightPage ?? leftPage;

  bool get isSpread => rightPage != null;

  int get pageCount => isSpread ? 2 : 1;

  bool containsPage(int page) => leftPage == page || rightPage == page;

  @override
  List<Object?> get props => [leftPage, rightPage];
}

/// 纯函数无状态双页跨页编排器。
class SpreadLayoutCalculator {
  const SpreadLayoutCalculator._();

  /// 判定横向宽幅跨页图的宽高比阈值（`width / height > 1.15`）。
  static const double wideAspectThreshold = 1.15;

  /// 判定竖长条漫切片的宽高比阈值（`height / width >= 1.85`）。
  static const double tallStripAspectThreshold = 1.85;

  /// `DualPageMode.auto` 触发双页所需的最小视口宽度（逻辑像素）。
  static const double autoMinViewportWidth = 720.0;

  /// 判定当前视口与模式是否激活双页拼接。
  ///
  /// 在 [DualPageMode.auto] 下，若当前章节已被识别为竖长条漫切片（[isStripChapter] 为 `true`），
  /// 自动退回单页展示，避免将上下连贯的条漫切片错误地左右并排；[DualPageMode.dual] 仍强制双页。
  static bool isDualPageActive({
    required bool isHorizontal,
    required DualPageMode mode,
    required Size viewportSize,
    bool isStripChapter = false,
  }) {
    if (!isHorizontal) return false;
    switch (mode) {
      case DualPageMode.single:
        return false;
      case DualPageMode.dual:
        return true;
      case DualPageMode.auto:
        if (isStripChapter) return false;
        return viewportSize.width > viewportSize.height &&
            viewportSize.width >= autoMinViewportWidth;
    }
  }

  /// 判定给定像素宽高是否属于横向跨页大图（`width / height > 1.15`）。
  static bool isWideAspectRatio(double width, double height) {
    if (width <= 0 || height <= 0 || !width.isFinite || !height.isFinite) {
      return false;
    }
    return (width / height) > wideAspectThreshold;
  }

  /// 判定给定像素宽高是否属于竖长条漫切片（`height / width >= 1.85`）。
  static bool isTallStripAspectRatio(double width, double height) {
    if (width <= 0 || height <= 0 || !width.isFinite || !height.isFinite) {
      return false;
    }
    return (height / width) >= tallStripAspectThreshold;
  }

  /// 判定已测量页面的集合是否表现为竖长条漫章节（至少 2 张已测量图片且半数及以上为竖长条切片）。
  static bool isStripChapter({
    required int measuredPageCount,
    required int tallPageCount,
  }) {
    if (measuredPageCount < 2 || tallPageCount < 2) return false;
    return tallPageCount * 2 >= measuredPageCount;
  }

  /// 计算整条图片流对应的 [SpreadSlot] 序列。
  ///
  /// 规则：
  /// - `totalPages <= 0` 返回空列表。
  /// - `!dualActive` 返回一页一槽的单页序列。
  /// - `dualActive` 时按 [chapterBoundaries] 切分章节段，**绝不跨章节边界拼成同一槽位**；
  ///   每个章节段若 `coverAlone` 为 `true` 则首张单页独占（即使该页同时在 [widePageIndices]
  ///   中也仅占一次，不把下一张拆单）；宽页独占一屏；其余相邻非宽页成对拼接，落单页独占。
  static List<SpreadSlot> computeSpreads({
    required int totalPages,
    required bool dualActive,
    required bool coverAlone,
    required Set<int> widePageIndices,
    List<ChapterBoundary> chapterBoundaries = const [],
  }) {
    if (totalPages <= 0) return const [];

    if (!dualActive) {
      return List<SpreadSlot>.generate(
        totalPages,
        SpreadSlot.single,
        growable: false,
      );
    }

    final segmentStartsSet = <int>{0};
    for (final boundary in chapterBoundaries) {
      final start = boundary.startIndex;
      if (start > 0 && start < totalPages) {
        segmentStartsSet.add(start);
      }
    }
    final segmentStarts = segmentStartsSet.toList(growable: false)..sort();

    final slots = <SpreadSlot>[];
    for (int s = 0; s < segmentStarts.length; s++) {
      final segStart = segmentStarts[s];
      final segEnd =
          s + 1 < segmentStarts.length ? segmentStarts[s + 1] : totalPages;

      int i = segStart;
      if (coverAlone && i < segEnd) {
        slots.add(SpreadSlot.single(i));
        i += 1;
      }

      while (i < segEnd) {
        if (widePageIndices.contains(i)) {
          slots.add(SpreadSlot.single(i));
          i += 1;
          continue;
        }

        final next = i + 1;
        if (next >= segEnd || widePageIndices.contains(next)) {
          slots.add(SpreadSlot.single(i));
          i += 1;
          continue;
        }

        slots.add(SpreadSlot.pair(i, next));
        i += 2;
      }
    }

    return List<SpreadSlot>.unmodifiable(slots);
  }

  /// 查找包含 [pageIndex] 的 [SpreadSlot] 下标；越界时安全夹取到首尾槽位。
  static int spreadIndexForPage(List<SpreadSlot> spreads, int pageIndex) {
    if (spreads.isEmpty) return 0;
    for (int i = 0; i < spreads.length; i++) {
      if (spreads[i].containsPage(pageIndex)) return i;
    }
    if (pageIndex < spreads.first.leftPage) return 0;
    return spreads.length - 1;
  }

  /// 返回 [slot] 在屏幕从左到右的视觉页码顺序。
  ///
  /// RTL 双页槽返回 `[rightPage!, leftPage]`，使翻开书右侧对应较小页码。
  static List<int> orderedPages(SpreadSlot slot, {required bool isRtl}) {
    if (!slot.isSpread) return <int>[slot.leftPage];
    return isRtl
        ? <int>[slot.rightPage!, slot.leftPage]
        : <int>[slot.leftPage, slot.rightPage!];
  }
}
