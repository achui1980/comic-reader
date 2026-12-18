import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show AssetBundle, ByteData, rootBundle;
import 'package:wasm_run/wasm_run.dart';

/// Loads hanabimanga.com's official `reader.wasm` module and invokes its
/// `unscramble` export to reverse the site's page-shuffling obfuscation.
///
/// By default, bytes are loaded offline from the bundled Flutter asset
/// ([bundledAssetKey]) with zero network latency and no proxy/CORS coupling.
/// When running in an environment where `ServicesBinding` / assets are not
/// available, it falls back to an injected [fallbackLoader] (wired to the
/// app's shared `HttpClient` in `ChapterImagePipeline` /
/// `HanabiChapterDecryptor`) or pre-supplied `wasmBytes`.
class HanabiWasmUnscrambler {
  static const String bundledAssetKey = 'assets/wasm/hanabi_reader.wasm';
  static const String remoteWasmUrl = 'https://web.hanabimanga.com/reader.wasm';

  final Uint8List? _initialWasmBytes;
  Future<Uint8List> Function()? _fallbackLoader;
  final AssetBundle? _assetBundle;

  WasmInstance? _instance;
  WasmMemory? _memory;
  WasmFunction? _unscrambleFn;
  WasmFunction? _allocFn;
  WasmFunction? _deallocFn;
  WasmFunction? _addStackFn;
  static bool _libSetUp = false;

  /// 进行中的加载任务。并发调用 [ensureLoaded] 时严格复用同一个 Future，
  /// 避免重复编译泄漏多余 WASM 实例；若加载抛错会清空 `_loading` 允许下次重试。
  Future<void>? _loading;

  HanabiWasmUnscrambler({
    Uint8List? wasmBytes,
    Future<Uint8List> Function()? fallbackLoader,
    AssetBundle? assetBundle,
  }) : _initialWasmBytes = wasmBytes,
       _fallbackLoader = fallbackLoader,
       _assetBundle = assetBundle;

  /// 供仓库管线在未显式传入 [fallbackLoader] 时挂载基于统一 `HttpClient` 的回退下载器。
  void attachFallbackLoader(Future<Uint8List> Function() loader) {
    _fallbackLoader ??= loader;
  }

  /// Loads and instantiates the WASM module if not already loaded.
  /// Pass [wasmBytesOverride] (e.g. in tests) to bypass asset/fallback loading.
  Future<void> ensureLoaded({Uint8List? wasmBytesOverride}) {
    if (_instance != null) return Future.value();
    final pending = _loading;
    if (pending != null) return pending;

    late final Future<void> future;
    future = _load(wasmBytesOverride).whenComplete(() {
      if (identical(_loading, future)) {
        _loading = null;
      }
    });
    _loading = future;
    return future;
  }

  AssetBundle? _resolveAssetBundle() {
    final explicit = _assetBundle;
    if (explicit != null) return explicit;
    try {
      return rootBundle;
    } catch (_) {
      return null;
    }
  }

  Future<void> _load(Uint8List? wasmBytesOverride) async {
    if (!_libSetUp) {
      final bundle = _resolveAssetBundle();
      await WasmRunLibrary.setUp(
        isFlutter: bundle != null,
        loadAsset: bundle?.load,
      );
      _libSetUp = true;
    }

    final bytes = await _resolveWasmBytes(wasmBytesOverride);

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

  Future<Uint8List> _resolveWasmBytes(Uint8List? wasmBytesOverride) async {
    final direct = wasmBytesOverride ?? _initialWasmBytes;
    if (direct != null) {
      if (!looksLikeWasm(direct)) {
        throw FormatException(
          'Provided hanabi wasm bytes have an invalid magic header (${direct.length} bytes)',
        );
      }
      return direct;
    }

    Object? assetError;
    final bundle = _resolveAssetBundle();
    if (bundle != null) {
      try {
        final ByteData data = await bundle.load(bundledAssetKey);
        final assetBytes = Uint8List.fromList(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        );
        if (looksLikeWasm(assetBytes)) {
          return assetBytes;
        }
        assetError = FormatException(
          'Bundled asset $bundledAssetKey is not a valid WASM binary (${assetBytes.length} bytes)',
        );
      } catch (e) {
        assetError = e;
        debugPrint('[hanabi-wasm] 读取内置 asset ($bundledAssetKey) 失败，尝试回退加载: $e');
      }
    }

    final fallback = _fallbackLoader;
    if (fallback != null) {
      final fallbackBytes = await fallback();
      if (!looksLikeWasm(fallbackBytes)) {
        throw FormatException(
          'Fallback loader returned invalid WASM bytes (${fallbackBytes.length} bytes)',
        );
      }
      return fallbackBytes;
    }

    throw StateError(
      'Unable to load hanabi reader.wasm from bundled asset ($bundledAssetKey)'
      '${assetError != null ? ': $assetError' : ''}, and no fallbackLoader was provided.',
    );
  }

  @visibleForTesting
  static bool looksLikeWasm(Uint8List bytes) =>
      bytes.length > 8 &&
      bytes[0] == 0x00 &&
      bytes[1] == 0x61 &&
      bytes[2] == 0x73 &&
      bytes[3] == 0x6d;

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
    // frees them itself (via Rust's `Drop`) before returning. Only `resultPtr`
    // below is caller-owned and must be freed via `_deallocFn`.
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
