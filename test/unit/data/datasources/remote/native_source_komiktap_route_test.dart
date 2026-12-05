import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:kuron_native/kuron_native.dart';
import 'package:kuron_special/kuron_special.dart';
import 'package:logger/logger.dart';
import 'package:nhasixapp/data/datasources/remote/native_source_client.dart';

class _RecordingKomiktapChannel extends SourceEngineChannel {
  final List<String> operations = [];
  final List<Map<String, Object?>> paramsHistory = [];
  bool throwOnExecute = false;

  @override
  Future<bool> configureSource({
    required String sourceId,
    required String configRevision,
    required Map<String, Object?> config,
  }) async =>
      true;

  @override
  Future<SourceEngineReply> execute({
    required String requestId,
    required String sourceId,
    required String configRevision,
    required String operation,
    Map<String, Object?> params = const <String, Object?>{},
  }) async {
    operations.add(operation);
    paramsHistory.add(Map<String, Object?>.from(params));

    if (throwOnExecute) {
      throw const SourceEngineException(
        code: 'network',
        retryable: true,
        diagnostics: <String, String>{'message': 'simulated native failure'},
      );
    }

    switch (operation) {
      case 'home':
        final page = (params['page'] as int?) ?? 1;
        return SourceEngineReply(
          version: 1,
          requestId: requestId,
          status: SourceEngineStatus.ok,
          data: <String, Object?>{
            'items': <Object?>[
              <String, Object?>{
                'id': page == 1 ? 'solo-leveling' : 'doctors-rebirth',
                'sourceId': 'komiktap',
                'title': page == 1 ? 'Solo Leveling' : "Doctor's Rebirth",
                'coverUrl': 'https://cdn.ktapk.org/covers/sample.jpg',
                'classifications': const <Object?>[
                  <String, Object?>{'kind': 'tag', 'label': 'Action'},
                ],
              },
            ],
            'pagination': <String, Object?>{
              'hasNext': page < 3,
              'nextToken': page < 3 ? 'tok-p${page + 1}' : null,
              'currentPage': page,
              'totalPages': 3,
              'totalItems': 60,
              'perPage': 20,
            },
          },
        );
      case 'detail':
        return SourceEngineReply(
          version: 1,
          requestId: requestId,
          status: SourceEngineStatus.ok,
          data: const <String, Object?>{
            'id': 'doctors-rebirth',
            'sourceId': 'komiktap',
            'title': "Doctor's Rebirth",
            'description': 'A surgeon gets a second chance at life.',
            'coverUrl': 'https://cdn.ktapk.org/covers/doctors-rebirth.jpg',
            'status': 'Ongoing',
            'pageCount': 2,
            'classifications': <Object?>[
              <String, Object?>{'kind': 'tag', 'label': 'Drama'},
            ],
            'chapters': <Object?>[
              <String, Object?>{
                'id': 'doctors-rebirth/12',
                'rawId': '12',
                'title': 'The Second Operation',
                'url': 'doctors-rebirth/12',
                'date': '2026-11-20T10:00:00Z',
                'pages': 48,
              },
              <String, Object?>{
                'id': 'doctors-rebirth/11',
                'rawId': '11',
                'title': 'Recovery',
                'url': 'doctors-rebirth/11',
              },
            ],
          },
        );
      case 'reader':
        return SourceEngineReply(
          version: 1,
          requestId: requestId,
          status: SourceEngineStatus.ok,
          data: <String, Object?>{
            'chapterId': params['chapterId'],
            'referer': 'https://ktapk.org',
            'globalHeaders': const <String, Object?>{
              'Accept': 'application/json',
              'User-Agent': 'Kuron/2.0',
            },
            'prevChapterId': 'doctors-rebirth/11',
            'nextChapterId': 'doctors-rebirth/13',
            'pages': const <Object?>[
              <String, Object?>{
                'pageNumber': 1,
                'url': 'https://cdn.ktapk.org/chapters/doctors-rebirth/12/01.jpg',
                'kind': 'directImage',
              },
              <String, Object?>{
                'pageNumber': 2,
                'url': 'https://cdn.ktapk.org/chapters/doctors-rebirth/12/02.jpg',
                'kind': 'directImage',
              },
            ],
          },
        );
      default:
        throw UnsupportedError('Unexpected op $operation');
    }
  }
}

class _FakeSessionAdapter implements WebViewSessionAdapter {
  final List<String> requestedUrls = [];

  @override
  Future<Response<T>> requestWithBypass<T>(
    String url, {
    Options? options,
    CancelToken? cancelToken,
    bool forceBypass = false,
  }) async {
    requestedUrls.add(url);
    return Response<T>(
      requestOptions: RequestOptions(path: url),
      statusCode: 200,
      data: <String, dynamic>{
        'data': <String, dynamic>{
          'items': const <dynamic>[],
          'pagination': const <String, dynamic>{
            'page': 1,
            'totalPages': 1,
            'total': 0,
            'perPage': 20,
          },
        },
      } as T,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final rawKomiktapConfig = <String, dynamic>{
    'source': 'komiktap',
    'version': '1.1.11',
    'baseUrl': 'https://ktapk.org',
    'api': <String, dynamic>{
      'enabled': true,
      'url': 'https://ktapk.org',
      'endpoints': <String, dynamic>{
        'allGalleries': <String, dynamic>{
          'path': '/api/v2/catalog/comics',
          'params': <String, dynamic>{'page': '{page}', 'perPage': '20'},
        },
        'detail': <String, dynamic>{'path': '/api/v2/catalog/comics/{id}'},
        'images': <String, dynamic>{
          'path': '/api/v2/catalog/comics/{id}/chapters/{chapter}',
        },
      },
      'list': <String, dynamic>{
        'items': r'$.data.items[*]',
        'pagination': <String, dynamic>{
          'currentPage': <String, dynamic>{'path': r'$.data.pagination.page'},
          'totalPages': <String, dynamic>{
            'path': r'$.data.pagination.totalPages',
          },
          'total': <String, dynamic>{'path': r'$.data.pagination.total'},
          'limit': <String, dynamic>{'path': r'$.data.pagination.perPage'},
        },
        'fields': <String, dynamic>{
          'id': <String, dynamic>{'selector': r'$.id'},
          'title': <String, dynamic>{'selector': r'$.title'},
          'coverUrl': <String, dynamic>{'selector': r'$.coverUrl'},
        },
      },
      'detail': <String, dynamic>{
        'fields': <String, dynamic>{
          'id': <String, dynamic>{'selector': r'$.data.id'},
          'title': <String, dynamic>{'selector': r'$.data.title'},
          'coverUrl': <String, dynamic>{'selector': r'$.data.coverUrl'},
        },
        'chapters': <String, dynamic>{
          'items': r'$.data.chapters[*]',
          'fields': <String, dynamic>{
            'id': <String, dynamic>{'selector': r'$.number'},
            'title': <String, dynamic>{'selector': r'$.title'},
          },
          'composeIdWithContentId': true,
          'idJoiner': '/',
        },
      },
      'images': <String, dynamic>{
        'mode': 'direct',
        'items': r'$.data.pages[*]',
      },
    },
  };

  test(
    'KomiktapSourceFactory routes enrolled Dev list, Detail, and Reader through normal entry with no post-dispatch fallback',
    () async {
      final channel = _RecordingKomiktapChannel();
      final client = NativeSourceHomeClient(channel: channel);
      final sessionAdapter = _FakeSessionAdapter();

      final factory = KomiktapSourceFactory(
        dio: Dio(),
        sessionAdapter: sessionAdapter,
        logger: Logger(),
        nativeHomeExecutor: client,
        nativeSearchExecutor: client,
        nativeHomePolicy: const NativeHomeRoutePolicy(
          verificationEnabled: true,
          enrolledHomeKeys: {'komiktap@1.1.11:home'},
        ),
        nativeDetailExecutor: client,
        nativeDetailPolicy: const NativeDetailRoutePolicy(
          verificationEnabled: true,
          enrolledDetailKeys: {'komiktap@1.1.11:detail'},
        ),
        nativeReaderExecutor: client,
        nativeReaderPolicy: const NativeReaderRoutePolicy(
          verificationEnabled: true,
          enrolledReaderKeys: {'komiktap@1.1.11:reader'},
        ),
      );

      final source = factory.create(rawKomiktapConfig);

      // Page 1 + Next (page 2)
      final p1 = await source.getList(page: 1);
      final p2 = await source.getList(page: 2);
      expect(p1.contents.single.id, 'solo-leveling');
      expect(p1.hasNext, isTrue);
      expect(p1.totalPages, 3);
      expect(p2.contents.single.id, 'doctors-rebirth');
      expect(channel.operations.sublist(0, 2), ['home', 'home']);
      expect(channel.paramsHistory[0]['page'], 1);
      expect(channel.paramsHistory[1]['page'], 2);

      // Detail preserves composite chapter identity
      final detail = await source.getDetail('doctors-rebirth');
      expect(detail.id, 'doctors-rebirth');
      expect(detail.chapters, isNotNull);
      expect(detail.chapters!.map((c) => c.id).toList(), [
        'doctors-rebirth/12',
        'doctors-rebirth/11',
      ]);

      // Reader receives composite chapter identity and returns ordered pages
      final chapterData = await source.getChapterImages('doctors-rebirth/12');
      expect(chapterData, isNotNull);
      expect(chapterData!.images, [
        'https://cdn.ktapk.org/chapters/doctors-rebirth/12/01.jpg',
        'https://cdn.ktapk.org/chapters/doctors-rebirth/12/02.jpg',
      ]);
      expect(chapterData.prevChapterId, 'doctors-rebirth/11');
      expect(chapterData.nextChapterId, 'doctors-rebirth/13');
      expect(channel.operations, ['home', 'home', 'detail', 'reader']);
      expect(sessionAdapter.requestedUrls, isEmpty);

      // No post-dispatch fallback on enrolled native failure
      channel.throwOnExecute = true;
      await expectLater(
        source.getList(page: 1),
        throwsA(isA<SourceEngineException>()),
      );
      expect(sessionAdapter.requestedUrls, isEmpty);
    },
  );

  test(
    'KomiktapSourceFactory preserves Special WebViewSessionAdapter behavior when verification is disabled',
    () async {
      final channel = _RecordingKomiktapChannel();
      final client = NativeSourceHomeClient(channel: channel);
      final sessionAdapter = _FakeSessionAdapter();

      final factory = KomiktapSourceFactory(
        dio: Dio(),
        sessionAdapter: sessionAdapter,
        logger: Logger(),
        nativeHomeExecutor: client,
        nativeHomePolicy: const NativeHomeRoutePolicy(
          verificationEnabled: false,
          enrolledHomeKeys: {'komiktap@1.1.11:home'},
        ),
      );

      final source = factory.create(rawKomiktapConfig);
      final p1 = await source.getList(page: 1);
      expect(p1.contents, isEmpty);
      expect(channel.operations, isEmpty);
      expect(sessionAdapter.requestedUrls, hasLength(1));
    },
  );
}
