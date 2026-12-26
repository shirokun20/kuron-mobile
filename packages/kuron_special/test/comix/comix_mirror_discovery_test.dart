import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_special/src/comix/comix_mirror_discovery.dart';

class _HubAdapter implements HttpClientAdapter {
  _HubAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;
  int calls = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    calls++;
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  group('ComixMirrorDiscovery.parseHubHtml', () {
    test('extracts normalized deduplicated https comix origins', () {
      const html = '''
<html><body>
  <section aria-labelledby="domains-title">
    <a href="https://comix.li/">Primary</a>
    <a href="https://comix.ws/browse">Mirror WS</a>
    <a href="https://comix.li">Duplicate</a>
    <a href="https://comix.st">Mirror ST</a>
  </section>
  <a href="https://comix.evil-outside.example">Outside section</a>
</body></html>
''';

      expect(ComixMirrorDiscovery.parseHubHtml(html), [
        'https://comix.li',
        'https://comix.ws',
        'https://comix.st',
      ]);
    });

    test(
      'rejects non-https, javascript, data, empty hosts, and unrelated domains',
      () {
        const html = '''
<html><body>
  <section aria-labelledby="domains-title">
    <a href="http://comix.li">HTTP</a>
    <a href="javascript:alert(1)">JS</a>
    <a href="data:text/html,hi">Data</a>
    <a href="https://">Empty</a>
    <a href="https://evil.example.com">Unrelated</a>
    <a href="https://comix.co.uk">Multi-label</a>
    <a href="https://notcomix.li">Suffix spoof</a>
    <a href="https://comix.to/">Valid</a>
  </section>
</body></html>
''';

        expect(ComixMirrorDiscovery.parseHubHtml(html), ['https://comix.to']);
      },
    );
  });

  group('ComixMirrorDiscovery.discover', () {
    test('returns fallbackMirrors when hub fetch fails', () async {
      final adapter = _HubAdapter(
        (_) async => ResponseBody.fromString('error', 503),
      );
      final dio = Dio()..httpClientAdapter = adapter;
      final discovery = ComixMirrorDiscovery(dio: dio);

      final mirrors = await discovery.discover();
      expect(mirrors, ComixMirrorDiscovery.fallbackMirrors);
    });

    test(
      'returns fallbackMirrors when hub HTML has no valid mirrors',
      () async {
        final adapter = _HubAdapter(
          (_) async => ResponseBody.fromString('<html></html>', 200),
        );
        final dio = Dio()..httpClientAdapter = adapter;
        final discovery = ComixMirrorDiscovery(dio: dio);

        final mirrors = await discovery.discover();
        expect(mirrors, ComixMirrorDiscovery.fallbackMirrors);
      },
    );

    test(
      'caches result within cacheTtl and re-fetches when forceRefresh is true',
      () async {
        const html = '''
<section aria-labelledby="domains-title">
  <a href="https://comix.li">LI</a>
</section>
''';
        final adapter = _HubAdapter(
          (_) async => ResponseBody.fromString(html, 200),
        );
        final dio = Dio()..httpClientAdapter = adapter;
        final discovery = ComixMirrorDiscovery(
          dio: dio,
          cacheTtl: const Duration(hours: 6),
        );

        final first = await discovery.discover();
        final second = await discovery.discover();
        final forced = await discovery.discover(forceRefresh: true);

        expect(first, ['https://comix.li']);
        expect(second, ['https://comix.li']);
        expect(forced, ['https://comix.li']);
        expect(adapter.calls, 2);
      },
    );

    test(
      'rethrows cancel DioException without swallowing cancellation',
      () async {
        final token = CancelToken()..cancel('user-cancelled');
        final adapter = _HubAdapter(
          (options) async => throw DioException.requestCancelled(
            requestOptions: options,
            reason: 'cancelled',
          ),
        );
        final dio = Dio()..httpClientAdapter = adapter;
        final discovery = ComixMirrorDiscovery(dio: dio);

        await expectLater(
          discovery.discover(cancelToken: token),
          throwsA(
            isA<DioException>().having(
              (e) => e.type,
              'type',
              DioExceptionType.cancel,
            ),
          ),
        );
      },
    );
    test('rethrows cancel DioException even when cache is warm', () async {
      const html = '''
<section aria-labelledby="domains-title">
  <a href="https://comix.li">LI</a>
</section>
''';
      final adapter = _HubAdapter(
        (_) async => ResponseBody.fromString(html, 200),
      );
      final dio = Dio()..httpClientAdapter = adapter;
      final discovery = ComixMirrorDiscovery(dio: dio);

      expect(await discovery.discover(), ['https://comix.li']);
      final token = CancelToken()..cancel('user-cancelled');
      await expectLater(
        discovery.discover(cancelToken: token),
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            'type',
            DioExceptionType.cancel,
          ),
        ),
      );
    });
  });
}
