import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

class _FakeRestHomeExecutor
    implements NativeHomeExecutor, NativeSearchExecutor {
  int homeCalls = 0;
  int searchCalls = 0;

  @override
  Future<AdapterSearchResult> fetchHome({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    required int page,
    OnCancelRegister? onCancel,
  }) async {
    homeCalls++;
    return NativeHomeResultMapper.fromEngineData(
      sourceId: sourceId,
      page: page,
      data: const <String, Object?>{
        'items': <Object?>[
          <String, Object?>{
            'id': '32d76d19-8a05-4db0-9fc2-e0b0648fe9d0',
            'sourceId': 'mangadex',
            'title': 'Na Honjaman Level-Up',
            'classifications': <Object?>[
              <String, Object?>{
                'kind': 'author',
                'label': 'Chugong',
                'sourceKey': 'author-uuid-1',
              },
              <String, Object?>{
                'kind': 'artist',
                'label': 'DUBU',
                'sourceKey': 'artist-uuid-1',
              },
            ],
          },
        ],
        'pagination': <String, Object?>{
          'hasNext': true,
          'currentPage': 1,
          'totalPages': 2,
          'totalItems': 45,
        },
      },
    );
  }

  @override
  Future<AdapterSearchResult> fetchSearch({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    required SearchFilter filter,
    OnCancelRegister? onCancel,
  }) async {
    searchCalls++;
    return NativeHomeResultMapper.fromEngineData(
      sourceId: sourceId,
      page: filter.page,
      data: const <String, Object?>{
        'items': <Object?>[],
        'pagination': <String, Object?>{'hasNext': false, 'currentPage': 1},
      },
    );
  }

  @override
  Future<AdapterSearchResult> fetchTagFeed({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    required Tag tag,
    required int page,
    OnCancelRegister? onCancel,
  }) => throw UnimplementedError();

  @override
  Future<Map<String, Object?>> fetchSearchForm({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    OnCancelRegister? onCancel,
  }) => throw UnimplementedError();

  @override
  Future<Map<String, Object?>> submitForm({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    required Map<String, Object?> values,
    int page = 1,
    OnCancelRegister? onCancel,
  }) => throw UnimplementedError();
}

class _FakeRestDetailExecutor implements NativeDetailExecutor {
  int detailCalls = 0;
  String? lastVolume;
  String? lastLanguage;
  String? lastScanGroup;

  @override
  Future<AdapterDetailResult> fetchDetail({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    required String contentId,
    String? language,
    String? scanGroup,
    OnCancelRegister? onCancel,
  }) async {
    detailCalls++;
    return NativeDetailResultMapper.detailFromEngineData(
      sourceId: sourceId,
      contentId: contentId,
      data: const <String, Object?>{
        'id': '32d76d19-8a05-4db0-9fc2-e0b0648fe9d0',
        'sourceId': 'mangadex',
        'title': 'Na Honjaman Level-Up',
        'classifications': <Object?>[
          <String, Object?>{
            'kind': 'genre',
            'label': 'Action',
            'sourceKey': '391b0423-d847-456f-aff0-8b0cfc03066b',
            'target': <String, Object?>{
              'filterKind': 'genre',
              'value': '391b0423-d847-456f-aff0-8b0cfc03066b',
            },
          },
          <String, Object?>{
            'kind': 'author',
            'label': 'Chugong',
            'sourceKey': 'author-uuid-1',
          },
          <String, Object?>{
            'kind': 'artist',
            'label': 'DUBU',
            'sourceKey': 'artist-uuid-1',
          },
        ],
      },
    );
  }

  @override
  Future<NativeChaptersResult> fetchChapters({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    required String contentId,
    String? language,
    String? scanGroup,
    String? volume,
    int? page,
    int? offset,
    int? limit,
    String? pageToken,
    OnCancelRegister? onCancel,
  }) async {
    lastLanguage = language;
    lastScanGroup = scanGroup;
    lastVolume = volume;
    if (pageToken == 'cross-lane-invalid') {
      throw StateError('invalidContinuation');
    }
    return NativeDetailResultMapper.chaptersFromEngineData(
      sourceId: sourceId,
      data: const <String, Object?>{
        'chapters': <Object?>[
          <String, Object?>{
            'id': 'uuid-ch10-en',
            'title': 'Ch. 10 - Awakening',
            'url': 'uuid-ch10-en',
            'language': 'en',
            'scanGroup': 'Group Alpha',
          },
          <String, Object?>{
            'id': 'uuid-ch10-id',
            'title': 'Ch. 10 - Kebangkitan',
            'url': 'https://mangaplus.shueisha.co.jp/viewer/100',
            'language': 'id',
            'scanGroup': 'Group Indo',
            'externalUrl': 'https://mangaplus.shueisha.co.jp/viewer/100',
            'isExternal': true,
          },
        ],
        'pagination': <String, Object?>{
          'hasNext': true,
          'nextToken': 'tok-p2',
          'currentPage': 1,
          'totalPages': 2,
        },
      },
    );
  }
}

void main() {
  final mangadexConfig = <String, dynamic>{
    'source': 'mangadex',
    'version': '1.1.14',
    'baseUrl': 'https://api.mangadex.org',
    'api': <String, dynamic>{
      'endpoints': <String, dynamic>{
        'allGalleries': '/manga?limit=30&offset={offset}',
        'search': '/manga?title={query}&limit=30&offset={offset}',
        'detail': '/manga/{id}',
      },
    },
  };

  test('GenericSourceFactory routes enrolled MangaDex REST home/search/detail under Dev policy while keeping production off', () async {
    final homeExec = _FakeRestHomeExecutor();
    final detailExec = _FakeRestDetailExecutor();

    final devFactory = GenericSourceFactory(
      dio: Dio(),
      logger: Logger(),
      nativeHomeExecutor: homeExec,
      nativeSearchExecutor: homeExec,
      nativeHomePolicy: const NativeHomeRoutePolicy(
        verificationEnabled: true,
        enrolledHomeKeys: {'mangadex@1.1.14:home'},
        enrolledSearchKeys: {'mangadex@1.1.14:search'},
      ),
      nativeDetailExecutor: detailExec,
      nativeDetailPolicy: const NativeDetailRoutePolicy(
        verificationEnabled: true,
        enrolledDetailKeys: {'mangadex@1.1.14:detail'},
        enrolledChaptersKeys: {'mangadex@1.1.14:chapters'},
      ),
    );

    final devSource = devFactory.create(mangadexConfig);
    final home = await devSource.getList(page: 1);
    expect(homeExec.homeCalls, 1);
    expect(home.contents.single.artists, contains('DUBU'));

    await devSource.search(const SearchFilter(query: 'kingdom', page: 1));
    expect(homeExec.searchCalls, 1);

    final detail = await devSource.getDetail(
      '32d76d19-8a05-4db0-9fc2-e0b0648fe9d0',
    );
    expect(detailExec.detailCalls, 1);
    expect(
      detail.tags.firstWhere((t) => t.name == 'Action').sourceKey,
      '391b0423-d847-456f-aff0-8b0cfc03066b',
    );
    expect(
      detail.tags.firstWhere((t) => t.type == 'author').sourceKey,
      'author-uuid-1',
    );
    expect(detail.getTagsByType('author').map((t) => t.name), ['Chugong']);
    expect(detail.artists, ['DUBU']);

    final chapters = await devSource.getChapters(
      '32d76d19-8a05-4db0-9fc2-e0b0648fe9d0',
      language: 'en',
      scanGroup: 'Group Alpha',
      volume: '2',
      page: 1,
    );
    expect(detailExec.lastLanguage, 'en');
    expect(detailExec.lastScanGroup, 'Group Alpha');
    expect(detailExec.lastVolume, '2');
    expect(chapters, hasLength(2));
    expect(chapters[0].id, 'uuid-ch10-en');
    expect(chapters[0].language, 'en');
    expect(chapters[0].scanGroup, 'Group Alpha');
    expect(chapters[0].isExternal, isFalse);
    expect(chapters[1].id, 'uuid-ch10-id');
    expect(chapters[1].language, 'id');
    expect(chapters[1].isExternal, isTrue);
    expect(
      chapters[1].externalUrl,
      'https://mangaplus.shueisha.co.jp/viewer/100',
    );
  });
}
