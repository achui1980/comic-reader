import 'package:comic_reader/core/utils/hash_utils.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('combineHash', () {
    test('无章节时拼成 source&manga', () {
      expect(combineHash('copy', 'm1'), 'copy&m1');
    });

    test('有章节时拼成 source&manga&chapter', () {
      expect(combineHash('copy', 'm1', 'c9'), 'copy&m1&c9');
    });
  });

  group('splitHash', () {
    test('拆两段', () {
      final r = splitHash('copy&m1');
      expect(r.sourceId, 'copy');
      expect(r.mangaId, 'm1');
      expect(r.chapterId, isNull);
    });

    test('拆三段', () {
      final r = splitHash('copy&m1&c9');
      expect(r.sourceId, 'copy');
      expect(r.mangaId, 'm1');
      expect(r.chapterId, 'c9');
    });

    test('与 combineHash 往返一致', () {
      final r = splitHash(combineHash('hitomi', '12345', 'p/2'));
      expect((r.sourceId, r.mangaId, r.chapterId), ('hitomi', '12345', 'p/2'));
    });

    test('少于两段抛 ArgumentError', () {
      expect(() => splitHash('onlysource'), throwsArgumentError);
    });

    test('已知限制: mangaId 含 & 时无法正确往返', () {
      // 记录当前行为：id 中的 & 会被当成分隔符。若将来修复，更新此断言。
      final r = splitHash(combineHash('src', 'a&b'));
      expect(r.mangaId, 'a');
      expect(r.chapterId, 'b');
    });
  });
}
