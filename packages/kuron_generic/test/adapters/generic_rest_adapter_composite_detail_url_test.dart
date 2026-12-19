// Composite-ID detail URL regression: `_compositeIdParams` rebound `{id}`
// to the LAST slash-separated part for ANY multi-part content ID, so the
// shipped schale-family detail template `/books/detail/{id}` received only
// the key (`/books/detail/<key>`, live 404) while the reader POST builds
// the full two-segment path itself (`/books/detail/<id>/<key>`, live 200
// tokenless for GET / 403-without-token for POST).
//
// Dio is mocked ([DioAdapter]); no network. All fixtures are synthetic
// (fake host, fake id/key) — no real content identifiers.
library;

import 'package:dio/dio.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

const _apiBase = 'https://api.hdoujin.test';
const _chapterId = '123/abc123def456';

/// Sanitized mirror of the shipped hdoujin `api` block: list composes
/// `id/key` via `composeWith`, detail template uses bare `{id}`.
Map<String, dynamic> _config() => <String, dynamic>{
  'source': 'hdoujin-test',
  'baseUrl': _apiBase,
  'api': {
    'url': _apiBase,
    'endpoints': {'detail': '/books/detail/{id}'},
    'list': {
      'items': r'$.entries[*]',
      'fields': {
        'id': {
          'selector': r'$.id',
          'composeWith': {'field': 'key', 'joiner': '/'},
        },
        'key': {'selector': r'$.key'},
      },
    },
    'detail': {
      'fields': {
        'title': {'selector': r'$.title'},
        'key': {'selector': r'$.key'},
      },
    },
    'images': {
      'mode': 'schaleData',
      'quality': '0',
      'dataSelector': r'$.data.0',
    },
  },
};

GenericRestAdapter _adapter(Dio dio) => GenericRestAdapter(
  dio: dio,
  urlBuilder: const GenericUrlBuilder(baseUrl: _apiBase),
  parser: GenericJsonParser(logger: Logger(level: Level.off)),
  logger: Logger(level: Level.off),
  sourceId: 'hdoujin-test',
);

void main() {
  late Dio dio;
  late DioAdapter dioAdapter;
  late GenericRestAdapter adapter;
  late List<RequestOptions> captured;

  setUp(() {
    dio = Dio(BaseOptions(baseUrl: _apiBase));
    dioAdapter = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
    captured = <RequestOptions>[];
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          captured.add(options);
          handler.next(options);
        },
      ),
    );
    adapter = _adapter(dio);
  });

  group('composite detail URLs', () {
    test('detail GET keeps both id and key segments', () async {
      dioAdapter.onGet(
        '$_apiBase/books/detail/$_chapterId',
        (s) =>
            s.reply(200, {'title': 'Synthetic Title', 'key': 'abc123def456'}),
      );

      final result = await adapter.fetchDetail(_chapterId, _config());

      final get = captured.lastWhere((r) => r.method == 'GET');
      expect(
        get.uri.path,
        '/books/detail/$_chapterId',
        reason: 'bare {id} must resolve to the full composite id',
      );
      expect(result.content.title, 'Synthetic Title');
    });

    test('reader POST uses the full id/key path', () async {
      dioAdapter.onPost(
        '$_apiBase/books/detail/$_chapterId',
        (s) => s.reply(200, {
          'data': [
            {'id': '7', 'key': 'q0key'},
          ],
        }),
      );
      dioAdapter.onGet(
        '$_apiBase/books/data/$_chapterId/7/q0key/0',
        (s) => s.reply(200, {
          'base': 'https://cdn.test/f/',
          'entries': [
            {'path': 'p1.jpg'},
          ],
        }),
      );

      final chapter = await adapter.fetchChapterImages(_chapterId, _config());

      final post = captured.lastWhere((r) => r.method == 'POST');
      expect(post.uri.path, '/books/detail/$_chapterId');
      expect(chapter, isNotNull);
      expect(chapter!.images, ['https://cdn.test/f/p1.jpg']);
    });

    test('single IDs are unaffected', () async {
      dioAdapter.onGet(
        '$_apiBase/books/detail/solo-id',
        (s) => s.reply(200, {'title': 'Solo', 'key': 'k'}),
      );

      final result = await adapter.fetchDetail('solo-id', _config());

      expect(captured.single.uri.path, '/books/detail/solo-id');
      expect(result.content.title, 'Solo');
    });

    test('explicit split placeholders keep legacy binding', () async {
      // Kemono-style: template names {service}/{user}/{id}, so {id} stays
      // the trailing part by design.
      final config = _config();
      final endpoints =
          (config['api'] as Map<String, dynamic>)['endpoints']
              as Map<String, dynamic>;
      endpoints['detail'] = '/api/v1/{service}/user/{user}/post/{id}';
      dioAdapter.onGet(
        '$_apiBase/api/v1/patreon/user/90822862/post/147648418',
        (s) => s.reply(200, {'title': 'Post', 'key': 'k'}),
      );

      final result = await adapter.fetchDetail(
        'patreon/90822862/147648418',
        config,
      );

      expect(
        captured.single.uri.path,
        '/api/v1/patreon/user/90822862/post/147648418',
      );
      expect(result.content.title, 'Post');
    });

    test('explicit positional placeholders are unaffected', () async {
      // Porntasia/iwara-style: {id0}/{id1} never relied on rebinding.
      final config = _config();
      final endpoints =
          (config['api'] as Map<String, dynamic>)['endpoints']
              as Map<String, dynamic>;
      endpoints['detail'] = '/pwa/video/info/{id1}?video_type={id0}';
      dioAdapter.onGet(
        '$_apiBase/pwa/video/info/vid9?video_type=long',
        (s) => s.reply(200, {'title': 'Clip', 'key': 'k'}),
      );

      final result = await adapter.fetchDetail('long/vid9', config);

      expect(captured.single.uri.path, '/pwa/video/info/vid9');
      expect(result.content.title, 'Clip');
    });
  });
}
