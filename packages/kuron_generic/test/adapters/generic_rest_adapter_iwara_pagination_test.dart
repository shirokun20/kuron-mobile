// Phase 1.2 + Iwara seam: new-schema REST pagination (`$.pages` without
// `currentPage`, 0-indexed `startPage: 0`, page-fullness `hasNext`) and
// `api.images.mode == "fileUrl"` two-hop video extraction.
library;

import 'package:dio/dio.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

const _apiBase = 'https://api.iwara.tv';
const _webReferer = 'https://www.iwara.ai/';

Map<String, dynamic> _searchConfig({Map<String, dynamic>? pagination}) => {
  'source': 'iwara-test',
  'baseUrl': 'https://www.iwara.tv',
  'api': {
    'url': _apiBase,
    'endpoints': {
      'allGalleries': '/videos?page={page}&limit=24',
      'search': '/search?type=videos&query={query}&page={page}&limit=24',
      'detail': '/video/{id}',
      'images': '/video/{id}',
    },
    'list': {
      'items': r'$.results[*]',
      'pagination':
          pagination ?? {'totalPages': r'$.pages', 'pageSize': 24},
      'fields': {
        'id': {'selector': r'$.id'},
        'title': {'selector': r'$.title'},
      },
    },
  },
};

Map<String, dynamic> _fileUrlConfig() => {
  'source': 'iwara-test',
  'baseUrl': 'https://www.iwara.tv',
  'network': {
    'headers': {'Referer': _webReferer},
  },
  'api': {
    'url': _apiBase,
    'endpoints': {
      'allGalleries': '/videos?page={page}&limit=24',
      'search': '/search?type=videos&query={query}&page={page}&limit=24',
      'detail': '/video/{id}',
      'images': '/video/{id}',
    },
    'list': {
      'items': r'$.results[*]',
      'pagination': {'pageSize': 24, 'startPage': 0},
      'fields': {
        'id': {'selector': r'$.id'},
        'title': {'selector': r'$.title'},
      },
    },
    'images': {'mode': 'fileUrl', 'videoReferer': _webReferer},
  },
};

GenericRestAdapter _buildAdapter(Dio dio) => GenericRestAdapter(
  dio: dio,
  urlBuilder: const GenericUrlBuilder(baseUrl: _apiBase),
  parser: GenericJsonParser(logger: Logger(level: Level.off)),
  logger: Logger(level: Level.off),
  sourceId: 'iwara-test',
);

List<Map<String, dynamic>> _items(int count, {String prefix = 'v'}) =>
    List.generate(count, (i) => {'id': '$prefix$i', 'title': 'Title $i'});

void _stubJson(DioAdapter m, String url, Object body) {
  m.onGet(url, (s) => s.reply(200, body));
}

void main() {
  group('new-schema pagination without currentPage', () {
    test('preserves totalPages and derives hasNext from requestedPage', () async {
      final dio = Dio(BaseOptions(baseUrl: _apiBase));
      final m = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
      final adapter = _buildAdapter(dio);
      _stubJson(m, '$_apiBase/videos?page=1&limit=24', {
        'pages': 12,
        'results': _items(24),
      });
      _stubJson(m, '$_apiBase/videos?page=12&limit=24', {
        'pages': 12,
        'results': _items(3, prefix: 'last'),
      });

      final first = await adapter.search(
        const SearchFilter(query: '', page: 1),
        _searchConfig(),
      );
      expect(first.items, hasLength(24));
      expect(first.totalPages, 12);
      expect(first.hasNextPage, isTrue);

      final last = await adapter.search(
        const SearchFilter(query: '', page: 12),
        _searchConfig(),
      );
      expect(last.totalPages, 12);
      expect(last.hasNextPage, isFalse);
    });

    test('0-indexed startPage shifts outgoing page and echo', () async {
      final dio = Dio(BaseOptions(baseUrl: _apiBase));
      final m = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
      final adapter = _buildAdapter(dio);
      _stubJson(m, '$_apiBase/videos?page=0&limit=24', {
        'count': 25,
        'limit': 24,
        'page': 0,
        'results': _items(24),
      });

      final config = _searchConfig(
        pagination: {'total': r'$.count', 'pageSize': 24, 'startPage': 0},
      );
      final result = await adapter.search(
        const SearchFilter(query: '', page: 1),
        config,
      );
      // count/limit derive 2 pages; the 0-indexed echo is normalized so
      // page 1 of 2 still has a next page.
      expect(result.items, hasLength(24));
      expect(result.totalPages, 2);
      expect(result.hasNextPage, isTrue);
    });

    test('hasNext falls back to page fullness without any total', () async {
      final dio = Dio(BaseOptions(baseUrl: _apiBase));
      final m = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
      final adapter = _buildAdapter(dio);
      final config = _searchConfig(pagination: {'pageSize': 24});
      _stubJson(m, '$_apiBase/videos?page=1&limit=24', {
        'results': _items(24),
      });
      _stubJson(m, '$_apiBase/videos?page=2&limit=24', {
        'results': _items(10, prefix: 'p2'),
      });

      final full = await adapter.search(
        const SearchFilter(query: '', page: 1),
        config,
      );
      expect(full.totalPages, isNull);
      expect(full.hasNextPage, isTrue);

      final partial = await adapter.search(
        const SearchFilter(query: '', page: 2),
        config,
      );
      expect(partial.items, hasLength(10));
      expect(partial.hasNextPage, isFalse);
    });
  });

  group('fileUrl two-hop video extraction', () {
    const detailUrl = '$_apiBase/video/E4P8b9bNaJbAHm';
    const fileUrl =
        'https://filesq.iwara.tv/file/c7623fb1?expires=1796831112392&hash=abc';
    final resolutionArray = [
      {
        'id': 'ebc28bdc',
        'name': '360',
        'src': {
          'view':
              '//acheron.iwara.tv/view?hash=h&filename=c7623fb1_360.mp4&path=x&expires=1796831517',
          'download': '//acheron.iwara.tv/download?hash=h',
        },
        'type': 'video/mp4',
      },
      {
        'id': 'preview-id',
        'name': 'preview',
        'src': {
          'view': '//blade.iwara.tv/view?hash=p&filename=prev.mp4',
          'download': '//blade.iwara.tv/download?hash=p',
        },
        'type': 'video/mp4',
      },
      {
        'id': 'source-id',
        'name': 'Source',
        'src': {
          'view':
              '//acheron.iwara.tv/view?hash=h2&filename=c7623fb1_Source.mp4&expires=1796831517',
          'download': '//acheron.iwara.tv/download?hash=h2',
        },
        'type': 'video/mp4',
      },
    ];

    test('maps resolutions, upgrades //, skips preview', () async {
      final dio = Dio(BaseOptions(baseUrl: _apiBase));
      final m = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
      final adapter = _buildAdapter(dio);
      _stubJson(m, detailUrl, {'id': 'E4P8b9bNaJbAHm', 'fileUrl': fileUrl});
      _stubJson(m, fileUrl, resolutionArray);

      final result = await adapter.fetchChapterImages(
        'E4P8b9bNaJbAHm',
        _fileUrlConfig(),
      );
      expect(result, isNotNull);
      expect(result!.images, isEmpty);
      expect(result.videoReferer, _webReferer);
      expect(result.videoSources, hasLength(2));

      final low = result.videoSources.firstWhere((s) => s.label == '360');
      expect(low.url.startsWith('https://acheron.iwara.tv/view?'), isTrue);
      expect(low.kind, VideoStreamKind.progressive);
      expect(low.mimeType, 'video/mp4');
      expect(low.qualityHeight, 360);
      expect(low.referer, _webReferer);
      expect(
        low.expiresAt,
        DateTime.fromMillisecondsSinceEpoch(1796831517 * 1000, isUtc: true),
      );

      final source = result.videoSources.firstWhere(
        (s) => s.label == 'Source',
      );
      expect(source.kind, VideoStreamKind.progressive);
      expect(source.qualityHeight, isNull);
    });

    test('falls back to embedUrl when fileUrl is absent', () async {
      const embedHop = 'https://embed.example.com/videos/abc';
      final dio = Dio(BaseOptions(baseUrl: _apiBase));
      final m = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
      final adapter = _buildAdapter(dio);
      _stubJson(m, detailUrl, {
        'id': 'E4P8b9bNaJbAHm',
        'embedUrl': embedHop,
      });
      _stubJson(m, embedHop, [resolutionArray.first]);

      final result = await adapter.fetchChapterImages(
        'E4P8b9bNaJbAHm',
        _fileUrlConfig(),
      );
      expect(result, isNotNull);
      expect(result!.videoSources, hasLength(1));
      expect(result.videoSources.single.label, '360');
    });

    test('empty fileUrl returns null', () async {
      final dio = Dio(BaseOptions(baseUrl: _apiBase));
      final m = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
      final adapter = _buildAdapter(dio);
      _stubJson(m, detailUrl, {'id': 'E4P8b9bNaJbAHm'});

      expect(
        await adapter.fetchChapterImages('E4P8b9bNaJbAHm', _fileUrlConfig()),
        isNull,
      );
    });

    test('failed second hop returns null', () async {
      final dio = Dio(BaseOptions(baseUrl: _apiBase));
      final m = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
      final adapter = _buildAdapter(dio);
      _stubJson(m, detailUrl, {'id': 'E4P8b9bNaJbAHm', 'fileUrl': fileUrl});
      m.onGet(fileUrl, (s) => s.reply(404, 'not found'));

      expect(
        await adapter.fetchChapterImages('E4P8b9bNaJbAHm', _fileUrlConfig()),
        isNull,
      );
    });

    test('fileUrl sorts 540 before 360 and Source for faster default playback', () async {
      final dio = Dio(BaseOptions(baseUrl: _apiBase));
      final m = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
      final adapter = _buildAdapter(dio);
      _stubJson(m, detailUrl, {'id': 'E4P8b9bNaJbAHm', 'fileUrl': fileUrl});
      _stubJson(m, fileUrl, [
        {
          'name': 'Source',
          'type': 'video/mp4',
          'src': {'view': '//acheron.iwara.tv/view?filename=src.mp4'},
        },
        {
          'name': '360',
          'type': 'video/mp4',
          'src': {'view': '//acheron.iwara.tv/view?filename=360.mp4'},
        },
        {
          'name': '540',
          'type': 'video/mp4',
          'src': {'view': '//acheron.iwara.tv/view?filename=540.mp4'},
        },
      ]);

      final result = await adapter.fetchChapterImages(
        'E4P8b9bNaJbAHm',
        _fileUrlConfig(),
      );
      expect(
        result!.videoSources.map((s) => s.label).toList(),
        ['540', '360', 'Source'],
      );
    });

    test('fileUrl falls back to imageItemsPath when fileUrl is absent (iwara images)', () async {
      final dio = Dio(BaseOptions(baseUrl: _apiBase));
      final m = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
      final adapter = _buildAdapter(dio);
      final cfg = _fileUrlConfig();
      (cfg['api'] as Map<String, dynamic>)['images'] = {
        'mode': 'fileUrl',
        'fileUrlPath': r'$.fileUrl',
        'imageItemsPath': r'$.files[*]',
        'imageTemplate': 'https://i.iwara.tv/image/large/{id}/{name}',
      };
      _stubJson(m, detailUrl, {
        'id': 'gx5Qc8uYdAeULI',
        'files': [
          {'id': 'img-1', 'name': 'one.png'},
          {'id': 'img-2', 'name': 'two.png'},
        ],
      });

      final result = await adapter.fetchChapterImages('E4P8b9bNaJbAHm', cfg);
      expect(result, isNotNull);
      expect(result!.videoSources, isEmpty);
      expect(result.images, [
        'https://i.iwara.tv/image/large/img-1/one.png',
        'https://i.iwara.tv/image/large/img-2/two.png',
      ]);
    });
  });

  test('idPrefixFromType and coverBuilder fallbackSelectors distinguish videos vs images', () async {
    final dio = Dio(BaseOptions(baseUrl: _apiBase));
    final m = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
    final adapter = _buildAdapter(dio);
    final cfg = _searchConfig(pagination: {'startPage': 0});
    final apiList = (cfg['api'] as Map<String, dynamic>)['list'] as Map<String, dynamic>;
    apiList['idPrefixFromType'] = true;
    final fields = Map<String, dynamic>.from(apiList['fields'] as Map);
    fields['coverUrl'] = {
      'type': 'coverBuilder',
      'mangaIdPath': r'$.file.id',
      'filenamePath': r'$.file.id',
      'template': 'https://i.iwara.tv/image/thumbnail/{mangaId}/thumbnail-00.jpg',
      'fallbackSelectors': [
        {
          'type': 'coverBuilder',
          'mangaIdPath': r'$.thumbnail.id',
          'filenamePath': r'$.thumbnail.name',
          'template': 'https://i.iwara.tv/image/thumbnail/{mangaId}/{fileName}',
        },
      ],
    };
    apiList['fields'] = fields;

    _stubJson(m, '$_apiBase/videos?page=0&limit=24', {
      'page': 0,
      'limit': 24,
      'results': [
        {'id': 'v1', 'title': 'Vid', 'file': {'id': 'f1'}},
        {'id': 'i1', 'title': 'Img', 'thumbnail': {'id': 't1', 'name': 't1.png'}},
      ],
    });

    final res = await adapter.search(const SearchFilter(page: 1), cfg);
    expect(res.items.map((e) => e.id).toList(), ['video/v1', 'image/i1']);
    expect(res.items[0].coverUrl, 'https://i.iwara.tv/image/thumbnail/f1/thumbnail-00.jpg');
    expect(res.items[1].coverUrl, 'https://i.iwara.tv/image/thumbnail/t1/t1.png');
  });

  test('fetchDetail preserves video/image prefix and fetchChapterImages resolves /{id0}/{id1}', () async {
    final dio = Dio(BaseOptions(baseUrl: _apiBase));
    final m = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
    final adapter = _buildAdapter(dio);
    final cfg = _fileUrlConfig();
    final api = cfg['api'] as Map<String, dynamic>;
    api['endpoints'] = {
      'detail': '/{id0}/{id1}',
      'images': '/{id0}/{id1}',
    };
    api['list'] = {
      'idPrefixFromType': true,
      'items': r'$.results[*]',
      'fields': {'id': {'selector': r'$.id'}},
    };
    api['detail'] = {
      'fields': {
        'id': {'selector': r'$.id'},
        'title': {'selector': r'$.title'},
      },
    };

    const videoEndpoint = '$_apiBase/video/E4P8b9bNaJbAHm';
    const fileUrl = 'https://filesq.iwara.tv/file/abc?expires=99&hash=xyz';
    _stubJson(m, videoEndpoint, {
      'id': 'E4P8b9bNaJbAHm',
      'title': 'Test Video',
      'fileUrl': fileUrl,
    });
    _stubJson(m, fileUrl, [
      {
        'name': '540',
        'type': 'video/mp4',
        'src': {'view': '//acheron.iwara.tv/view?filename=540.mp4'},
      },
    ]);

    final detail = await adapter.fetchDetail('video/E4P8b9bNaJbAHm', cfg);
    expect(detail.content.id, 'video/E4P8b9bNaJbAHm');

    final ch = await adapter.fetchChapterImages(detail.content.id, cfg);
    expect(ch, isNotNull);
    expect(ch!.videoSources.single.label, '540');

    // Legacy unprefixed bookmark fallback also resolves /video/{id}
    final chLegacy = await adapter.fetchChapterImages('E4P8b9bNaJbAHm', cfg);
    expect(chLegacy, isNotNull);
    expect(chLegacy!.videoSources.single.label, '540');
  });

  group('fileUrl BYO relay + cdnFallbackHosts (Item 120)', () {
    const detailUrl = '$_apiBase/video/E4P8b9bNaJbAHm';
    const fileUrl =
        'https://filesq.iwara.tv/file/c7623fb1?expires=1796831112392&hash=abc';
    final resolutionArray = [
      {
        'id': 'ebc28bdc',
        'name': '360',
        'src': {
          'view':
              '//acheron.iwara.tv/view?hash=h&filename=c7623fb1_360.mp4&path=x&expires=1796831517',
        },
        'type': 'video/mp4',
      },
      {
        'id': 'source-id',
        'name': 'Source',
        'src': {
          'view':
              '//acheron.iwara.tv/view?hash=h2&filename=c7623fb1_Source.mp4&expires=1796831517',
        },
        'type': 'video/mp4',
      },
    ];

    Map<String, dynamic> relayConfig({
      Object? template = 'https://ss.ixq.pp.ua/view?url={url}',
      Object? hosts = const ['mikoto.iwara.tv', 'hime.iwara.tv'],
    }) {
      final cfg = _fileUrlConfig();
      (cfg['api'] as Map<String, dynamic>)['images'] = {
        'mode': 'fileUrl',
        'videoReferer': _webReferer,
        'iwaraRelayEnabled': true,
        'iwaraRelayUrlTemplate': template,
        'cdnFallbackHosts': hosts,
      };
      (cfg['network'] as Map<String, dynamic>)['headers'] = {
        'Referer': _webReferer,
        'X-Site': 'www.iwara.tv',
      };
      return cfg;
    }

    test('wraps every resolution after kind+expiresAt, keeps headers',
        () async {
      final dio = Dio(BaseOptions(baseUrl: _apiBase));
      final m = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
      final adapter = _buildAdapter(dio);
      _stubJson(m, detailUrl, {'id': 'E4P8b9bNaJbAHm', 'fileUrl': fileUrl});
      _stubJson(m, fileUrl, resolutionArray);

      final result = await adapter.fetchChapterImages(
        'E4P8b9bNaJbAHm',
        relayConfig(),
      );
      expect(result, isNotNull);
      expect(result!.videoSources, hasLength(2));
      for (final s in result.videoSources) {
        // Still progressive with a valid expiry: inferred BEFORE wrapping.
        expect(s.kind, VideoStreamKind.progressive);
        expect(
          s.expiresAt,
          DateTime.fromMillisecondsSinceEpoch(1796831517 * 1000, isUtc: true),
        );
        // Only the URL is rewritten — per-source X-Site survives.
        expect(s.headers['X-Site'], 'www.iwara.tv');
        expect(s.cdnFallbackHosts, ['mikoto.iwara.tv', 'hime.iwara.tv']);
        expect(
          s.url.startsWith('https://ss.ixq.pp.ua/view?url='),
          isTrue,
          reason: s.label,
        );
      }
    });

    test('bare base template normalizes to /view?url={url}', () async {
      final dio = Dio(BaseOptions(baseUrl: _apiBase));
      final m = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
      final adapter = _buildAdapter(dio);
      _stubJson(m, detailUrl, {'id': 'E4P8b9bNaJbAHm', 'fileUrl': fileUrl});
      _stubJson(m, fileUrl, [resolutionArray.first]);

      final result = await adapter.fetchChapterImages(
        'E4P8b9bNaJbAHm',
        relayConfig(template: 'https://ss.ixq.pp.ua'),
      );
      expect(result, isNotNull);
      expect(result!.videoSources, hasLength(1));
      expect(
        result.videoSources.single.url.startsWith(
          'https://ss.ixq.pp.ua/view?url=',
        ),
        isTrue,
      );
      expect(result.videoSources.single.kind, VideoStreamKind.progressive);
    });

    test('relay off leaves direct view URLs untouched', () async {
      final dio = Dio(BaseOptions(baseUrl: _apiBase));
      final m = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
      final adapter = _buildAdapter(dio);
      _stubJson(m, detailUrl, {'id': 'E4P8b9bNaJbAHm', 'fileUrl': fileUrl});
      _stubJson(m, fileUrl, [resolutionArray.first]);

      final result = await adapter.fetchChapterImages(
        'E4P8b9bNaJbAHm',
        _fileUrlConfig(),
      );
      expect(result, isNotNull);
      expect(result!.videoSources, hasLength(1));
      expect(
        result.videoSources.single.url.startsWith(
          'https://acheron.iwara.tv/view?',
        ),
        isTrue,
      );
      // Unconfigured hosts default to mikoto/hime at parse time.
      expect(
        result.videoSources.single.cdnFallbackHosts,
        ['mikoto.iwara.tv', 'hime.iwara.tv'],
      );
    });
  });
}
