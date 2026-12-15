import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/remote/http_client.dart';
import 'package:comic_reader/data/repositories/fetch_pipeline.dart';
import 'package:comic_reader/data/sources/pica_comic.dart';

class MockHttpClient extends Mock implements HttpClient {}

DioException _unauthorized(FetchConfig c) {
  final options = RequestOptions(path: c.url);
  return DioException(
    requestOptions: options,
    response: Response(requestOptions: options, statusCode: 401),
    type: DioExceptionType.badResponse,
  );
}

void main() {
  late MockHttpClient http;
  late PicaComic source;

  setUpAll(() => registerFallbackValue(const FetchConfig(url: '')));

  setUp(() {
    http = MockHttpClient();
    source = PicaComic()..syncExtraData({'token': 'expired'});
  });

  FetchConfig build() =>
      source.prepareDiscoveryFetch(1, const {'type': 'random'});

  test('401 时重新登录并用新 token 重试', () async {
    when(() => http.execute(any())).thenAnswer((inv) async {
      final c = inv.positionalArguments.first as FetchConfig;
      if (c.headers?['Authorization'] != 'fresh') throw _unauthorized(c);
      return Response(requestOptions: RequestOptions(path: c.url), statusCode: 200);
    });
    var relogins = 0;
    final pipeline = FetchPipeline(http, reauthenticate: (s) async {
      relogins++;
      s.invalidateSession();
      s.syncExtraData({'token': 'fresh'});
      return true;
    });

    final res = await pipeline.executeWithFallback(
        pipeline.mergeHeaders(build(), source), source, build);

    expect(res.statusCode, 200);
    expect(relogins, 1);
  });

  test('重新登录失败时抛出原 401', () async {
    when(() => http.execute(any()))
        .thenAnswer((inv) async => throw _unauthorized(
            inv.positionalArguments.first as FetchConfig));
    final pipeline = FetchPipeline(http, reauthenticate: (_) async => false);

    await expectLater(
      pipeline.executeWithFallback(
          pipeline.mergeHeaders(build(), source), source, build),
      throwsA(isA<DioException>()
          .having((e) => e.response?.statusCode, 'status', 401)),
    );
    verify(() => http.execute(any())).called(1);
  });

  test('invalidateSession 清掉 token', () {
    expect(source.isAuthenticated, isTrue);
    source.invalidateSession();
    expect(source.isAuthenticated, isFalse);
  });
}
