// Regression and contract tests for opt-in `splitDelimiter` support in
// `GenericRestAdapter._extractRestFields` (e.g. comma-joined taxonomy strings
// returned by JSON series endpoints).
//
// Dio is mocked ([DioAdapter]); no network. All fixtures and source IDs are
// sanitized synthetic data.
library;

import 'package:dio/dio.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

const _apiBase = 'https://api.example.test';
const _sourceId = 'rest-split-test';

Map<String, dynamic> _candidateConfig({
  Map<String, dynamic>? extraDetailFields,
  Map<String, dynamic>? genresField,
}) => <String, dynamic>{
  'source': _sourceId,
  'idType': 'slug',
  'schemaVersion': '2.0',
  'defaultLanguage': 'indonesian',
  'baseUrl': _apiBase,
  'api': {
    'enabled': true,
    'url': _apiBase,
    'endpoints': {
      'allGalleries': '/api/latest?page={page}',
      'search': '/api/search?q={query}&page={page}',
      'detail': '/api/series/{id}',
      'images': '/api/read/{id}/{chapter}',
    },
    'list': {
      'items': r'$.items[*]',
      'pagination': {
        'totalPages': {'path': r'$.totalPages'},
        'currentPage': {'path': r'$.page'},
      },
      'fields': {
        'id': {'selector': r'$.slug'},
        'title': {'selector': r'$.title', 'transform': 'cleanText'},
        'coverUrl': {'prefix': _apiBase, 'selector': r'$.cover_image'},
      },
    },
    'detail': {
      'fields': {
        'title': {'selector': r'$.series.title', 'transform': 'cleanText'},
        'description': {'selector': r'$.series.synopsis'},
        'coverUrl': {'prefix': _apiBase, 'selector': r'$.series.cover_image'},
        'author': {'selector': r'$.series.author'},
        'artist': {'selector': r'$.series.artist'},
        'status': {'selector': r'$.series.status'},
        'genres':
            genresField ??
            {'selector': r'$.series.genres', 'splitDelimiter': ','},
        ...?extraDetailFields,
      },
      'chapters': {
        'items': r'$.chapters[*]',
        'composeIdWithContentId': true,
        'idJoiner': '/',
        'fields': {
          'id': {'selector': r'$.chapter_number'},
          'chapterNum': {'selector': r'$.chapter_number'},
          'title': {'selector': r'$.title', 'transform': 'cleanText'},
          'date': {'selector': r'$.published_at'},
        },
      },
    },
    'images': {'mode': 'direct', 'items': r'$.chapter.images[*]'},
  },
};

GenericRestAdapter _buildAdapter(Dio dio) => GenericRestAdapter(
  dio: dio,
  urlBuilder: const GenericUrlBuilder(baseUrl: _apiBase),
  parser: GenericJsonParser(logger: Logger(level: Level.off)),
  logger: Logger(level: Level.off),
  sourceId: _sourceId,
);

void main() {
  late Dio dio;
  late DioAdapter dioAdapter;
  late GenericRestAdapter adapter;

  setUp(() {
    dio = Dio(BaseOptions(baseUrl: _apiBase));
    dioAdapter = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
    adapter = _buildAdapter(dio);
  });

  group('GenericRestAdapter splitDelimiter', () {
    test('splits comma-joined genres string in candidate detail config while preserving order and metadata', () async {
      dioAdapter.onGet(
        '$_apiBase/api/series/sample-series',
        (s) => s.reply(200, {
          'series': {
            'slug': 'sample-series',
            'title': 'Sample Doujin Series',
            'cover_image': '/uploads/covers/sample.jpg',
            'status': 'Ongoing',
            'author': 'Sample Author',
            'artist': 'Sample Artist',
            'genres': 'Adult,Gangbang,Mature,Threesome,Virgin',
            'synopsis': 'Sample synopsis text.',
          },
          'chapters': [
            {
              'id': 101,
              'chapter_number': '1',
              'title': 'Chapter 1',
              'published_at': '2026-12-18T08:00:00.000Z',
            },
          ],
        }),
      );

      final result = await adapter.fetchDetail(
        'sample-series',
        _candidateConfig(),
      );
      final content = result.content;

      final genreTags = content.tags
          .where((t) => t.type == 'genre')
          .map((t) => t.name)
          .toList();
      expect(genreTags, ['Adult', 'Gangbang', 'Mature', 'Threesome', 'Virgin']);
      expect(content.language, 'indonesian');
      expect(content.artists, ['Sample Artist']);
      expect(content.chapters, hasLength(1));
      expect(content.chapters!.first.id, 'sample-series/1');
    });

    test(
      'trims parts, drops empty segments, and deduplicates preserving order',
      () async {
        dioAdapter.onGet(
          '$_apiBase/api/series/messy-genres',
          (s) => s.reply(200, {
            'series': {
              'title': 'Messy Genres',
              'genres': ' Action , , Fantasy , Action , Sci-Fi , ',
            },
            'chapters': <Map<String, dynamic>>[],
          }),
        );

        final result = await adapter.fetchDetail(
          'messy-genres',
          _candidateConfig(),
        );

        final genreTags = result.content.tags
            .where((t) => t.type == 'genre')
            .map((t) => t.name)
            .toList();
        expect(genreTags, ['Action', 'Fantasy', 'Sci-Fi']);
      },
    );

    test(
      'keeps distinct genre, tag, and category types when labels overlap',
      () async {
        dioAdapter.onGet(
          '$_apiBase/api/series/distinct-taxonomies',
          (s) => s.reply(200, {
            'series': {
              'title': 'Distinct Taxonomies',
              'genres': 'Action, Comedy',
              'tags': 'Action, Magic',
              'categories': 'Webtoon|Oneshot',
            },
            'chapters': <Map<String, dynamic>>[],
          }),
        );

        final result = await adapter.fetchDetail(
          'distinct-taxonomies',
          _candidateConfig(
            extraDetailFields: {
              'tags': {'selector': r'$.series.tags', 'splitDelimiter': ','},
              'categories': {
                'selector': r'$.series.categories',
                'splitDelimiter': '|',
              },
            },
          ),
        );

        final taxonomyPairs = result.content.tags
            .where((t) => const {'genre', 'tag', 'category'}.contains(t.type))
            .map((t) => '${t.type}:${t.name}')
            .toList();

        expect(taxonomyPairs, [
          'tag:Action',
          'tag:Magic',
          'genre:Action',
          'genre:Comedy',
          'category:Webtoon',
          'category:Oneshot',
        ]);
      },
    );

    test('works with multi: true on comma-joined strings and arrays without altering plain arrays', () async {
      dioAdapter.onGet(
        '$_apiBase/api/series/arrays-and-multi',
        (s) => s.reply(200, {
          'series': {
            'title': 'Arrays And Multi',
            'genres': ['Action, Comedy', 'Drama'],
            'tags': ['PlainOne', 'PlainTwo'],
          },
          'chapters': <Map<String, dynamic>>[],
        }),
      );

      final result = await adapter.fetchDetail(
        'arrays-and-multi',
        _candidateConfig(
          genresField: {
            'selector': r'$.series.genres[*]',
            'multi': true,
            'splitDelimiter': ',',
          },
          extraDetailFields: {
            'tags': {'selector': r'$.series.tags[*]', 'multi': true},
          },
        ),
      );

      expect(
        result.content.tags
            .where((t) => t.type == 'genre')
            .map((t) => t.name)
            .toList(),
        ['Action', 'Comedy', 'Drama'],
      );
      expect(
        result.content.tags
            .where((t) => t.type == 'tag')
            .map((t) => t.name)
            .toList(),
        ['PlainOne', 'PlainTwo'],
      );
    });

    test(
      'works with multi: true on scalar string and multi: false on JSON array',
      () async {
        dioAdapter.onGet(
          '$_apiBase/api/series/mixed-shapes',
          (s) => s.reply(200, {
            'series': {
              'title': 'Mixed Shapes',
              'genres': 'Action, Comedy',
              'tags': ['Sci-Fi, Fantasy', 'Slice of Life'],
            },
            'chapters': <Map<String, dynamic>>[],
          }),
        );

        final result = await adapter.fetchDetail(
          'mixed-shapes',
          _candidateConfig(
            genresField: {
              'selector': r'$.series.genres',
              'multi': true,
              'splitDelimiter': ',',
            },
            extraDetailFields: {
              'tags': {'selector': r'$.series.tags', 'splitDelimiter': ','},
            },
          ),
        );

        expect(
          result.content.tags
              .where((t) => t.type == 'genre')
              .map((t) => t.name)
              .toList(),
          ['Action', 'Comedy'],
        );
        expect(
          result.content.tags
              .where((t) => t.type == 'tag')
              .map((t) => t.name)
              .toList(),
          ['Sci-Fi', 'Fantasy', 'Slice of Life'],
        );
      },
    );

    test(
      'leaves value untouched when splitDelimiter is absent or empty',
      () async {
        dioAdapter.onGet(
          '$_apiBase/api/series/no-delimiter',
          (s) => s.reply(200, {
            'series': {'title': 'No Delimiter', 'genres': 'Adult,Mature'},
            'chapters': <Map<String, dynamic>>[],
          }),
        );

        final result = await adapter.fetchDetail(
          'no-delimiter',
          _candidateConfig(genresField: {'selector': r'$.series.genres'}),
        );

        expect(
          result.content.tags
              .where((t) => t.type == 'genre')
              .map((t) => t.name)
              .toList(),
          ['Adult,Mature'],
        );
      },
    );

    test('empty, delimiter-only, and null values produce zero tags', () async {
      for (final rawGenres in <dynamic>['', ' , , ', null]) {
        dioAdapter.onGet(
          '$_apiBase/api/series/empty-genres',
          (s) => s.reply(200, {
            'series': {'title': 'Empty Genres', 'genres': rawGenres},
            'chapters': <Map<String, dynamic>>[],
          }),
        );

        final result = await adapter.fetchDetail(
          'empty-genres',
          _candidateConfig(),
        );
        expect(
          result.content.tags.where((t) => t.type == 'genre'),
          isEmpty,
          reason: 'rawGenres=$rawGenres should yield zero genre tags',
        );
      }
    });

    test(
      'caps split parts at bounded maximum to avoid unbounded growth',
      () async {
        final oversized = List<String>.generate(200, (i) => 'g$i').join(',');
        dioAdapter.onGet(
          '$_apiBase/api/series/bounded-split',
          (s) => s.reply(200, {
            'series': {'title': 'Bounded Split', 'genres': oversized},
            'chapters': <Map<String, dynamic>>[],
          }),
        );

        final result = await adapter.fetchDetail(
          'bounded-split',
          _candidateConfig(),
        );
        final genres = result.content.tags
            .where((t) => t.type == 'genre')
            .map((t) => t.name)
            .toList();

        expect(genres.length, 128);
        expect(genres.first, 'g0');
        expect(genres.last, 'g127');
      },
    );
  });
}
