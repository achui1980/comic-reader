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
/// [sourceId] 用于对下载到的原始字节施加该来源自己的 raw-bytes 变换（例如
/// 按站点解密图片）。**不传它，那些下发加密图的来源就会把密文写进相册。**
/// 只有 `http(s)://` 分支需要它 —— `data:` 与 `file://` 拿到的字节在上游
/// （`ChapterImagePipeline` / 离线缓存）已经是解密后的成品。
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
    return await saveImageBytesToGallery(bytes, ext: ext);
  } catch (e) {
    // 本函数唯一入口是阅读器长按菜单，原实现 `catch (_)` 吞掉一切、
    // 用户只看到「保存失败」且无任何可诊断信息。新增三条分支各有独立
    // 失败模式（FormatException / FileSystemException / Gal 拒收），必须留日志。
    _log.warning('Failed to save image to gallery ($kind): $e');
    return false;
  }
}

/// 将已解码/重排完成的图片字节写入临时文件并存入系统相册。
Future<bool> saveImageBytesToGallery(
  Uint8List bytes, {
  String ext = 'png',
}) async {
  if (kIsWeb) return false;
  if (bytes.isEmpty) {
    _log.warning('Refusing to save empty image bytes');
    return false;
  }

  final cleanExt = ext.startsWith('.') ? ext.substring(1) : ext;
  final effectiveExt = cleanExt.isEmpty ? 'png' : cleanExt;

  try {
    final dir = await getTemporaryDirectory();
    final file = File(
      '${dir.path}/save_${DateTime.now().millisecondsSinceEpoch}.$effectiveExt',
    );
    await file.writeAsBytes(bytes);
    try {
      await Gal.putImage(file.path);
    } finally {
      if (await file.exists()) {
        await file.delete();
      }
    }
    return true;
  } catch (e) {
    _log.warning('Failed to save image bytes to gallery: $e');
    return false;
  }
}

String _extensionFromMimeType(String? mimeType) {
  if (mimeType == null) return 'jpg';
  final lower = mimeType.toLowerCase();
  if (lower.contains('png')) return 'png';
  if (lower.contains('webp')) return 'webp';
  if (lower.contains('gif')) return 'gif';
  // wu55comic_decoder 会产出 image/avif（`_mimeTypes[4]`）。不认它就会把
  // AVIF 字节存成名叫 .jpg 的文件 —— 相册里得到一个扩展名撒谎的文件，
  // 比扩展名不常见糟得多。
  if (lower.contains('avif')) return 'avif';
  return 'jpg';
}

String _extensionFromPath(String path) {
  final dotIdx = path.lastIndexOf('.');
  final slashIdx = path.lastIndexOf('/');
  // `dotIdx < 0` 是死条件：dotIdx == -1 时 `dotIdx <= slashIdx`
  // （slashIdx >= -1）已经为真并短路，它永远不是决定项。
  if (dotIdx <= slashIdx) return 'jpg';
  return path.substring(dotIdx + 1);
}
