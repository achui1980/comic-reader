# 阅读器双页并排与白边裁切渲染设计文档

- **日期**：2026-12-21
- **状态**：已批准设计，待用户审阅规格文档
- **对应路线图项**：阶段 5（`#7` 平板/桌面端双页并排与白边裁切实际渲染实现）

---

## 1. 背景与目标

此前提交 `5fac3d9` 清理了 `AppSettings` 中尚未接线的 `splitWidePages` 与 `cropBorders` 占位开关。在大屏设备（macOS、Windows、iPad、Android 平板及横屏手机）阅读日漫/港漫/单行本时，单页居中展示既浪费横向视口，也破坏跨页分镜（Spread）的叙事连贯性；同时许多图源带有厚重的扫描白边或黑边，既压缩有效画面，又会在双页并排时造成中间断裂白缝。

本设计在不破坏现有条漫滚动、JMC/Wu55/花火解扰、预取缓存、长按保存相册及 AI 气泡翻译的前提下，交付端到端的**三档智能双页并排**与**零重编码自动白/黑边裁切**：

1. **三档智能双页（`DualPageMode`）**：
   - `single`（单页，默认）、`auto`（自动：横向模式且视口满足 `width > height && width >= 720` 时启用双页，竖屏/窄屏自动回退单页）、`dual`（强制双页，仅横向翻页模式生效，条漫纵向滚动始终保持单列）。
   - 支持**首页单页模式**（`dualPageCoverAlone`，默认 `true`），并在阅读器控制栏提供一键切换「首页单页 / 首页并排」以即时修正奇偶错页。
   - **宽幅跨页图自动独占**：当检测到单张图片天然宽高比 `width / height > 1.15` 时，自动独占一整屏，不与前后单页强行拼接；章节分界（`ChapterBoundary`）两侧的页面也绝不跨话混排。
2. **自动边缘裁切（`cropBorders`）**：
   - 默认 `false`；开启后基于 GPU 缩略图采样自动检测近白（亮度 `>= 240`）或近黑（亮度 `<= 18`）纯色边框，每条边最大裁切比例不超过 `18%`。
   - **按布局自适应裁边方向**：横向翻页模式裁切**上下左右四边**（消除双页中缝白边使跨页无缝拼合）；纵向条漫模式仅裁切**左右两边**（保留条漫刻意设计的上下留白节奏，且避免图片加载后高度跳变引发滚动抖动）。
   - **零重编码渲染与气泡翻译像素级对齐**：不修改磁盘缓存字节、不二次编码 JPEG/PNG，通过视口几何变换与 `ClipRect` 渲染有效内容区，并同步变换 `ReaderTranslationOverlayPainter` 叠层坐标；长按保存原图仍保留完整画质。

---

## 2. 整体架构与模块边界

采用「**纯函数逻辑跨页编排器 + GPU 缩略图边缘检测缓存 + 统一几何裁切视口**」三层解耦设计：

| 模块 | 文件路径 | 职责边界 |
| --- | --- | --- |
| 设置模型与持久化 | `lib/data/local/settings_store.dart` | 新增 `DualPageMode { single, auto, dual }`、`dualPageCoverAlone`（默认 `true`）、`cropBorders`（默认 `false`），随单一 `settings` JSON 自动纳入备份恢复 |
| 跨页纯函数编排器 | `lib/presentation/reader/utils/spread_layout_calculator.dart` | 输入总页数、`coverAlone`、`widePageIndices`、`chapterBoundaryStarts`，纯函数生成 `List<PageSpread>` 并提供页码定位、前后跨页步进与显示文案 |
| 边缘检测与缓存 | `lib/presentation/reader/utils/border_crop_detector.dart` | 纯像素扫描算法 `detectFromRgba` + 基于 `ImageProvider` 的 `240×320` GPU 缩略采样与有界 LRU 缓存（容量 300） |
| 几何裁切视口组件 | `lib/presentation/reader/widgets/cropped_page_viewport.dart` | 根据原图尺寸、`CropInsets`、`BoxFit` 与 `Alignment`（含双页中缝贴合对齐）对任意子组件及 AI 气泡翻译叠层做精确裁剪与坐标变换 |
| 阅读器状态与事件 | `lib/presentation/reader/bloc/reader_state.dart`, `reader_event.dart`, `reader_bloc.dart` | 持有双页/裁边状态、`isWideViewport` 与 `widePageIndices`，统一驱动进度条、页码胶囊、键盘/音量键翻页、自动翻页与双页同步触发翻译 |
| 横/纵向阅读器视图 | `lib/presentation/reader/widgets/horizontal_reader.dart`, `vertical_reader.dart`, `manga_image.dart` | 横向按 `PageSpread` 渲染单页或左右拼合双页（中缝零间隙贴合 + 整体双指/双击缩放）；纵向应用左右裁边并按裁切后宽高比计算布局高度 |
| 控制栏与全局设置 | `lib/presentation/reader/widgets/reader_controls.dart`, `lib/presentation/settings/sections/reading_section.dart`, `reader_enhancements_section.dart`, `settings_cubit.dart` | 全局默认设置开关 + 阅读器底栏会话级快捷切换入口 |

---

## 3. 核心数据结构与算法细则

### 3.1 `DualPageMode` 与持久化字段（`settings_store.dart`）

```dart
enum DualPageMode { single, auto, dual }
```

`AppSettings` 新增字段与默认值：
- `final DualPageMode dualPageMode`：默认 `DualPageMode.single`
- `final bool dualPageCoverAlone`：默认 `true`
- `final bool cropBorders`：默认 `false`

JSON 序列化键名分别为 `'dualPageMode'`（枚举 `.name`，未知值回退 `DualPageMode.single`）、`'dualPageCoverAlone'`（缺省 `true`）、`'cropBorders'`（缺省 `false`）。由于复用 `BackupService.storageKeys` 已登记的 `'settings'` 键，备份导出与导入自动兼容。

### 3.2 跨页编排器（`SpreadLayoutCalculator`）

```dart
class PageSpread extends Equatable {
  /// 按自然阅读顺序排列的页索引，长度为 1（[p]）或 2（[p, p + 1]）。
  final List<int> pages;

  int get firstPage => pages.first;
  int get lastPage => pages.last;
  bool get isDual => pages.length == 2;
  bool containsPage(int page) => pages.contains(page);

  /// 视觉左/右槽位页索引：
  /// - LTR: 左 = pages[0], 右 = pages[1]
  /// - RTL: 左 = pages[1], 右 = pages[0]
  int leftPage(ReadingDirection direction) =>
      direction == ReadingDirection.rtl && isDual ? pages[1] : pages[0];
  int rightPage(ReadingDirection direction) =>
      direction == ReadingDirection.rtl && isDual ? pages[0] : pages[1];

  /// 页码展示标签（1-based）：单页返回 "5"，双页返回 "4-5"
  String get label =>
      isDual ? '${firstPage + 1}-${lastPage + 1}' : '${firstPage + 1}';
}
```

**贪心分组规则 `SpreadLayoutCalculator.compute(...)`**：
- 输入：`int totalPages`、`bool enabled`、`bool coverAlone`、`Set<int> widePageIndices`（`width / height > 1.15` 的页索引集合）、`Set<int> chapterBoundaryStarts`（无缝续接章节的起始全局索引集合，如 `{0, 24, 48}`）。
- 若 `!enabled || totalPages <= 0`：退化为每页一个单页 `PageSpread([i])`（`0 <= i < totalPages`）。
- 否则从 `i = 0` 循环至 `totalPages - 1`：
  1. 判断 `i` 是否为章节起始页：`isChapterStart = (i == 0) || chapterBoundaryStarts.contains(i)`。
  2. 若 `(coverAlone && isChapterStart)` 或 `widePageIndices.contains(i)` 或 `i + 1 >= totalPages`：生成单页 `PageSpread([i])`，`i += 1`。
  3. 否则检查下一页 `j = i + 1`：若 `chapterBoundaryStarts.contains(j)`（跨章节边界）或 `widePageIndices.contains(j)`（下一页本身是宽幅跨页图），当前页 `i` 无法与 `j` 拼合，生成单页 `PageSpread([i])`，`i += 1`。
  4. 否则生成双页 `PageSpread([i, i + 1])`，`i += 2`。

**导航与状态不变式**：
- `ReaderState.currentPage` **始终存储原图页索引**（当前跨页的 `firstPage` 或跳页目标页），保证阅读历史 `ReadingHistoryStore` 在横竖屏、单双页及设备间切换时 100% 兼容。
- `spreadIndexForPage(spreads, page)`：查找包含 `page` 的跨页下标（越界时 clamp 至合法范围）。
- **宽幅图动态加载锚定**：当某张图片解码完成后发现 `width / height > 1.15`，触发 `ReportPageWideStatus(pageIndex, isWide: true)`。只有当 `isWide` 与 `state.widePageIndices.contains(pageIndex)` 不一致时才更新集合（普通竖版漫画页解码完成**零状态发射、零重建**）；重算 `spreads` 后，`HorizontalReader` 自动将 `PageController` 对齐到包含当前 `state.currentPage` 的新 `spreadIndex`，杜绝跳页。
- **翻页步进与章节已读判定**：
  - 键盘/音量键/自动翻页向后翻一屏：取当前所在跨页 `sIdx`；若 `sIdx + 1 < spreads.length` 则跳至 `spreads[sIdx + 1].firstPage`，否则触发 `LoadNextChapter`。向前翻一屏：若 `sIdx - 1 >= 0` 则跳至 `spreads[sIdx - 1].firstPage`，否则触发 `LoadPreviousChapter`。
  - 进度记录与预取：跨页切换时以 `spread.firstPage` 更新 `state.currentPage`，同时用 `spread.lastPage` 判定章节末尾预取（`spread.lastPage >= state.images.length - 2`）与已读标记（确保例如仅 2 页且合并为单跨页 `[0, 1]` 的短篇一打开即正确标记已读）。
  - AI 气泡翻译：当 `state.translationEnabled == true` 且当前跨页为双页 `[p, p + 1]` 时，对 `spread.pages` 中的每一页均触发 `TranslatePageRequested`，避免右半页或左半页漏翻。

### 3.3 自动白/黑边检测与缓存（`BorderCropDetector`）

```dart
class CropInsets extends Equatable {
  final double left;
  final double top;
  final double right;
  final double bottom;

  const CropInsets({
    this.left = 0,
    this.top = 0,
    this.right = 0,
    this.bottom = 0,
  });

  static const CropInsets zero = CropInsets();
  bool get isZero => left == 0 && top == 0 && right == 0 && bottom == 0;

  CropInsets forLayout(LayoutMode mode) => mode == LayoutMode.vertical
      ? CropInsets(left: left, right: right)
      : this;

  Rect croppedSourceRect(Size imageSize) => Rect.fromLTRB(
        left * imageSize.width,
        top * imageSize.height,
        (1.0 - right) * imageSize.width,
        (1.0 - bottom) * imageSize.height,
      );
}
```

**纯像素检测算法 `BorderCropDetector.detectFromRgba(Uint8List rgba, int width, int height)`**：
1. **常量约束**：
   - 单边最大裁切比例 `maxCropFraction = 0.18`（即最多裁掉 18%，防止大面积留白分镜被误裁）。
   - 近白像素判定：亮度 `lum >= 240`（`a < 16` 透明像素视同近白背景 `lum = 255`；否则 `lum = (r * 299 + g * 587 + b * 114) ~/ 1000`）。
   - 近黑像素判定：亮度 `lum <= 18` 且 `a >= 200`。
   - 最小生效阈值 `minCropFraction = 0.008`（不足 `0.8%` 归零，避免无边框彩漫产生亚像素抖动）。
2. **单边极性判定与向内扫描**（四条边相互独立，兼容「外黑内无」或「左右白边、上下无边」的图源）：
   - 取该边最外侧第 0 行/列像素统计近白占比与近黑占比（忽略首尾各 `2%` 角落噪点）：
     - 若近白像素占比 `>= 0.94`，锁定该边极性为 `white`；
     - 若近黑像素占比 `>= 0.94`，锁定该边极性为 `black`；
     - 否则该边裁切量为 `0.0`。
   - 从外向内逐行/逐列扫描至 `(dimension * maxCropFraction).floor()`：
     - 对 `white` 极性：要求该行/列 `lum >= 240` 的像素占比 `>= 0.96`，且深色墨迹像素（`lum < 200`）占比 `<= 0.01`；一旦不满足立即停止（保护分镜外框细黑线与角落页码）。
     - 对 `black` 极性：要求该行/列 `lum <= 18` 的像素占比 `>= 0.96`，且亮色像素（`lum > 55`）占比 `<= 0.01`；一旦不满足立即停止。
   - 若扫描得到的裁切行数 `count > 2`，回退保留 `1` 个缩略图像素的安全呼吸边距（`count - 1`），确保漫画框线不被贴边削断。
   - 归一化比例 `fraction = count / dimension`，若 `< minCropFraction` 则置 `0.0`，否则 clamp 至 `[0.0, maxCropFraction]`。

**GPU 缩略采样与 LRU 缓存（`BorderCropCache`）**：
- 缓存键：`'$sourceId|$mangaId|$chapterId|$imageIndex|${image.url.hashCode}'`，最大容量 `300` 条（LRU 淘汰）。
- 采样流程：当 `cropBorders == true` 且缓存未命中时，监听已加载的 `ImageProvider`（或 JMC/Wu55 解扰后的 `ui.Image`）解码结果，通过 `ui.PictureRecorder` + `Canvas.drawImageRect` 在 GPU 侧直接缩绘至最高 `240 × 320` 的小尺寸 `ui.Image`，调用 `toByteData(format: ui.ImageByteFormat.rawRgba)` 取得约 `300 KB` 临时字节后立即 `dispose()` 缩略图与 `Picture`，执行 `detectFromRgba` 写入缓存。
- 异常与平台降级：Web 端未启用 CORS 代理时的跨站 `<img>`（`HtmlElementView`）无法读取像素，以及任何解码异常场景，静默返回 `CropInsets.zero`。

### 3.4 零重编码几何裁切与双页中缝对齐（`CroppedPageViewport` & `HorizontalReader`）

给定原图尺寸 `imageSize = (W, H)`、当前布局生效的 `CropInsets c = rawCrop.forLayout(layoutMode)`、槽位尺寸 `slotSize`、缩放模式 `fit` 与对齐方式 `alignment`：

1. **横向模式（单页与双页通用）**：
   - 原图可见子矩形 `srcRect = c.croppedSourceRect(imageSize)`，`croppedSize = srcRect.size`。
   - 计算目标落位矩形：
     - `fitted = applyBoxFit(fit, croppedSize, slotSize)`
     - `destRect = alignment.inscribe(fitted.destination, Offset.zero & slotSize)`
   - 屏幕缩放比：`sx = destRect.width / croppedSize.width`，`sy = destRect.height / croppedSize.height`。
   - 在 `ClipRect`（裁剪至 `destRect`）内，将完整原图组件与 `ReaderTranslationOverlayPainter` 同尺寸设为 `(W * sx, H * sy)`，并统一平移至 `(destRect.left - srcRect.left * sx, destRect.top - srcRect.top * sy)`。
   - **双页中缝无缝贴合**：双页并排的左右两个 `Expanded` 半屏槽位之间间距为 `0`；左半屏槽位固定使用 `Alignment.centerRight`，右半屏槽位固定使用 `Alignment.centerLeft`（单页或独占宽幅跨页图使用 `Alignment.center`）。两张页面裁除内侧白边后在屏幕正中严丝合缝拼成完整跨页！
2. **横向手势容器统一**：
   - 当处于单页且 `!cropBorders && !_isJmcContent` 时，保留原有 `ExtendedImageGesturePageView.builder` 零回归路径。
   - 当启用双页（`state.isDualPageActive`）、开启裁边（`state.cropBorders`）或为 JMC 内容时，统一使用 `PageView.builder` + 提炼后的通用 `ZoomableReaderPage`（`InteractiveViewer` `1.0..4.0` 双指缩放 + 双击 `2.5x` 焦点放大，放大态 `scale > 1.02` 时锁定外层翻页滚动并屏蔽边缘点击翻页，支持整张双页跨页一体缩放平移）。
   - 双页下左右两个 `MangaImage` 各自保留独立的 `onLongPress` 保存相册弹窗能力，用户长按左页存左页、长按右页存右页。
3. **纵向条漫模式（`VerticalReader`）**：
   - 仅取左右裁边 `c = rawCrop.forLayout(LayoutMode.vertical)`（`top = 0, bottom = 0`），有效宽度比例 `fw = 1.0 - c.left - c.right`。
   - 视口宽度为 `Vw` 时，裁边并撑满宽度后的显示高度为 `Vh = Vw * (H / (W * fw))`；通过 `SizedBox(width: Vw, height: Vh)` + `ClipRect` 将宽度为 `Vw / fw` 的原图与气泡翻译叠层水平左移 `-c.left * (Vw / fw)`。
   - 为避免滚动回跳：优先从 `BorderCropCache` 同步命中已有裁切值；首次异步检出非零裁边时仅对当前视口及下方页面平滑更新 `_itemHeights`。

---

## 4. UI 交互入口设计

1. **全局设置页**：
   - `ReadingSection`（`lib/presentation/settings/sections/reading_section.dart`）：
     - 新增「双页模式」选择项（`SegmentedButton<DualPageMode>` 或 `ListTile` 弹窗）：`单页` / `自动（宽屏）` / `双页`。
     - 当选择 `自动` 或 `双页` 时，显示子开关「首页单独成页（封面模式）」（默认开启）。
   - `ReaderEnhancementsSection`（`lib/presentation/settings/sections/reader_enhancements_section.dart`）：
     - 新增 `SwitchListTile`：「自动裁切白边/黑边」（副标题：「横向裁切四周使双页中缝贴合，条漫仅裁切左右黑/白边」）。
2. **阅读器内快捷控制栏（`ReaderControls` 底栏）**：
   - 页码与进度条：双页激活且当前为双页跨页时显示 `4-5 / 24`（右下角常驻页码胶囊同步显示 `4-5 / 24`）；`Slider` 仍以 `1..totalPages` 拖动，松手或滑动时定位至包含目标页的跨页。
   - 横向模式下在底栏工具行提供：
     - **双页切换按钮**：循环切换 `单页 → 自动 → 双页`（带清晰图标与 Tooltip 文案）。
     - **封面偏移按钮**（仅当前 `isDualPageActive == true` 时显示）：一键切换 `dualPageCoverAlone`（「封面单页」/「封面并排」），用于立即修复扫图版缺少扉页导致的跨页左右错位。
   - 横/纵向皆提供**裁边快捷开关图标按钮**（高亮表示当前已开启裁边），方便针对个别特殊彩漫即时开关。

---

## 5. 测试与验收标准

1. **纯函数与算法单元测试**：
   - `test/presentation/reader/utils/spread_layout_calculator_test.dart`：覆盖单页退化、`coverAlone` 奇偶配对、宽幅图（`ratio > 1.15`）独占前/中/后位置、跨 `ChapterBoundary` 绝不混排、LTR/RTL 左右槽位映射、前后跨页步进与页码文案。
   - `test/presentation/reader/utils/border_crop_detector_test.dart`：用合成 RGBA 像素矩阵测试四边白边、四边黑边、不对称单侧边框、超过 `18%` 大留白截断保护、含细黑框线/角落页码的防误裁停止、无边框彩图返回 `CropInsets.zero`、纵向模式 `forLayout(LayoutMode.vertical)` 仅保留左右裁边，以及 `BorderCropCache` LRU 命中与淘汰。
2. **BLoC 状态与事件测试**：
   - `test/presentation/reader/bloc/reader_bloc_dual_page_test.dart`：验证从 `SettingsStore` 加载 `dualPageMode`/`dualPageCoverAlone`/`cropBorders`、`UpdateReaderViewport` 宽窄屏阈值切换、`ReportPageWideStatus` 幂等不重复 emit、`AutoPageTick` 按跨页步进不卡死、双页下 `TranslateChapterToggled` / `PageChanged` 同时触发左右两页翻译、2 页单跨篇打开即标记已读。
3. **组件与交互 Widget 测试**：
   - `test/presentation/reader/widgets/cropped_page_viewport_test.dart`：验证单页居中裁边、双页左槽 `centerRight` / 右槽 `centerLeft` 中缝零间隙对齐、AI 气泡翻译叠层在裁边后的对齐变换。
   - `test/presentation/reader/widgets/horizontal_reader_dual_page_test.dart`：验证双页同时渲染两张图片、LTR 与 RTL 左右顺序翻转、封面单页切换重排、键盘方向键按跨页翻页及末跨页触发下一话。
   - 设置页与 `SettingsStore` 序列化往返单测更新。
4. **全量门禁**：
   - `flutter analyze` 0 issue，全量 `flutter test` 100% 通过，`graphify update .` 刷新图谱。
