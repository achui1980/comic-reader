# 非 http URI 兼容与备份漏项 实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 让章节下载与长按存图正确处理 `data:` / `file://` 形态的图片 URI，并补上 `reading_timeline` 备份漏项与花火解密失败时的乱码图落盘污染。

**Architecture:** 新建纯函数模块 `lib/core/utils/image_uri.dart` 承担 URI 形态分类与字节/字符串互转，收敛目前散落 7 处的手写实现；`downloadChapter` 与 `saveImageToGallery` 各自在现有网络路径**之前**插入非 http 分支，不改动任何既有的重试、并发、落盘策略。

**Tech Stack:** Flutter / Dart（SDK `^3.11.4`）、`dio`、`gal`、`path_provider`、`logging`、测试用 `flutter_test` + `mocktail`。

**Spec:** `docs/superpowers/specs/2026-09-20-non-http-uri-download-save-design.md`（278 行，10 章。本计划的每个任务都对应其中一节，执行时应同时阅读该 spec。）

## Global Constraints

- **所有回复与 git commit message 必须用简体中文**（项目 `AGENTS.md` 硬规则）。代码标识符、文件路径、CLI 命令不翻译。
- shell 命令一律加 `rtk` 前缀（例：`rtk flutter test ...`）。调试时可去掉。
- 改完代码需跑 `graphify update .` 保持知识图谱同步（在最后一个任务执行）。
- **`flutter test` 全仓不能当冒烟检查**：`test/verify_*.dart`、`test/check_jmc_chapters.dart`、`test/test_wu55_decrypt*.dart`、`test/test_cover_url.dart` 是手工联网脚本，需用 `dart run` 单独跑。本计划所有测试命令都**指定具体文件路径**，不跑全仓。
- 花火 wasm 相关 3 个测试（`hanabi_wasm_unscrambler_test.dart`、`chapter_image_pipeline_hanabi_test.dart`、`hanabi_chapter_decryptor_test.dart`）在 `flutter test` 下默认失败（native asset 无法加载），需手动 stage dylib 到 `wasm_run_dart.framework/`。Task 7 有专门说明。
- `lib/core/utils/image_uri.dart` **严禁** `import 'dart:io'`、严禁网络、严禁 async、严禁状态 —— 它必须能在 web 下编译。
- 新模块的 import 风格用 `package:comic_reader/...`（与同目录 `image_response_decoder.dart` 一致），不用相对路径。
- `ChapterImage.scrambleType` 在所有新分支中**必须原样透传**，不得硬写 `ScrambleType.none`（wu55 的 `data:` URI 内仍是切片乱序图，写 none 会永久污染 manifest 导致离线渲染不重排）。

---

## 任务概览

| Task | 内容 | spec 章节 |
|---|---|---|
| 1 | 新建 `image_uri.dart` + 全量纯单测 | §3 |
| 2 | `ChapterImage` 加 `decryptFailed` 字段 | §6.2 |
| 3 | `downloadChapter` 非 http 分支 | §4 |
| 4 | `saveImageToGallery` 非 http 分支 | §5 |
| 5 | 调用点优先用 `_localPath`（相邻修正①） | §5 |
| 6 | `reading_timeline` 补进备份 + 完备性断言 | §6.1 |
| 7 | 花火解密失败不落盘（相邻修正②） | §6.2 |
| 8 | 收敛其余重复实现 + `graphify update` | §3 |

Task 1 和 Task 2 无依赖可并行。Task 3 依赖 1+2。Task 4、6 只依赖 1。Task 5 依赖 4。Task 7 依赖 2。Task 8 依赖 1。

---

### Task 1: 新建 `image_uri.dart` 纯函数模块

**Files:**
- Create: `lib/core/utils/image_uri.dart`
- Test: `test/core/utils/image_uri_test.dart`（新建）

**Interfaces:**
- Consumes: 无（这是最底层模块）
- Produces: 后续所有任务依赖这 6 个 API：
  - `enum ImageUriKind { http, data, file, empty }`
  - `ImageUriKind classifyImageUri(String url)`
  - `Uint8List decodeDataUri(String url)` — 无逗号分隔符时抛 `FormatException`
  - `String filePathFromUri(String url)`
  - `String encodeDataUri(Uint8List bytes, String mimeType)`
  - `String? mimeTypeFromDataUri(String url)` — 非 data URI 或无 mime 段时返 `null`

- [ ] **Step 1: 写失败的测试**

创建 `test/core/utils/image_uri_test.dart`：

```dart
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
```

- [ ] **Step 2: 运行测试确认失败**

```bash
rtk flutter test test/core/utils/image_uri_test.dart
```

预期：编译失败，`Error: Couldn't resolve the package 'comic_reader/core/utils/image_uri.dart'` 或 `Error: Not found: image_uri.dart`。

- [ ] **Step 3: 写实现**

创建 `lib/core/utils/image_uri.dart`：

```dart
import 'dart:convert';
import 'dart:typed_data';

/// 图片 URL 的形态分类。
///
/// 刻意只有 4 个值：这是 `downloadChapter` 与 `saveImageToGallery` 需要分流的
/// 全部情形。未知 scheme 归到 [ImageUriKind.http]，让下游网络层去报错 ——
/// 与本模块引入之前的行为完全一致，不引入新的失败模式。
enum ImageUriKind { http, data, file, empty }

/// 判断 [url] 的形态。
///
/// 纯字符串前缀判定，不做 [Uri.parse]（多 MB 的 data URI 走 Uri.parse 有可观开销）。
ImageUriKind classifyImageUri(String url) {
  if (url.isEmpty) return ImageUriKind.empty;
  if (url.startsWith('data:')) return ImageUriKind.data;
  if (url.startsWith('file://')) return ImageUriKind.file;
  return ImageUriKind.http;
}

/// 解出 data URI 的 base64 载荷。
///
/// 语义与被它收敛掉的三处手写实现一致：以第一个逗号为分界，
/// 没有逗号即抛 [FormatException]（调用方必须 catch，见 spec §4）。
Uint8List decodeDataUri(String url) {
  final commaIdx = url.indexOf(',');
  if (commaIdx < 0) {
    throw const FormatException('Invalid data: URI (no comma separator)');
  }
  return base64Decode(url.substring(commaIdx + 1));
}

/// 把 `file://` URI 转成本地文件系统路径。
///
/// 只做转换，不读盘 —— 读盘需要 `dart:io`，会让本模块无法在 web 下编译。
/// 调用方（均已在 `dart:io` 环境）自行 `File(path).readAsBytes()`。
String filePathFromUri(String url) => Uri.parse(url).toFilePath();

/// 把字节编码成 data URI。
String encodeDataUri(Uint8List bytes, String mimeType) =>
    'data:$mimeType;base64,${base64Encode(bytes)}';

/// 取出 data URI 的 MIME 类型，非 data URI 或缺 MIME 段时返回 null。
///
/// 返回值可直接喂给 `ChapterCacheService.saveImage(contentType:)`，
/// 后者的 `_extensionFromContentType` 正是按 MIME 字符串推导扩展名。
///
/// 存在的直接原因：`save_image.dart` 原先用 `url.contains('.png')` 判扩展名，
/// 对 `data:image/png;base64,...` 会判成 false（串里没有 `.png` 字面量），
/// 把 PNG 存成 `.jpg`。
String? mimeTypeFromDataUri(String url) {
  if (!url.startsWith('data:')) return null;
  final commaIdx = url.indexOf(',');
  final headerEnd = commaIdx < 0 ? url.length : commaIdx;
  // 'data:' 之后、第一个 ';' 或 ',' 之前的那一段就是 MIME。
  var mimeEnd = url.indexOf(';', 5);
  if (mimeEnd < 0 || mimeEnd > headerEnd) mimeEnd = headerEnd;
  final mime = url.substring(5, mimeEnd);
  return mime.isEmpty ? null : mime;
}
```

- [ ] **Step 4: 运行测试确认通过**

```bash
rtk flutter test test/core/utils/image_uri_test.dart
```

预期：全部通过（14 个用例）。

- [ ] **Step 5: 确认没有引入 dart:io 依赖**

```bash
rtk grep "dart:io" lib/core/utils/image_uri.dart
```

预期：**无任何输出**。这是本模块能在 web 下编译的硬约束（spec §3）。

- [ ] **Step 6: 提交**

```bash
rtk git add lib/core/utils/image_uri.dart test/core/utils/image_uri_test.dart
rtk git commit -m "feat: 新增 image_uri 纯函数模块，统一图片 URI 形态判定与编解码"
```

---

### Task 2: `ChapterImage` 增加 `decryptFailed` 字段

**Files:**
- Modify: `lib/domain/entities/chapter.dart:25-80`（`ChapterImage` 类）

**Interfaces:**
- Consumes: 无
- Produces: `ChapterImage.decryptFailed`（`bool`，默认 `false`）。Task 3 读它，Task 7 写它。

**为什么不加 `ScrambleType` 枚举值**（spec §6.2）：加值会波及 manifest 序列化（`_writeManifestEntry` 写 `scrambleType.name`）与 `resolveScrambleFromManifest` 的字符串匹配，且会让已经是死值的 `ScrambleType.rm5` 更难辨认。`decryptFailed` 是 data 层内部信号，不进 manifest、不进备份、不影响任何渲染分支。

- [ ] **Step 1: 写失败的测试**

在 `test/domain/entities/` 下新建 `chapter_image_test.dart`（若该目录不存在则一并创建）：

```dart
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ChapterImage.decryptFailed', () {
    test('默认为 false', () {
      const image = ChapterImage(url: 'https://example.com/a.jpg');
      expect(image.decryptFailed, isFalse);
    });

    test('可以显式置为 true', () {
      const image = ChapterImage(
        url: 'https://example.com/a.webp',
        scrambleType: ScrambleType.hanabi,
        decryptFailed: true,
      );
      expect(image.decryptFailed, isTrue);
    });

    test('参与相等性判定，避免 Equatable 漏字段导致状态不刷新', () {
      const a = ChapterImage(url: 'https://example.com/a.jpg');
      const b = ChapterImage(url: 'https://example.com/a.jpg', decryptFailed: true);
      expect(a, isNot(b));
    });
  });
}
```

- [ ] **Step 2: 运行测试确认失败**

```bash
rtk flutter test test/domain/entities/chapter_image_test.dart
```

预期：编译失败，`No named parameter with the name 'decryptFailed'`。

- [ ] **Step 3: 写实现**

在 `lib/domain/entities/chapter.dart` 的 `ChapterImage` 类里做三处改动。

3a. 在字段声明区（`hanabiRows` 之后）加字段：

```dart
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
```

3b. 在构造器参数列表末尾（`this.hanabiRows,` 之后）加：

```dart
    this.decryptFailed = false,
```

3c. 在 `props` 列表末尾（`hanabiRows,` 之后）加：

```dart
        decryptFailed,
```

- [ ] **Step 4: 运行测试确认通过**

```bash
rtk flutter test test/domain/entities/chapter_image_test.dart
```

预期：3 个用例全部通过。

- [ ] **Step 5: 确认没有破坏既有消费方**

```bash
rtk flutter analyze lib/domain/entities/chapter.dart
```

预期：无 error。新字段有默认值，所有现存 `const ChapterImage(...)` 调用点不受影响。

- [ ] **Step 6: 提交**

```bash
rtk git add lib/domain/entities/chapter.dart test/domain/entities/chapter_image_test.dart
rtk git commit -m "feat: ChapterImage 新增 decryptFailed 标记，为阻止乱码图落盘做准备"
```

---

### Task 3: `downloadChapter` 增加非 http 分支

**Files:**
- Modify: `lib/data/local/chapter_cache_service.dart`（`downloadOne` 闭包内，`:443-462` 的 skip-existing 循环之后、`:464` 的 `var attempt = 0;` 之前）
- Test: `test/data/local/chapter_cache_service_test.dart`（在现有 `group('ChapterCacheService.downloadChapter concurrency')` 之后新增一个 group）

**Interfaces:**
- Consumes: Task 1 的 `classifyImageUri` / `decodeDataUri` / `filePathFromUri` / `mimeTypeFromDataUri`；Task 2 的 `ChapterImage.decryptFailed`
- Produces: 无新公开 API（`downloadChapter` 签名不变）

**插入位置不可调换**（spec §4）：必须在 skip-existing 之后。花火 native 场景下 `getChapter` 的解密副作用已把 PNG 写到同一路径（key `(sourceId, mangaId, chapterId, index)` 两边完全相同），skip 分支命中 `.png` 后 `completed++` 并补 manifest —— **这是花火下载目前实际能成功的机制**，不动它。

- [ ] **Step 1: 写失败的测试**

在 `test/data/local/chapter_cache_service_test.dart` 顶部 imports 区加入：

```dart
import 'package:comic_reader/core/utils/image_uri.dart';
```

同时确认以下 import 已存在，缺则补上（该文件已用 `Directory.systemTemp` 与 `File`，`dart:io` 必在；但 `_fakeImageResponse` 用的是 `List<int>` 而非 `Uint8List`，`dart:typed_data` 可能缺失）：

```bash
rtk grep "^import" test/data/local/chapter_cache_service_test.dart
```

需要齐备的是：`dart:io`、`dart:typed_data`、`package:comic_reader/domain/entities/entities.dart`（为 `ChapterImage` / `ScrambleType`）。

在文件内（与其他 group 同级）新增：

```dart
  group('ChapterCacheService.downloadChapter 非 http URI', () {
    test('data: URI 直接落盘，完全不打网络', () async {
      final service = ChapterCacheService(dio: mockDio);
      final payload = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]);

      final result = await service.downloadChapter(
        sourceId: 'wu55comic',
        mangaId: 'm1',
        chapterId: 'c1',
        images: [
          ChapterImage(
            url: encodeDataUri(payload, 'image/png'),
            scrambleType: ScrambleType.wu55,
            wu55BookId: 42,
            wu55PageNumber: 1,
          ),
        ],
      );

      expect(result.cancelled, isFalse);
      expect(result.completedImages, 1);
      expect(result.failedImageIndexes, isEmpty);

      // 断言「没打网络」比断言「成功了」更重要：data: 走到 dio 也可能
      // 凑巧被包装成 DioException 而只计入 failed，看起来像正常失败。
      verifyNever(
        () => mockDio.get<List<int>>(
          any(),
          options: any(named: 'options'),
          cancelToken: any(named: 'cancelToken'),
        ),
      );

      // 扩展名由 mimeTypeFromDataUri 推出的 image/png 决定，不是默认的 .jpg
      final saved = await service.getImageFile('wu55comic', 'm1', 'c1', 0);
      expect(saved, isNotNull);
      expect(saved, endsWith('.png'));
      expect(await File(saved!).readAsBytes(), payload);
    });

    test('data: URI 落盘时原样保留 scrambleType，不硬写 none', () async {
      final service = ChapterCacheService(dio: mockDio);

      await service.downloadChapter(
        sourceId: 'wu55comic',
        mangaId: 'm1',
        chapterId: 'c1',
        images: [
          ChapterImage(
            url: encodeDataUri(Uint8List.fromList([1, 2, 3]), 'image/jpeg'),
            scrambleType: ScrambleType.wu55,
          ),
        ],
      );

      final manifest =
          await service.readScrambleManifest('wu55comic', 'm1', 'c1');
      expect(manifest, isNotNull);
      // 写 none 会让离线渲染不做切片重排 → 用户看到乱序图
      expect((manifest!['0000'] as Map)['scrambleType'], 'wu55');
    });

    test('畸形 data: URI 计入 failed 而不是让整章抛异常', () async {
      final service = ChapterCacheService(dio: mockDio);

      final result = await service.downloadChapter(
        sourceId: 'wu55comic',
        mangaId: 'm1',
        chapterId: 'c1',
        images: const [ChapterImage(url: 'data:image/png;base64')], // 无逗号
      );

      expect(result.cancelled, isFalse);
      expect(result.completedImages, 0);
      expect(result.failedImageIndexes, [0]);
    });

    test('file:// URI 源文件已在目标章节目录内时只补 manifest，不拷贝', () async {
      final service = ChapterCacheService(dio: mockDio);
      final payload = Uint8List.fromList([7, 7, 7]);

      // 先用 saveImage 造出一个「已在缓存里」的文件，模拟花火解密副作用
      await service.saveImage(
        'hanabi_manga', 'm1', 'c1', 0, payload,
        contentType: 'image/png',
        scrambleType: ScrambleType.none,
      );
      final existing =
          await service.getImageFile('hanabi_manga', 'm1', 'c1', 0);
      expect(existing, isNotNull);

      final result = await service.downloadChapter(
        sourceId: 'hanabi_manga',
        mangaId: 'm1',
        chapterId: 'c1',
        images: [ChapterImage(url: Uri.file(existing!).toString())],
      );

      expect(result.completedImages, 1);
      expect(result.failedImageIndexes, isEmpty);
      verifyNever(
        () => mockDio.get<List<int>>(
          any(),
          options: any(named: 'options'),
          cancelToken: any(named: 'cancelToken'),
        ),
      );
      expect(await File(existing).readAsBytes(), payload);
    });

    test('file:// URI 源文件在章节目录外时拷贝进来', () async {
      final service = ChapterCacheService(dio: mockDio);
      final payload = Uint8List.fromList([5, 6]);
      final outside = File('${tempDir.path}/outside.webp');
      await outside.writeAsBytes(payload);

      final result = await service.downloadChapter(
        sourceId: 'hanabi_manga',
        mangaId: 'm2',
        chapterId: 'c2',
        images: [ChapterImage(url: Uri.file(outside.path).toString())],
      );

      expect(result.completedImages, 1);
      final saved = await service.getImageFile('hanabi_manga', 'm2', 'c2', 0);
      expect(saved, isNotNull);
      // dest 扩展名沿用源文件扩展名，不按 contentType 重新推导
      expect(saved, endsWith('.webp'));
      expect(await File(saved!).readAsBytes(), payload);
      expect(await outside.exists(), isTrue, reason: '源文件不能被移动或删除');
    });

    test('file:// 源文件不存在时计入 failed', () async {
      final service = ChapterCacheService(dio: mockDio);

      final result = await service.downloadChapter(
        sourceId: 'hanabi_manga',
        mangaId: 'm3',
        chapterId: 'c3',
        images: [
          ChapterImage(url: Uri.file('${tempDir.path}/nope.png').toString()),
        ],
      );

      expect(result.completedImages, 0);
      expect(result.failedImageIndexes, [0]);
    });

    test('空 url 计入 failed，不静默成功', () async {
      final service = ChapterCacheService(dio: mockDio);

      final result = await service.downloadChapter(
        sourceId: 'ehentai',
        mangaId: 'm1',
        chapterId: 'c1',
        images: const [ChapterImage(url: '')],
      );

      expect(result.completedImages, 0);
      expect(result.failedImageIndexes, [0]);
    });

    test('decryptFailed 的图一个字节都不落盘', () async {
      final service = ChapterCacheService(dio: mockDio);

      final result = await service.downloadChapter(
        sourceId: 'hanabi_manga',
        mangaId: 'm1',
        chapterId: 'c1',
        images: const [
          ChapterImage(
            url: 'https://cdn.example.com/scrambled.webp',
            scrambleType: ScrambleType.hanabi,
            decryptFailed: true,
          ),
        ],
      );

      expect(result.completedImages, 0);
      expect(result.failedImageIndexes, [0]);
      verifyNever(
        () => mockDio.get<List<int>>(
          any(),
          options: any(named: 'options'),
          cancelToken: any(named: 'cancelToken'),
        ),
      );
      expect(
        await service.getImageFile('hanabi_manga', 'm1', 'c1', 0),
        isNull,
        reason: '乱码图落盘后无法自愈，必须在下载前就拦住',
      );
    });
  });
```

- [ ] **Step 2: 运行测试确认失败**

```bash
rtk flutter test test/data/local/chapter_cache_service_test.dart --plain-name "非 http URI"
```

预期：多个用例 FAIL。`data:` / `file://` 用例会因为走到 `_dio.get`（未 stub）而失败或 `verifyNever` 断言失败；`decryptFailed` 用例会因为图被正常下载而失败。

- [ ] **Step 3: 写实现**

3a. 在 `lib/data/local/chapter_cache_service.dart` 的 imports 区加入：

```dart
import 'package:comic_reader/core/utils/image_uri.dart';
```

3b. 在 `downloadOne(int i)` 内，skip-existing 的 `for (final ext in [...])` 循环**结束之后**、`var attempt = 0;` **之前**，插入：

```dart
      // ---- 非 http URI 分支（spec §4）----
      // 必须在 skip-existing 之后：花火 native 场景下 getChapter 的解密副作用
      // 已把 PNG 写到同一路径，skip 分支命中后 completed++ 并补 manifest ——
      // 那是花火下载目前实际能成功的机制，不能被这里抢先。
      final image = images[i];

      // 解密失败的图是乱码，落盘后不可自愈（离线渲染对 hanabi 无恢复手段，
      // 且 skip-existing 会让重下也命中缓存）。必须在任何写盘之前拦住。
      if (image.decryptFailed) {
        _log.warning(
          'Skipping image $i of $sourceId/$mangaId/$chapterId: decryption failed upstream',
        );
        failedIndexes.add(i);
        onProgress?.call(completed, images.length);
        return;
      }

      final kind = classifyImageUri(image.url);
      if (kind != ImageUriKind.http) {
        // 非 http 分支没有 dio 调用，cancelToken 不会被自动检查，手动查一次。
        if (cancelToken?.isCancelled ?? false) return;

        // 所有异常都必须在分支内 catch：FormatException 与 FileSystemException
        // 都不是 DioException，会穿透 downloadOne 的 `on DioException catch`
        // 与 downloadChapter 的同名 catch，冒泡到 download_manager 让**整章**
        // 标记 failed，而不是逐图 partiallyFailed。
        try {
          switch (kind) {
            case ImageUriKind.data:
              final bytes = decodeDataUri(image.url);
              await saveImage(
                sourceId,
                mangaId,
                chapterId,
                i,
                bytes,
                contentType: mimeTypeFromDataUri(image.url),
                // 原样透传：wu55 的 data URI 内仍是切片乱序图，
                // 硬写 none 会永久污染 manifest 导致离线渲染不重排。
                scrambleType: image.scrambleType,
                scrambleId: image.scrambleId,
              );
            case ImageUriKind.file:
              final srcPath = filePathFromUri(image.url);
              final srcFile = File(srcPath);
              if (!await srcFile.exists()) {
                throw FileSystemException('Source file missing', srcPath);
              }
              // 只比对目录前缀、不比对扩展名：源文件扩展名由它写入时的
              // contentType 决定，不一定等于本次能推导出的值，全路径比对会
              // 把「已在缓存里」误判成「需要拷贝」。
              if (srcPath.startsWith('$dir/')) {
                await _writeManifestEntry(
                  dir,
                  i,
                  image.scrambleType,
                  image.scrambleId,
                );
              } else {
                final dotIdx = srcPath.lastIndexOf('.');
                final slashIdx = srcPath.lastIndexOf('/');
                final ext =
                    (dotIdx > slashIdx && dotIdx >= 0) ? srcPath.substring(dotIdx) : '';
                await srcFile.copy('$dir/$baseName$ext');
                await _writeManifestEntry(
                  dir,
                  i,
                  image.scrambleType,
                  image.scrambleId,
                );
              }
            case ImageUriKind.empty:
              // 空 url 只在 getChapterStream 的 E-Hentai 占位符里出现，
              // download_manager 走的是 getChapter（静默丢弃语义），
              // 出现即上游 bug，不该静默成功。
              throw const FormatException('Empty image url');
            case ImageUriKind.http:
              // 上面 `kind != http` 已排除，编译器要求穷尽。
              break;
          }
          completed++;
          onProgress?.call(completed, images.length);
        } catch (e) {
          _log.warning(
            'Failed to persist non-http image $i of $sourceId/$mangaId/$chapterId: $e',
          );
          failedIndexes.add(i);
          onProgress?.call(completed, images.length);
        }
        return;
      }
      // ---- 以下为原有的 http 重试路径，一行未改 ----
```

3c. 把原有 http 路径中的 `images[i]` 引用改用新的局部变量 `image`（可选，但能避免同一闭包里两种写法并存）。若选择改，需同时改 `:467-474` 的 `images[i].url` / `images[i].headers` 与 `:475-499` 的 `images[i].responseEncoding` / `images[i].scrambleType` / `images[i].scrambleId`。**若不改，跳过本步** —— 功能等价。

- [ ] **Step 4: 运行测试确认通过**

```bash
rtk flutter test test/data/local/chapter_cache_service_test.dart
```

预期：全部通过（新增 8 个 + 原有全部）。原有用例一个都不能变红 —— 它们守护的是 http 路径的重试次数、并发上限 4、CancelToken 行为，本任务不该碰到。

- [ ] **Step 5: 提交**

```bash
rtk git add lib/data/local/chapter_cache_service.dart test/data/local/chapter_cache_service_test.dart
rtk git commit -m "fix: downloadChapter 支持 data: 与 file:// URI，并拒绝落盘解密失败的图"
```

---

### Task 4: `saveImageToGallery` 增加非 http 分支

**Files:**
- Modify: `lib/core/utils/save_image.dart`（全文 52 行，改动集中在 `:24` 之后）
- Test: `test/core/utils/save_image_test.dart`（新建，该文件目前零测试覆盖）

**Interfaces:**
- Consumes: Task 1 的 `classifyImageUri` / `decodeDataUri` / `filePathFromUri` / `mimeTypeFromDataUri`
- Produces: `saveImageToGallery` 签名不变（`Future<bool>`，四个命名参数）

**本任务唯一可能丢用户数据的点**（spec §5）：原有尾部 `:47 await file.delete();` 删的是 temp 文件。`file://` 指向的是**用户的离线缓存文件**，若复用这条尾部就会把缓存删掉，且异常被 `:49 catch (_)` 吞掉毫无提示。因此 `file://` 分支的做法是**先拷贝到 temp 再 putImage**，delete 只作用于 temp —— 代价是一次几 MB 文件拷贝（毫秒级），换来 delete 作用域在代码结构上就不可能触及缓存目录。

**可测性边界**（spec §7）：`saveImageToGallery` 是顶层函数 + 内部 `Dio()` 局部 new + 直接调 `Gal.putImage`，**http 路径无法单测**（改它等于把函数重构成类，超出本次范围）。但非 http 两条新分支不碰 dio，给 `Gal` 挂 mock method channel 即可跑完整流程。

- [ ] **Step 1: 先确认 `gal` 的 MethodChannel 名称**

下一步的测试要 mock `Gal.putImage` 的 platform channel，channel 名必须与 `gal` 包实际使用的一致，否则 mock 不生效、测试会去调真实相册。

```bash
rtk grep -r "MethodChannel" ~/.pub-cache/hosted/pub.dev/gal-*/lib/
```

记下实际的 channel 名与 `putImage` 的参数键名（下面的测试代码假定 channel 为 `'gal'`、参数为 `{'path': ...}`，若实际不同，按实际值替换测试中的 `galChannel` 常量与参数读取方式）。

若 `gal` 使用的是 Pigeon 生成的 channel（名字形如 `dev.flutter.pigeon.gal.GalApi.putImage`），则需按 Pigeon 的 codec 约定 mock，参数是位置化的 `List`，不是 `Map`。

- [ ] **Step 2: 写失败的测试**

```dart
import 'dart:io';
import 'dart:typed_data';

import 'package:comic_reader/core/utils/image_uri.dart';
import 'package:comic_reader/core/utils/save_image.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// 把 getTemporaryDirectory 指向测试临时目录。
class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.tempPath);
  final String tempPath;

  @override
  Future<String?> getTemporaryPath() async => tempPath;

  @override
  Future<String?> getApplicationDocumentsPath() async => tempPath;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  // Gal 走 platform channel，记录它收到的路径以便断言。
  final galCalls = <String>[];

  const galChannel = MethodChannel('gal');

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('save_image_test');
    PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
    galCalls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(galChannel, (call) async {
      if (call.method == 'putImage') {
        galCalls.add((call.arguments as Map)['path'] as String);
        return null;
      }
      return null;
    });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(galChannel, null);
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  group('saveImageToGallery data: URI', () {
    test('保存成功并按 MIME 决定扩展名', () async {
      final payload = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 1, 2]);

      final ok = await saveImageToGallery(encodeDataUri(payload, 'image/png'));

      expect(ok, isTrue);
      expect(galCalls, hasLength(1));
      // url.contains('.png') 对 data URI 恒为 false，原实现会存成 .jpg
      expect(galCalls.single, endsWith('.png'));
    });

    test('畸形 data: URI 返回 false 而不是抛异常', () async {
      final ok = await saveImageToGallery('data:image/png;base64');

      expect(ok, isFalse);
      expect(galCalls, isEmpty);
    });
  });

  group('saveImageToGallery file:// URI', () {
    test('保存成功，且源文件必须仍然存在', () async {
      final payload = Uint8List.fromList([1, 2, 3, 4, 5]);
      final src = File('${tempDir.path}/cached_0000.png');
      await src.writeAsBytes(payload);

      final ok = await saveImageToGallery(Uri.file(src.path).toString());

      expect(ok, isTrue);
      expect(galCalls, hasLength(1));
      // 这是整个改动里唯一可能丢用户数据的点：delete 只能作用于 temp 副本
      expect(await src.exists(), isTrue);
      expect(await src.readAsBytes(), payload);
    });

    test('沿用源文件扩展名', () async {
      final src = File('${tempDir.path}/cached_0001.webp');
      await src.writeAsBytes(Uint8List.fromList([9]));

      final ok = await saveImageToGallery(Uri.file(src.path).toString());

      expect(ok, isTrue);
      expect(galCalls.single, endsWith('.webp'));
    });

    test('源文件不存在时返回 false', () async {
      final ok =
          await saveImageToGallery(Uri.file('${tempDir.path}/nope.png').toString());

      expect(ok, isFalse);
      expect(galCalls, isEmpty);
    });

    test('putImage 之后 temp 副本被清理', () async {
      final src = File('${tempDir.path}/cached_0002.png');
      await src.writeAsBytes(Uint8List.fromList([4, 5]));

      await saveImageToGallery(Uri.file(src.path).toString());

      expect(await File(galCalls.single).exists(), isFalse);
    });
  });

  group('saveImageToGallery 空 url', () {
    test('返回 false', () async {
      expect(await saveImageToGallery(''), isFalse);
      expect(galCalls, isEmpty);
    });
  });
}
```

- [ ] **Step 3: 运行测试确认失败**

```bash
rtk flutter test test/core/utils/save_image_test.dart
```

预期：`data:` 与 `file://` 的成功用例 FAIL（`ok` 为 false，因为 `dio.get` 处理不了这两种 scheme 且异常被吞）。

- [ ] **Step 4: 写实现**

把 `lib/core/utils/save_image.dart` 整体替换为：

```dart
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:gal/gal.dart';
import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';

import 'package:comic_reader/core/utils/image_response_decoder.dart';
import 'package:comic_reader/core/utils/image_uri.dart';
import 'package:comic_reader/data/sources/source_image_transform.dart';
import 'package:comic_reader/domain/entities/entities.dart';

final _log = Logger('saveImageToGallery');

/// 把图片保存到系统相册。
///
/// 支持三种 URL 形态（见 `core/utils/image_uri.dart`）：
/// - `http(s)://` — 下载后保存（原有行为，未改动）
/// - `data:` — 解 base64 后保存，扩展名按 MIME 推导
/// - `file://` — 拷贝到临时目录后保存，**源文件不会被删除**
///
/// 已知局限：jmc 与 wu55 的图在这一层仍是切片乱序的，像素重排发生在
/// 渲染期（`JmcUnscramblePainter`），本函数签名里没有 scrambleType，
/// 拿不到重排所需信息。这不是本次改动引入的回归。
Future<bool> saveImageToGallery(
  String url, {
  Map<String, String>? headers,
  ImageResponseEncoding responseEncoding = ImageResponseEncoding.binary,
  String? sourceId,
}) async {
  if (kIsWeb) return false;

  final kind = classifyImageUri(url);
  if (kind == ImageUriKind.empty) {
    _log.warning('Refusing to save empty image url');
    return false;
  }

  try {
    final Uint8List bytes;
    final String ext;

    switch (kind) {
      case ImageUriKind.data:
        bytes = decodeDataUri(url);
        ext = _extensionFromMimeType(mimeTypeFromDataUri(url));
      case ImageUriKind.file:
        final srcPath = filePathFromUri(url);
        final srcFile = File(srcPath);
        if (!await srcFile.exists()) {
          _log.warning('Source file missing: $srcPath');
          return false;
        }
        bytes = await srcFile.readAsBytes();
        ext = _extensionFromPath(srcPath);
      case ImageUriKind.http:
        final dio = Dio();
        final response = await dio.get<List<int>>(
          url,
          options: Options(
            responseType: ResponseType.bytes,
            headers: headers,
          ),
        );
        bytes = applySourceImageTransform(
          decodeImageResponseBytes(
            Uint8List.fromList(response.data!),
            responseEncoding,
          ),
          sourceId,
        );
        ext = url.contains('.png') ? 'png' : 'jpg';
      case ImageUriKind.empty:
        return false; // 上面已提前返回，编译器要求穷尽
    }

    // 三条分支统一在这里落 temp 文件并交给 Gal。
    // 关键：delete 只作用于这个 temp 文件 —— file:// 分支的源文件是用户的
    // 离线缓存，绝不能被这条 delete 触及，所以先拷贝而不是零拷贝直传。
    final dir = await getTemporaryDirectory();
    final file =
        File('${dir.path}/save_${DateTime.now().millisecondsSinceEpoch}.$ext');
    await file.writeAsBytes(bytes);
    await Gal.putImage(file.path);
    await file.delete();
    return true;
  } catch (e) {
    // 本函数唯一入口是阅读器长按菜单，原实现 `catch (_)` 吞掉一切、
    // 用户只看到「保存失败」且无任何可诊断信息。新增三条分支各有独立
    // 失败模式（FormatException / FileSystemException / Gal 拒收），必须留日志。
    _log.warning('Failed to save image to gallery ($kind): $e');
    return false;
  }
}

String _extensionFromMimeType(String? mimeType) {
  if (mimeType == null) return 'jpg';
  final lower = mimeType.toLowerCase();
  if (lower.contains('png')) return 'png';
  if (lower.contains('webp')) return 'webp';
  if (lower.contains('gif')) return 'gif';
  return 'jpg';
}

String _extensionFromPath(String path) {
  final dotIdx = path.lastIndexOf('.');
  final slashIdx = path.lastIndexOf('/');
  if (dotIdx <= slashIdx || dotIdx < 0) return 'jpg';
  return path.substring(dotIdx + 1);
}
```

- [ ] **Step 5: 运行测试确认通过**

```bash
rtk flutter test test/core/utils/save_image_test.dart
```

预期：8 个用例全部通过。

- [ ] **Step 6: 确认 http 路径的行为未变**

```bash
rtk flutter analyze lib/core/utils/save_image.dart
```

预期：无 error。http 分支的 `dio.get` 调用、`applySourceImageTransform`、`decodeImageResponseBytes`、`url.contains('.png')` 扩展名判定全部与改动前逐字一致。

- [ ] **Step 7: 提交**

```bash
rtk git add lib/core/utils/save_image.dart test/core/utils/save_image_test.dart
rtk git commit -m "fix: 长按存图支持 data: 与 file:// URI，并补上诊断日志"
```

---

### Task 5: 存图调用点优先使用本地缓存路径

**Files:**
- Modify: `lib/presentation/reader/widgets/manga_image.dart:213-218`（`_showSaveDialog` 内的 `saveImageToGallery` 调用）

**Interfaces:**
- Consumes: Task 4 改造后的 `saveImageToGallery`（签名未变）
- Produces: 无

这是相邻修正①（spec §5）。收益仅是**省一次网络 + 让离线状态下也能保存**，不改变正确性（jmc 的本地缓存文件本身就是乱序的）。包成 `Uri.file(...)` 而非传裸路径，是为了不破坏 Task 1 定的 4-kind 模型（`ImageUriKind` 里没有「裸路径」这一类），让它落到 `file` 分支复用同一条代码路径。

- [ ] **Step 1: 读取当前调用点确认上下文**

```bash
rtk read lib/presentation/reader/widgets/manga_image.dart
```

定位 `_showSaveDialog` 方法（约 `:197-226`），确认 `_localPath` 是同一个 `_MangaImageState` 的字段（由 `_checkCache()` 填充），且当前 `:213-218` 形如：

```dart
      final success = await saveImageToGallery(
        widget.image.url,
        headers: widget.image.headers,
        responseEncoding: widget.image.responseEncoding,
        sourceId: widget.sourceId,
      );
```

- [ ] **Step 2: 改成优先用 `_localPath`**

```dart
      // 本地缓存命中时直接读盘，省一次网络；离线状态下也能保存。
      // 包成 file:// URI 而不是传裸路径，是为了落到 saveImageToGallery
      // 的 file 分支（ImageUriKind 没有「裸路径」这一类）。
      final saveUrl = _localPath != null
          ? Uri.file(_localPath!).toString()
          : widget.image.url;
      final success = await saveImageToGallery(
        saveUrl,
        headers: widget.image.headers,
        responseEncoding: widget.image.responseEncoding,
        sourceId: widget.sourceId,
      );
```

- [ ] **Step 3: 确认编译通过**

```bash
rtk flutter analyze lib/presentation/reader/widgets/manga_image.dart
```

预期：无 error。

- [ ] **Step 4: 跑阅读器相关测试确认无回归**

```bash
rtk flutter test test/presentation/reader/
```

预期：全部通过（本改动不新增测试 —— 它是纯 widget state 读取，无逻辑分支可单测；正确性由 Task 4 的 `file://` 分支测试保证）。

- [ ] **Step 5: 提交**

```bash
rtk git add lib/presentation/reader/widgets/manga_image.dart
rtk git commit -m "fix: 长按存图优先读取本地缓存文件，省去重复网络请求"
```

---

### Task 6: `reading_timeline` 补进备份并加完备性断言

**Files:**
- Modify: `lib/data/local/backup_service.dart:23-31`（`_storageKeys`）
- Modify: `test/data/local/backup_service_test.dart:31-37` 与 `:63-71`（两处硬编码 key 列表）+ 新增完备性断言用例

**Interfaces:**
- Consumes: 无
- Produces: `BackupService.storageKeys`（公开的 `List<String>` 常量，供测试断言完备性）

**为什么必须加完备性断言**（spec §6.1）：`reading_timeline` 从 2026-08-11 漏到今天，不是没人注意，是现有测试**结构上不可能发现** —— `:31-37` 只断言「这 7 个 key 存在」，加第 8 项仍然绿。必须用 `unorderedEquals` 断言 `storageKeys` **恰好等于**预期集合，否则下一次漏项会以同样方式静默发生。

两个前提已确认成立：`reading_timeline` 的存储 shape 是 `{'items': [...]}`（`reading_history_store.dart:141-145`），满足 `importData` 的 `data[key] is Map<String, dynamic>` 校验；导入是逐 key 全量覆盖，不需 merge。

**不在本任务范围**：mihon-gap 计划里的「导入后孤儿清理」（剔除 favorites 里指向不存在 category 的 `categoryIds`）留给后续 WebDAV 子项目。

- [ ] **Step 1: 写失败的测试**

6a. 在 `test/data/local/backup_service_test.dart` 的 `group('BackupService.exportData')` 内、第一个用例之前，新增完备性断言：

```dart
    test('storageKeys 恰好等于预期集合（防止再次漏项）', () {
      // 这一条是本次改动的核心防回归断言。
      // reading_timeline 从 2026-08-11 漏到现在，根因是下面那个
      // 'includes all expected storage keys' 用例只断言「存在」，
      // 漏一项仍然绿。必须断言「恰好等于」。
      expect(
        BackupService.storageKeys,
        unorderedEquals(<String>[
          'favorites',
          'reading_history',
          'reading_timeline',
          'settings',
          'update_status',
          'categories',
          'ai_metadata',
          'work_groups',
        ]),
      );
      // 故意排除的两项：auth（含凭据）、download_tasks（本机瞬时状态）
      expect(BackupService.storageKeys, isNot(contains('auth')));
      expect(BackupService.storageKeys, isNot(contains('download_tasks')));
    });
```

6b. 在 `:31-37` 的七行逐个断言之后补第八行：

```dart
      expect(data['reading_timeline'], {'value': 'reading_timeline'});
```

6c. 在 `:63-71` 的循环 list literal 里补一项（加在 `'reading_history',` 之后）：

```dart
        'reading_timeline',
```

- [ ] **Step 2: 运行测试确认失败**

```bash
rtk flutter test test/data/local/backup_service_test.dart
```

预期：完备性断言用例 FAIL（`BackupService.storageKeys` 不存在 → 编译错误），另两处补充的断言也会 FAIL。

- [ ] **Step 3: 写实现**

在 `lib/data/local/backup_service.dart` 中，把私有的 `_storageKeys` 改成公开常量并加入 `reading_timeline`。保留原有的中英文注释，在其后补一句说明 `reading_timeline`：

```dart
  /// 参与备份的 storage key 清单。
  ///
  /// 公开是为了让测试能断言它的**完备性** —— 历史上 reading_timeline 漏了
  /// 半年，根因是测试只断言「某些 key 存在」而非「恰好是这些 key」。
  ///
  /// 故意排除：
  /// - `auth` — 含凭据，明文备份有安全风险
  /// - `download_tasks` — 本机瞬时状态，跨设备恢复无意义
  ///
  /// 注意 `reading_history` 与 `reading_timeline` 是 ReadingHistoryStore 里
  /// 两套完全独立的数据（前者是 per-manga 进度 + 已读章节集合，
  /// 后者是最近 200 条阅读时间线），两者都要备份。
  static const List<String> storageKeys = [
    'favorites',
    'reading_history',
    'reading_timeline',
    'settings',
    'update_status',
    'categories',
    'ai_metadata',
    'work_groups',
  ];
```

然后把 `exportData()`（`:43-48`）与 `importData()`（`:90-94`）里的 `_storageKeys` 引用改为 `storageKeys`。

**检查是否有其他引用**：

```bash
rtk grep "_storageKeys" lib/
```

预期：改完后无输出。

- [ ] **Step 4: 运行测试确认通过**

```bash
rtk flutter test test/data/local/backup_service_test.dart
```

预期：全部通过（新增 1 个 + 原有全部）。

- [ ] **Step 5: 提交**

```bash
rtk git add lib/data/local/backup_service.dart test/data/local/backup_service_test.dart
rtk git commit -m "fix: 备份补上 reading_timeline 并加 storageKeys 完备性断言"
```

---

### Task 7: 花火解密失败时不落盘

**Files:**
- Modify: `lib/data/repositories/hanabi_chapter_decryptor.dart:137` 与 `:167-170`（两个失败返回点）
- Modify: `lib/data/repositories/hanabi_chapter_decryptor.dart:165`（改用 `encodeDataUri`）
- Test: `test/data/repositories/hanabi_chapter_decryptor_test.dart`（新增用例）

**Interfaces:**
- Consumes: Task 1 的 `encodeDataUri`；Task 2 的 `ChapterImage.decryptFailed`
- Produces: 无（`decrypt` 签名不变）

**两个失败返回点都要改**：spec §6.2 只写了异常分支（`:167-170`），但 `:137 if (pngBytes == null) return chapterImage;` 是**同一失败模式的同一个修法** —— 两处都返回原 CDN url 且 `scrambleType` 仍是 `hanabi`，都会让 `downloadChapter` 成功下载并永久落盘乱码 webp。一并处理不扩大范围。

**保留「返回原 url」的行为**：渲染期继续降级显示乱码图，与现状一致，不引入新的空白页行为。只有下载路径会因为 `decryptFailed` 而拒绝落盘。

- [ ] **Step 1: 写失败的测试**

在 `test/data/repositories/hanabi_chapter_decryptor_test.dart` 内新增：

```dart
    test('解密失败时打 decryptFailed 标记，且不在缓存里留下文件', () async {
      // 让 CDN 返回一段不是有效图片的字节 → _decodeToRgba 返回 null
      when(() => mockHttpClient.execute(any())).thenAnswer(
        (_) async => Response<List<int>>(
          requestOptions: RequestOptions(path: 'https://cdn.example.com/x.webp'),
          data: const [0, 0, 0, 0, 0, 0, 0, 0],
        ),
      );

      final tempDir =
          await Directory.systemTemp.createTemp('hanabi_decrypt_fail');
      final previous = ChapterCacheService.customDownloadDirectory;
      ChapterCacheService.customDownloadDirectory = tempDir.path;
      addTearDown(() async {
        ChapterCacheService.customDownloadDirectory = previous;
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      final cache = ChapterCacheService();
      final decryptor = HanabiChapterDecryptor(
        mockHttpClient,
        pipeline,
        unscrambler,
        cache,
      );

      const input = ChapterImage(
        url: 'https://cdn.example.com/x.webp',
        scrambleType: ScrambleType.hanabi,
        hanabiTicket: 't',
        hanabiNonce: 'n',
        hanabiCols: 4,
        hanabiRows: 4,
      );

      final result = await decryptor.decrypt(
        input,
        source,
        mangaId: 'm1',
        chapterId: 'c1',
        imageIndex: 0,
      );

      // 保留「返回原 url」的降级行为，渲染期继续显示乱码图（与改动前一致）
      expect(result.url, input.url);
      expect(result.scrambleType, ScrambleType.hanabi);
      // 新增的标记：downloadChapter 看到它就拒绝落盘
      expect(result.decryptFailed, isTrue);
      // 缓存目录里不能有任何文件
      expect(await cache.getImageFile('hanabi_manga', 'm1', 'c1', 0), isNull);
    });
```

（`mockHttpClient`、`pipeline`、`unscrambler`、`source` 的构造沿用该文件现有 `setUp` 中的变量名；若命名不同，按文件实际情况调整。`registerFallbackValue(const FetchConfig(url: ''))` 已在 `:22` 注册，无需重复。）

- [ ] **Step 2: 运行测试确认失败**

花火相关测试需先 stage native dylib（见 `AGENTS.md`）：

```bash
rtk flutter test test/data/repositories/hanabi_chapter_decryptor_test.dart
```

预期：新用例 FAIL（`result.decryptFailed` 为 false）。

若报 native asset 加载失败（`Failed to load dynamic library`），按 `AGENTS.md` 的 workaround 把 `native_libs/` 下的 dylib 拷到 `wasm_run_dart.framework/wasm_run_dart` 后重跑。**若环境无法满足，跳到 Step 3，在 Step 4 用 `flutter analyze` 与人工 diff 核验，并在提交信息中注明测试未能本地运行。**

- [ ] **Step 3: 写实现**

3a. imports 区加入：

```dart
import 'package:comic_reader/core/utils/image_uri.dart';
```

3b. `:137` 的 `pngBytes == null` 分支改为：

```dart
      if (pngBytes == null) {
        // 解扰产不出 PNG。必须打标记：否则返回的原始 CDN url 看起来是个
        // 正常 http 图，downloadChapter 会成功下载并永久落盘乱码 webp，
        // 而离线渲染对 hanabi 无重排手段（ticket/nonce/cols/rows 不进
        // manifest），且 skip-existing 让重下也命中缓存 → 不可自愈。
        return ChapterImage(
          url: chapterImage.url,
          scrambleType: chapterImage.scrambleType,
          responseEncoding: chapterImage.responseEncoding,
          headers: chapterImage.headers,
          scrambleId: chapterImage.scrambleId,
          hanabiTicket: chapterImage.hanabiTicket,
          hanabiNonce: chapterImage.hanabiNonce,
          hanabiCols: chapterImage.hanabiCols,
          hanabiRows: chapterImage.hanabiRows,
          decryptFailed: true,
        );
      }
```

3c. `:165` 的 data URI 编码改用新辅助函数：

```dart
      return ChapterImage(
        url: encodeDataUri(pngBytes, 'image/png'),
        scrambleType: ScrambleType.none,
      );
```

3d. `:167-170` 的 catch 分支改为：

```dart
    } catch (e) {
      debugPrint('HanabiChapterDecryptor failed: $e');
      // 同 pngBytes == null 分支：保留降级显示，但阻止落盘。
      return ChapterImage(
        url: chapterImage.url,
        scrambleType: chapterImage.scrambleType,
        responseEncoding: chapterImage.responseEncoding,
        headers: chapterImage.headers,
        scrambleId: chapterImage.scrambleId,
        hanabiTicket: chapterImage.hanabiTicket,
        hanabiNonce: chapterImage.hanabiNonce,
        hanabiCols: chapterImage.hanabiCols,
        hanabiRows: chapterImage.hanabiRows,
        decryptFailed: true,
      );
    }
```

**注意**：上面两处都手写了完整的字段透传。若 `ChapterImage` 已有或可加 `copyWith`，优先用 `chapterImage.copyWith(decryptFailed: true)` —— 先检查：

```bash
rtk grep "copyWith" lib/domain/entities/chapter.dart
```

若无输出（当前事实是没有），按上面手写字段的写法执行。**不要**在本任务新增 `copyWith` —— 那会牵扯 11 个字段的全量实现与测试，超出范围。

- [ ] **Step 4: 运行测试确认通过**

```bash
rtk flutter test test/data/repositories/hanabi_chapter_decryptor_test.dart
```

预期：新用例 + 原有 3 个用例全部通过。原有的「有 cache 时返回 `file://`」与「无 cache 时返回 `data:`」两个用例必须仍然绿 —— 它们守护的是成功路径，Task 7 只改失败路径。

若 native asset 问题导致无法运行，退化核验：

```bash
rtk flutter analyze lib/data/repositories/hanabi_chapter_decryptor.dart
rtk git diff lib/data/repositories/hanabi_chapter_decryptor.dart
```

- [ ] **Step 5: 提交**

```bash
rtk git add lib/data/repositories/hanabi_chapter_decryptor.dart test/data/repositories/hanabi_chapter_decryptor_test.dart
rtk git commit -m "fix: 花火解密失败时标记 decryptFailed，阻止乱码图永久落盘"
```

---

### Task 8: 收敛其余重复实现并同步知识图谱

**Files:**
- Modify: `lib/data/repositories/wu55_chapter_decryptor.dart:46-47`
- Modify: `lib/presentation/reader/widgets/manga_image_loader.dart:44-46` 与 `:55-60`
- Modify: `lib/presentation/reader/widgets/manga_image.dart:235-241` 与 `:349`

**Interfaces:**
- Consumes: Task 1 的全部 6 个 API
- Produces: 无

这是 spec §3 的收敛目标落地：把剩余 4 个文件里手写的 data URI 编解码与 `file://` 路径转换全部换成 `image_uri.dart` 调用。**纯等价替换，行为一个字节都不变** —— 所以没有新测试，靠现有测试保证无回归。

**必须保留的性能特性**：`manga_image.dart:63-82` 按 String **实例**（`identical()`）缓存 `_dataUriBytes` 的优化不能动。它解决的是多 MB 串重复 `base64Decode` 导致的闪屏 + 60% CPU（见 commit `7ec7d70`）。只把缓存壳**内层**那几行 `base64Decode` 换成 `decodeDataUri` 调用，壳原样不动。

- [ ] **Step 1: 改 `wu55_chapter_decryptor.dart`**

imports 加 `import 'package:comic_reader/core/utils/image_uri.dart';`，并把 `:46-47` 两行：

```dart
      final base64Data = base64Encode(decoded.imageBytes);
      final dataUri = 'data:${decoded.mimeType};base64,$base64Data';
```

换成：

```dart
      final dataUri = encodeDataUri(decoded.imageBytes, decoded.mimeType);
```

若 `dart:convert` 的 `base64Encode` 在该文件已无其他用途，一并移除 `import 'dart:convert';`。用 `rtk grep "base64" lib/data/repositories/wu55_chapter_decryptor.dart` 确认。

- [ ] **Step 2: 改 `manga_image_loader.dart`**

imports 加 `import '../../../core/utils/image_uri.dart';`（该文件用相对路径风格，保持一致）。

2a. `:44-46` 的 `file://` 分支：

```dart
  if (classifyImageUri(image.url) == ImageUriKind.file) {
    return File(filePathFromUri(image.url)).readAsBytes();
  }
```

2b. `:55-60` 的解码头部（保留 `:48-54` 与 `:72-83` 的所有注释）：

```dart
  if (classifyImageUri(image.url) == ImageUriKind.data) {
    final bytes = decodeDataUri(image.url);
```

—— 即删掉 `final commaIdx = ...` / `if (commaIdx < 0) throw ...` / `base64Decode(...)` 三段，其余（`canCache` 判定与 `saveImage` 调用）原样保留。

若 `base64Decode` 在该文件已无其他用途，把 `:1 import 'dart:convert' show base64Decode;` 移除。

- [ ] **Step 3: 改 `manga_image.dart`**

imports 加 `import '../../../core/utils/image_uri.dart';`（确认该文件的相对路径深度，必要时调整 `../` 层数）。

3a. `:235-241` 缓存壳**内层**的解码：把

```dart
      final commaIdx = uri.indexOf(',');
      ...
      bytes = base64Decode(uri.substring(commaIdx + 1));
```

换成：

```dart
      bytes = decodeDataUri(uri);
```

**`identical()` 缓存逻辑与 `_dataUriBytes` 字段一行不动。**

3b. `:349` 的 `file://` 路径转换：把 `Uri.parse(url).toFilePath()` 换成 `filePathFromUri(url)`。

3c. `:359` 的 `url.startsWith('data:')` 与 `:347` 的 `url.startsWith('file://')` 可改为 `classifyImageUri(url) == ImageUriKind.data` / `.file`。**这一步可选** —— `_buildImageContent` 的分支顺序有其他前置条件（`url.isEmpty`、`_localPath != null`、`_usesWebDirectImage`）交织，改判定方式不改变行为但会增大 diff。若选择不改，跳过。

- [ ] **Step 4: 全量静态检查**

```bash
rtk flutter analyze lib/
```

预期：无 error、无新增 warning（特别注意「unused import」—— 若某文件移除了最后一处 `base64Decode`/`base64Encode` 使用点却留着 `dart:convert`，会报 unused）。

- [ ] **Step 5: 跑本次改动涉及的全部测试**

```bash
rtk flutter test test/core/ test/domain/ test/data/local/ test/presentation/reader/
```

预期：全部通过。这些目录覆盖了 Task 1-8 触及的所有非花火代码。

花火与 wu55 相关（需 native asset，可能在本地环境受限）：

```bash
rtk flutter test test/data/repositories/
```

若因 native asset 失败，记录下来，不阻塞提交 —— 但必须在提交信息或 PR 描述中注明。

- [ ] **Step 6: 同步知识图谱**

```bash
rtk graphify update .
```

（项目 `AGENTS.md` 要求：修改代码后保持 `graphify-out/` 当前。AST-only，无 API 开销。）

- [ ] **Step 7: 提交**

```bash
rtk git add lib/data/repositories/wu55_chapter_decryptor.dart lib/presentation/reader/widgets/manga_image_loader.dart lib/presentation/reader/widgets/manga_image.dart graphify-out/
rtk git commit -m "refactor: 收敛散落的 data URI 编解码与 file 路径转换到 image_uri"
```

---

## 完成后的验收缺口（不假装已覆盖）

spec §8 已记录，这里重申执行者必须知道的部分：

1. **真机未验证**。花火源从未在真机上跑过，wu55 的 `data:` 路径同理。单测能证明「给 `data:` 会落盘」，不能证明「手机上花火下载好了」。本计划全部任务完成后，仍需真机验证才能关闭 `todolist.md` 的 P1 #3/#4。
2. **jmc 与 wu55 长按存图得到的仍是切片乱序图**。像素重排在渲染期（`JmcUnscramblePainter`），`saveImageToGallery` 签名里没有 `scrambleType`。这不是本次引入的回归 —— jmc 现在就是这个行为。
3. **`file://` 分支在花火主流程几乎永不触发**。花火 native 场景下 skip-existing 会先命中。真正触发场景只有两个：用户中途改了 `customDownloadDirectory`（`_cachePath` 每次现读），或将来有别的源产出 `file://`。它是正确性兜底，不是热路径。
4. **wu55 四路并发 base64Decode 的内存峰值**。`_maxConcurrentImagesPerChapter = 4` 未改，4 张多 MB 图同时解码有内存峰值（移动端低端机风险）。降并发是独立决策，不在本次范围。
5. **`saveImageToGallery` 的 http 路径仍无测试**。它是顶层函数 + 局部 `Dio()` + 直接调 `Gal`，改成可注入类超出本次范围。结果：新增的两条非 http 分支全覆盖，旧的 http 分支覆盖率仍为 0。
