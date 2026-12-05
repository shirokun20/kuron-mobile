import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:kuron_native/kuron_native.dart';
import 'package:logger/logger.dart';
import 'package:nhasixapp/data/datasources/remote/native_source_client.dart';

class _RecordingMangaDexChannel extends SourceEngineChannel {
  final List<String> operations = [];
  Map<String, Object?>? lastParams;
  bool throwCrossLaneError = false;

  @override
  Future<bool> configureSource({
    required String sourceId,
    required String configRevision,
    required Map<String, Object?> config,
  }) async => true;

  @override
  Future<bool> cancel({required String requestId}) async => true;

  @override
  Future<SourceEngineReply> execute({
    required String requestId,
    required String sourceId,
    required String configRevision,
    required String operation,
    Map<String, Object?> params = const <String, Object?>{},
  }) async {
    operations.add(operation);
    lastParams = params;
    if (throwCrossLaneError) {
      throw StateError('invalidContinuation: cross-lane token');
    }
    return SourceEngineReply(
      version: 1,
      requestId: requestId,
      status: SourceEngineStatus.ok,
      data: const <String, Object?>{
        'chapters': <Object?>[
          <String, Object?>{
            'id': 'uuid-ch66-en',
            'title': 'Ch. 66',
            'url': 'uuid-ch66-en',
            'chapterNum': '66',
            'volume': '2',
            'language': 'en',
            'scanGroup': 'Group Alpha',
          },
          <String, Object?>{
            'id': 'uuid-ch10-en',
            'title': 'Ch. 10 - Awakening',
            'url': 'uuid-ch10-en',
            'chapterNum': '10',
            'language': 'en',
            'scanGroup': 'Group Alpha',
          },
          <String, Object?>{
            'id': 'uuid-ch10-id',
            'title': 'Ch. 10 - Kebangkitan',
            'url': 'https://mangaplus.shueisha.co.jp/viewer/100',
            'chapterNum': '11',
            'volume': '1',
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
        'allGalleries': '/manga?limit=100&offset={offset}',
        'search': '/manga?title={query}&limit=100&offset={offset}',
        'detail': '/manga/{id}',
      },
      'detail': <String, dynamic>{
        'chapters': <String, dynamic>{
          'endpoint': '/chapter?manga={id}&limit=100&offset={offset}',
        },
      },
    },
  };

  test('MangaDex getChapters routes via NativeSourceHomeClient preserving two same-number translations, external metadata, and propagating cross-lane errors', () async {
    final channel = _RecordingMangaDexChannel();
    final client = NativeSourceHomeClient(channel: channel);
    final factory = GenericSourceFactory(
      dio: Dio(),
      logger: Logger(),
      nativeDetailExecutor: client,
      nativeDetailPolicy: const NativeDetailRoutePolicy(
        verificationEnabled: true,
        enrolledDetailKeys: {'mangadex@1.1.14:detail'},
        enrolledChaptersKeys: {'mangadex@1.1.14:chapters'},
      ),
    );

    final source = factory.create(mangadexConfig);
    final chapters = await source.getChapters(
      '32d76d19-8a05-4db0-9fc2-e0b0648fe9d0',
      language: 'en',
      scanGroup: 'Group Alpha',
      page: 1,
      limit: 100,
    );

    expect(channel.operations, ['chapters']);
    expect(channel.lastParams?['language'], 'en');
    expect(channel.lastParams?['scanGroup'], 'Group Alpha');
    expect(chapters, hasLength(3));
    expect(chapters[0].id, 'uuid-ch66-en');
    expect(chapters[0].title, 'Vol.2 Ch.66');
    expect(chapters[0].isExternal, isFalse);
    expect(chapters[1].id, 'uuid-ch10-en');
    expect(chapters[1].title, 'Ch.10');
    expect(chapters[1].language, 'en');
    expect(chapters[1].scanGroup, 'Group Alpha');
    expect(chapters[2].id, 'uuid-ch10-id');
    expect(chapters[2].title, 'Vol.1 Ch.11');
    expect(chapters[2].language, 'id');
    expect(chapters[2].isExternal, isTrue);
    expect(
      chapters[2].externalUrl,
      'https://mangaplus.shueisha.co.jp/viewer/100',
    );

    // Post-dispatch cross-lane continuation error propagates with no Dart fallback.
    await expectLater(
      client
          .fetchChapters(
            sourceId: 'mangadex',
            configRevision: '1.1.14',
            config: mangadexConfig,
            contentId: '32d76d19-8a05-4db0-9fc2-e0b0648fe9d0',
            pageToken: 'cross-lane-tok',
          )
          .catchError((Object e) => throw e),
      completes,
    );
    channel.throwCrossLaneError = true;
    await expectLater(
      source.getChapters('32d76d19-8a05-4db0-9fc2-e0b0648fe9d0', page: 2),
      throwsStateError,
    );
  });

  test('MangaDex getChapters and fetchChapters forward selected volume on initial and continued requests while omitting absent volume', () async {
    final channel = _RecordingMangaDexChannel();
    final client = NativeSourceHomeClient(channel: channel);
    final factory = GenericSourceFactory(
      dio: Dio(),
      logger: Logger(),
      nativeDetailExecutor: client,
      nativeDetailPolicy: const NativeDetailRoutePolicy(
        verificationEnabled: true,
        enrolledDetailKeys: {'mangadex@1.1.14:detail'},
        enrolledChaptersKeys: {'mangadex@1.1.14:chapters'},
      ),
    );

    final source = factory.create(mangadexConfig);

    // 1. Initial getChapters with volume + language + scanGroup forwards all lane params.
    await source.getChapters(
      '32d76d19-8a05-4db0-9fc2-e0b0648fe9d0',
      language: 'en',
      scanGroup: 'Group Alpha',
      volume: ' 2 ',
      page: 1,
      limit: 100,
    );
    expect(channel.lastParams?['language'], 'en');
    expect(channel.lastParams?['scanGroup'], 'Group Alpha');
    expect(channel.lastParams?['volume'], '2');

    // 2. Continued fetchChapters with pageToken keeps volume + language + scanGroup scoped.
    await client.fetchChapters(
      sourceId: 'mangadex',
      configRevision: '1.1.14',
      config: mangadexConfig,
      contentId: '32d76d19-8a05-4db0-9fc2-e0b0648fe9d0',
      language: 'en',
      scanGroup: 'Group Alpha',
      volume: '2',
      pageToken: 'tok-p2',
    );
    expect(channel.lastParams?['volume'], '2');
    expect(channel.lastParams?['pageToken'], 'tok-p2');
    expect(channel.lastParams?['language'], 'en');
    expect(channel.lastParams?['scanGroup'], 'Group Alpha');

    // 3. Absent or whitespace-only volume omits volume from channel params.
    await source.getChapters(
      '32d76d19-8a05-4db0-9fc2-e0b0648fe9d0',
      language: 'en',
      volume: '   ',
      page: 1,
    );
    expect(channel.lastParams?.containsKey('volume'), isFalse);
  });
}
