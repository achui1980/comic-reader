import 'dart:convert';
import 'dart:typed_data';

import 'package:comic_reader/core/utils/image_uri.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('classifyImageUri', () {
    test('空串归类为 empty', () {
      expect(classifyImageUri(''), ImageUriKind.empty);
    });

    test('http 与 https 都归类为 http', () {
      expect(classifyImageUri('http://example.com/a.jpg'), ImageUriKind.http);
      expect(classifyImageUri('https://example.com/a.jpg'), ImageUriKind.http);
    });

    test('data: 归类为 data', () {
      expect(
        classifyImageUri('data:image/png;base64,iVBORw0KGgo='),
        ImageUriKind.data,
      );
    });

    test('file:// 归类为 file', () {
      expect(classifyImageUri('file:///tmp/a.png'), ImageUriKind.file);
    });

    test('未知 scheme 归类为 http，交由下游网络层去失败', () {
      // 不新增 unknown 分类：4-kind 模型是刻意的最小集，
      // 未知形态落到 http 分支后由 dio 报错，行为与改动前一致。
      expect(classifyImageUri('ftp://example.com/a.jpg'), ImageUriKind.http);
    });
  });

  group('decodeDataUri', () {
    test('解出 base64 载荷', () {
      final bytes = Uint8List.fromList([1, 2, 3, 4]);
      final uri = 'data:image/png;base64,${base64Encode(bytes)}';
      expect(decodeDataUri(uri), bytes);
    });

    test('没有逗号分隔符时抛 FormatException', () {
      expect(
        () => decodeDataUri('data:image/png;base64'),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('filePathFromUri', () {
    test('file:// URI 转成本地路径', () {
      const path = '/tmp/chapter_cache/0000.png';
      expect(filePathFromUri(Uri.file(path).toString()), path);
    });
  });

  group('encodeDataUri', () {
    test('编码出可被 decodeDataUri 还原的 data URI', () {
      final bytes = Uint8List.fromList([9, 8, 7]);
      final uri = encodeDataUri(bytes, 'image/webp');
      expect(uri, startsWith('data:image/webp;base64,'));
      expect(decodeDataUri(uri), bytes);
    });
  });

  group('mimeTypeFromDataUri', () {
    test('取出 mime 段', () {
      expect(
        mimeTypeFromDataUri('data:image/png;base64,iVBORw0KGgo='),
        'image/png',
      );
    });

    test('无 base64 标记时也能取出 mime 段', () {
      expect(mimeTypeFromDataUri('data:image/gif,abc'), 'image/gif');
    });

    test('非 data URI 返回 null', () {
      expect(mimeTypeFromDataUri('https://example.com/a.png'), isNull);
    });

    test('缺 mime 段返回 null', () {
      expect(mimeTypeFromDataUri('data:;base64,abc'), isNull);
    });
  });
}
