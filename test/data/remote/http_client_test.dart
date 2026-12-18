import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:comic_reader/core/models/fetch_config.dart';
import 'package:comic_reader/data/remote/http_client.dart';
import 'package:comic_reader/data/remote/webview_fetcher.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockDio extends Mock implements Dio {}

class MockWebViewFetcher extends Mock implements WebViewFetcher {}

Response<dynamic> _fakeResponse({int? statusCode = 200, dynamic data}) {
  return Response<dynamic>(
    requestOptions: RequestOptions(path: 'https://example.com'),
    statusCode: statusCode,
    data: data,
  );
}

void main() {
  setUpAll(() {
    registerFallbackValue(Duration.zero);
  });

  late MockDio mockDio;

  setUp(() {
    mockDio = MockDio();
    when(() => mockDio.options).thenReturn(BaseOptions());
    when(() => mockDio.interceptors).thenReturn(Interceptors());
  });

  void stubDioRequest({dynamic data, int? statusCode = 200}) {
    when(() => mockDio.request<dynamic>(
          any(),
          data: any(named: 'data'),
          queryParameters: any(named: 'queryParameters'),
          options: any(named: 'options'),
        )).thenAnswer((_) async => _fakeResponse(data: data, statusCode: statusCode));
  }

  group('HttpClient.execute (Dio path)', () {
    test('sends a GET request by default and returns the Dio response', () async {
      final client = HttpClient(dio: mockDio);
      stubDioRequest(data: 'ok');

      final response =
          await client.execute(const FetchConfig(url: 'https://example.com/api'));

      expect(response.data, 'ok');
      final captured = verify(() => mockDio.request<dynamic>(
            captureAny(),
            data: captureAny(named: 'data'),
            queryParameters: captureAny(named: 'queryParameters'),
            options: captureAny(named: 'options'),
          )).captured;
      expect(captured[0], 'https://example.com/api');
      final options = captured[3] as Options;
      expect(options.method, 'GET');
    });

    test('sends a POST request with the configured body', () async {
      final client = HttpClient(dio: mockDio);
      stubDioRequest();

      await client.execute(FetchConfig(
        url: 'https://example.com/api',
        method: HttpMethod.post,
        body: {'a': 1},
      ));

      final captured = verify(() => mockDio.request<dynamic>(
            captureAny(),
            data: captureAny(named: 'data'),
            queryParameters: captureAny(named: 'queryParameters'),
            options: captureAny(named: 'options'),
          )).captured;
      expect(captured[1], {'a': 1});
      final options = captured[3] as Options;
      expect(options.method, 'POST');
    });

    test('passes headers, extra, query parameters, and responseType through Options',
        () async {
      final client = HttpClient(dio: mockDio);
      stubDioRequest();

      await client.execute(FetchConfig(
        url: 'https://example.com/api',
        headers: {'X-Test': '1'},
        extra: {'foo': 'bar'},
        queryParameters: {'q': 'manga'},
        responseType: ResponseType.json,
      ));

      final captured = verify(() => mockDio.request<dynamic>(
            captureAny(),
            data: captureAny(named: 'data'),
            queryParameters: captureAny(named: 'queryParameters'),
            options: captureAny(named: 'options'),
          )).captured;
      expect(captured[2], {'q': 'manga'});
      final options = captured[3] as Options;
      expect(options.headers, {'X-Test': '1'});
      expect(options.extra, {'foo': 'bar'});
      expect(options.responseType, ResponseType.json);
    });
  });

  group('HttpClient.execute (WebView routing decision)', () {
    test('falls back to Dio when there is no WebViewFetcher', () async {
      final client = HttpClient(dio: mockDio);
      stubDioRequest();

      await client.execute(FetchConfig(
        url: 'https://example.com/api',
        extra: {'useWebViewFetch': true, 'cloudflareUrl': 'https://example.com'},
      ));

      verify(() => mockDio.request<dynamic>(
            any(),
            data: any(named: 'data'),
            queryParameters: any(named: 'queryParameters'),
            options: any(named: 'options'),
          )).called(1);
    });

    test('falls back to Dio when fetcher.isSupported is false', () async {
      final fetcher = MockWebViewFetcher();
      when(() => fetcher.isSupported).thenReturn(false);
      final client = HttpClient(dio: mockDio, webViewFetcher: fetcher);
      stubDioRequest();

      await client.execute(FetchConfig(
        url: 'https://example.com/api',
        extra: {'useWebViewFetch': true, 'cloudflareUrl': 'https://example.com'},
      ));

      verify(() => mockDio.request<dynamic>(
            any(),
            data: any(named: 'data'),
            queryParameters: any(named: 'queryParameters'),
            options: any(named: 'options'),
          )).called(1);
    });

    test('falls back to Dio when extra is missing useWebViewFetch/cloudflareUrl',
        () async {
      final fetcher = MockWebViewFetcher();
      when(() => fetcher.isSupported).thenReturn(true);
      final client = HttpClient(dio: mockDio, webViewFetcher: fetcher);
      stubDioRequest();

      // No extra at all.
      await client.execute(const FetchConfig(url: 'https://example.com/api'));
      // extra present but missing cloudflareUrl.
      await client.execute(FetchConfig(
        url: 'https://example.com/api',
        extra: {'useWebViewFetch': true},
      ));

      verify(() => mockDio.request<dynamic>(
            any(),
            data: any(named: 'data'),
            queryParameters: any(named: 'queryParameters'),
            options: any(named: 'options'),
          )).called(2);
    });
  });

  group('HttpClient.execute (WebView path)', () {
    void stubFetch(WebViewFetchResult result, MockWebViewFetcher fetcher) {
      when(() => fetcher.fetch(
            sourceId: any(named: 'sourceId'),
            cloudflareUrl: any(named: 'cloudflareUrl'),
            url: any(named: 'url'),
            method: any(named: 'method'),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            userAgent: any(named: 'userAgent'),
            binary: any(named: 'binary'),
            renderMode: any(named: 'renderMode'),
            timeout: any(named: 'timeout'),
          )).thenAnswer((_) async => result);
    }

    test('routes through the WebViewFetcher and maps a text response', () async {
      final fetcher = MockWebViewFetcher();
      when(() => fetcher.isSupported).thenReturn(true);
      stubFetch(
        const WebViewFetchResult(
          statusCode: 200,
          body: '<html>ok</html>',
          contentType: 'text/html',
        ),
        fetcher,
      );

      final client = HttpClient(dio: mockDio, webViewFetcher: fetcher);
      final response = await client.execute(FetchConfig(
        url: 'https://example.com/api?a=1',
        headers: {'User-Agent': 'test-ua'},
        extra: {
          'sourceId': 'my-source',
          'useWebViewFetch': true,
          'cloudflareUrl': 'https://example.com/cf',
        },
      ));

      expect(response.statusCode, 200);
      expect(response.data, '<html>ok</html>');

      // NOTE: mocktail's `captured` list order for many simultaneous
      // captureAny() calls in one verify() follows Dart's internal
      // Invocation.namedArguments grouping (required params first, then
      // params with a default value, then nullable params without a
      // default -- each group in declaration order) rather than the order
      // captureAny() was written. For fetch()'s signature that resolves to:
      // [sourceId, cloudflareUrl, url, method, binary, renderMode, timeout,
      //  headers, body, userAgent]. All assertions must be made from a
      // single verify() call since mocktail marks matched invocations as
      // "verified" and a second verify() on the same call finds no match.
      final captured = verify(() => fetcher.fetch(
            sourceId: captureAny(named: 'sourceId'),
            cloudflareUrl: captureAny(named: 'cloudflareUrl'),
            url: captureAny(named: 'url'),
            method: captureAny(named: 'method'),
            headers: captureAny(named: 'headers'),
            body: captureAny(named: 'body'),
            userAgent: captureAny(named: 'userAgent'),
            binary: captureAny(named: 'binary'),
            renderMode: captureAny(named: 'renderMode'),
            timeout: captureAny(named: 'timeout'),
          )).captured;
      expect(captured[0], 'my-source');
      expect(captured[1], 'https://example.com/cf');
      expect(captured[2], 'https://example.com/api?a=1');
      expect(captured[4], false, reason: 'binary'); // binary
      expect(captured[9], 'test-ua', reason: 'userAgent'); // userAgent
    });

    test('requests bytes and decodes them into Uint8List when responseType is bytes',
        () async {
      final fetcher = MockWebViewFetcher();
      when(() => fetcher.isSupported).thenReturn(true);
      stubFetch(
        const WebViewFetchResult(
          statusCode: 200,
          bytes: [1, 2, 3],
          contentType: 'image/png',
        ),
        fetcher,
      );

      final client = HttpClient(dio: mockDio, webViewFetcher: fetcher);
      final response = await client.execute(FetchConfig(
        url: 'https://example.com/img.png',
        responseType: ResponseType.bytes,
        extra: {
          'useWebViewFetch': true,
          'cloudflareUrl': 'https://example.com/cf',
        },
      ));

      expect(response.data, isA<Uint8List>());
      expect(response.data, [1, 2, 3]);

      final captured = verify(() => fetcher.fetch(
            sourceId: captureAny(named: 'sourceId'),
            cloudflareUrl: captureAny(named: 'cloudflareUrl'),
            url: captureAny(named: 'url'),
            method: captureAny(named: 'method'),
            headers: captureAny(named: 'headers'),
            body: captureAny(named: 'body'),
            userAgent: captureAny(named: 'userAgent'),
            binary: captureAny(named: 'binary'),
            renderMode: captureAny(named: 'renderMode'),
            timeout: captureAny(named: 'timeout'),
          )).captured;
      // See ordering note in the previous test: for this signature,
      // index 2 is url and index 4 is binary.
      expect(captured[2], 'https://example.com/img.png');
      expect(captured[4], true, reason: 'binary');
    });

    test('throws a badResponse DioException when the WebView status is outside 200-399',
        () async {
      final fetcher = MockWebViewFetcher();
      when(() => fetcher.isSupported).thenReturn(true);
      stubFetch(
        const WebViewFetchResult(statusCode: 403, body: 'forbidden'),
        fetcher,
      );

      final client = HttpClient(dio: mockDio, webViewFetcher: fetcher);

      await expectLater(
        client.execute(FetchConfig(
          url: 'https://example.com/api',
          extra: {
            'useWebViewFetch': true,
            'cloudflareUrl': 'https://example.com/cf',
          },
        )),
        throwsA(isA<DioException>()
            .having((e) => e.type, 'type', DioExceptionType.badResponse)),
      );
    });

    test('merges existing query parameters with new ones without dropping repeated keys',
        () async {
      final fetcher = MockWebViewFetcher();
      when(() => fetcher.isSupported).thenReturn(true);
      stubFetch(
        const WebViewFetchResult(statusCode: 200, body: 'ok'),
        fetcher,
      );

      final client = HttpClient(dio: mockDio, webViewFetcher: fetcher);
      await client.execute(FetchConfig(
        url: 'https://example.com/api?includes[]=a&includes[]=b&page=1',
        queryParameters: {'page': 2},
        extra: {
          'useWebViewFetch': true,
          'cloudflareUrl': 'https://example.com/cf',
        },
      ));

      final captured = verify(() => fetcher.fetch(
            sourceId: any(named: 'sourceId'),
            cloudflareUrl: any(named: 'cloudflareUrl'),
            url: captureAny(named: 'url'),
            method: any(named: 'method'),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            userAgent: any(named: 'userAgent'),
            binary: any(named: 'binary'),
            renderMode: any(named: 'renderMode'),
            timeout: any(named: 'timeout'),
          )).captured;
      final resolvedUri = Uri.parse(captured[0] as String);
      expect(resolvedUri.queryParametersAll['includes[]'], ['a', 'b']);
      expect(resolvedUri.queryParametersAll['page'], ['2']);
    });
  });

  group('HttpClient misc', () {
    test('addInterceptor forwards to the underlying Dio interceptors list', () {
      final interceptors = Interceptors();
      when(() => mockDio.interceptors).thenReturn(interceptors);
      final client = HttpClient(dio: mockDio);
      final interceptor = InterceptorsWrapper();

      client.addInterceptor(interceptor);

      expect(interceptors, contains(interceptor));
    });

    test('dio getter exposes the underlying Dio instance', () {
      final client = HttpClient(dio: mockDio);
      expect(client.dio, same(mockDio));
    });
  });

  group('HttpClient.execute (POST redirect following)', () {
    test('follows multi-hop 301/308 redirects on POST while preserving method and body',
        () async {
      final hop2Server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final hop1Server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await hop1Server.close(force: true);
        await hop2Server.close(force: true);
      });

      String? receivedMethod;
      String? receivedContentType;
      String? receivedBody;

      hop1Server.listen((req) async {
        await req.drain<void>();
        req.response.statusCode = HttpStatus.movedPermanently; // 301
        req.response.headers.set(
          HttpHeaders.locationHeader,
          'http://127.0.0.1:${hop2Server.port}/step2',
        );
        await req.response.close();
      });

      hop2Server.listen((req) async {
        if (req.uri.path == '/step2') {
          await req.drain<void>();
          req.response.statusCode = HttpStatus.permanentRedirect; // 308
          req.response.headers.set(HttpHeaders.locationHeader, '/final');
          await req.response.close();
          return;
        }
        receivedMethod = req.method;
        receivedContentType = req.headers.contentType?.mimeType;
        receivedBody = await utf8.decoder.bind(req).join();
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentType = ContentType.json;
        req.response.write('{"code":200}');
        await req.response.close();
      });

      final client = HttpClient();
      final response = await client.execute(FetchConfig(
        url: 'http://127.0.0.1:${hop1Server.port}/api/cate/',
        method: HttpMethod.post,
        headers: {'Content-Type': 'application/json'},
        body: '{"category":"comic"}',
        responseType: ResponseType.plain,
      ));

      expect(response.statusCode, 200);
      expect(response.data, '{"code":200}');
      expect(receivedMethod, 'POST');
      expect(receivedContentType, 'application/json');
      expect(receivedBody, '{"category":"comic"}');
    });

    test('converts 303 See Other redirect on POST into GET without body', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      String? finalMethod;
      String? finalBody;

      server.listen((req) async {
        if (req.uri.path == '/submit') {
          await req.drain<void>();
          req.response.statusCode = HttpStatus.seeOther; // 303
          req.response.headers.set(HttpHeaders.locationHeader, '/done');
          await req.response.close();
          return;
        }
        finalMethod = req.method;
        finalBody = await utf8.decoder.bind(req).join();
        req.response.statusCode = HttpStatus.ok;
        req.response.write('done-ok');
        await req.response.close();
      });

      final client = HttpClient();
      final response = await client.execute(FetchConfig(
        url: 'http://127.0.0.1:${server.port}/submit',
        method: HttpMethod.post,
        headers: {'Content-Type': 'application/json'},
        body: '{"submit":true}',
        responseType: ResponseType.plain,
      ));

      expect(response.statusCode, 200);
      expect(response.data, 'done-ok');
      expect(finalMethod, 'GET');
      expect(finalBody, isEmpty);
    });

    test('throws badResponse DioException when POST redirects exceed maxRedirects',
        () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        await req.drain<void>();
        req.response.statusCode = HttpStatus.movedPermanently;
        req.response.headers.set(HttpHeaders.locationHeader, '/loop');
        await req.response.close();
      });

      final client = HttpClient();
      await expectLater(
        client.execute(FetchConfig(
          url: 'http://127.0.0.1:${server.port}/loop',
          method: HttpMethod.post,
          body: '{"a":1}',
        )),
        throwsA(isA<DioException>()
            .having((e) => e.type, 'type', DioExceptionType.badResponse)),
      );
    });
  });
}
