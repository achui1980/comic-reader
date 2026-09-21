# 非 http URI 兼容与备份漏项 — 设计文档

日期：2026-09-20
基线 commit：`00e69ec`
范围代号：S2（拆分自「A 已有半成品/坏掉的功能 + B 对标 mihon 的书架缺口」，三个子项目 S2 → S3 → S1 的第一个）

## 1. 问题陈述

`getChapter` / `getChapterStream` 返回的 `ChapterImage.url` 有四种形态，但下游两条消费路径只认 http：

| 形态 | 产出位置 |
|---|---|
| `http(s)://…` | 绝大多数源 |
| `data:<mime>;base64,…` | `wu55_chapter_decryptor.dart:46-47`；`hanabi_chapter_decryptor.dart:165`（web 或缺 identity 时） |
| `file:///…` | `hanabi_chapter_decryptor.dart:93`（缓存命中）与 `:157`（刚落盘） |
| `''` | `chapter_image_pipeline.dart:548`（E-Hentai 流式占位符，仅 `getChapterStream`） |

两条坏掉的路径：

- **`chapter_cache_service.dart:467-474`**：`downloadChapter` 把 `ImageProxy.url(images[i].url)` 直接丢给 `_dio.get`。对 `data:` / `file://` 无分支。
- **`save_image.dart:26-32`**：`saveImageToGallery` 用局部 new 的 `Dio()` 打 `url`，无任何非 http 分支。

另有一项独立的备份漏项：**`backup_service.dart:23` 的 `_storageKeys` 缺 `reading_timeline`**（`ROADMAP.md` #23 / `docs/plans/2026-08-11-mihon-gap-improvement-plan.md` 第 1.2 节的遗留，当时列的 4 项现已补到 7 项，只剩这一项）。

### 1.1 对 `todolist.md` P1 #3/#4 的三处事实纠正

调查过程中核实了三件与 `todolist.md` 记载不同的事，它们直接决定本设计的取舍，必须在此固定：

1. **`downloadChapter` 不是裸 `Dio()`**。它是构造器注入的成员 `_dio`（`:180`、`:225-231`），有 connectTimeout 30s / receiveTimeout 60s，可被测试 mock。「裸 `Dio()`」只对 `save_image.dart:25` 成立。它也**已有并发控制**：`_maxConcurrentImagesPerChapter = 4`（`:177`）+ `_maxImageRetries = 2`（`:178`），锁步批调度在 `:517-528`。

2. **花火的章节下载在 native 上大概率并不「每页 failed」**。`injection.dart:217` 给 `MangaRepositoryImpl` 注入了 `ChapterCacheService`，`HanabiChapterDecryptor:140-148` 在解密时已经把 PNG 写进缓存，key `(sourceId, mangaId, chapterId, imageIndex)` 与 `downloadChapter` 使用的 key 完全相同。因此 `downloadChapter` 的「跳过已存在」分支（`:443-462`）会在 `.png` 上命中并报成功。**花火的下载实际是靠 `getChapter` 的副作用完成的**，`downloadChapter` 只是补写 manifest。

3. **真正 100% 坏的是 wu55**。`wu55_chapter_decryptor.dart` 完全不落盘，返回纯 `data:` URI，`downloadChapter` 无文件可跳过，必然把 `data:…` 丢给 `_dio.get`。

长按保存则是**花火 + wu55 双双 100% 失败**（花火 native 产出 `file://`，wu55 产出 `data:`）。

### 1.2 一项 `todolist.md` 未记录的更严重隐患

`hanabi_chapter_decryptor.dart:167-170` 在解密异常时返回**原始 CDN url 且 `scrambleType` 仍为 `hanabi`**。后果链：`downloadChapter` 看到一个正常的 http URL → 成功下载乱码 webp → `saveImage(..., scrambleType: hanabi)` → **永久落盘**。离线渲染路径 `manga_image.dart:306-339` 只对 `jmc` 做重排，对 `hanabi` 无任何恢复手段（WASM 解扰需 ticket/nonce/cols/rows，这些不进 manifest）。且「跳过已存在」会让重新下载也直接跳过 —— **除非手动清缓存，不可自愈**。

这是本设计五项改动里唯一的**静默数据污染**。`todolist.md` #9 只记录了渲染期症状（「解密失败静默返回乱码图」），没有推导出落盘后果。

## 2. 范围

本设计包含 5 项改动：

1. 提取 `lib/core/utils/image_uri.dart`
2. `downloadChapter` 加非 http 分支
3. `save_image.dart` 加非 http 分支
4. `reading_timeline` 补进 `backup_service._storageKeys`
5. 两个相邻修正：① 长按保存优先用已命中的本地缓存路径；② 花火解密失败时不落盘

## 3. 第一节：新模块 `lib/core/utils/image_uri.dart`

### 3.1 职责与约束

职责严格限定为 **URI 形态的分类与纯字符串/字节变换**。约束：**零 `dart:io`、零网络、零 async、零状态**。

两个具体后果证成这个约束：

- **能在 web 下编译**。`ChapterCacheService` 直接 `import 'dart:io'` 靠每个方法开头的 `if (kIsWeb)` 早退来实现 no-op，这个做法不能照搬到 `core/`。
- **能用纯单元测试全覆盖、不需 mock 任何东西**。这正是 `save_image.dart` 目前零测试覆盖的破解方式。

### 3.2 API 面（6 个）

| 成员 | 收敛掉的重复 |
|---|---|
| `enum ImageUriKind { http, data, file, empty }` | 新增。目前判形态是散落的 `startsWith('file://')` / `startsWith('data:')` / `isEmpty` 字符串比较 |
| `ImageUriKind classifyImageUri(String url)` | 同上 |
| `Uint8List decodeDataUri(String url)` | 收敛 3 处手写 base64 解码：`manga_image.dart:235-241`、`manga_image_loader.dart:55-60`、`image_response_decoder.dart:16-20`（后者是 bytes 输入的变体） |
| `String filePathFromUri(String url)` | 收敛 2 处 `Uri.parse(url).toFilePath()`：`manga_image.dart:349`、`manga_image_loader.dart:45` |
| `String encodeDataUri(Uint8List bytes, String mimeType)` | 收敛 2 处编码：`wu55_chapter_decryptor.dart:46-47`、`hanabi_chapter_decryptor.dart:165` |
| `String? mimeTypeFromDataUri(String url)` | 新增。专为修 `save_image.dart:42` 的 bug：`url.contains('.png')` 对 `data:image/png;base64,…` 判定为 false（串里没有 `.png` 字面量），会把 PNG 存成 `.jpg` 扩展名 |

`decodeDataUri` 沿用现有语义：`indexOf(',')` 定位，无逗号抛 `FormatException`。

### 3.3 明确不放进来的两样

- **文件读取**。`file://` 分支要读盘，但需 `dart:io`，会破掉 web 安全性。所以本模块只回答「这是个 file URI，路径是 X」，`File(X).readAsBytes()` 由调用方做（`downloadChapter` 与 `save_image` 都已在 `dart:io` 环境）。
- **identity 缓存**。`manga_image.dart:63-82` 按 String 实例缓存 `_dataUriBytes` 的优化必须保留（它解决的是多 MB 串重复 `base64Decode` 导致的闪屏 + 60% CPU，见 commit `7ec7d70`），但它绑 widget state 生命周期，属 presentation 层关注点，不下移。替换时只把内层那几行 `base64Decode` 换成 `decodeDataUri` 调用，缓存壳原样不动。

### 3.4 不改 `image_response_decoder.dart`

其 `decodeImageResponseBytes(Uint8List, ...)` 的语义是「HTTP 响应体里恰好装着一段 base64 文本」，输入是字节不是 URL，与本模块处理的「url 字段本身是 data URI」是不同的事，强行合并会把两个语义捣在一起。其 `hasImageSignature` / `isJpegBytesComplete` 继续直接复用。

## 4. 第二节：`downloadChapter` 的非 http 分支

### 4.1 插入位置

**在 `downloadOne(i)` 内部，「跳过已存在」检查（`:443-462`）之后、`while(true)` 重试循环之前。**

顺序不能反：如 1.1 第 2 点所述，花火 native 场景下 skip 分支命中 `.png` 是花火下载目前实际能成功的机制，不动它。

随之而来的后果必须如实标注：**`file://` 分支在花火主流程里几乎永不触发**。真正触发场景只有两个 —— 用户中途改了 `customDownloadDirectory`（`_cachePath` 每次现读，`:243`），或将来有别的源产出 `file://`。它是正确性兜底，不是热路径。

### 4.2 四种 kind 的行为

| `classifyImageUri` | 行为 |
|---|---|
| `http` | 原样进入现有 `while(true)` 循环，**一行不改** |
| `data` | `decodeDataUri(url)` → `saveImage(..., contentType: mimeTypeFromDataUri(url), scrambleType: images[i].scrambleType, scrambleId: images[i].scrambleId)` → `completed++` → return |
| `file` | `filePathFromUri(url)` → 若源路径已位于本章目标目录内（`_chapterDir` 前缀比对，不比对扩展名，因为源文件扩展名由写入时的 `contentType` 决定、不一定等于本次推导值）则只 `_writeManifestEntry` + `completed++`；否则 `File(src).copy(dest)` 后同样写 manifest，`dest` 扩展名沿用源文件扩展名 |
| `empty` | 直接计入 `failedImageIndexes` |

`empty` 不静默成功的理由：E-Hentai 占位符只存在于 `getChapterStream`，而 `download_manager` 走的是 `getChapter`（静默丢弃语义），出现即上游 bug。

### 4.3 `scrambleType` 必须原样透传

**不能硬写 `none`。** 写 `none` 会永久污染 manifest，离线渲染时 `resolveScrambleFromManifest` 读回 `none` → 不重排 → 乱序图。wu55 的 `data:` URI 里装的仍是切片乱序的 JPEG（`wu55_chapter_decryptor.dart:51` 在 `needsUnscramble` 时返回的 `scrambleType` 仍是 `wu55`），像素重排推迟到渲染期。这与 `manga_image_loader.dart:72-83` 的长注释是同一个结论，两处语义必须保持一致。

### 4.4 不调用的两个函数

**不调 `decodeImageResponseBytes`，也不调 `applySourceImageTransform`。** 两者的语义都是「把 image HTTP response 变成 bytes」（`source_image_transform.dart:9-13` 的文档注释明确如此自我定位）。非 http 分支拿到的字节不是 HTTP 响应体。参考实现 `manga_image_loader.dart:33-86` 的两个非 http 分支同样都不调这两个函数。

### 4.5 异常必须在分支内 catch

这是本节唯一的**新增**风险控制点，不是可选项。

`decodeDataUri` 抛 `FormatException`，`File.copy` 抛 `FileSystemException`，两者都不是 `DioException` → 穿透 `downloadOne` 的 `on DioException catch`（`:503`）→ 穿透 `downloadChapter:529` → 冒泡到 `download_manager.dart:314 catch (e)` → **整章 `failed`** 而非逐图 `partiallyFailed`。

两个分支都要 `try/catch (e)` → `failedImageIndexes.add(i)` + `_log.warning`。

### 4.6 不动的三样 + cancelToken

不动：重试循环（非 http 无网络可重试）、`_maxConcurrentImagesPerChapter = 4` 的锁步批、`ImageProxy.url()`（非 http 分支不该调它；web 已在 `:423` 早退）。

`cancelToken`：非 http 分支无 dio 调用，在分支入口加一次 `if (cancelToken?.isCancelled ?? false) return;`。

## 5. 第三节：`save_image.dart` 与其调用点

### 5.1 `file://` 分支必须与 `file.delete()` 严格隔离

**这是整个 S2 里唯一可能造成用户数据丢失的改动点。**

`save_image.dart:47` 现有的 `await file.delete();` 是给 temp 文件用的。`file://` 指向的是用户的离线缓存文件；若复用这个尾部，会删掉缓存，且异常被 `:49-51` 的 `catch (_) { return false; }` 吞掉，用户只看到「保存失败」而缓存已经没了。

做法：**`file://` 分支拷贝到 temp 后再 `Gal.putImage`，delete 只作用于 temp。**

不选「直接 `Gal.putImage(srcPath)` 零拷贝」。代价是一次几 MB 文件拷贝（毫秒级），换来 delete 作用域在代码结构上就不可能触及缓存目录。零拷贝方案还额外依赖一个不确定前提 —— `Gal.putImage` 是否接受扩展名与内容不符的文件，而缓存里确实存在这种文件（`manga_image_loader.dart` 的 `data:` 分支落盘时未传 `contentType`，扩展名走默认 `.jpg`）。

### 5.2 扩展名策略

| kind | 扩展名来源 |
|---|---|
| `data` | `mimeTypeFromDataUri(url)` |
| `file` | 沿用源文件扩展名 |
| `http` | 保留现有 `url.contains('.png') ? 'png' : 'jpg'`，**不动** |

### 5.3 非 http 分支不使用三个 HTTP 语义参数

`headers` / `responseEncoding` / `sourceId` 都是 HTTP 响应语义的参数，非 http 分支不使用它们。函数签名不变。

### 5.4 相邻修正①：调用点优先用 `_localPath`

`manga_image.dart:214` 目前传 `widget.image.url`，即使本地缓存文件已存在（`_localPath != null`，渲染走的是磁盘），保存仍会去打网络。

改成 `_localPath != null ? Uri.file(_localPath!).toString() : widget.image.url`。

包成 `Uri.file(...)` 而非裸路径，是为了不破坏第一节定的 4-kind 模型（`ImageUriKind` 里没有「裸路径」这一类），直接落到 `file` 分支复用同一条代码路径。

**收益仅是省一次网络 + 让离线状态下也能保存**，不改变正确性（jmc 本地缓存文件本身就是乱序的）。

### 5.5 加日志

给 `save_image.dart` 加 `_log.warning`。理由：本设计给这个零测试、唯一入口在 UI 长按、`catch (_)` 吞掉一切异常的函数新增三条分支，每条有各自的失败模式（`FormatException`、`FileSystemException`、`Gal` 拒绝非常规扩展名），没有日志等于新增三个不可诊断的失败路径。`logging` 已是项目依赖，`_log.warning` 模式在 `chapter_cache_service` 里就有。

返回值语义一行不改。这算第三个相邻修正。

## 6. 第四节：备份漏项与花火落盘污染

### 6.1 `reading_timeline` 补进备份

`backup_service.dart:23` 的 `_storageKeys` 加第 8 项 `'reading_timeline'`。两个前提刚好成立：

- 存储 shape 是 `{'items': [...]}`（`reading_history_store.dart:141-145`），天然满足 `importData` 的 `data[key] is Map<String, dynamic>` 校验（`:90-94`）。
- 导入是逐 key 全量覆盖（`LocalStorage.write` 覆写整个文件），不需 merge。

注意 `reading_history`（已在列表里）与 `reading_timeline` 是同一个 store 里两套完全独立的数据（`:54` vs `:55`）：前者是 per-manga 进度 + 已读章节集合，后者是最近 200 条时间线。

至此 `ROADMAP.md` #23 / mihon-gap 1.2 的备份 key 缺口关闭。

> **实施后补记（评审 I-1）**：上面这句在实施当时并不成立。全仓 LocalStorage key 共 **11** 个，本设计只补到 8 个，第 11 项 `ai_config`（`lib/core/ai/ai_config.dart:148`）既不在包含列表也不在排除列表里，属于漏项。它已在后续修复中补进 `storageKeys`：`AiConfig.toJson()` 只序列化 `enabled`/`provider`/`baseUrl`/`model`，API key 走 SecureStore 的独立 key `ai_api_key`，因此它是纯非密配置，与 `reading_timeline` 同性质。同时新增 `BackupService.intentionallyExcludedKeys`，把「故意排除」从注释里的口头承诺变成可测的代码事实。**这句话现在才成立。**

mihon-gap 计划里的「导入后孤儿清理」（剔除 favorites 里指向不存在 category 的 `categoryIds`）**不在本设计范围**，留给 WebDAV 那一摊。

`ROADMAP.md:135` 写的「补 categories/auth/download_tasks/reading_timeline」与 mihon-gap 计划「明确不加 auth 和 download_tasks」互相矛盾，`:137` 的注解已裁定以 mihon-gap 计划为准，本设计遵循该裁定：**不加 `auth`（含凭据）与 `download_tasks`（本机瞬时状态）**。

### 6.2 相邻修正②：花火解密失败时不落盘

问题链见 1.2 节。

**修法：不碰 `ScrambleType` 枚举**（加值会波及 manifest 序列化与 `resolveScrambleFromManifest` 的字符串匹配，且会让 `ScrambleType.rm5` 这个死值更难看），改在 `ChapterImage` 上加一个 `bool decryptFailed`，默认 `false`。

- `hanabi_chapter_decryptor.dart:167-170` 的异常分支置 `true`，**保留返回原 url 的行为**（渲染期降级显示乱码图，与现状一致，不引入新的空白页行为）。
- `downloadChapter` 在 URI 分类**之前**先看这个标志，为 `true` 则直接计入 `failedImageIndexes` 并 return，一个字节不落盘 —— 重试时会真的重试。

该字段是 data 层内部信号：不进 manifest、不进备份、不影响渲染分支。

## 7. 第五节：测试策略

### 7.1 核心断言：`_storageKeys` 完备性

`_storageKeys` 从 2026-08-11 漏 `reading_timeline` 至今，不是没人注意，是**现有测试结构上不可能发现**：`backup_service_test.dart:31-37` 只断言「这 7 个 key 存在」，加第 8 项仍然绿；`:63-71` 的 null 省略循环同理。

因此：把 `_storageKeys` 暴露成可测常量，用 `unorderedEquals` 断言它**恰好等于**预期集合。这是唯一一条防未来回归的断言，其余测试都只验证本次改动。

> **实施后补记（评审 I-2）**：`unorderedEquals` 这个方案本身也不够 —— 它断言的是「`storageKeys` 恰好等于**另一份硬编码列表**」，结构上依然抓不住「新加了一个 store 却忘了加进备份」，而那正是 `reading_timeline` 漏半年、`ai_config` 漏到评审才被发现的成因（两份列表一起改，测试照绿）。已改成**扫描式**：测试去扫 `lib/data/local` + `lib/core/ai` 下的 key 常量声明（`static const _key = '…'` / `_storeKey` / `_timelineKey`，跳过名字里含 `Secure` 的 SecureStore key），断言每个扫到的 key 要么在 `storageKeys`、要么在 `intentionallyExcludedKeys`，失败信息直接指出是哪个 key 在哪一行没表态；并反向断言扫描能看到所有已声明的 key，防止扫描规则过时后门禁静默失效。

### 7.2 各目标

| 目标 | 形态 | 关键点 |
|---|---|---|
| `image_uri.dart` | 新建纯单测，零 mock | 这是把逻辑提到 `core/` 的全部回报。6 个 API 逐个覆盖边界：`data:` 无逗号抛 `FormatException`；`mimeTypeFromDataUri('data:image/png;base64,…')` → `image/png`（正是 `save_image.dart:42` 的 bug 所在）；`classifyImageUri('')` → `empty` |
| `chapter_cache_service_test.dart` | 在现有 `with mocked Dio` group 内加用例 | 必须 `verifyNever(() => mockDio.get(any(), ...))`。断言「没打网络」比断言「成功了」更重要 —— `data:` 走到 dio 也可能凑巧被包装成 `DioException` 而只是计入 failed，看起来像正常失败 |
| `save_image.dart` | 新建测试文件（目前零覆盖） | 唯一硬约束：`file://` 分支跑完后**源文件必须仍然存在**，直接对应 5.1 节那个唯一可能丢用户数据的点 |
| `backup_service_test.dart` | 改 `:31-37` 与 `:63-71` 两处硬编码列表 + 加 7.1 的完备性断言 | 见上 |
| `hanabi_chapter_decryptor_test.dart` | 加一个用例 | 断言解密失败时 `decryptFailed == true`，且**缓存目录里没有新文件** |

测试手法沿用现有基线：mocktail + `ChapterCacheService(dio: mockDio)` 构造器注入 + `when(() => mockDio.options).thenReturn(BaseOptions())` + `FakePathProviderPlatform`。

### 7.3 `save_image.dart` 的可测性障碍（不在本设计修）

它是顶层函数 + 内部局部 new `Dio()` + 直接调 `Gal.putImage`。`Gal` 是 platform channel，`Dio()` 不可注入 → **http 路径单测测不了**。改它等于把函数重构成类，超出本设计范围。

但**非 http 两条新分支不碰 dio 也不需要真相册**，给 `Gal` 挂 mock method channel 即可跑完整流程。结果：新增代码可测，旧的不可测部分原样，覆盖率从 0 变成「新分支全覆盖」。

### 7.4 两处明确不测

1. **wu55 端到端下载**。`wu55_chapter_decryptor.dart` 零单测，补它需 mock `HttpClient` 喂两个 AES 分片 fixture —— 那是给 wu55 补测试，不是给本设计补。本设计只需保证 `downloadChapter` 收到 `data:` URI 时行为正确，用例可直接手写 `data:` URI。
2. **真机验证**。见 8.4。

## 8. 已知局限

以下十一项是本设计有意不解决的，逐条说明为什么这不构成回归。8.1–8.4 是设计阶段就识别到的；8.5–8.11 是实施完成后的整支代码评审补记（评审结论见下，其中 8.8 对评审原始表述做了事实纠正）。

### 8.1 jmc / wu55 长按保存仍得到切片乱序图

wu55 的 `data:` URI 里装的是切片乱序的 JPEG，jmc 下载的原始 http 图本身就是乱序的，像素重排都发生在渲染期（`Wu55MemoryImage` → `JmcUnscramblePainter`）。而 `saveImageToGallery` 的签名里没有 `scrambleType` 参数，拿不到重排所需信息。

**这不是本设计引入的回归 —— jmc 现在就是这个行为。** 把 URI 取字节修好之后，jmc/wu55 存出的仍是乱序图。

要真正修它得把渲染期的 jmc/wu55 重排抽成纯字节变换（需碰 `dart:ui` 图像合成），工作量翻倍，属独立项。

### 8.2 `file://` 分支在花火主流程几乎永不触发

见 4.1。它是正确性兜底，不是热路径。不要因为「花火下载修好了」就认为这个分支被验证过。

### 8.3 wu55 四路并发 base64Decode 的内存峰值

`downloadChapter` 的锁步批并发是 4，wu55 场景下意味着同时持有 4 份完整图片字节 + 4 份 base64 字符串。本设计不动 `_maxConcurrentImagesPerChapter`（`todolist.md` #12 建议移动端从 4 降到 2，属独立项）。

### 8.4 真机未验证

花火从未在真机上跑过（`todolist.md` 明确记录），wu55 的 `data:` 路径同理。单测能证明「给 `data:` 会落盘」，不能证明「手机上花火下载好了」。这是**验收缺口**，不假装测试覆盖。

### 8.5 非 http 分支的写盘失败不可重试

`chapter_cache_service.dart` 的 `data` / `file` 两条新分支没有重试循环：`saveImage` 或 `File.copy` 抛 `FileSystemException`（磁盘满、权限不足、外部存储被拔出）时**一次即判 failed**，而 http 路径有 `_maxImageRetries = 2`（共 3 次尝试）。

对 `decodeDataUri` 的 `FormatException` **不重试是对的** —— 同一个 `data:` 字符串再解 100 次还是同样失败，那是确定性失败，重试只是浪费时间。少掉重试的是**瞬时性**的写盘失败：磁盘一时写满、权限一时被系统收回，http 路径会再试两次、非 http 分支不会。

代价有限（用户手动重下即可，`failedImageIndexes` 会正确上报），但这是 http 与非 http 两条路径之间一处真实的健壮性不对称。要修需把重试循环按「异常是否瞬时」分类抽出来，属独立项。

### 8.6 花火解扰参数缺失时**故意**不打 `decryptFailed`

`hanabi_chapter_decryptor.dart:76-78` 的参数缺失返回点（`hanabiTicket` / `hanabiNonce` / `hanabiCols` / `hanabiRows` 任一为 null）直接 `return chapterImage`，**不置 `decryptFailed`**。这与 `:127` / `:148` / `:183` 三个真·失败点的处理不同，是刻意的。

理由：参数缺失意味着**根本没进入解扰流程**，无法确知那张图的字节是否乱码。这种情形最可能的成因是上游 parse 回归（`hanabi_manga.dart` 没解析出 ticket/nonce 却仍把 `scrambleType` 标成 `hanabi`），此时图很可能是正常可用的；若在这里标 failed，会把一批可用的图直接拒掉，把一个「元数据解析退化」放大成「整章下载失败」。

正确修法是修上游 —— 让 `hanabi_manga.dart` 在拿不到解扰参数时就不要标 `ScrambleType.hanabi`，属另一个任务。

**后果**：参数缺失路径下的花火图仍会落盘乱码 webp。本设计只关闭了「解扰流程跑了但失败」这一类，不关闭「压根没跑」这一类。

### 8.7 Windows 路径分隔符与 `file` 分支的自拷贝风险

`_chapterDir` 用 `/` 拼接路径，而 `Uri.toFilePath()` 在 Windows 上返回 `\` 分隔的路径。于是 `file` 分支里的 `srcPath.startsWith('$dir/')` 在 Windows 上**必然为 false**（一边混着 `/`、一边全是 `\`），即使源文件确实就在目标章节目录里也判成「在目录外」→ 走到 `copy('$dir/$baseName$ext')` → Windows 容忍 `/` 作分隔符 → 目标路径解析出来**可能就是源文件自己** → `File.copy` 把文件拷到自身（sharing violation，或最坏情况下先截断再读、把文件清成 0 字节）。

实际不可达：skip-existing 循环同样用混合分隔符拼路径、Windows 同样容忍 `/`，所以它会**先**命中并 `return`，永远走不到 `file` 分支。但这条「不可达」的成立条件是源文件扩展名落在扩展名白名单内 —— 白名单之外的扩展名会让 skip-existing 也失配（见 8.8 与 I-3 的修复）。

记录它是因为真实代价比「多做一次多余拷贝」严重得多，而不是因为它今天会发生。

### 8.8 `file` 分支「只补 manifest 不拷贝」那条路径在生产不可达，且现有测试并不真的覆盖它

`srcPath` 落在 `$dir/` 内，意味着源文件名就是 `$dir/0000.<ext>` —— 而那正是 skip-existing 循环要找的文件名，它必先命中并 `return`。所以这条 `if (!srcPath.startsWith(...))` 为 false 的分支在生产里走不到。

需要纠正评审的原始表述（「零测试覆盖」）：`test/data/local/chapter_cache_service_test.dart:212` 有一个名为「`file://` URI 源文件已在目标章节目录内时只补 manifest，不拷贝」的用例，所以并非没人写过测试。但那个用例构造的前提（先 `saveImage` 造出 `0000.png`，再拿 `getImageFile` 的返回值包成 `file://`）恰好也满足 skip-existing 的命中条件，于是它**实际走的是 skip-existing 路径**，断言（completedImages==1 / 没打网络 / 字节未变）在两条路径下都成立，区分不开。

结论：这条分支**事实上**没有有效覆盖，且测试之所以覆盖不到，与生产之所以到不了是同一个原因。它是纯正确性兜底。

### 8.9 缓存命中导流进 `file` 分支后，`.webp` / `.gif` 扩展名首次暴露给 `Gal.putImage`

改动前，长按存图恒定走 http 分支，扩展名由 `url.contains('.png') ? 'png' : 'jpg'` 决定 —— 也就是永远只交付 `.jpg` 或 `.png` 给 `Gal`。改动后（`manga_image.dart` 优先用 `_localPath` 包成 `file://`），缓存命中时扩展名取自缓存文件名，而缓存文件名的扩展名由 `_extensionFromContentType` 决定，会产出 `.webp` / `.gif`。

两种可能：若 `Gal` 对这两种格式更严格，用户会看到一个**本次改动新引入**的「保存失败」（且只在缓存命中时出现，不命中时仍走 http 分支恒为 jpg/png，症状因此看着很随机）；若 `Gal` 接受，新行为其实比旧的更正确 —— 扩展名终于对得上字节内容。

**需真机验证**，单测给 `Gal` 挂的是 mock method channel，恒定接受，测不出这件事。

### 8.10 `manga_image.dart` 与 `Wu55ChapterDecryptor.decrypt()` 零测试覆盖

全仓 `test/` 下没有任何测试 `import` `manga_image.dart`（有测试的是它旁边的 `manga_image_loader.dart`）。本设计对 `manga_image.dart` 的三处改动 —— 长按存图优先用 `_localPath`、`data:` 解码改调 `decodeDataUri`、`file://` 路径转换改调 `filePathFromUri` —— 全部只靠静态核验，没有任何自动化断言守着。

`Wu55ChapterDecryptor` 同理：它只在 `chapter_image_pipeline_hanabi_test.dart:85` / `:182` 被 `new` 出来当 `ChapterImagePipeline` 的构造参数，那两个用例喂的都是 hanabi 图，`decrypt()` 一次都没被调到。而 wu55 正是本设计 `data:` 分支的主要生产者。

（7.4 已把「给 `wu55_chapter_decryptor.dart` 补单测」排除在范围外，这里补记的是**后果**：`data:` 分支的上游至今没有测试保证它产出的是什么。）

### 8.11 只阻止新的乱码图落盘，不治愈存量污染

`decryptFailed` 检查的位置在 skip-existing **之后**（4.1 节强制的顺序，对新下载是正确的 —— 花火 native 场景下 `getChapter` 的解密副作用已经把 PNG 写进同一路径，那是花火下载目前唯一能成功的机制）。

代价：旧版本已经落盘的乱码 webp 仍会被 skip-existing 命中、补上 manifest、`completed++`、报成功。本设计**没有**迁移路径、没有清理路径、也没有任何检测手段能把「已在盘上的乱码图」认出来（判定所需的 ticket/nonce/cols/rows 不进 manifest）。受影响用户只能手动清缓存。

这是 1.2 节那条隐患的一半：新污染止住了，存量污染留着。

## 9. 明确不在范围

- mihon-gap 计划的「导入后孤儿清理」（见 6.1）
- 把渲染期 jmc/wu55 重排抽成纯字节变换（见 8.1）
- 把 `save_image.dart` 重构成可注入的类（见 7.3）
- 给 `wu55_chapter_decryptor.dart` 补单测（见 7.4）
- 调整 `_maxConcurrentImagesPerChapter`（见 8.3）
- 清理 `ScrambleType.rm5` 死枚举值

## 10. 改动文件清单

| 文件 | 改动 |
|---|---|
| `lib/core/utils/image_uri.dart` | **新建**。6 个 API |
| `lib/data/local/chapter_cache_service.dart` | `downloadOne` 加非 http 分支 |
| `lib/core/utils/save_image.dart` | 加非 http 分支 + 扩展名策略 + 日志 |
| `lib/presentation/reader/widgets/manga_image.dart` | `:214` 优先用 `_localPath`；`data:` 解码内层换成 `decodeDataUri`（缓存壳不动） |
| `lib/presentation/reader/widgets/manga_image_loader.dart` | 两处手写解码/路径转换换成 `image_uri.dart` 的调用 |
| `lib/domain/entities/chapter.dart` | `ChapterImage` 加 `bool decryptFailed = false` |
| `lib/data/repositories/hanabi_chapter_decryptor.dart` | 异常分支置 `decryptFailed: true`；`:165` 编码换成 `encodeDataUri` |
| `lib/data/repositories/wu55_chapter_decryptor.dart` | `:46-47` 编码换成 `encodeDataUri` |
| `lib/data/local/backup_service.dart` | `_storageKeys` 加 `reading_timeline` 并暴露为可测常量 |
| `test/core/utils/image_uri_test.dart` | **新建** |
| `test/core/utils/save_image_test.dart` | **新建** |
| `test/data/local/chapter_cache_service_test.dart` | 加非 http 用例 |
| `test/data/local/backup_service_test.dart` | 改两处硬编码列表 + 加完备性断言 |
| `test/data/repositories/hanabi_chapter_decryptor_test.dart` | 加 `decryptFailed` 用例 |
