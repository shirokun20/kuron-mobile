import 'dart:io';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:kuron_special/src/schale/schale_source_factory.dart';
import 'package:kuron_special/src/webview_dom/webview_dom_reader_source.dart';
import 'package:kuron_special/src/webview_session/webview_session_adapter.dart';
import 'package:logger/logger.dart';

final List<Directory> _createdTempDirs = [];

WebViewSessionAdapter _sessionAdapter() {
  final dir = Directory.systemTemp.createTempSync('schale_factory_test');
  _createdTempDirs.add(dir);
  return WebViewSessionAdapter(
    dio: Dio(),
    cookieJar: PersistCookieJar(storage: FileStorage(dir.path)),
    config: const WebViewSessionConfig(bypassEnabled: true),
    baseUrl: 'https://koakuma.moe',
  );
}

SchaleSourceFactory _factory({bool withSession = true}) {
  return SchaleSourceFactory(
    dio: Dio(),
    logger: Logger(level: Level.off),
    secureStorage: InMemorySecureValueStore(),
    sessionAdapterProvider: withSession ? _sessionAdapter : null,
  );
}

Map<String, dynamic> _config({bool webviewDom = true, bool bypass = true}) {
  return {
    'source': 'schale-network',
    'baseUrl': 'https://koakuma.moe',
    'api': {'enabled': true, 'url': 'https://koakuma.moe/api/v1'},
    'network': {'requiresBypass': bypass},
    'scraper': {
      'urlPatterns': {'chapter': '/g/{id}/read/1'},
      'selectors': {
        'reader': {
          if (webviewDom) 'mode': 'webviewDom',
          'visibleOnly': true,
          'images': {
            'selector': "img[src*='/data/optimized/']",
            'attribute': 'src',
          },
        },
      },
    },
  };
}

void main() {
  tearDown(() {
    for (final dir in _createdTempDirs) {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    }
    _createdTempDirs.clear();
  });

  group('shouldDelegateToGenericBypass', () {
    test('true only for requiresBypass + webviewDom', () {
      expect(
        SchaleSourceFactory.shouldDelegateToGenericBypass(_config()),
        isTrue,
      );
      expect(
        SchaleSourceFactory.shouldDelegateToGenericBypass(
          _config(webviewDom: false),
        ),
        isFalse,
      );
      expect(
        SchaleSourceFactory.shouldDelegateToGenericBypass(
          _config(bypass: false),
        ),
        isFalse,
      );
      expect(SchaleSourceFactory.shouldDelegateToGenericBypass({}), isFalse);
      expect(
        SchaleSourceFactory.shouldDelegateToGenericBypass({
          'network': 'junk',
          'scraper': 42,
        }),
        isFalse,
      );
    });
  });

  test('hybrid requiresBypass+webviewDom delegates and wraps in '
      'WebViewDomReaderSource with visibleOnly read URL', () {
    final source = _factory().create(_config());

    expect(source, isA<WebViewDomReaderSource>());
    final reader = source as WebViewDomReaderSource;
    expect(reader.visibleOnly, isTrue);
    expect(reader.contentReadUrlFor('123'), 'https://koakuma.moe/g/123/read/1');
  });

  test('legacy config without webviewDom keeps the clearance path', () {
    final source = _factory().create(_config(webviewDom: false));

    expect(source, isA<GenericHttpSource>());
    expect(source, isNot(isA<WebViewDomReaderSource>()));
  });

  test('hybrid config without a session falls back to the clearance path', () {
    final source = _factory(withSession: false).create(_config());

    expect(source, isA<GenericHttpSource>());
    expect(source, isNot(isA<WebViewDomReaderSource>()));
  });
}
