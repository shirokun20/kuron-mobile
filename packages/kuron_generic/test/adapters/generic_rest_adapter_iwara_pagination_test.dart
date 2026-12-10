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
  });
}
