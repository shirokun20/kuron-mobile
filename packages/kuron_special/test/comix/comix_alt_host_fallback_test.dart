import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_special/src/comix/comix_alt_host_fallback.dart';
import 'package:kuron_special/src/comix/comix_network.dart';

class _RecordingAdapter implements HttpClientAdapter {
  _RecordingAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;
  final List<RequestOptions> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    requests.add(options);
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  group('ComixAltHostFallbackInterceptor', () {
    test('swaps host to alt[0] with ?r=1 on 502 and resolves on 200', () async {
      final adapter = _RecordingAdapter((options) async {
        if (options.uri.host == 'cdn1.example') {
          return ResponseBody.fromString('bad gateway', 502);
        }
        return ResponseBody.fromString('image-bytes', 200);
      });
      final dio = Dio()..httpClientAdapter = adapter;
      dio.interceptors.add(ComixAltHostFallbackInterceptor(dio));

      final response = await dio.get<String>(
        'https://cdn1.example/i5/page1.webp',
        options: Options(
          headers: {'Referer': 'https://comix.li/'},
          extra: {
            ComixAltHostFallbackInterceptor.altHostsExtraKey: [
              'cdn2.example',
              'cdn3.example',
            ],
          },
        ),
      );

      expect(response.statusCode, 200);
      expect(adapter.requests, hasLength(2));
      expect(adapter.requests[1].uri.host, 'cdn2.example');
      expect(adapter.requests[1].uri.queryParameters['r'], '1');
      expect(adapter.requests[1].headers.containsKey('Referer'), isFalse);
    });

    test(
      'tries each unique candidate host at most once on repeated errors',
      () async {
        final adapter = _RecordingAdapter(
          (_) async => ResponseBody.fromString('not found', 404),
        );
        final dio = Dio()..httpClientAdapter = adapter;
        dio.interceptors.add(ComixAltHostFallbackInterceptor(dio));

        await expectLater(
          dio.get<String>(
            'https://cdn1.example/i5/page1.webp',
            options: Options(
              extra: {
                ComixAltHostFallbackInterceptor.altHostsExtraKey: [
                  'cdn2.example',
                  'cdn2.example',
                  'cdn3.example',
                ],
              },
            ),
          ),
          throwsA(isA<DioException>()),
        );

        expect(adapter.requests.map((r) => r.uri.toString()).toList(), [
          'https://cdn1.example/i5/page1.webp',
          'https://cdn2.example/i5/page1.webp?r=1',
          'https://cdn3.example/i5/page1.webp?r=2',
        ]);
      },
    );

    test('aborts immediately when cancelToken is already cancelled', () async {
      final token = CancelToken();
      final adapter = _RecordingAdapter((_) async {
        token.cancel('cancelled');
        return ResponseBody.fromString('bad gateway', 502);
      });
      final dio = Dio()..httpClientAdapter = adapter;
      dio.interceptors.add(ComixAltHostFallbackInterceptor(dio));

      await expectLater(
        dio.get<String>(
          'https://cdn1.example/i5/page1.webp',
          cancelToken: token,
          options: Options(
            extra: {
              ComixAltHostFallbackInterceptor.altHostsExtraKey: [
                'cdn2.example',
              ],
            },
          ),
        ),
        throwsA(isA<DioException>()),
      );

      expect(adapter.requests, hasLength(1));
    });

    test('passes original error through when no alt hosts attached', () async {
      final adapter = _RecordingAdapter(
        (_) async => ResponseBody.fromString('fail', 502),
      );
      final dio = Dio()..httpClientAdapter = adapter;
      dio.interceptors.add(ComixAltHostFallbackInterceptor(dio));

      await expectLater(
        dio.get<String>('https://cdn1.example/i5/page1.webp'),
        throwsA(
          isA<DioException>().having(
            (e) => e.response?.statusCode,
            'statusCode',
            502,
          ),
        ),
      );

      expect(adapter.requests, hasLength(1));
    });

    test('does not restart alt-host sequence when chained with ComixRetryInterceptor', () async {
      final adapter = _RecordingAdapter(
        (_) async => ResponseBody.fromString('bad gateway', 502),
      );
      final dio = Dio()..httpClientAdapter = adapter;
      dio.interceptors.add(ComixAltHostFallbackInterceptor(dio));
      dio.interceptors.add(ComixRetryInterceptor(dio));

      await expectLater(
        dio.get<String>(
          'https://cdn1.example/i5/page1.webp',
          options: Options(
            extra: {
              ComixAltHostFallbackInterceptor.altHostsExtraKey: [
                'cdn2.example',
                'cdn3.example',
              ],
            },
          ),
        ),
        throwsA(isA<DioException>()),
      );

      expect(adapter.requests.map((r) => r.uri.toString()).toList(), [
        'https://cdn1.example/i5/page1.webp',
        'https://cdn2.example/i5/page1.webp?r=1',
        'https://cdn3.example/i5/page1.webp?r=2',
      ]);
    });

    test(
      'uses recorded host cache when request omits comix_alt_hosts extra',
      () async {
        final adapter = _RecordingAdapter((options) async {
          if (options.uri.host == 'cdn1.example') {
            return ResponseBody.fromString('bad gateway', 502);
          }
          return ResponseBody.fromString('ok', 200);
        });
        final dio = Dio()..httpClientAdapter = adapter;
        final interceptor = ComixAltHostFallbackInterceptor(dio)
          ..recordAltHosts(
            'https://cdn1.example/',
            const ComixAltHostMetadata(
              altHosts: ['cdn2.example'],
              alt2: 'cdn3.example',
            ),
          );
        dio.interceptors.add(interceptor);

        final response = await dio.get<String>(
          'https://cdn1.example/i5/p.webp',
        );

        expect(response.statusCode, 200);
        expect(adapter.requests.last.uri.host, 'cdn2.example');
        expect(adapter.requests.last.uri.queryParameters['r'], '1');
      },
    );

    test('snapshots candidate list so concurrent cache updates do not repeat hosts', () async {
      late ComixAltHostFallbackInterceptor interceptor;
      final adapter = _RecordingAdapter((options) async {
        if (options.uri.host == 'host-a.example') {
          interceptor.recordAltHosts(
            'https://cdn1.example/',
            const ComixAltHostMetadata(
              altHosts: ['host-b.example', 'host-a.example'],
            ),
          );
        }
        return ResponseBody.fromString('bad gateway', 502);
      });
      final dio = Dio()..httpClientAdapter = adapter;
      interceptor = ComixAltHostFallbackInterceptor(dio)
        ..recordAltHosts(
          'https://cdn1.example/',
          const ComixAltHostMetadata(
            altHosts: ['host-a.example', 'host-b.example'],
          ),
        );
      dio.interceptors.add(interceptor);

      await expectLater(
        dio.get<String>('https://cdn1.example/i5/p.webp'),
        throwsA(isA<DioException>()),
      );

      expect(adapter.requests.map((r) => r.uri.toString()).toList(), [
        'https://cdn1.example/i5/p.webp',
        'https://host-a.example/i5/p.webp?r=1',
        'https://host-b.example/i5/p.webp?r=2',
      ]);
    });
  });
}
