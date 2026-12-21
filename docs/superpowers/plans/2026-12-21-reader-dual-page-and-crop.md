# 阅读器双页并排与白边裁切渲染实现 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 为阅读器交付三档智能双页并排（`single` / `auto` / `dual` + 封面单页偏移 + 宽幅跨页图自动独占 + 跨章节边界隔离）与零重编码自动白/黑边裁切（横向裁四周使双页中缝贴合、纵向仅裁左右保留条漫留白、AI 气泡翻译叠层像素级同步变换）。

**Architecture:** 采用「纯函数逻辑跨页编排器 `SpreadLayoutCalculator` + GPU `240×320` 缩略图边缘检测与有界 LRU 缓存 `BorderCropDetector` + 几何裁切视口 `CroppedPageViewport`」三层解耦架构。`ReaderState.currentPage` 始终保持原图页索引以确保阅读历史兼容，双页布局、进度/页码展示、键盘/自动翻页与气泡翻译调度统一由 `ReaderState` 纯计算属性驱动。

**Tech Stack:** Flutter 3.41 / Dart 3.11, `flutter_bloc`, `equatable`, `extended_image`, `dart:ui` (`PictureRecorder` / `ImageByteFormat.rawRgba`)

**Spec:** `docs/superpowers/specs/2026-12-21-reader-dual-page-and-crop-design.md`

## Global Constraints

- 所有对话、代码新增 UI 文案与 Git 提交说明必须使用**简体中文**（提交前缀如 `feat(reader):`、`test(reader):` 保留英文）。
- 严格遵循 TDD：每个任务先编写失败单测并运行观测 RED，再编写最小实现使测试与既有回归测试全绿（GREEN），且 `flutter analyze` 零告警。
- `DualPageMode` 固定三档：`single`（默认）、`auto`（横向且 `width > height && width >= 720` 时激活双页）、`dual`（横向强制双页；纵向条漫始终单列）。
- `dualPageCoverAlone` 默认 `true`；宽幅跨页图判定阈值为 `width / height > 1.15`；章节分界 `ChapterBoundary.startIndex` 两侧页面绝不跨话混排。
- `cropBorders` 默认 `false`；单边最大裁切比例 `maxCropFraction = 0.18`，最小生效阈值 `minCropFraction = 0.008`；近白像素亮度 `lum >= 240`，近黑像素亮度 `lum <= 18`；横向裁四周，纵向仅裁左右（`top = 0, bottom = 0`）。
- 零重编码原则：严禁改写磁盘缓存图片字节或二次编码 JPEG/PNG；长按保存相册仍保存完整原图（或 JMC/Wu55 解扰完整图）；AI 气泡翻译叠层 `ReaderTranslationOverlayPainter` 必须随裁切与中缝对齐同步几何变换。
- 执行包含花火 WASM 的全量测试时传入环境变量 `WASM_RUN_DART_DYNAMIC_LIBRARY="$PWD/native_libs/wasm_run_dart-dynamic-aarch64-apple-darwin"`。

---

### Task 1: 持久化设置模型扩展与纯函数跨页编排器 `SpreadLayoutCalculator`

**Files:**
- Modify: `lib/data/local/settings_store.dart`
- Create: `lib/presentation/reader/utils/spread_layout_calculator.dart`
- Modify: `test/data/local/settings_store_test.dart`
- Create: `test/presentation/reader/utils/spread_layout_calculator_test.dart`

**Interfaces:**
- Consumes: `ReadingDirection` from `lib/presentation/reader/bloc/reader_state.dart` (or layout-independent bool `isRtl` + helper)
- Produces:
  - `enum DualPageMode { single, auto, dual }` in `lib/data/local/settings_store.dart`
  - `AppSettings.dualPageMode` (`DualPageMode.single`), `AppSettings.dualPageCoverAlone` (`true`), `AppSettings.cropBorders` (`false`)
  - `class PageSpread extends Equatable` (`pages`, `firstPage`, `lastPage`, `isDual`, `containsPage(int)`, `leftPage({required bool isRtl})`, `rightPage({required bool isRtl})`, `label`)
  - `class SpreadLayoutCalculator` (`wideAspectThreshold = 1.15`, `autoWideMinWidth = 720.0`, `isWideAspectRatio(double width, double height)`, `isWideViewport(double width, double height)`, `compute({required int totalPages, required bool enabled, bool coverAlone = true, Set<int> widePageIndices = const {}, Set<int> chapterBoundaryStarts = const {}})`, `spreadIndexForPage(List<PageSpread> spreads, int page)`)

- [ ] **Step 1: 编写设置序列化单测与 `SpreadLayoutCalculator` 失败单测（RED）**

在 `test/data/local/settings_store_test.dart` 补充 `dualPageMode`、`dualPageCoverAlone`、`cropBorders` 的默认值、JSON 往返与非法枚举回退测试；并新建 `test/presentation/reader/utils/spread_layout_calculator_test.dart`：

```dart
import 'package:comic_reader/presentation/reader/utils/spread_layout_calculator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SpreadLayoutCalculator', () {
    test('returns single-page spreads when disabled', () {
      final spreads = SpreadLayoutCalculator.compute(
        totalPages: 4,
        enabled: false,
        coverAlone: true,
      );
      expect(spreads.map((s) => s.pages).toList(), [
        [0],
        [1],
        [2],
        [3],
      ]);
    });

    test('coverAlone=true keeps page 0 solo and pairs subsequent pages', () {
      final spreads = SpreadLayoutCalculator.compute(
        totalPages: 6,
        enabled: true,
        coverAlone: true,
      );
      expect(spreads.map((s) => s.pages).toList(), [
        [0],
        [1, 2],
        [3, 4],
        [5],
      ]);
      expect(spreads[0].label, '1');
      expect(spreads[1].label, '2-3');
    });

    test('coverAlone=false pairs from page 0', () {
      final spreads = SpreadLayoutCalculator.compute(
        totalPages: 5,
        enabled: true,
        coverAlone: false,
      );
      expect(spreads.map((s) => s.pages).toList(), [
        [0, 1],
        [2, 3],
        [4],
      ]);
    });

    test('wide pages stand alone and prevent previous page from pairing with them', () {
      // Pages: 0 (cover solo), 1 (portrait), 2 (wide), 3 (portrait), 4 (portrait)
      final spreads = SpreadLayoutCalculator.compute(
        totalPages: 5,
        enabled: true,
        coverAlone: true,
        widePageIndices: {2},
      );
      expect(spreads.map((s) => s.pages).toList(), [
        [0],
        [1],
        [2],
        [3, 4],
      ]);
    });

    test('never pairs pages across chapterBoundaryStarts and keeps chapter cover solo when coverAlone=true', () {
      // Chapter 1: 0..2 (3 pages), Chapter 2 starts at 3: 3..5 (3 pages)
      final spreads = SpreadLayoutCalculator.compute(
        totalPages: 6,
        enabled: true,
        coverAlone: true,
        chapterBoundaryStarts: {0, 3},
      );
      expect(spreads.map((s) => s.pages).toList(), [
        [0],
        [1, 2],
        [3],
        [4, 5],
      ]);

      final noCoverSolo = SpreadLayoutCalculator.compute(
        totalPages: 6,
        enabled: true,
        coverAlone: false,
        chapterBoundaryStarts: {0, 3},
      );
      // Chapter 1: [0,1], [2] (cannot pair 2 with 3 across boundary!), Chapter 2: [3,4], [5]
      expect(noCoverSolo.map((s) => s.pages).toList(), [
        [0, 1],
        [2],
        [3, 4],
        [5],
      ]);
    });

    test('LTR and RTL slot mapping and spreadIndexForPage work accurately', () {
      const spread = PageSpread([2, 3]);
      expect(spread.leftPage(isRtl: false), 2);
      expect(spread.rightPage(isRtl: false), 3);
      expect(spread.leftPage(isRtl: true), 3);
      expect(spread.rightPage(isRtl: true), 2);

      final spreads = SpreadLayoutCalculator.compute(
        totalPages: 5,
        enabled: true,
        coverAlone: true,
      );
      expect(SpreadLayoutCalculator.spreadIndexForPage(spreads, 0), 0);
      expect(SpreadLayoutCalculator.spreadIndexForPage(spreads, 1), 1);
      expect(SpreadLayoutCalculator.spreadIndexForPage(spreads, 2), 1);
      expect(SpreadLayoutCalculator.spreadIndexForPage(spreads, 99), 2);
    });

    test('isWideAspectRatio and isWideViewport enforce exact thresholds', () {
      expect(SpreadLayoutCalculator.isWideAspectRatio(1160, 1000), isTrue);
      expect(SpreadLayoutCalculator.isWideAspectRatio(1150, 1000), isFalse);
      expect(SpreadLayoutCalculator.isWideViewport(900, 700), isTrue);
      expect(SpreadLayoutCalculator.isWideViewport(700, 500), isFalse);
      expect(SpreadLayoutCalculator.isWideViewport(800, 900), isFalse);
    });
  });
}
```

- [ ] **Step 2: 运行测试验证失败（RED）**

Run: `flutter test --no-pub test/data/local/settings_store_test.dart test/presentation/reader/utils/spread_layout_calculator_test.dart`
Expected: 编译失败（缺少 `DualPageMode` 与 `spread_layout_calculator.dart`）。

- [ ] **Step 3: 实现 `DualPageMode` 持久化字段与 `SpreadLayoutCalculator`（GREEN）**

1. 在 `lib/data/local/settings_store.dart` 新增 `enum DualPageMode { single, auto, dual }`，并在 `AppSettings` 的构造函数、`copyWith`、`toJson`、`fromJson`、`props` 中加入：
   - `this.dualPageMode = DualPageMode.single`
   - `this.dualPageCoverAlone = true`
   - `this.cropBorders = false`
2. 创建 `lib/presentation/reader/utils/spread_layout_calculator.dart`：

```dart
import 'package:equatable/equatable.dart';

class PageSpread extends Equatable {
  final List<int> pages;

  const PageSpread(this.pages) : assert(pages.length == 1 || pages.length == 2);

  int get firstPage => pages.first;
  int get lastPage => pages.last;
  bool get isDual => pages.length == 2;

  bool containsPage(int page) => pages.contains(page);

  int leftPage({required bool isRtl}) =>
      isRtl && isDual ? pages[1] : pages[0];

  int rightPage({required bool isRtl}) =>
      isRtl && isDual ? pages[0] : pages[1];

  String get label =>
      isDual ? '${firstPage + 1}-${lastPage + 1}' : '${firstPage + 1}';

  @override
  List<Object?> get props => [pages];
}

class SpreadLayoutCalculator {
  const SpreadLayoutCalculator._();

  static const double wideAspectThreshold = 1.15;
  static const double autoWideMinWidth = 720.0;

  static bool isWideAspectRatio(double width, double height) {
    if (width <= 0 || height <= 0) return false;
    return (width / height) > wideAspectThreshold;
  }

  static bool isWideViewport(double width, double height) {
    return width > height && width >= autoWideMinWidth;
  }

  static List<PageSpread> compute({
    required int totalPages,
    required bool enabled,
    bool coverAlone = true,
    Set<int> widePageIndices = const {},
    Set<int> chapterBoundaryStarts = const {},
  }) {
    if (totalPages <= 0) return const [];
    if (!enabled) {
      return List<PageSpread>.generate(totalPages, (i) => PageSpread([i]));
    }

    final result = <PageSpread>[];
    var i = 0;
    while (i < totalPages) {
      final isChapterStart = i == 0 || chapterBoundaryStarts.contains(i);
      if ((coverAlone && isChapterStart) ||
          widePageIndices.contains(i) ||
          i + 1 >= totalPages) {
        result.add(PageSpread([i]));
        i += 1;
        continue;
      }

      final next = i + 1;
      if (chapterBoundaryStarts.contains(next) ||
          widePageIndices.contains(next)) {
        result.add(PageSpread([i]));
        i += 1;
        continue;
      }

      result.add(PageSpread([i, next]));
      i += 2;
    }
    return result;
  }

  static int spreadIndexForPage(List<PageSpread> spreads, int page) {
    if (spreads.isEmpty) return 0;
    final clamped = page.clamp(0, spreads.last.lastPage);
    for (var i = 0; i < spreads.length; i++) {
      if (spreads[i].containsPage(clamped)) return i;
    }
    return spreads.length - 1;
  }
}
```

- [ ] **Step 4: 运行测试与静态分析验证通过（GREEN）**

Run: `flutter test --no-pub test/data/local/settings_store_test.dart test/presentation/reader/utils/spread_layout_calculator_test.dart test/data/local/backup_service_test.dart && flutter analyze`
Expected: 全部测试通过，`No issues found!`。

- [ ] **Step 5: 提交 Task 1**

```bash
rtk git add lib/data/local/settings_store.dart lib/presentation/reader/utils/spread_layout_calculator.dart test/data/local/settings_store_test.dart test/presentation/reader/utils/spread_layout_calculator_test.dart && rtk git commit -m "feat(reader): 新增双页与裁边设置持久化及跨页编排器 SpreadLayoutCalculator"
```

---

### Task 2: 自动白/黑边检测算法与 GPU 缩略缓存 `BorderCropDetector`

**Files:**
- Create: `lib/presentation/reader/utils/border_crop_detector.dart`
- Create: `test/presentation/reader/utils/border_crop_detector_test.dart`

**Interfaces:**
- Consumes: `dart:ui` (`Image`, `PictureRecorder`, `Canvas`, `ImageByteFormat`), `package:flutter/painting.dart` (`ImageProvider`, `ImageStream`, `ImageConfiguration`, `Size`, `Rect`)
- Produces:
  - `class CropInsets extends Equatable` (`left`, `top`, `right`, `bottom`, `zero`, `isZero`, `forVerticalLayout()`, `croppedSourceRect(Size)`, `croppedPixelSize(Size)`)
  - `class BorderCropDetector` (`maxCropFraction = 0.18`, `minCropFraction = 0.008`, `detectFromRgba(Uint8List rgba, int width, int height)`, `detectFromUiImage(ui.Image image)`, `detectFromProvider(ImageProvider provider, {Duration timeout})`)
  - `class BorderCropCache` (`BorderCropCache.instance`, `maxEntries = 300`, `buildKey({required String sourceId, required String mangaId, required String chapterId, required int imageIndex, required String imageUrl})`, `get(String key)`, `put(String key, CropInsets value)`, `resolveForImage(...)`)

- [ ] **Step 1: 编写 `BorderCropDetector` 与 `BorderCropCache` 失败单测（RED）**

创建 `test/presentation/reader/utils/border_crop_detector_test.dart`，用合成 RGBA 像素数组覆盖：
1. 四周对称白边（如 `200×300` 图四周各有 `20px` 白边）检出对应归一化 `CropInsets`，且保留 1px 呼吸边距。
2. 四周黑边（亮度 `<= 18`）检出正确裁切。
3. 不对称边框（仅左右有白边、上下直接是彩色分镜）仅裁左右，上下为 `0`。
4. 超过 `18%` 的大面积留白被截断在 `<= 0.18`。
5. 白边内侧存在 1px 细黑分镜框线或角落页码暗像素时，扫描在该行前立即停止，绝不削断框线。
6. 无边框全彩图或低于 `0.8%` 的极窄噪点归零返回 `CropInsets.zero`。
7. `forVerticalLayout()` 保留 `left`/`right`，强制 `top = 0, bottom = 0`。
8. `detectFromUiImage` 在真实 `PictureRecorder` 生成的 `1000×1500` 带白边 `ui.Image` 上完成 `<= 240×320` 采样并检出正确比例。
9. `BorderCropCache` 命中缓存不重复计算，超出容量淘汰最久未访问项。

- [ ] **Step 2: 运行测试验证失败（RED）**

Run: `flutter test --no-pub test/presentation/reader/utils/border_crop_detector_test.dart`
Expected: 编译失败（`border_crop_detector.dart` 不存在）。

- [ ] **Step 3: 实现 `CropInsets`、`BorderCropDetector` 与 `BorderCropCache`（GREEN）**

创建 `lib/presentation/reader/utils/border_crop_detector.dart`：
- `CropInsets`:
  - `forVerticalLayout()` 返回 `CropInsets(left: left, right: right)`。
  - `croppedSourceRect(Size imageSize)` 返回 `Rect.fromLTRB(left * w, top * h, (1.0 - right) * w, (1.0 - bottom) * h)`。
  - `croppedPixelSize(Size imageSize)` 返回 `croppedSourceRect(imageSize).size`。
- `BorderCropDetector.detectFromRgba(Uint8List rgba, int width, int height)`:
  - 若 `width < 16 || height < 16 || rgba.length < width * height * 4` 返回 `CropInsets.zero`。
  - 像素亮度函数：`a < 16 ? 255 : (r * 299 + g * 587 + b * 114) ~/ 1000`。
  - 对上、下、左、右四边分别调用单边扫描器 `_scanEdge(...)`：
    - 忽略每行/列首尾 `2%` 角落像素，检查第 0 行/列：近白（`lum >= 240`）占比 `>= 0.94` 定为白边极性；近黑（`lum <= 18 && a >= 200`）占比 `>= 0.94` 定为黑边极性；否则返回 `0.0`。
    - 从 `line = 0` 扫至 `maxLines = (dimension * maxCropFraction).floor()`：
      - 白边极性要求该行 `lum >= 240` 占比 `>= 0.96` 且墨迹像素（`lum < 200`）占比 `<= 0.01`。
      - 黑边极性要求该行 `lum <= 18 && a >= 200` 占比 `>= 0.96` 且亮色像素（`lum > 55`）占比 `<= 0.01`。
      - 一旦不满足立即 `break`。
    - 若 `count > 2`，`count -= 1` 留出安全呼吸边距；计算 `fraction = (count / dimension).clamp(0.0, maxCropFraction)`，若 `< minCropFraction` 返回 `0.0`。
- `BorderCropDetector.detectFromUiImage(ui.Image image)`:
  - 若 `image.width <= 240 && image.height <= 320`，直接 `image.toByteData(format: ui.ImageByteFormat.rawRgba)` 调用 `detectFromRgba`。
  - 否则用 `ui.PictureRecorder` + `Canvas.drawImageRect` 缩绘至 `targetWidth = min(240, image.width)`、`targetHeight = min(320, image.height)`，读取 `rawRgba` 后在 `finally` 中 `picture.dispose()` 与 `thumb.dispose()`。
- `BorderCropDetector.detectFromProvider(ImageProvider provider, {Duration timeout = const Duration(seconds: 5)})`:
  - 通过 `provider.resolve(ImageConfiguration.empty)` 监听单次 `ImageInfo`，调用 `detectFromUiImage(info.image)`，然后 `info.dispose()`；超时或异常返回 `CropInsets.zero`。
- `BorderCropCache`:
  - 使用 `LinkedHashMap<String, CropInsets>` 实现 LRU（默认 `maxEntries = 300`）及并发去重 `Map<String, Future<CropInsets>> _inflight`，同一图片并发请求共享同一个 `Future<CropInsets>`。

- [ ] **Step 4: 运行测试与静态分析验证通过（GREEN）**

Run: `flutter test --no-pub test/presentation/reader/utils/border_crop_detector_test.dart && flutter analyze`
Expected: 全部测试通过，`No issues found!`。

- [ ] **Step 5: 提交 Task 2**

```bash
rtk git add lib/presentation/reader/utils/border_crop_detector.dart test/presentation/reader/utils/border_crop_detector_test.dart && rtk git commit -m "feat(reader): 实现自动白黑边像素检测器与 GPU 缩略采样 LRU 缓存"
```

---

### Task 3: `ReaderState`、`ReaderEvent`、`ReaderBloc` 与键盘/自动翻页跨页集成

**Files:**
- Modify: `lib/presentation/reader/bloc/reader_state.dart`
- Modify: `lib/presentation/reader/bloc/reader_event.dart`
- Modify: `lib/presentation/reader/bloc/reader_bloc.dart`
- Modify: `lib/presentation/reader/reader_screen.dart`
- Create: `test/presentation/reader/bloc/reader_bloc_dual_page_test.dart`

**Interfaces:**
- Consumes: `DualPageMode` (`settings_store.dart`), `PageSpread` & `SpreadLayoutCalculator` (`spread_layout_calculator.dart`)
- Produces:
  - `ReaderState` 新增字段：`dualPageMode` (`DualPageMode.single`), `dualPageCoverAlone` (`true`), `cropBorders` (`false`), `isWideViewport` (`false`), `widePageIndices` (`const <int>{}`)
  - `ReaderState` 计算属性：
    - `bool get isDualPageActive` (`layoutMode == LayoutMode.horizontal && (dualPageMode == DualPageMode.dual || (dualPageMode == DualPageMode.auto && isWideViewport))`)
    - `List<PageSpread> get spreads`
    - `int get currentSpreadIndex`
    - `PageSpread? get currentSpread`
    - `List<int> get currentSpreadPages`
    - `String get currentPageIndicatorText`（如 `'2-3 / 24'` 或 `'1 / 24'`）
    - `int? get nextSpreadFirstPage` / `int? get previousSpreadFirstPage`
  - `ReaderEvent` 新增事件：`ChangeDualPageMode(DualPageMode mode)`、`ToggleDualPageCoverAlone()`、`ToggleCropBorders()`、`UpdateReaderViewport({required double width, required double height})`、`ReportPageWideStatus({required int pageIndex, required bool isWide})`

- [ ] **Step 1: 编写 `ReaderBloc` 与 `handleReaderKeyEvent` 双页行为失败单测（RED）**

新建 `test/presentation/reader/bloc/reader_bloc_dual_page_test.dart`，测试：
1. `_applySettings` 从 `SettingsStore` 读取 `dualPageMode`、`dualPageCoverAlone`、`cropBorders`。
2. `DualPageMode.auto` 下：`UpdateReaderViewport(width: 1024, height: 768)` 使 `isDualPageActive == true`；相同宽屏尺寸重复派发不重复 `emit`；窄屏 `(390, 844)` 使 `isDualPageActive == false`。
3. `ReportPageWideStatus` 对竖图 `isWide: false` 幂等不触发多余 `emit`；对跨页宽图 `isWide: true` 更新 `widePageIndices`，且切换章节 `LoadChapter` 时清空 `widePageIndices`。
4. `AutoPageTick` 在双页模式下从 `[1, 2]`（`currentPage == 1`）直接跳至下一跨页首图 `3`，不会在 `2` 卡住多停一拍。
5. 双页模式下开启 `TranslateChapterToggled(enabled: true)` 或翻至双页跨页时，对当前跨页的两张页面均入队触发翻译。
6. 仅有 2 页且 `coverAlone == false` 合并为单跨页 `[0, 1]` 的短篇章节加载完成后立即调用 `markChapterRead`。
7. `handleReaderKeyEvent` 在双页模式下按右方向键（LTR）从 `[1, 2]` 跳至 `3`，在末尾跨页 `[4, 5]`（共 6 页，`currentPage == 4`）直接触发 `LoadNextChapter`。

- [ ] **Step 2: 运行测试验证失败（RED）**

Run: `flutter test --no-pub test/presentation/reader/bloc/reader_bloc_dual_page_test.dart`
Expected: 编译失败（缺少新状态字段与事件）。

- [ ] **Step 3: 实现 `ReaderState`、`ReaderEvent`、`ReaderBloc` 与 `reader_screen.dart` 跨页集成（GREEN）**

1. `lib/presentation/reader/bloc/reader_state.dart`：
   - 新增上述 5 个字段、更新 `copyWith` 与 `props`，并实现计算属性：
     - `chapterBoundaryStarts`: `chapterBoundaries.map((b) => b.startIndex).toSet()`
     - `spreads`: `SpreadLayoutCalculator.compute(totalPages: images.isNotEmpty ? images.length : totalPages, enabled: isDualPageActive, coverAlone: dualPageCoverAlone, widePageIndices: widePageIndices, chapterBoundaryStarts: chapterBoundaries.map((b) => b.startIndex).toSet())`
     - `currentSpreadIndex`: `SpreadLayoutCalculator.spreadIndexForPage(spreads, currentPage)`
     - `currentSpread`: `spreads.isEmpty ? null : spreads[currentSpreadIndex]`
     - `currentSpreadPages`: `currentSpread?.pages ?? (totalPages > 0 ? [currentPage] : const [])`
     - `currentPageIndicatorText`: `final sp = currentSpread; return '${sp != null ? sp.label : '${currentPage + 1}'} / $totalPages';`
     - `nextSpreadFirstPage`: `currentSpreadIndex + 1 < spreads.length ? spreads[currentSpreadIndex + 1].firstPage : null`
     - `previousSpreadFirstPage`: `currentSpreadIndex - 1 >= 0 ? spreads[currentSpreadIndex - 1].firstPage : null`
2. `lib/presentation/reader/bloc/reader_event.dart`：新增 5 个 `ReaderEvent` 子类。
3. `lib/presentation/reader/bloc/reader_bloc.dart`：
   - `_applySettings` 同步加载 `dualPageMode: s.dualPageMode`、`dualPageCoverAlone: s.dualPageCoverAlone`、`cropBorders: s.cropBorders`。
   - `_onLoadChapter` 重置 `widePageIndices: const {}`。
   - `_onAutoPageTick`：使用 `final nextPage = state.isDualPageActive ? state.nextSpreadFirstPage : (state.currentPage < state.totalPages - 1 ? state.currentPage + 1 : null);`，若 `nextPage != null` 跳页，否则停止定时器。
   - `_onImagesUpdated` 与 `_onPageChanged`：在检查已读与预取时，取 `effectiveLastPage = state.currentSpread?.lastPage ?? state.currentPage`，确保双页末跨页（如 2 页单跨页 `[0, 1]`）正确触发已读标记与下一话预取；若 `state.translationEnabled == true`，在 `_onPageChanged` 与 `_onTranslateChapterToggled(enabled: true)` 中对 `state.currentSpreadPages` 逐页调用 `_translationCoordinator.enqueuePage(p)`。
   - 实现 `ChangeDualPageMode`、`ToggleDualPageCoverAlone`、`ToggleCropBorders`、`UpdateReaderViewport`（仅当 `nextWide != state.isWideViewport` 时 `emit`）、`ReportPageWideStatus`（仅当集合实际增删时 `emit`）。
4. `lib/presentation/reader/reader_screen.dart`：
   - 在 `Scaffold.body` 外包裹 `LayoutBuilder`，当计算出的 `isWide = SpreadLayoutCalculator.isWideViewport(constraints.maxWidth, constraints.maxHeight)` 与 `state.isWideViewport` 不同时，通过 `WidgetsBinding.instance.addPostFrameCallback` 派发 `UpdateReaderViewport`。
   - 更新 `_turnPageOrChapter`：当 `state.isDualPageActive` 时，`delta > 0` 取 `state.nextSpreadFirstPage`（为 `null` 且 `state.hasNextChapter` 时派发 `LoadNextChapter`），`delta < 0` 取 `state.previousSpreadFirstPage`（为 `null` 且 `state.hasPreviousChapter` 时派发 `LoadPreviousChapter`）。
   - 更新 `_buildPageIndicator` 使用 `state.currentPageIndicatorText`。

- [ ] **Step 4: 运行测试与静态分析验证通过（GREEN）**

Run: `flutter test --no-pub test/presentation/reader/bloc/reader_bloc_dual_page_test.dart test/presentation/reader/bloc/reader_bloc_test.dart test/presentation/reader/bloc/reader_prefetch_helper_test.dart && flutter analyze`
Expected: 全部测试通过，`No issues found!`。

- [ ] **Step 5: 提交 Task 3**

```bash
rtk git add lib/presentation/reader/bloc/reader_state.dart lib/presentation/reader/bloc/reader_event.dart lib/presentation/reader/bloc/reader_bloc.dart lib/presentation/reader/reader_screen.dart test/presentation/reader/bloc/reader_bloc_dual_page_test.dart && rtk git commit -m "feat(reader): 在 ReaderBloc 与键盘导航中集成智能双页与裁边状态"
```

---

### Task 4: 几何裁切视口 `CroppedPageViewport`、`MangaImage` 回调扩展与 `VerticalReader` 左右裁边

**Files:**
- Create: `lib/presentation/reader/widgets/cropped_page_viewport.dart`
- Modify: `lib/presentation/reader/widgets/manga_image.dart`
- Modify: `lib/presentation/reader/widgets/manga_image_file_io.dart`
- Modify: `lib/presentation/reader/widgets/manga_image_file_stub.dart`
- Modify: `lib/presentation/reader/widgets/manga_image_network_view.dart`
- Modify: `lib/presentation/reader/widgets/jmc_unscramble.dart`
- Modify: `lib/presentation/reader/widgets/vertical_reader.dart`
- Create: `test/presentation/reader/widgets/cropped_page_viewport_test.dart`

**Interfaces:**
- Consumes: `CropInsets`, `BorderCropCache`, `BorderCropDetector` (`border_crop_detector.dart`), `ReaderTranslationOverlayPainter` (`reader_translation_overlay_painter.dart`)
- Produces:
  - `typedef ResolvedMangaVisual = ({Size naturalSize, ImageProvider? provider, ui.Image? rawUiImage});`
  - `MangaImage.onVisualResolved` (`ValueChanged<ResolvedMangaVisual>?`) 与 `MangaImage.alignment` (`Alignment`, default `Alignment.center`)
  - `computeCroppedPagePlacement({required Size originalSize, required CropInsets crop, required Size slotSize, required BoxFit fit, Alignment alignment = Alignment.center})`
  - `class CroppedPageViewport extends StatelessWidget`（横向单/双页几何裁剪 + 中缝对齐 + 气泡翻译叠层同步变换）
  - `class CroppedVerticalPageBox extends StatelessWidget`（纵向条漫左右裁边 + 宽度撑满自适应高度 + 气泡翻译叠层同步变换）

- [ ] **Step 1: 编写 `CroppedPageViewport` 与 `CroppedVerticalPageBox` 几何与渲染失败单测（RED）**

新建 `test/presentation/reader/widgets/cropped_page_viewport_test.dart`，验证：
1. `computeCroppedPagePlacement` 在 `originalSize = 1000×1500`、`crop = CropInsets(left: 0.1, top: 0.05, right: 0.1, bottom: 0.05)`、`slotSize = 500×1000`、`alignment = Alignment.centerRight` 时，`destRect.right == 500.0`（紧贴中缝），`uncroppedRenderSize == Size(625, 937.5)`，`uncroppedOffset == Offset(-62.5, 31.25)`（即 `destRect.topLeft - (62.5, 46.875)`）。
2. `CroppedPageViewport` 同时包裹子图与 `ReaderTranslationOverlayPainter` 时，两者共享完全一致的 `uncroppedRenderSize` 与偏移并受 `destRect` 裁剪。
3. `CroppedVerticalPageBox` 对 `1000×1500` 图应用 `left: 0.1, right: 0.1` 在 `400px` 宽视口下产出精确布局高度 `400 * 1500 / 800 = 750.0`，内部原图渲染宽度为 `500.0` 并左移 `-50.0`。

- [ ] **Step 2: 运行测试验证失败（RED）**

Run: `flutter test --no-pub test/presentation/reader/widgets/cropped_page_viewport_test.dart`
Expected: 编译失败（`cropped_page_viewport.dart` 不存在）。

- [ ] **Step 3: 实现 `CroppedPageViewport`、`MangaImage` 视觉源回调与 `VerticalReader` 左右裁边（GREEN）**

1. 创建 `lib/presentation/reader/widgets/cropped_page_viewport.dart`，实现纯函数 `computeCroppedPagePlacement`、`CroppedPageViewport` 与 `CroppedVerticalPageBox`。
2. 扩展 `MangaImage`（及 `buildFileImage`、`MangaImageNetworkView`、`JmcUnscrambledImage`）：
   - 增加可选 `this.alignment = Alignment.center`（透传至内部 `ExtendedImage` / `Image.memory`）与 `this.onVisualResolved`。
   - 当普通图片解码完成（`ExtendedImageState.completed` 或 `ImageStream` 回调）时回调 `(naturalSize: size, provider: imageProvider, rawUiImage: extendedImageInfo?.image)`；当 `JmcUnscrambledImage` 解扰完成时回调解扰后的 `ui.Image`（使 JMC 乱序图也能在解扰后准确检测边框与宽高比！）。
3. 更新 `lib/presentation/reader/widgets/vertical_reader.dart`：
   - 维护每页 `Map<int, Size> _naturalSizes` 与 `Map<int, CropInsets> _pageCrops`。
   - 当 `state.cropBorders == true` 时，优先同步读取 `BorderCropCache.instance.get(key)`，未命中则在 `onVisualResolved` 中异步调用 `BorderCropCache.instance.resolveForImage(...)`（应用 `.forVerticalLayout()` 仅取左右裁边），结果非零时更新 `_pageCrops[index]` 并刷新对应 `_itemHeights[index]`。
   - 当某页存在非零左右裁边且已知 `_naturalSizes[index]` 时，用 `CroppedVerticalPageBox` 包裹该页 `MangaImage` 与翻译叠层，否则走原有零开销分支。

- [ ] **Step 4: 运行测试与静态分析验证通过（GREEN）**

Run: `flutter test --no-pub test/presentation/reader/widgets/cropped_page_viewport_test.dart test/presentation/reader/widgets/vertical_reader_test.dart && flutter analyze`
Expected: 全部测试通过，`No issues found!`。

- [ ] **Step 5: 提交 Task 4**

```bash
rtk git add lib/presentation/reader/widgets/cropped_page_viewport.dart lib/presentation/reader/widgets/manga_image.dart lib/presentation/reader/widgets/manga_image_file_io.dart lib/presentation/reader/widgets/manga_image_file_stub.dart lib/presentation/reader/widgets/manga_image_network_view.dart lib/presentation/reader/widgets/jmc_unscramble.dart lib/presentation/reader/widgets/vertical_reader.dart test/presentation/reader/widgets/cropped_page_viewport_test.dart && rtk git commit -m "feat(reader): 实现零重编码几何裁切视口与条漫左右自动裁边"
```

---

### Task 5: `HorizontalReader` 双页跨页并排、中缝贴合与整体缩放交互

**Files:**
- Modify: `lib/presentation/reader/widgets/horizontal_reader.dart`
- Create: `test/presentation/reader/widgets/horizontal_reader_dual_page_test.dart`

**Interfaces:**
- Consumes: `ReaderState` (`isDualPageActive`, `spreads`, `currentSpreadIndex`, `cropBorders`, `direction`, `scaleBoxFit`, `pageTranslations`), `ReportPageWideStatus`, `CroppedPageViewport`, `BorderCropCache`
- Produces:
  - `HorizontalReader` 支持单页零回归路径与双页/裁边通用 `ZoomableReaderPage` 路径，支持 LTR/RTL 左右顺序翻转、中缝零间隙贴合（左槽 `Alignment.centerRight`、右槽 `Alignment.centerLeft`）、宽幅图自动独占重排锚定、双页独立气泡翻译叠层与长按单页保存。

- [ ] **Step 1: 编写 `HorizontalReader` 双页并排与 RTL/偏移切换失败单测（RED）**

新建 `test/presentation/reader/widgets/horizontal_reader_dual_page_test.dart`（使用内存 `data:image/png;base64,...` 1×1 竖图与 3×1 宽幅跨页图测试样本，离线零网络）：
1. `DualPageMode.dual` + `dualPageCoverAlone: true`（共 5 页竖图）：第 0 屏仅渲染 1 个 `MangaImage`（封面单页），翻到第 1 屏同时渲染 2 个 `MangaImage`（第 2、3 页），且左槽位使用 `Alignment.centerRight`、右槽位使用 `Alignment.centerLeft`。
2. LTR 与 RTL 方向校验：在第 1 屏 `[1, 2]` 下，LTR 左槽为 `images[1]`、右槽为 `images[2]`；切换 `ReadingDirection.rtl` 后左槽为 `images[2]`、右槽为 `images[1]`。
3. 会话内派发 `ToggleDualPageCoverAlone` 时，`PageView` 重算跨页并保持锚定在包含当前 `state.currentPage` 的跨页上。
4. 当第 2 页为 `300×100` 宽幅跨页图时，解码完成后自动上报 `ReportPageWideStatus(pageIndex: 2, isWide: true)` 并独占一屏。

- [ ] **Step 2: 运行测试验证失败（RED）**

Run: `flutter test --no-pub test/presentation/reader/widgets/horizontal_reader_dual_page_test.dart`
Expected: 测试失败（当前 `HorizontalReader` 固定每屏只渲染 1 张图片）。

- [ ] **Step 3: 实现 `HorizontalReader` 双页跨页渲染与手势同步（GREEN）**

重构 `lib/presentation/reader/widgets/horizontal_reader.dart`：
1. 将原 `_ZoomableJmcPage` 泛化为 `ZoomableReaderPage`（支持包裹任意单页或双页 `Row`，保留 `InteractiveViewer(minScale: 1.0, maxScale: 4.0)`、双击 `2.5x` 焦点放大及 `scale > 1.02` 时锁定外层 `PageView` 滚动与边缘点击翻页）。
2. 当 `!state.isDualPageActive && !state.cropBorders && !_isJmcContent` 时保留既有 `ExtendedImageGesturePageView.builder` 快速路径，确保既有手势测试 100% 兼容。
3. 当 `state.isDualPageActive || state.cropBorders || _isJmcContent` 时，使用 `PageView.builder(itemCount: spreads.length, reverse: state.direction == ReadingDirection.rtl, ...)`：
   - `onPageChanged(spreadIdx)` 派发 `PageChanged(page: spreads[spreadIdx].firstPage)`，并在 `state.translationEnabled` 时对 `spreads[spreadIdx].pages` 派发 `TranslatePageRequested`。
   - 单页跨页 `[p]`：渲染单个槽位（`alignment: Alignment.center`）。
   - 双页跨页 `[p0, p1]`：`Row(children: [Expanded(child: _buildSlot(leftPage, Alignment.centerRight)), Expanded(child: _buildSlot(rightPage, Alignment.centerLeft))])`，槽位间零间距。
   - 每个槽位在 `onVisualResolved` 中：(a) 计算 `SpreadLayoutCalculator.isWideAspectRatio(w, h)` 并派发 `ReportPageWideStatus`；(b) 若 `state.cropBorders == true` 则通过 `BorderCropCache.instance` 解析四边 `CropInsets` 并包裹 `CroppedPageViewport`（同步承载该页的 `ReaderTranslationOverlayPainter` 与翻译失败重试角标）。
   - 当 `spreads` 因切换双页/封面偏移/宽幅图识别而变化时，在 `BlocListener` / `didUpdateWidget` 中检查 `_pageController.page?.round() != state.currentSpreadIndex`，若不一致则平滑 `jumpToPage(state.currentSpreadIndex)` 保持当前页不丢失。
   - 翻页点击区域（左/中/右三段式）：向前/向后翻页按 `spreadIndex ± 1` 驱动 `_pageController`，在首/末跨页边界派发 `LoadPreviousChapter` / `LoadNextChapter`。

- [ ] **Step 4: 运行测试与静态分析验证通过（GREEN）**

Run: `flutter test --no-pub test/presentation/reader/widgets/horizontal_reader_dual_page_test.dart test/presentation/reader/widgets/horizontal_reader_test.dart test/presentation/reader/widgets/horizontal_reader_swipe_test.dart && flutter analyze`
Expected: 全部测试通过，`No issues found!`。

- [ ] **Step 5: 提交 Task 5**

```bash
rtk git add lib/presentation/reader/widgets/horizontal_reader.dart test/presentation/reader/widgets/horizontal_reader_dual_page_test.dart && rtk git commit -m "feat(reader): 实现横向阅读器智能双页并排、中缝贴合与跨页整体缩放"
```

---

### Task 6: 全局设置页、`SettingsCubit`、阅读器快捷控制栏入口与全仓文档收口

**Files:**
- Modify: `lib/presentation/settings/bloc/settings_cubit.dart`
- Modify: `lib/presentation/settings/sections/reading_section.dart`
- Modify: `lib/presentation/settings/sections/reader_enhancements_section.dart`
- Modify: `lib/presentation/reader/widgets/reader_controls.dart`
- Modify: `test/presentation/settings/bloc/settings_cubit_test.dart`
- Modify: `test/presentation/settings/sections/section_widgets_test.dart`
- Create: `test/presentation/reader/widgets/reader_controls_dual_crop_test.dart`
- Modify: `AGENTS.md`
- Modify: `README.md`
- Modify: `ROADMAP.md`

**Interfaces:**
- Consumes: `DualPageMode` (`settings_store.dart`), `ChangeDualPageMode` / `ToggleDualPageCoverAlone` / `ToggleCropBorders` (`reader_event.dart`), `ReaderState.currentPageIndicatorText` / `isDualPageActive`
- Produces:
  - `SettingsCubit.setDualPageMode(DualPageMode mode)`、`setDualPageCoverAlone(bool enabled)`、`setCropBorders(bool enabled)`
  - `ReadingSection` 双页模式选择与首页单独成页开关、`ReaderEnhancementsSection` 自动裁切白边/黑边开关
  - `ReaderControls` 底栏双页档位循环按钮、封面单页/并排快捷偏移按钮、自动裁边快捷按钮与跨页页码文案（`2-3 / 24`）

- [ ] **Step 1: 编写 `SettingsCubit`、设置分区与 `ReaderControls` 快捷按钮失败单测（RED）**

1. 在 `test/presentation/settings/bloc/settings_cubit_test.dart` 补充 `setDualPageMode`、`setDualPageCoverAlone`、`setCropBorders` 测试。
2. 在 `test/presentation/settings/sections/section_widgets_test.dart` 补充 `ReadingSection`（双页模式 + 封面单页子开关）与 `ReaderEnhancementsSection`（自动裁切白边/黑边开关）渲染与交互测试。
3. 新建 `test/presentation/reader/widgets/reader_controls_dual_crop_test.dart`，验证：
   - 双页激活且处于 `[1, 2]`（共 10 页）时，底栏页码显示 `'2-3 / 10'`；
   - 点击双页模式按钮依次派发 `ChangeDualPageMode`（`single -> auto -> dual -> single`）；
   - 双页激活时显示封面偏移按钮，点击派发 `ToggleDualPageCoverAlone`；
   - 点击裁边按钮派发 `ToggleCropBorders`。

- [ ] **Step 2: 运行测试验证失败（RED）**

Run: `flutter test --no-pub test/presentation/settings/bloc/settings_cubit_test.dart test/presentation/settings/sections/section_widgets_test.dart test/presentation/reader/widgets/reader_controls_dual_crop_test.dart`
Expected: 编译或断言失败（缺少方法与按钮）。

- [ ] **Step 3: 实现 `SettingsCubit`、全局设置 UI、`ReaderControls` 快捷入口并同步文档（GREEN）**

1. `lib/presentation/settings/bloc/settings_cubit.dart`：新增 `setDualPageMode`、`setDualPageCoverAlone`、`setCropBorders`。
2. `lib/presentation/settings/sections/reading_section.dart`：
   - 新增「双页模式」选择项（展示当前状态：`单页` / `自动（宽屏横屏）` / `强制双页`，点击弹出单选对话框）；
   - 当 `settings.dualPageMode != DualPageMode.single` 时展示 `SwitchListTile`「首页单独成页（封面模式）」。
3. `lib/presentation/settings/sections/reader_enhancements_section.dart`：
   - 新增 `SwitchListTile`「自动裁切白边/黑边」（副标题：`横向裁切四周使双页中缝贴合，条漫仅裁切左右边框`）。
4. `lib/presentation/reader/widgets/reader_controls.dart`：
   - 页码文案改为 `state.currentPageIndicatorText`；
   - `Slider` 在双页下拖动到某页 `p` 时正常派发 `SeekToPage(page: p)`；
   - 在底栏新增快捷图标按钮组（紧凑排布不挤占小屏）：
     - 横向模式下显示双页档位切换按钮（`single -> auto -> dual` 循环）及 `state.isDualPageActive` 时的封面单页偏移按钮（`Icons.filter_1` / `Icons.looks_two`）；
     - 横/纵向均显示自动裁边开关按钮（`Icons.crop`，开启态高亮主色）。
5. 同步更新 `README.md`（功能特性补充智能双页并排与自动裁切白边/黑边）、`ROADMAP.md`（标记双页与裁边渲染及大文件模块化拆分已完成）、`AGENTS.md`（Key File Index 补充阅读器跨页/裁边工具模块），并运行 `graphify update .`。

- [ ] **Step 4: 运行全量验证门禁（GREEN）**

Run:
```bash
flutter analyze && flutter analyze tools/manual_checks/check_all_sources.dart && WASM_RUN_DART_DYNAMIC_LIBRARY="$PWD/native_libs/wasm_run_dart-dynamic-aarch64-apple-darwin" flutter test --no-pub && node --test tools/cors_proxy.test.js
```
Expected: `flutter analyze` 0 issue，全量 Dart 单测与 Node CORS 代理单测 100% 通过。

- [ ] **Step 5: 提交 Task 6**

```bash
rtk git add lib/presentation/settings/bloc/settings_cubit.dart lib/presentation/settings/sections/reading_section.dart lib/presentation/settings/sections/reader_enhancements_section.dart lib/presentation/reader/widgets/reader_controls.dart test/presentation/settings/bloc/settings_cubit_test.dart test/presentation/settings/sections/section_widgets_test.dart test/presentation/reader/widgets/reader_controls_dual_crop_test.dart AGENTS.md README.md ROADMAP.md graphify-out/ && rtk git commit -m "feat(reader): 新增双页与自动裁边全局设置、阅读器快捷开关及文档同步"
```
