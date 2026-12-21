import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:comic_reader/data/local/chapter_scramble_manifest.dart';
import 'package:comic_reader/domain/entities/entities.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp(
      'chapter_scramble_manifest_test_',
    );
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('scrambleManifestFileName & isManifestFileName', () {
    test('identifies .manifest.json paths and ignores image files', () {
      expect(scrambleManifestFileName, '.manifest.json');
      expect(isManifestFileName('.manifest.json'), isTrue);
      expect(isManifestFileName('/a/b/c/.manifest.json'), isTrue);
      expect(isManifestFileName('/a/b/c/0000.jpg'), isFalse);
      expect(isManifestFileName('/a/b/c/not.manifest.json'), isFalse);
    });
  });

  group('resolveScrambleFromManifest', () {
    const original = ChapterImage(
      url: 'https://example.invalid/0.jpg',
      scrambleType: ScrambleType.none,
      headers: {'Referer': 'https://example.invalid'},
      wu55BookId: 12,
      wu55PageNumber: 3,
    );

    test('returns identical original when manifest is null or missing index', () {
      expect(resolveScrambleFromManifest(original, null, 0), same(original));
      expect(
        resolveScrambleFromManifest(
          original,
          const {
            '0001': {'scrambleType': 'jmc', 'scrambleId': 220980},
          },
          0,
        ),
        same(original),
      );
      expect(
        resolveScrambleFromManifest(original, const {'0000': 'invalid'}, 0),
        same(original),
      );
    });

    test('applies scrambleType and scrambleId while preserving other fields', () {
      final resolved = resolveScrambleFromManifest(
        original,
        const {
          '0007': {'scrambleType': 'jmc', 'scrambleId': 268850},
        },
        7,
      );

      expect(resolved.scrambleType, ScrambleType.jmc);
      expect(resolved.scrambleId, 268850);
      expect(resolved.url, original.url);
      expect(resolved.headers, original.headers);
      expect(resolved.responseEncoding, original.responseEncoding);
      expect(resolved.wu55BookId, original.wu55BookId);
      expect(resolved.wu55PageNumber, original.wu55PageNumber);
    });

    test('clears scrambleId when manifest entry omits it', () {
      const originalWithId = ChapterImage(
        url: 'https://example.invalid/0.jpg',
        scrambleType: ScrambleType.jmc,
        scrambleId: 220980,
      );
      final resolved = resolveScrambleFromManifest(
        originalWithId,
        const {
          '0000': {'scrambleType': 'none'},
        },
        0,
      );

      expect(resolved.scrambleType, ScrambleType.none);
      expect(resolved.scrambleId, isNull);
    });

    test('falls back to original image when scrambleType is unrecognized', () {
      const originalJmc = ChapterImage(
        url: 'https://example.invalid/0.jpg',
        scrambleType: ScrambleType.jmc,
        scrambleId: 220980,
      );
      final resolved = resolveScrambleFromManifest(
        originalJmc,
        const {
          '0000': {'scrambleType': 'future_unknown_type', 'scrambleId': 111},
        },
        0,
      );

      expect(resolved, same(originalJmc));
    });
  });

  group('ChapterScrambleManifestStore', () {
    test('returns null when manifest file does not exist and caches negative lookup', () async {
      var diskReads = 0;
      final store = ChapterScrambleManifestStore(
        readFileAsString: (file) async {
          diskReads++;
          return file.readAsString();
        },
      );
      final dir = '${tempDir.path}/ch_empty';
      await Directory(dir).create(recursive: true);

      expect(await store.readManifest(dir), isNull);
      expect(await store.readManifest(dir), isNull);
      expect(diskReads, 0);
    });

    test('serializes concurrent writeEntry calls without dropping entries', () async {
      final store = ChapterScrambleManifestStore();
      final dir = '${tempDir.path}/ch_concurrent';
      await Directory(dir).create(recursive: true);

      await Future.wait([
        for (var i = 0; i < 10; i++)
          store.writeEntry(
            dir,
            i,
            i.isEven ? ScrambleType.jmc : ScrambleType.none,
            i.isEven ? 220980 + i : null,
          ),
      ]);

      final cached = await store.readManifest(dir);
      expect(cached, isNotNull);
      expect(() => cached!['9999'] = {}, throwsUnsupportedError);

      final onDisk =
          jsonDecode(
                await File('$dir/$scrambleManifestFileName').readAsString(),
              )
              as Map<String, dynamic>;

      for (var i = 0; i < 10; i++) {
        final key = i.toString().padLeft(4, '0');
        expect(cached![key], isNotNull);
        expect(onDisk[key], isNotNull);
        if (i.isEven) {
          expect(cached[key]['scrambleType'], 'jmc');
          expect(cached[key]['scrambleId'], 220980 + i);
        } else {
          expect(cached[key]['scrambleType'], 'none');
          expect((cached[key] as Map).containsKey('scrambleId'), isFalse);
        }
      }
    });

    test('deduplicates concurrent cold readManifest calls via single-flight', () async {
      final dir = '${tempDir.path}/ch_singleflight';
      await Directory(dir).create(recursive: true);
      await File('$dir/$scrambleManifestFileName').writeAsString(
        jsonEncode({
          '0000': {'scrambleType': 'wu55'},
        }),
      );

      var diskReads = 0;
      final gate = Completer<void>();
      final store = ChapterScrambleManifestStore(
        readFileAsString: (file) async {
          diskReads++;
          await gate.future;
          return file.readAsString();
        },
      );

      final futures = List.generate(5, (_) => store.readManifest(dir));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(diskReads, 1);

      gate.complete();
      final results = await Future.wait(futures);
      expect(diskReads, 1);
      for (final manifest in results) {
        expect(manifest?['0000']?['scrambleType'], 'wu55');
      }

      // Subsequent read hits memory cache without reading disk again.
      final warm = await store.readManifest(dir);
      expect(warm?['0000']?['scrambleType'], 'wu55');
      expect(diskReads, 1);
    });

    test('readManifest awaits in-flight writeEntry on the same directory', () async {
      final dir = '${tempDir.path}/ch_read_after_write';
      await Directory(dir).create(recursive: true);
      await File('$dir/$scrambleManifestFileName').writeAsString(
        jsonEncode({
          '0000': {'scrambleType': 'none'},
        }),
      );

      final writeReadGate = Completer<void>();
      final store = ChapterScrambleManifestStore(
        readFileAsString: (file) async {
          await writeReadGate.future;
          return file.readAsString();
        },
      );

      final writeFuture = store.writeEntry(dir, 1, ScrambleType.jmc, 300000);
      final readFuture = store.readManifest(dir);

      writeReadGate.complete();
      await writeFuture;
      final manifest = await readFuture;

      expect(manifest?['0000']?['scrambleType'], 'none');
      expect(manifest?['0001']?['scrambleType'], 'jmc');
      expect(manifest?['0001']?['scrambleId'], 300000);
    });

    test('recovers gracefully from corrupt manifest on read and write', () async {
      final dir = '${tempDir.path}/ch_corrupt';
      await Directory(dir).create(recursive: true);
      final file = File('$dir/$scrambleManifestFileName');
      await file.writeAsString('{not valid json');

      final store = ChapterScrambleManifestStore();
      expect(await store.readManifest(dir), isNull);

      store.evict(dir);
      await store.writeEntry(dir, 0, ScrambleType.hanabi, null);
      final recovered = await store.readManifest(dir);
      expect(recovered?['0000']?['scrambleType'], 'hanabi');
    });

    test('enforces LRU maxCacheEntries and supports evict/clear', () async {
      var diskReads = 0;
      final store = ChapterScrambleManifestStore(
        maxCacheEntries: 2,
        readFileAsString: (file) async {
          diskReads++;
          return file.readAsString();
        },
      );

      final dirs = <String>[];
      for (var i = 0; i < 3; i++) {
        final d = '${tempDir.path}/ch_lru_$i';
        await Directory(d).create(recursive: true);
        await File('$d/$scrambleManifestFileName').writeAsString(
          jsonEncode({
            '0000': {'scrambleType': 'none'},
          }),
        );
        dirs.add(d);
      }

      await store.readManifest(dirs[0]); // cache: [0]
      await store.readManifest(dirs[1]); // cache: [0, 1]
      await store.readManifest(dirs[0]); // refresh 0 -> cache: [1, 0]
      await store.readManifest(dirs[2]); // evicts 1 -> cache: [0, 2]
      expect(diskReads, 3);

      // dirs[0] is still cached; dirs[1] was evicted so re-reads disk.
      await store.readManifest(dirs[0]);
      expect(diskReads, 3);
      await store.readManifest(dirs[1]);
      expect(diskReads, 4);

      store.clear();
      await store.readManifest(dirs[0]);
      expect(diskReads, 5);
    });
  });
}
