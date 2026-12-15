import 'package:flutter_test/flutter_test.dart';

import 'package:comic_reader/data/sources/hongguo_manga.dart';

void main() {
  late HongguoManga source;

  setUp(() {
    source = HongguoManga();
  });

  test('metadata uses a stable independent source id', () {
    expect(source.id, 'hongguo');
    expect(source.name, '红果漫画');
    expect(source.shortName, '红果');
  });

  test('category request uses 24-item paging', () {
    final first = source.prepareDiscoveryFetch(1, {'category_id': '784'});
    final second = source.prepareDiscoveryFetch(2, {'category_id': '784'});

    expect(first.url, 'https://reading.snssdk.com/reading/bookapi/bookmall/cell/change/v1/');
    expect(first.queryParameters?['category_id'], '784');
    expect(first.queryParameters?['limit'], 24);
    expect(first.queryParameters?['offset'], 0);
    expect(second.queryParameters?['offset'], 24);
  });

  test('ranking request uses verified algo_type 159', () {
    final config = source.prepareDiscoveryFetch(1, {'category_id': '159'});

    expect(config.queryParameters?['algo_type'], 159);
    expect(config.queryParameters?['cell_name'], '排行榜');
  });

  test('parseDiscovery filters comic genre and deduplicates ids', () {
    final result = source.parseDiscovery({
      'code': 0,
      'data': {
        'cell_view': {
          'picture_data': [
            {
              'book_List': [
                {
                  'book_id': '7012224788982664228',
                  'book_name': '都市漫画',
                  'genre_type': 110,
                  'cover_url': 'https://example.com/cover.jpg',
                  'author': '作者',
                },
                {
                  'book_id': '7012224788982664228',
                  'book_name': '重复漫画',
                  'genre_type': 110,
                },
                {
                  'book_id': '3',
                  'book_name': '小说',
                  'genre_type': 0,
                },
              ],
            },
          ],
        },
      },
    });

    expect(result, hasLength(1));
    expect(result.first.id, '7012224788982664228');
    expect(result.first.sourceId, 'hongguo');
    expect(result.first.title, '都市漫画');
  });

  test('search remains explicitly disabled by returning no results', () {
    expect(source.parseSearch({'code': 0, 'data': {}}), isEmpty);
  });

  test('parseDiscovery accepts newer book_data response shape', () {
    final result = source.parseDiscovery({
      'code': 0,
      'data': {
        'cell_view': {
          'book_data': [
            {
              'book_id': '7012224788982664228',
              'book_name': '榜单漫画',
              'genre_type': 110,
              'cover_url': 'https://example.com/book.jpg',
            },
          ],
        },
      },
    });

    expect(result, hasLength(1));
    expect(result.first.title, '榜单漫画');
  });

  test('chapter list uses the directory endpoint', () {
    final config =
        source.prepareChapterListFetch('7012224788982664228', 1);
    expect(config, isNotNull);
    expect(
      config!.url,
      'https://reading.snssdk.com/reading/bookapi/directory/all_items/v/',
    );
    expect(config.queryParameters?['directory_source'], '0');
  });

  test('parseChapterList reads item_data_list', () {
    final result = source.parseChapterList({
      'code': 0,
      'data': {
        'item_data_list': [
          {'item_id': '7012259784548155917', 'title': '第一话'},
          {'item_id': '7012259785173107214', 'title': '第二话'},
        ],
      },
    }, '7012224788982664228');

    expect(result.chapters, hasLength(2));
    expect(result.chapters.first.id, '7012259784548155917');
    expect(result.chapters.first.title, '第一话');
  });

  test('detail does not expose incomplete chapter anchors as a full list', () {
    final detail = source.parseMangaInfo({
      'code': 0,
      'data': {
        'book_id': '7012224788982664228',
        'book_name': '妙手狂医',
        'cover_url': 'https://example.com/cover.jpg',
        'abstract': '简介',
        'author': '作者',
        'first_chapter_item_id': '7012259784548155917',
        'second_chapter_item_id': '7012259784548155918',
        'last_chapter_item_id': '7012259784548155999',
        'first_chapter_title': '第一章',
        'last_chapter_title': '最终章',
      },
    }, '7012224788982664228');

    expect(detail.title, '妙手狂医');
    expect(detail.chapters, isEmpty);
  });

  test('chapter directory errors are not presented as an empty list', () {
    expect(
      () => source.parseChapterList({'code': 101104}, '123'),
      throwsFormatException,
    );
    expect(
      () => source.parseChapterList({'code': 0, 'data': {}}, '123'),
      throwsFormatException,
    );
  });
}
