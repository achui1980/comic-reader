import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../data/hongguo/hongguo_chapter.dart';
import '../../data/hongguo/hongguo_client.dart';

class HongguoReaderScreen extends StatefulWidget {
  final HongguoClient? client;

  const HongguoReaderScreen({super.key, this.client});

  @override
  State<HongguoReaderScreen> createState() => _HongguoReaderScreenState();
}

class _HongguoReaderScreenState extends State<HongguoReaderScreen> {
  static const _prefetchRadius = 2;
  final _book = TextEditingController();
  final _chapterId = TextEditingController();
  final _proxy = TextEditingController(text: '127.0.0.1:2222');
  HongguoClient? _client;
  HongguoChapter? _chapter;
  Uint8List? _image;
  final _pageRequests = <int, Future<Uint8List>>{};
  int _index = 0;
  int? _retryIndex;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _book.dispose();
    _chapterId.dispose();
    _proxy.dispose();
    super.dispose();
  }

  String _message(Object error) {
    if (error is FormatException) return error.message;
    if (error is HttpException) return error.message;
    if (error is TimeoutException) return '请求超时，请重试';
    if (error is UnsupportedError) return error.message ?? '当前平台不支持';
    if (error is FileSystemException || error is ProcessException) {
      return '无法读取本机红果配置或启动签名器';
    }
    return '加载失败，请检查本机红果配置和网络后重试';
  }

  Future<void> _open() async {
    final bookId = _book.text.trim();
    final chapterId = _chapterId.text.trim();
    _pageRequests.clear();
    setState(() {
      _busy = true;
      _error = null;
      _image = null;
      _chapter = null;
      _retryIndex = null;
    });
    try {
      HongguoLocalClient.validateIds(bookId, chapterId);
      final client =
          widget.client ?? HongguoLocalClient(proxyAddress: _proxy.text.trim());
      final chapter = await client.loadChapter(bookId, chapterId);
      if (!mounted) return;
      _client = client;
      _chapter = chapter;
      await _loadPage(0);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = _message(error);
        _busy = false;
      });
    }
  }

  Future<void> _loadPage(int index) async {
    final client = _client;
    final chapter = _chapter;
    if (client == null || chapter == null) return;
    setState(() {
      _busy = true;
      _error = null;
      _retryIndex = null;
    });
    final request = _requestPage(client, chapter, index);
    try {
      final bytes = await request;
      if (!mounted) return;
      setState(() {
        _image = bytes;
        _index = index;
        _busy = false;
      });
      _pageRequests.removeWhere(
        (page, _) => (page - index).abs() > _prefetchRadius,
      );
      for (var offset = 1; offset <= _prefetchRadius; offset++) {
        for (final page in [index + offset, index - offset]) {
          if (page >= 0 && page < chapter.pages.length) {
            unawaited(_prefetchPage(client, chapter, page));
          }
        }
      }
    } catch (error) {
      if (identical(_pageRequests[index], request)) {
        _pageRequests.remove(index);
      }
      if (!mounted) return;
      setState(() {
        _error = _message(error);
        _retryIndex = index;
        _busy = false;
      });
    }
  }

  Future<Uint8List> _requestPage(
    HongguoClient client,
    HongguoChapter chapter,
    int index,
  ) => _pageRequests.putIfAbsent(
    index,
    () => Future.sync(() => client.loadPage(chapter, index)),
  );

  Future<void> _prefetchPage(
    HongguoClient client,
    HongguoChapter chapter,
    int index,
  ) async {
    final request = _requestPage(client, chapter, index);
    try {
      await request;
    } catch (error) {
      if (identical(_pageRequests[index], request)) {
        _pageRequests.remove(index);
      }
      debugPrint('红果第 ${index + 1} 页预加载失败: $error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final chapter = _chapter;
    return Scaffold(
      appBar: AppBar(title: const Text('红果漫画')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Wrap(
              spacing: 12,
              runSpacing: 12,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SizedBox(
                  width: 220,
                  child: TextField(
                    key: const Key('hongguo-book-id'),
                    controller: _book,
                    enabled: !_busy,
                    decoration: const InputDecoration(labelText: '作品 ID'),
                  ),
                ),
                SizedBox(
                  width: 220,
                  child: TextField(
                    key: const Key('hongguo-chapter-id'),
                    controller: _chapterId,
                    enabled: !_busy,
                    decoration: const InputDecoration(labelText: '章节 ID'),
                  ),
                ),
                if (widget.client == null)
                  SizedBox(
                    width: 200,
                    child: TextField(
                      controller: _proxy,
                      enabled: !_busy,
                      decoration: const InputDecoration(
                        labelText: '本机代理（留空直连）',
                      ),
                    ),
                  ),
                FilledButton(
                  onPressed: _busy ? null : _open,
                  child: const Text('打开章节'),
                ),
              ],
            ),
          ),
          const Text('仅支持已知作品和章节 ID；搜索、榜单和完整目录尚不可用。'),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          Expanded(
            child: Center(
              child: _image == null
                  ? _busy
                        ? const CircularProgressIndicator()
                        : const Text('输入 ID 后打开章节')
                  : Stack(
                      children: [
                        SingleChildScrollView(
                          child: Image.memory(
                            _image!,
                            gaplessPlayback: true,
                            errorBuilder: (_, _, _) => const Text('图片格式无效'),
                          ),
                        ),
                        if (_busy)
                          const Positioned(
                            top: 0,
                            left: 0,
                            right: 0,
                            child: LinearProgressIndicator(),
                          ),
                      ],
                    ),
            ),
          ),
          if (chapter != null)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  TextButton(
                    onPressed: !_busy && _image != null && _index > 0
                        ? () => _loadPage(_index - 1)
                        : null,
                    child: const Text('上一页'),
                  ),
                  if (_image != null)
                    Text('第 ${_index + 1} / ${chapter.pages.length} 页'),
                  if (_retryIndex != null)
                    TextButton(
                      onPressed: _busy ? null : () => _loadPage(_retryIndex!),
                      child: const Text('重试当前页'),
                    ),
                  TextButton(
                    onPressed:
                        !_busy &&
                            _image != null &&
                            _index + 1 < chapter.pages.length
                        ? () => _loadPage(_index + 1)
                        : null,
                    child: const Text('下一页'),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
