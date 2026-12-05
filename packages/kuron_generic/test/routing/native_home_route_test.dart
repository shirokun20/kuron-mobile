// Regression tests for OpenSpec `native-source-engine` task 1.4.
//
// Mock-driven Home integration through the normal [ContentSource] entry
// point for nicomanga@1.3.5 only, behind default-off explicit internal
// verification routing. No Kotlin, no live fetch.
//
// Run: `fvm flutter test packages/kuron_generic/test/routing/native_home_route_test.dart`
library;

import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:kuron_generic/src/mappers/generic_content_mapper.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

class _FakeAdapter implements GenericAdapter {
  _FakeAdapter(this.result);

  AdapterSearchResult result;
  int searchCalls = 0;

  @override
  Duration get detailTimeout => const Duration(seconds: 30);

  @override
  Future<AdapterSearchResult> search(
    SearchFilter filter,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) async {
    searchCalls++;
    return result;
  }

  @override
  Future<AdapterDetailResult> fetchDetail(
    String contentId,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) {
    throw UnimplementedError();
  }

  @override
  Future<List<Content>> fetchRelated(
    String contentId,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) => throw UnimplementedError();

  @override
  Future<List<Comment>> fetchComments(
    String contentId,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) => throw UnimplementedError();

  @override
  Future<ChapterData?> fetchChapterImages(
    String chapterId,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) => throw UnimplementedError();

  @override
  Future<List<Chapter>> fetchChapters(
    String contentId,
    Map<String, dynamic> rawConfig, {
    String? language,
    String? scanGroup,
    int? page,
    int? offset,
    int? limit,
    CancelToken? cancelToken,
  }) => throw UnimplementedError();
}

class _FakeNativeExecutor implements NativeHomeExecutor {
  _FakeNativeExecutor(this.result);

  AdapterSearchResult result;
  Object? errorToThrow;
  int calls = 0;
  int? lastPage;
  OnCancelRegister? lastOnCancel;

  @override
  Future<AdapterSearchResult> fetchHome({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    required int page,
    OnCancelRegister? onCancel,
  }) async {
    calls++;
    lastPage = page;
    lastOnCancel = onCancel;
    final error = errorToThrow;
    if (error != null) throw error;
    return result;
  }
}

class _FakeNativeSearchExecutor implements NativeSearchExecutor {
  _FakeNativeSearchExecutor(this.result);

  AdapterSearchResult result;
  int searchCalls = 0;
  int tagFeedCalls = 0;
  SearchFilter? lastFilter;
  Tag? lastTag;
  int? lastPage;

  @override
  Future<AdapterSearchResult> fetchSearch({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    required SearchFilter filter,
    OnCancelRegister? onCancel,
  }) async {
    searchCalls++;
    lastFilter = filter;
    lastPage = filter.page;
    return result;
  }

  @override
  Future<AdapterSearchResult> fetchTagFeed({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    required Tag tag,
    required int page,
    OnCancelRegister? onCancel,
  }) async {
    tagFeedCalls++;
    lastTag = tag;
    lastPage = page;
    return result;
  }

  @override
  Future<Map<String, Object?>> fetchSearchForm({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    OnCancelRegister? onCancel,
  }) async => const <String, Object?>{};

  @override
  Future<Map<String, Object?>> submitForm({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    required Map<String, Object?> values,
    int page = 1,
    OnCancelRegister? onCancel,
  }) async => const <String, Object?>{};
}

Map<String, dynamic> _nicomangaConfig() => <String, dynamic>{
  'source': 'nicomanga',
  'version': '1.3.5',
  'baseUrl': 'https://nicomanga.com',
  'scraper': const <String, dynamic>{},
};

AdapterSearchResult _nativePage({
  required bool hasNext,
  int? totalPages,
  int? totalItems,
}) => AdapterSearchResult(
  items: [
    GenericContentMapper.toListItem(const {
      'id': 'https://nicomanga.com/manga6770/395a262c.html',
      'title': 'CARD ONE',
      'coverUrl': 'https://img.test/c1.jpg',
    }, sourceId: 'nicomanga'),
  ],
  hasNextPage: hasNext,
  totalPages: totalPages,
  totalItems: totalItems,
);

GenericHttpSource _source({
  required _FakeAdapter adapter,
  NativeHomeExecutor? executor,
  NativeSearchExecutor? searchExecutor,
  NativeHomeRoutePolicy? policy,
}) => GenericHttpSource(
  rawConfig: _nicomangaConfig(),
  dio: Dio(),
  logger: Logger(),
  adapterOverride: adapter,
  nativeHomeExecutor: executor,
  nativeSearchExecutor: searchExecutor,
  nativeHomePolicy: policy,
);

void main() {
  group('NativeHomeRoutePolicy', () {
    test('default-off: nothing enrolled', () {
      const policy = NativeHomeRoutePolicy();
      expect(policy.isHomeEnrolled('nicomanga', '1.3.5'), isFalse);
    });

    test('enabled policy enrolls only listed keys', () {
      const policy = NativeHomeRoutePolicy(
        verificationEnabled: true,
        enrolledHomeKeys: {'nicomanga@1.3.5:home'},
      );
      expect(policy.isHomeEnrolled('nicomanga', '1.3.5'), isTrue);
      expect(policy.isHomeEnrolled('nicomanga', '1.3.6'), isFalse);
      expect(policy.isHomeEnrolled('other', '1.3.5'), isFalse);
    });
  });

  group('NativeHomeResultMapper', () {
    Map<String, Object?> wireData() => <String, Object?>{
      'items': <Object?>[
        <String, Object?>{
          'id': 'https://nicomanga.com/manga6770/395a262c.html',
          'title': 'CARD ONE',
          'coverUrl': 'https://img.test/c1.jpg',
          'sourceId': 'nicomanga',
        },
        <String, Object?>{
          'id': 'https://nicomanga.com/manga7008/9483f2aa.html',
          'title': 'CARD TWO',
        },
      ],
      'pagination': <String, Object?>{'hasNext': true, 'totalPages': 274},
    };

    test('maps items in order with pagination', () {
      final result = NativeHomeResultMapper.fromEngineData(
        data: wireData(),
        sourceId: 'nicomanga',
        page: 1,
      );
      expect(result.items.map((e) => e.id).toList(), [
        'https://nicomanga.com/manga6770/395a262c.html',
        'https://nicomanga.com/manga7008/9483f2aa.html',
      ]);
      expect(result.items.map((e) => e.sourceId).toSet(), {'nicomanga'});
      expect(result.items.first.coverUrl, 'https://img.test/c1.jpg');
      expect(result.hasNextPage, isTrue);
      expect(result.totalPages, 274);
    });

    test('valid empty keeps empty items', () {
      final result = NativeHomeResultMapper.fromEngineData(
        data: const <String, Object?>{
          'items': <Object?>[],
          'pagination': <String, Object?>{'hasNext': false},
        },
        sourceId: 'nicomanga',
        page: 1,
      );
      expect(result.items, isEmpty);
      expect(result.hasNextPage, isFalse);
    });

    test('rejects malformed rows and identity mismatch', () {
      Map<String, Object?> withItems(Object? items) => <String, Object?>{
        'items': items,
        'pagination': const <String, Object?>{'hasNext': false},
      };
      // Missing items list.
      expect(
        () => NativeHomeResultMapper.fromEngineData(
          data: const <String, Object?>{
            'pagination': <String, Object?>{'hasNext': false},
          },
          sourceId: 'nicomanga',
          page: 1,
        ),
        throwsFormatException,
      );
      // Blank id.
      expect(
        () => NativeHomeResultMapper.fromEngineData(
          data: withItems([
            const <String, Object?>{'id': '', 'title': 'T'},
          ]),
          sourceId: 'nicomanga',
          page: 1,
        ),
        throwsFormatException,
      );
      // Missing title.
      expect(
        () => NativeHomeResultMapper.fromEngineData(
          data: withItems([
            const <String, Object?>{'id': 'x'},
          ]),
          sourceId: 'nicomanga',
          page: 1,
        ),
        throwsFormatException,
      );
      // Foreign source identity.
      expect(
        () => NativeHomeResultMapper.fromEngineData(
          data: withItems([
            const <String, Object?>{
              'id': 'x',
              'title': 'T',
              'sourceId': 'other',
            },
          ]),
          sourceId: 'nicomanga',
          page: 1,
        ),
        throwsFormatException,
      );
      // Missing hasNext.
      expect(
        () => NativeHomeResultMapper.fromEngineData(
          data: const <String, Object?>{
            'items': <Object?>[],
            'pagination': <String, Object?>{},
          },
          sourceId: 'nicomanga',
          page: 1,
        ),
        throwsFormatException,
      );
    });
  });

  group('GenericHttpSource native home routing', () {
    test(
      'getList routes enrolled home to executor, preserving numerics',
      () async {
        final adapter = _FakeAdapter(
          const AdapterSearchResult(items: [], hasNextPage: false),
        );
        final executor = _FakeNativeExecutor(
          _nativePage(hasNext: true, totalPages: 274, totalItems: 1000),
        );
        final source = _source(
          adapter: adapter,
          executor: executor,
          policy: const NativeHomeRoutePolicy(
            verificationEnabled: true,
            enrolledHomeKeys: {'nicomanga@1.3.5:home'},
          ),
        );

        final result = await source.getList(page: 1, onCancel: (_) {});

        expect(executor.calls, 1);
        expect(executor.lastPage, 1);
        expect(adapter.searchCalls, 0);
        expect(result.contents, hasLength(1));
        expect(result.currentPage, 1);
        expect(result.totalPages, 274);
        expect(result.totalCount, 1000);
        expect(result.hasNext, isTrue);
        expect(result.hasPrevious, isFalse);
      },
    );

    test('numeric page 2 keeps hasPrevious and executor page', () async {
      final adapter = _FakeAdapter(
        const AdapterSearchResult(items: [], hasNextPage: false),
      );
      final executor = _FakeNativeExecutor(_nativePage(hasNext: false));
      final source = _source(
        adapter: adapter,
        executor: executor,
        policy: const NativeHomeRoutePolicy(
          verificationEnabled: true,
          enrolledHomeKeys: {'nicomanga@1.3.5:home'},
        ),
      );

      final result = await source.getList(page: 2, onCancel: (_) {});

      expect(executor.lastPage, 2);
      expect(result.currentPage, 2);
      expect(result.hasPrevious, isTrue);
      expect(result.hasNext, isFalse);
      // Mapper totalPages absent: same derivation as the Dart path.
      expect(result.totalPages, 2);
      expect(result.totalCount, 1);
    });

    test('executor failure propagates with no Dart fallback', () async {
      final adapter = _FakeAdapter(
        const AdapterSearchResult(items: [], hasNextPage: false),
      );
      final executor = _FakeNativeExecutor(_nativePage(hasNext: true))
        ..errorToThrow = StateError('engine authRequired');
      final source = _source(
        adapter: adapter,
        executor: executor,
        policy: const NativeHomeRoutePolicy(
          verificationEnabled: true,
          enrolledHomeKeys: {'nicomanga@1.3.5:home'},
        ),
      );

      await expectLater(source.getList(page: 1), throwsStateError);
      expect(adapter.searchCalls, 0);
    });

    test('route off uses the Dart adapter', () async {
      final adapter = _FakeAdapter(_nativePage(hasNext: true, totalPages: 5));
      final executor = _FakeNativeExecutor(_nativePage(hasNext: true));
      final source = _source(adapter: adapter, executor: executor);

      final result = await source.getList(page: 1);

      expect(executor.calls, 0);
      expect(adapter.searchCalls, 1);
      expect(result.hasNext, isTrue);
    });

    test('unenrolled revision uses the Dart adapter', () async {
      final adapter = _FakeAdapter(
        const AdapterSearchResult(items: [], hasNextPage: false),
      );
      final executor = _FakeNativeExecutor(_nativePage(hasNext: true));
      final source = GenericHttpSource(
        rawConfig: <String, dynamic>{
          'source': 'nicomanga',
          'baseUrl': 'https://nicomanga.com',
          'version': '9.9.9',
        },
        dio: Dio(),
        logger: Logger(),
        adapterOverride: adapter,
        nativeHomeExecutor: executor,
        nativeHomePolicy: const NativeHomeRoutePolicy(
          verificationEnabled: true,
          enrolledHomeKeys: {'nicomanga@1.3.5:home'},
        ),
      );

      await source.getList(page: 1);

      expect(executor.calls, 0);
      expect(adapter.searchCalls, 1);
    });

    test('query search never routes even when enabled', () async {
      final adapter = _FakeAdapter(
        const AdapterSearchResult(items: [], hasNextPage: false),
      );
      final executor = _FakeNativeExecutor(_nativePage(hasNext: true));
      final source = _source(
        adapter: adapter,
        executor: executor,
        policy: const NativeHomeRoutePolicy(
          verificationEnabled: true,
          enrolledHomeKeys: {'nicomanga@1.3.5:home'},
        ),
      );

      await source.search(const SearchFilter(query: 'naruto', page: 1));

      expect(executor.calls, 0);
      expect(adapter.searchCalls, 1);
    });

    test('fromEngineData maps classifications losslessly without fabricating absent category or language', () {
      final result = NativeHomeResultMapper.fromEngineData(
        data: const <String, Object?>{
          'items': <Object?>[
            <String, Object?>{
              'id': 'manga1',
              'title': 'Mixed Taxonomy',
              'coverUrl': 'https://example.com/c.jpg',
              'sourceId': 'mangadex',
              'classifications': <Object?>[
                <String, Object?>{
                  'kind': 'genre',
                  'label': 'Action',
                  'sourceKey': 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee',
                  'target': <String, Object?>{
                    'filterKind': 'genre',
                    'value': 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee',
                  },
                },
                <String, Object?>{
                  'kind': 'tag',
                  'label': 'Action',
                  'sourceKey': 'ffffffff-1111-2222-3333-444444444444',
                  'target': <String, Object?>{
                    'filterKind': 'tag_theme',
                    'value': 'theme-action',
                  },
                },
                <String, Object?>{
                  'kind': 'author',
                  'label': 'Hanse',
                  'sourceKey': '12345678-1234-1234-1234-123456789012',
                },
                <String, Object?>{
                  'kind': 'artist',
                  'label': 'Jungeon',
                  'sourceKey': '87654321-4321-4321-4321-210987654321',
                },
                <String, Object?>{
                  'kind': 'unclassified',
                  'label': 'Special Badge',
                },
              ],
            },
          ],
          'pagination': <String, Object?>{'hasNext': false},
        },
        sourceId: 'mangadex',
        page: 1,
      );

      final content = result.items.single;
      expect(content.tags, hasLength(5));

      final genreAction = content.tags[0];
      expect(genreAction.type, 'genre');
      expect(genreAction.name, 'Action');
      expect(genreAction.id, 0);
      expect(genreAction.sourceKey, 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee');
      expect(genreAction.targetFilterKind, 'genre');
      expect(genreAction.targetValue, 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee');

      final tagAction = content.tags[1];
      expect(tagAction.type, 'tag');
      expect(tagAction.name, 'Action');
      expect(tagAction.sourceKey, 'ffffffff-1111-2222-3333-444444444444');
      expect(tagAction.targetFilterKind, 'tag_theme');
      expect(tagAction.targetValue, 'theme-action');

      expect(content.artists, ['Jungeon']);
      expect(content.language, isEmpty);
      expect(content.category, isEmpty);
      expect(content.getTagsByType('category'), isEmpty);
      expect(content.getTagsByType('language'), isEmpty);
    });

    test('enrolled search and tagFeed route through NativeSearchExecutor preserving target kind', () async {
      final adapter = _FakeAdapter(
        const AdapterSearchResult(items: [], hasNextPage: false),
      );
      final searchExec = _FakeNativeSearchExecutor(_nativePage(hasNext: true));
      final source = _source(
        adapter: adapter,
        searchExecutor: searchExec,
        policy: const NativeHomeRoutePolicy(
          verificationEnabled: true,
          enrolledSearchKeys: {'nicomanga@1.3.5:search'},
          enrolledTagFeedKeys: {'nicomanga@1.3.5:tagFeed'},
        ),
      );

      await source.search(const SearchFilter(query: 'naruto', page: 2));
      expect(searchExec.searchCalls, 1);
      expect(searchExec.lastFilter?.query, 'naruto');
      expect(searchExec.lastPage, 2);
      expect(adapter.searchCalls, 0);

      await source.search(
        SearchFilter(
          includeTags: const [
            FilterItem(id: 0, name: 'genre:Action', type: 'genre'),
          ],
          page: 1,
        ),
      );
      expect(searchExec.tagFeedCalls, 1);
      expect(searchExec.lastTag?.targetFilterKind, 'genre');
      expect(searchExec.lastTag?.targetValue, 'Action');
      expect(adapter.searchCalls, 0);
    });

    test('unambiguous TAGTAP query+includeTags routes to native tagFeed while mixed free-text and unenrolled stay on Dart', () async {
      final adapter = _FakeAdapter(
        const AdapterSearchResult(items: [], hasNextPage: false),
      );
      final searchExec = _FakeNativeSearchExecutor(_nativePage(hasNext: true));
      final enrolledSource = _source(
        adapter: adapter,
        searchExecutor: searchExec,
        policy: const NativeHomeRoutePolicy(
          verificationEnabled: true,
          enrolledSearchKeys: {'nicomanga@1.3.5:search'},
          enrolledTagFeedKeys: {'nicomanga@1.3.5:tagFeed'},
        ),
      );

      // 1) DetailScreen TAGTAP-style plain tag: query='Fantasy', includeTags=[tag:fantasy]
      await enrolledSource.search(
        SearchFilter(
          query: 'Fantasy',
          includeTags: const [FilterItem(id: 0, name: 'fantasy', type: 'tag')],
          page: 1,
        ),
      );
      expect(searchExec.tagFeedCalls, 1);
      expect(searchExec.lastTag?.type, 'tag');
      expect(searchExec.lastTag?.targetFilterKind, 'tag');
      expect(searchExec.lastTag?.targetValue, 'fantasy');
      expect(adapter.searchCalls, 0);

      // 2) Typed creator prefix matching item.type: query='artist:Toki Hayama'
      await enrolledSource.search(
        SearchFilter(
          query: 'artist:Toki Hayama',
          includeTags: const [
            FilterItem(id: 0, name: 'toki-hayama', type: 'artist'),
          ],
          page: 1,
        ),
      );
      expect(searchExec.tagFeedCalls, 2);
      expect(searchExec.lastTag?.type, 'artist');
      expect(searchExec.lastTag?.targetFilterKind, 'artist');
      expect(searchExec.lastTag?.targetValue, 'toki-hayama');
      expect(adapter.searchCalls, 0);

      // 3) Mixed free-text + tag filter must NOT route to tagFeed (falls back to Dart).
      await enrolledSource.search(
        SearchFilter(
          query: 'isekai adventure',
          includeTags: const [FilterItem(id: 0, name: 'fantasy', type: 'tag')],
          page: 1,
        ),
      );
      expect(searchExec.tagFeedCalls, 2);
      expect(adapter.searchCalls, 1);

      // 4) Prefix type mismatch must NOT route to tagFeed.
      await enrolledSource.search(
        SearchFilter(
          query: 'author:Toki Hayama',
          includeTags: const [
            FilterItem(id: 0, name: 'toki-hayama', type: 'artist'),
          ],
          page: 1,
        ),
      );
      expect(searchExec.tagFeedCalls, 2);
      expect(adapter.searchCalls, 2);

      // 5) Unenrolled source keeps legacy Dart adapter.
      final unenrolledSource = _source(
        adapter: adapter,
        searchExecutor: searchExec,
        policy: const NativeHomeRoutePolicy(verificationEnabled: false),
      );
      await unenrolledSource.search(
        SearchFilter(
          query: 'Fantasy',
          includeTags: const [FilterItem(id: 0, name: 'fantasy', type: 'tag')],
          page: 1,
        ),
      );
      expect(searchExec.tagFeedCalls, 2);
      expect(adapter.searchCalls, 3);
    });
  });
}
