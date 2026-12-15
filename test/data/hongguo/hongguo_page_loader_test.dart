import 'dart:async';

import 'package:comic_reader/data/hongguo/hongguo_page_loader.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('loads pages concurrently but emits them in order', () async {
    final completers = List.generate(4, (_) => Completer<int>());
    var active = 0;
    var maxActive = 0;
    final stream = loadPagesInOrder<int>(
      count: 4,
      concurrency: 3,
      load: (index) async {
        active++;
        if (active > maxActive) maxActive = active;
        try {
          return await completers[index].future;
        } finally {
          active--;
        }
      },
    );
    final emitted = <List<int>>[];
    final done = stream.forEach(emitted.add);
    await Future<void>.delayed(Duration.zero);
    expect(maxActive, 3);
    completers[2].complete(2);
    completers[1].complete(1);
    await Future<void>.delayed(Duration.zero);
    expect(emitted, isEmpty);
    completers[0].complete(0);
    completers[3].complete(3);
    await done;
    expect(emitted.last, [0, 1, 2, 3]);
    expect(maxActive, lessThanOrEqualTo(3));
  });

  test('propagates load errors', () async {
    final stream = loadPagesInOrder<int>(
      count: 2,
      concurrency: 2,
      load: (index) async =>
          index == 1 ? throw const FormatException('bad') : index,
    );
    await expectLater(stream.drain<void>(), throwsFormatException);
  });
}
