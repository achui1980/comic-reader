import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';
import 'package:wasm_run/wasm_run.dart';

/// Loads hanabimanga.com's official `/reader.wasm` module and invokes its
/// `unscramble` export to reverse the site's page-shuffling obfuscation.
///
/// This deliberately does NOT run the site's own reader page/React
/// component (which would trigger its canvas export DRM). Instead it loads
/// the same publicly-served WASM binary directly and drives it with our own
/// wasm-bindgen-compatible glue code.
class HanabiWasmUnscrambler {
  static const String _wasmUrl = 'https://web.hanabimanga.com/reader.wasm';

  WasmInstance? _instance;
  WasmMemory? _memory;
  WasmFunction? _unscrambleFn;
  WasmFunction? _allocFn;
  WasmFunction? _deallocFn;
  WasmFunction? _addStackFn;
  static bool _libSetUp = false;

  /// 进行中的加载任务。并发调用 [ensureLoaded] 时共用同一个 Future，
  /// 避免每路各自下载 + 编译一次 WASM 并泄漏多余实例。失败时清空以便重试。
  Future<void>? _loading;

  static const String _cacheFileName = 'hanabi_reader.wasm';
  static const int _maxDownloadAttempts = 3;

  /// Loads and instantiates the WASM module if not already loaded.
  /// Pass [wasmBytesOverride] (e.g. in tests) to skip the network download
  /// and use pre-fetched bytes instead.
  Future<void> ensureLoaded({Uint8List? wasmBytesOverride}) {
    if (_instance != null) return Future.value();
    final pending = _loading;
    if (pending != null) return pending;
    final future = _load(wasmBytesOverride);
    _loading = future;
    future.catchError((Object _) {
      if (identical(_loading, future)) _loading = null;
    });
    return future;
  }

  Future<void> _load(Uint8List? wasmBytesOverride) async {
    if (!_libSetUp) {
      await WasmRunLibrary.setUp(isFlutter: true, loadAsset: rootBundle.load);
      _libSetUp = true;
    }

    final bytes = wasmBytesOverride ?? await _loadWasmBytes();

    final module = await compileWasmModule(
      bytes,
      config: const ModuleConfig(
        wasmi: ModuleConfigWasmi(),
        wasmtime: ModuleConfigWasmtime(),
      ),
    );

    final builder = module.builder(wasiConfig: null);
    builder.addImport(
      './xfmanga_wasm_bg.js',
      '__wbg_Error_2e59b1b37a9a34c3',
      WasmFunction(
        (int msgPtr, int msgLen) => 0,
        params: [ValueTy.i32, ValueTy.i32],
        results: [ValueTy.i32],
      ),
    );
    builder.addImport(
      './xfmanga_wasm_bg.js',
      '__wbg___wbindgen_throw_81fc77679af83bc6',
      WasmFunction.voidReturn(
        (int msgPtr, int msgLen) {
          throw Exception('hanabi wasm unscramble threw an internal error');
        },
        params: [ValueTy.i32, ValueTy.i32],
      ),
    );

    final instance = await builder.build();

    final memory = instance.getMemory('memory');
    final unscrambleFn = instance.getFunction('unscramble');
    final allocFn = instance.getFunction('__wbindgen_export');
    final deallocFn = instance.getFunction('__wbindgen_export2');
    final addStackFn = instance.getFunction('__wbindgen_add_to_stack_pointer');

    if (memory == null ||
        unscrambleFn == null ||
        allocFn == null ||
        deallocFn == null ||
        addStackFn == null) {
      throw Exception('hanabi reader.wasm is missing expected exports');
    }

    _instance = instance;
    _memory = memory;
    _unscrambleFn = unscrambleFn;
    _allocFn = allocFn;
    _deallocFn = deallocFn;
    _addStackFn = addStackFn;
  }

  /// 优先读磁盘缓存；缓存不存在或损坏时再联网下载（带重试），成功后写回缓存。
  /// 这样冷启动不必每次重下，且下载一次后即使该域名暂时不可达也能用。
  Future<Uint8List> _loadWasmBytes() async {
    final cacheFile = await _cacheFile();
    if (cacheFile != null) {
      try {
        if (await cacheFile.exists()) {
          final cached = await cacheFile.readAsBytes();
          if (_looksLikeWasm(cached)) return cached;
          debugPrint('[hanabi-wasm] 缓存文件不是合法 wasm，重新下载');
        }
      } catch (e) {
        debugPrint('[hanabi-wasm] 读取 wasm 缓存失败: $e');
      }
    }

    final bytes = await _downloadWasm();
    if (cacheFile != null) {
      try {
        final tmp = File('${cacheFile.path}.tmp');
        await tmp.writeAsBytes(bytes, flush: true);
        await tmp.rename(cacheFile.path);
      } catch (e) {
        debugPrint('[hanabi-wasm] 写入 wasm 缓存失败: $e');
      }
    }
    return bytes;
  }

  Future<File?> _cacheFile() async {
    if (kIsWeb) return null;
    try {
      final dir = await getApplicationSupportDirectory();
      return File('${dir.path}/$_cacheFileName');
    } catch (e) {
      debugPrint('[hanabi-wasm] 获取缓存目录失败: $e');
      return null;
    }
  }

  static bool _looksLikeWasm(Uint8List bytes) =>
      bytes.length > 8 &&
      bytes[0] == 0x00 &&
      bytes[1] == 0x61 &&
      bytes[2] == 0x73 &&
      bytes[3] == 0x6d;

  Future<Uint8List> _downloadWasm() async {
    final dio = Dio(BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 30),
    ));
    Object? lastError;
    for (var attempt = 1; attempt <= _maxDownloadAttempts; attempt++) {
      try {
        final response = await dio.get<List<int>>(
          _wasmUrl,
          options: Options(responseType: ResponseType.bytes),
        );
        final data = response.data;
        if (data == null) throw Exception('reader.wasm 响应为空');
        final bytes = Uint8List.fromList(data);
        if (!_looksLikeWasm(bytes)) {
          throw Exception('reader.wasm 响应不是合法 wasm（${bytes.length} 字节）');
        }
        return bytes;
      } catch (e) {
        lastError = e;
        debugPrint('[hanabi-wasm] 下载 reader.wasm 第 $attempt 次失败: $e');
        if (attempt < _maxDownloadAttempts) {
          await Future<void>.delayed(Duration(milliseconds: 500 * attempt));
        }
      }
    }
    throw Exception('reader.wasm 下载失败: $lastError');
  }

  int _writeBytes(Uint8List bytes) {
    final ptr = _allocFn!.inner(bytes.length, 1) as int;
    _memory!.view.setRange(ptr, ptr + bytes.length, bytes);
    return ptr;
  }

  /// Unscrambles a decoded RGBA image buffer using the given ticket/nonce
  /// and grid dimensions (all sourced from the reader API's
  /// `metadata.scrambleInfo`). Returns a new RGBA buffer of the same length.
  Future<Uint8List> unscramble(
    Uint8List rgba,
    int width,
    int height,
    Uint8List ticket,
    Uint8List nonce,
    int cols,
    int rows,
  ) async {
    await ensureLoaded();

    final ticketPtr = _writeBytes(ticket);
    final noncePtr = _writeBytes(nonce);
    final imagePtr = _writeBytes(rgba);

    // NOTE: `ticketPtr`/`noncePtr`/`imagePtr` are deliberately NOT freed
    // here. The `unscramble` Rust export takes these three buffers by
    // value (reconstructing owned `Vec<u8>`s via the standard
    // wasm-bindgen `Vec<u8>`-param convention), so the WASM module already
    // frees them itself (via Rust's `Drop`) before returning. Verified
    // empirically: calling `__wbindgen_export2`/dealloc on any one of
    // these three pointers after this call returns immediately traps with
    // "wasm trap: unreachable" (Rust's panic-on-double-free, since
    // panic=abort compiles to `unreachable` on the wasm target) -- even on
    // the very first call, not just on repeated calls. Only `resultPtr`
    // below is caller-owned (a fresh `Vec<u8>` the Rust side allocates and
    // hands back to us) and must be freed by us, which the existing code
    // already does.
    final retPtr = _addStackFn!.inner(-16) as int;

    _unscrambleFn!.inner(
      retPtr,
      ticketPtr,
      ticket.length,
      noncePtr,
      nonce.length,
      imagePtr,
      rgba.length,
      width,
      height,
      cols,
      rows,
    );

    final retView = ByteData.sublistView(_memory!.view, retPtr, retPtr + 16);
    final resultPtr = retView.getInt32(0, Endian.little);
    final resultLen = retView.getInt32(4, Endian.little);
    final hasError = retView.getInt32(12, Endian.little);

    _addStackFn!.inner(16);

    if (hasError != 0) {
      throw Exception('hanabi wasm unscramble reported an error');
    }

    final decrypted = Uint8List.fromList(
      _memory!.view.sublist(resultPtr, resultPtr + resultLen),
    );

    _deallocFn!.inner(resultPtr, resultLen, 1);

    return decrypted;
  }
}
