import 'dart:convert';
import 'dart:io';

import 'package:comic_reader/data/repositories/hanabi_wasm_unscrambler.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

class _FailingAssetBundle extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async {
    throw StateError('Simulated unavailable asset: $key');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const expectedUnscrambledHash =
      '410f8598a95efb975e3ce55f441b6fee551a6b9d049fedf8464e3eebb3cd29d3';

  test('unscramble decrypts a real scrambled page using the real reader.wasm', () async {
    final wasmBytes = await File('test/fixtures/hanabi/reader.wasm').readAsBytes();
    final scrambledBytes =
        await File('test/fixtures/hanabi/scrambled_page001.webp').readAsBytes();

    final decoded = img.decodeImage(scrambledBytes)!;
    expect(decoded.width, 960);
    expect(decoded.height, 1372);
    final rgba = decoded.getBytes(order: img.ChannelOrder.rgba);

    final scrambledHash = sha256.convert(rgba).toString();
    expect(
      scrambledHash,
      'caa1d38c4b13cf9e2bc11f4e2e8988de03b3ddada0b931c7ba6b12c82744c456',
    );

    final ticket = base64Decode('Qi7trobdcZGeZuodLH1829AVM+00eSykQq83KThsKIM=');
    final nonce = base64Decode('ZkfsVQTteF2Ab4Ha');

    final unscrambler = HanabiWasmUnscrambler(wasmBytes: wasmBytes);
    await unscrambler.ensureLoaded();
    final result = await unscrambler.unscramble(
      rgba,
      decoded.width,
      decoded.height,
      ticket,
      nonce,
      4,
      4,
    );

    expect(result.length, 5268480);
    final resultHash = sha256.convert(result).toString();
    expect(resultHash, expectedUnscrambledHash);
  });

  test(
    'unscramble can be called repeatedly on the same instance without '
    'corrupting results (regression guard for input-buffer dealloc)',
    () async {
      final wasmBytes = await File('test/fixtures/hanabi/reader.wasm').readAsBytes();
      final scrambledBytes =
          await File('test/fixtures/hanabi/scrambled_page001.webp').readAsBytes();

      final decoded = img.decodeImage(scrambledBytes)!;
      final rgba = decoded.getBytes(order: img.ChannelOrder.rgba);

      final ticket = base64Decode('Qi7trobdcZGeZuodLH1829AVM+00eSykQq83KThsKIM=');
      final nonce = base64Decode('ZkfsVQTteF2Ab4Ha');

      final unscrambler = HanabiWasmUnscrambler();
      await unscrambler.ensureLoaded(wasmBytesOverride: wasmBytes);

      for (var i = 0; i < 3; i++) {
        final result = await unscrambler.unscramble(
          Uint8List.fromList(rgba),
          decoded.width,
          decoded.height,
          Uint8List.fromList(ticket),
          Uint8List.fromList(nonce),
          4,
          4,
        );
        expect(result.length, 5268480, reason: 'call #$i result length');
        final hash = sha256.convert(result).toString();
        expect(hash, expectedUnscrambledHash, reason: 'call #$i result hash');
      }
    },
  );

  test(
    'ensureLoaded loads bundled assets/wasm/hanabi_reader.wasm offline without network or overrides',
    () async {
      final scrambledBytes =
          await File('test/fixtures/hanabi/scrambled_page001.webp').readAsBytes();
      final decoded = img.decodeImage(scrambledBytes)!;
      final rgba = decoded.getBytes(order: img.ChannelOrder.rgba);
      final ticket = base64Decode('Qi7trobdcZGeZuodLH1829AVM+00eSykQq83KThsKIM=');
      final nonce = base64Decode('ZkfsVQTteF2Ab4Ha');

      var fallbackCalled = false;
      final unscrambler = HanabiWasmUnscrambler(
        fallbackLoader: () async {
          fallbackCalled = true;
          throw StateError('fallbackLoader should not be called when asset exists');
        },
      );

      await unscrambler.ensureLoaded();
      expect(fallbackCalled, isFalse);

      final result = await unscrambler.unscramble(
        rgba,
        decoded.width,
        decoded.height,
        ticket,
        nonce,
        4,
        4,
      );
      expect(sha256.convert(result).toString(), expectedUnscrambledHash);
    },
  );

  test(
    'ensureLoaded coalesces concurrent calls into a single load and resets _loading on failure for retry',
    () async {
      final wasmBytes = await File('test/fixtures/hanabi/reader.wasm').readAsBytes();

      var loaderAttempts = 0;
      var shouldFail = true;
      final unscrambler = HanabiWasmUnscrambler(
        assetBundle: _FailingAssetBundle(),
        fallbackLoader: () async {
          loaderAttempts++;
          await Future<void>.delayed(const Duration(milliseconds: 25));
          if (shouldFail) {
            throw StateError('transient download failure');
          }
          return wasmBytes;
        },
      );

      // Concurrent failing calls share the same in-flight Future (1 attempt) and clear _loading afterwards.
      await expectLater(
        Future.wait([
          unscrambler.ensureLoaded(),
          unscrambler.ensureLoaded(),
          unscrambler.ensureLoaded(),
        ]),
        throwsStateError,
      );
      expect(loaderAttempts, 1);

      // Subsequent retry succeeds and concurrent callers still share 1 compilation.
      shouldFail = false;
      await Future.wait([
        unscrambler.ensureLoaded(),
        unscrambler.ensureLoaded(),
        unscrambler.ensureLoaded(),
        unscrambler.ensureLoaded(),
      ]);
      expect(loaderAttempts, 2);
    },
  );
}
