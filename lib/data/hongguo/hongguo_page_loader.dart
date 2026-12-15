import 'dart:async';

/// 以最多 [concurrency] 个并发加载 [count] 页，按页序累积输出已就绪的前缀。
Stream<List<T>> loadPagesInOrder<T>({
  required int count,
  required Future<T> Function(int index) load,
  int concurrency = 4,
}) async* {
  final futures = List<Future<T>?>.filled(count, null);
  var next = 0;
  void startNext() {
    if (next < count) {
      final index = next++;
      futures[index] = load(index);
      // 防止尚未 await 的失败被当作未处理异常。
      futures[index]!.ignore();
    }
  }

  for (var i = 0; i < concurrency; i++) {
    startNext();
  }
  final results = <T>[];
  for (var index = 0; index < count; index++) {
    results.add(await futures[index]!);
    startNext();
    yield List.unmodifiable(results);
  }
}
