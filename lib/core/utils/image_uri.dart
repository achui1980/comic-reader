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
