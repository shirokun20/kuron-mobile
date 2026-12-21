// No-chapter detail hydration must skip visible-only WebView sources:
// grabbing the single detail thumbnail into content.imageUrls would send
// the native reader down the wrong route (1-image reader) instead of the
// direct visible WebView read page. Non-visibleOnly sources unchanged.
library;

import 'package:dio/dio.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:kuron_generic/src/adapters/generic_scraper_adapter.dart';
import 'package:kuron_generic/src/parsers/generic_html_parser.dart';
import 'package:kuron_generic/src/url_builder/generic_url_builder.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

const _baseUrl = 'https://hentaikun.example.com';
const _slug = 'my-slug-18117';

const _detailHtml =
    '<html><head>'
    '<meta property="og:title" content="My Title">'
    '<meta property="og:image" content="https://cdn.example.com/cover.jpg">'
    '</head><body>'
    '<div class="image-show"><img src="https://cdn.example.com/thumb.jpg" /></div>'
    '</body></html>';

Map<String, Object?> _config({bool? visibleOnly}) => {
  'source': 'hentaikun',
  'baseUrl': _baseUrl,
  'scraper': {
    'urlPatterns': {'detail': '/{id}/', 'chapter': '/{id}/read/'},
    'selectors': {
      'detail': {
        'fields': {
          'title': {
            'selector': 'meta[property="og:title"]',
            'attribute': 'content',
          },
          'coverUrl': {
            'selector': 'meta[property="og:image"]',
            'attribute': 'content',
          },
        },
      },
      'reader': {
        'mode': 'webviewDom',
        'visibleOnly': ?visibleOnly,
        'images': {'selector': '.image-show img', 'attribute': 'src'},
      },
    },
  },
};

GenericScraperAdapter _buildAdapter(Dio dio) => GenericScraperAdapter(
  dio: dio,
  urlBuilder: const GenericUrlBuilder(baseUrl: _baseUrl),
  parser: GenericHtmlParser(logger: Logger(level: Level.off)),
  logger: Logger(level: Level.off),
  sourceId: 'hentaikun',
);

void main() {
  group('fetchDetail() — visibleOnly detail hydration', () {
    late Dio dio;
    late DioAdapter dioAdapter;
    late GenericScraperAdapter adapter;

    setUp(() {
      dio = Dio(BaseOptions(baseUrl: _baseUrl));
      dioAdapter = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
      adapter = _buildAdapter(dio);
      dioAdapter.onGet(
        '$_baseUrl/$_slug/',
        (s) => s.reply(
          200,
          _detailHtml,
          headers: {
            Headers.contentTypeHeader: ['text/html; charset=utf-8'],
          },
        ),
      );
    });

    test(
      'visibleOnly:true leaves imageUrls empty (no thumbnail pollution)',
      () async {
        final result = await adapter.fetchDetail(
          _slug,
          _config(visibleOnly: true),
        );

        expect(result.imageUrls, isEmpty);
        expect(result.content.imageUrls, isEmpty);
      },
    );

    test(
      'visibleOnly absent keeps legacy single-thumbnail hydration',
      () async {
        final result = await adapter.fetchDetail(_slug, _config());

        expect(result.imageUrls, ['https://cdn.example.com/thumb.jpg']);
        expect(result.content.imageUrls, ['https://cdn.example.com/thumb.jpg']);
        expect(result.content.pageCount, 1);
      },
    );

    test('visibleOnly:false keeps legacy hydration', () async {
      final result = await adapter.fetchDetail(
        _slug,
        _config(visibleOnly: false),
      );

      expect(result.imageUrls, ['https://cdn.example.com/thumb.jpg']);
    });
  });
}
