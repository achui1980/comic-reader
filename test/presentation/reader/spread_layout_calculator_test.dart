import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:comic_reader/data/local/settings_store.dart';
import 'package:comic_reader/presentation/reader/bloc/reader_state.dart';
import 'package:comic_reader/presentation/reader/spread_layout_calculator.dart';

ChapterBoundary _boundary(int startIndex, String id) => ChapterBoundary(
      startIndex: startIndex,
      chapterId: id,
      chapterTitle: 'Chapter $id',
    );

void main() {
  group('SpreadSlot', () {
    test('single constructor sets leftPage only and reports single-page metadata', () {
      const slot = SpreadSlot.single(3);
      expect(slot.leftPage, 3);
      expect(slot.rightPage, isNull);
      expect(slot.primaryPage, 3);
      expect(slot.isSpread, isFalse);
      expect(slot.pageCount, 1);
      expect(slot.containsPage(3), isTrue);
      expect(slot.containsPage(4), isFalse);
    });

    test('pair constructor sets both pages and matches default constructor via Equatable', () {
      const pair = SpreadSlot.pair(2, 3);
      const explicit = SpreadSlot(leftPage: 2, rightPage: 3);
      expect(pair, equals(explicit));
      expect(pair.primaryPage, 2);
      expect(pair.isSpread, isTrue);
      expect(pair.pageCount, 2);
      expect(pair.containsPage(2), isTrue);
      expect(pair.containsPage(3), isTrue);
      expect(pair.containsPage(1), isFalse);
    });
  });

  group('SpreadLayoutCalculator.isDualPageActive', () {
    test('returns false whenever layout is vertical regardless of mode or viewport', () {
      expect(
        SpreadLayoutCalculator.isDualPageActive(
          isHorizontal: false,
          mode: DualPageMode.dual,
          viewportSize: const Size(1440, 900),
        ),
        isFalse,
      );
      expect(
        SpreadLayoutCalculator.isDualPageActive(
          isHorizontal: false,
          mode: DualPageMode.auto,
          viewportSize: const Size(1440, 900),
        ),
        isFalse,
      );
    });

    test('returns false for DualPageMode.single and true for DualPageMode.dual in horizontal mode', () {
      expect(
        SpreadLayoutCalculator.isDualPageActive(
          isHorizontal: true,
          mode: DualPageMode.single,
          viewportSize: const Size(1440, 900),
        ),
        isFalse,
      );
      expect(
        SpreadLayoutCalculator.isDualPageActive(
          isHorizontal: true,
          mode: DualPageMode.dual,
          viewportSize: const Size(390, 844),
        ),
        isTrue,
      );
    });

    test('DualPageMode.auto requires landscape (width > height) and width >= 720', () {
      expect(
        SpreadLayoutCalculator.isDualPageActive(
          isHorizontal: true,
          mode: DualPageMode.auto,
          viewportSize: const Size(1024, 768),
        ),
        isTrue,
      );
      expect(
        SpreadLayoutCalculator.isDualPageActive(
          isHorizontal: true,
          mode: DualPageMode.auto,
          viewportSize: const Size(720, 719),
        ),
        isTrue,
      );
      // Below 720 width
      expect(
        SpreadLayoutCalculator.isDualPageActive(
          isHorizontal: true,
          mode: DualPageMode.auto,
          viewportSize: const Size(719, 500),
        ),
        isFalse,
      );
      // Square (width == height)
      expect(
        SpreadLayoutCalculator.isDualPageActive(
          isHorizontal: true,
          mode: DualPageMode.auto,
          viewportSize: const Size(720, 720),
        ),
        isFalse,
      );
      // Portrait tablet (width >= 720 but width < height)
      expect(
        SpreadLayoutCalculator.isDualPageActive(
          isHorizontal: true,
          mode: DualPageMode.auto,
          viewportSize: const Size(800, 1024),
        ),
        isFalse,
      );
    });
  });

  group('SpreadLayoutCalculator.isWideAspectRatio', () {
    test('detects width / height strictly greater than 1.15 and guards non-positive sizes', () {
      expect(SpreadLayoutCalculator.isWideAspectRatio(800, 1200), isFalse);
      expect(SpreadLayoutCalculator.isWideAspectRatio(1150, 1000), isFalse);
      expect(SpreadLayoutCalculator.isWideAspectRatio(1160, 1000), isTrue);
      expect(SpreadLayoutCalculator.isWideAspectRatio(1600, 1200), isTrue);
      expect(SpreadLayoutCalculator.isWideAspectRatio(0, 1000), isFalse);
      expect(SpreadLayoutCalculator.isWideAspectRatio(1000, 0), isFalse);
      expect(SpreadLayoutCalculator.isWideAspectRatio(-500, 400), isFalse);
    });
  });

  group('SpreadLayoutCalculator.computeSpreads', () {
    test('returns empty list when totalPages <= 0', () {
      expect(
        SpreadLayoutCalculator.computeSpreads(
          totalPages: 0,
          dualActive: true,
          coverAlone: true,
          widePageIndices: const {},
        ),
        isEmpty,
      );
      expect(
        SpreadLayoutCalculator.computeSpreads(
          totalPages: -2,
          dualActive: false,
          coverAlone: false,
          widePageIndices: const {},
        ),
        isEmpty,
      );
    });

    test('returns 1-to-1 single slots when dualActive is false', () {
      final result = SpreadLayoutCalculator.computeSpreads(
        totalPages: 4,
        dualActive: false,
        coverAlone: true,
        widePageIndices: const {1},
      );
      expect(result, const [
        SpreadSlot.single(0),
        SpreadSlot.single(1),
        SpreadSlot.single(2),
        SpreadSlot.single(3),
      ]);
    });

    test('isolates cover page when coverAlone is true and pairs remaining pages', () {
      final oddResult = SpreadLayoutCalculator.computeSpreads(
        totalPages: 5,
        dualActive: true,
        coverAlone: true,
        widePageIndices: const {},
      );
      expect(oddResult, const [
        SpreadSlot.single(0),
        SpreadSlot.pair(1, 2),
        SpreadSlot.pair(3, 4),
      ]);

      final evenResult = SpreadLayoutCalculator.computeSpreads(
        totalPages: 6,
        dualActive: true,
        coverAlone: true,
        widePageIndices: const {},
      );
      expect(evenResult, const [
        SpreadSlot.single(0),
        SpreadSlot.pair(1, 2),
        SpreadSlot.pair(3, 4),
        SpreadSlot.single(5),
      ]);
    });

    test('pairs from page 0 when coverAlone is false', () {
      final result = SpreadLayoutCalculator.computeSpreads(
        totalPages: 5,
        dualActive: true,
        coverAlone: false,
        widePageIndices: const {},
      );
      expect(result, const [
        SpreadSlot.pair(0, 1),
        SpreadSlot.pair(2, 3),
        SpreadSlot.single(4),
      ]);
    });

    test('wide cover page with coverAlone=true occupies only one single slot without splitting page 1', () {
      final result = SpreadLayoutCalculator.computeSpreads(
        totalPages: 5,
        dualActive: true,
        coverAlone: true,
        widePageIndices: const {0},
      );
      expect(result, const [
        SpreadSlot.single(0),
        SpreadSlot.pair(1, 2),
        SpreadSlot.pair(3, 4),
      ]);
    });

    test('wide pages stand alone and prevent preceding page from pairing across them', () {
      final wideAtSecond = SpreadLayoutCalculator.computeSpreads(
        totalPages: 6,
        dualActive: true,
        coverAlone: true,
        widePageIndices: const {2},
      );
      expect(wideAtSecond, const [
        SpreadSlot.single(0),
        SpreadSlot.single(1),
        SpreadSlot.single(2),
        SpreadSlot.pair(3, 4),
        SpreadSlot.single(5),
      ]);

      final consecutiveWide = SpreadLayoutCalculator.computeSpreads(
        totalPages: 5,
        dualActive: true,
        coverAlone: false,
        widePageIndices: const {1, 2},
      );
      expect(consecutiveWide, const [
        SpreadSlot.single(0),
        SpreadSlot.single(1),
        SpreadSlot.single(2),
        SpreadSlot.pair(3, 4),
      ]);
    });

    test('never pairs pages across chapterBoundaries and applies coverAlone per chapter segment', () {
      // coverAlone=false: ch1 [0, 3) -> (0,1), (2); ch2 [3, 6) -> (3,4), (5).
      // Page 2 and page 3 must never merge into (2,3).
      final noCover = SpreadLayoutCalculator.computeSpreads(
        totalPages: 6,
        dualActive: true,
        coverAlone: false,
        widePageIndices: const {},
        chapterBoundaries: [_boundary(0, 'c1'), _boundary(3, 'c2')],
      );
      expect(noCover, const [
        SpreadSlot.pair(0, 1),
        SpreadSlot.single(2),
        SpreadSlot.pair(3, 4),
        SpreadSlot.single(5),
      ]);

      // coverAlone=true: ch1 [0, 4) -> (0), (1,2), (3); ch2 [4, 7) -> (4), (5,6).
      final withCover = SpreadLayoutCalculator.computeSpreads(
        totalPages: 7,
        dualActive: true,
        coverAlone: true,
        widePageIndices: const {},
        chapterBoundaries: [_boundary(0, 'c1'), _boundary(4, 'c2')],
      );
      expect(withCover, const [
        SpreadSlot.single(0),
        SpreadSlot.pair(1, 2),
        SpreadSlot.single(3),
        SpreadSlot.single(4),
        SpreadSlot.pair(5, 6),
      ]);

      // Wide cover at start of second chapter also occupies only one single slot.
      final secondWideCover = SpreadLayoutCalculator.computeSpreads(
        totalPages: 6,
        dualActive: true,
        coverAlone: true,
        widePageIndices: const {3},
        chapterBoundaries: [_boundary(3, 'c2')],
      );
      expect(secondWideCover, const [
        SpreadSlot.single(0),
        SpreadSlot.pair(1, 2),
        SpreadSlot.single(3),
        SpreadSlot.pair(4, 5),
      ]);
    });
  });

  group('SpreadLayoutCalculator.spreadIndexForPage & orderedPages', () {
    test('spreadIndexForPage maps both pages of a pair and clamps out-of-range indices', () {
      expect(SpreadLayoutCalculator.spreadIndexForPage(const [], 0), 0);

      const spreads = [
        SpreadSlot.single(0),
        SpreadSlot.pair(1, 2),
        SpreadSlot.single(3),
        SpreadSlot.pair(4, 5),
      ];
      expect(SpreadLayoutCalculator.spreadIndexForPage(spreads, 0), 0);
      expect(SpreadLayoutCalculator.spreadIndexForPage(spreads, 1), 1);
      expect(SpreadLayoutCalculator.spreadIndexForPage(spreads, 2), 1);
      expect(SpreadLayoutCalculator.spreadIndexForPage(spreads, 3), 2);
      expect(SpreadLayoutCalculator.spreadIndexForPage(spreads, 4), 3);
      expect(SpreadLayoutCalculator.spreadIndexForPage(spreads, 5), 3);
      expect(SpreadLayoutCalculator.spreadIndexForPage(spreads, -1), 0);
      expect(SpreadLayoutCalculator.spreadIndexForPage(spreads, 99), 3);
    });

    test('orderedPages returns visual left-to-right order respecting RTL', () {
      expect(
        SpreadLayoutCalculator.orderedPages(const SpreadSlot.single(4), isRtl: false),
        const [4],
      );
      expect(
        SpreadLayoutCalculator.orderedPages(const SpreadSlot.single(4), isRtl: true),
        const [4],
      );
      expect(
        SpreadLayoutCalculator.orderedPages(const SpreadSlot.pair(1, 2), isRtl: false),
        const [1, 2],
      );
      // RTL: open book right page is smaller index (1), left page is larger index (2).
      expect(
        SpreadLayoutCalculator.orderedPages(const SpreadSlot.pair(1, 2), isRtl: true),
        const [2, 1],
      );
    });
  });

  group('SpreadLayoutCalculator tall webtoon strip detection', () {
    test('isTallStripAspectRatio identifies tall webtoon slices (height/width >= 1.85)', () {
      expect(SpreadLayoutCalculator.isTallStripAspectRatio(800, 1200), isFalse); // 1.50 page manga
      expect(SpreadLayoutCalculator.isTallStripAspectRatio(720, 1331), isFalse); // ~1.848
      expect(SpreadLayoutCalculator.isTallStripAspectRatio(720, 1332), isTrue);  // 1.85 exact
      expect(SpreadLayoutCalculator.isTallStripAspectRatio(720, 1600), isTrue);  // 2.22 webtoon strip
      expect(SpreadLayoutCalculator.isTallStripAspectRatio(0, 1600), isFalse);
      expect(SpreadLayoutCalculator.isTallStripAspectRatio(720, 0), isFalse);
    });

    test('isStripChapter requires >=2 measured pages and >=50% tall strips', () {
      expect(
        SpreadLayoutCalculator.isStripChapter(measuredPageCount: 1, tallPageCount: 1),
        isFalse,
      );
      expect(
        SpreadLayoutCalculator.isStripChapter(measuredPageCount: 4, tallPageCount: 1),
        isFalse,
      );
      expect(
        SpreadLayoutCalculator.isStripChapter(measuredPageCount: 2, tallPageCount: 2),
        isTrue,
      );
      expect(
        SpreadLayoutCalculator.isStripChapter(measuredPageCount: 4, tallPageCount: 2),
        isTrue,
      );
    });

    test('isDualPageActive suppresses DualPageMode.auto on strip chapters while honoring DualPageMode.dual', () {
      const wideLandscape = Size(1280, 800);
      expect(
        SpreadLayoutCalculator.isDualPageActive(
          isHorizontal: true,
          mode: DualPageMode.auto,
          viewportSize: wideLandscape,
          isStripChapter: true,
        ),
        isFalse,
      );
      expect(
        SpreadLayoutCalculator.isDualPageActive(
          isHorizontal: true,
          mode: DualPageMode.dual,
          viewportSize: wideLandscape,
          isStripChapter: true,
        ),
        isTrue,
      );
    });
  });
}
