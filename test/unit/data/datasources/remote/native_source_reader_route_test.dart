import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:kuron_native/kuron_native.dart';
import 'package:logger/logger.dart';
import 'package:nhasixapp/data/datasources/remote/native_source_client.dart';

class _RecordingReaderChannel extends SourceEngineChannel {
  final List<String> operations = [];
  final List<String> cancelledRequestIds = [];
  Map<String, Object?>? lastParams;
  int configureCalls = 0;

  @override
  Future<bool> configureSource({
    required String sourceId,
    required String configRevision,
    required Map<String, Object?> config,
  }) async {
    configureCalls++;
    return true;
  }

  @override
  Future<bool> cancel({required String requestId}) async {
    cancelledRequestIds.add(requestId);
    return true;
  }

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
    return SourceEngineReply(
      version: 1,
      requestId: requestId,
      status: SourceEngineStatus.ok,
      data: const <String, Object?>{
        'chapterId': 'manga1/ch-2.html',
        'referer': 'https://nicomanga.com/manga1/ch-2.html',
        'globalHeaders': <String, Object?>{
          'Referer': 'https://nicomanga.com/',
          'User-Agent': 'Mozilla/5.0',
        },
        'prevChapterId': 'manga1/ch-1.html',
        'nextChapterId': 'manga1/ch-3.html',
        'pages': <Object?>[
          <String, Object?>{
            'pageNumber': 1,
            'url': 'https://cdn.example.com/1.webp',
            'kind': 'directImage',
          },
          <String, Object?>{
            'pageNumber': 2,
            'url': 'https://cdn.example.com/spacer.webp',
            'kind': 'directImage',
          },
          <String, Object?>{
            'pageNumber': 3,
            'url': 'https://cdn.example.com/2.webp',
            'kind': 'directImage',
          },
          <String, Object?>{
            'pageNumber': 4,
            'url': 'https://cdn.example.com/spacer.webp',
            'kind': 'directImage',
          },
        ],
      },
    );
  }
}

void main() {
  final rawNicomangaConfig = <String, dynamic>{
    'source': 'nicomanga',
    'version': '1.3.5',
    'baseUrl': 'https://nicomanga.com',
    'scraper': <String, dynamic>{
      'urlPatterns': <String, dynamic>{'chapter': '/{id}'},
    },
  };

  test('GenericSourceFactory wires NativeSourceHomeClient for enrolled Reader, preserving order, repeated URLs, prev/next, and cancellation', () async {
    final channel = _RecordingReaderChannel();
    final client = NativeSourceHomeClient(channel: channel);
    final factory = GenericSourceFactory(
      dio: Dio(),
      logger: Logger(),
      nativeReaderExecutor: client,
      nativeReaderPolicy: const NativeReaderRoutePolicy(
        verificationEnabled: true,
        enrolledReaderKeys: {'nicomanga@1.3.5:reader'},
      ),
    );

    final source = factory.create(rawNicomangaConfig);
    void Function()? cancelHook;
    final chapterData = await source.getChapterImages(
      'manga1/ch-2.html',
      onCancel: (hook) => cancelHook = hook,
    );

    expect(channel.configureCalls, 1);
    expect(channel.operations, ['reader']);
    expect(channel.lastParams?['chapterId'], 'manga1/ch-2.html');

    expect(chapterData, isNotNull);
    expect(chapterData!.images, [
      'https://cdn.example.com/1.webp',
      'https://cdn.example.com/spacer.webp',
      'https://cdn.example.com/2.webp',
      'https://cdn.example.com/spacer.webp',
    ]);
    expect(chapterData.prevChapterId, 'manga1/ch-1.html');
    expect(chapterData.nextChapterId, 'manga1/ch-3.html');

    expect(cancelHook, isNotNull);
    cancelHook!();
    expect(channel.cancelledRequestIds, hasLength(1));
    expect(
      channel.cancelledRequestIds.single,
      startsWith('nse-nicomanga-reader-'),
    );
  });

  test('NativeReaderResultMapper preserves request context and flags incomplete pages as not download-ready', () {
    final result = NativeReaderResultMapper.fromEngineData(
      sourceId: 'nicomanga',
      chapterId: 'manga1/ch-2.html',
      data: const <String, Object?>{
        'chapterId': 'manga1/ch-2.html',
        'referer': 'https://nicomanga.com/manga1/ch-2.html',
        'globalHeaders': <String, Object?>{'User-Agent': 'Mozilla/5.0'},
        'pages': <Object?>[
          <String, Object?>{
            'pageNumber': 1,
            'url': 'https://cdn.example.com/1.webp',
            'kind': 'directImage',
          },
          <String, Object?>{'pageNumber': 2, 'url': null, 'kind': 'unresolved'},
        ],
      },
    );

    expect(result.resolvedPages.chapterId, 'manga1/ch-2.html');
    expect(
      result.resolvedPages.referer,
      'https://nicomanga.com/manga1/ch-2.html',
    );
    expect(result.resolvedPages.globalHeaders, {'User-Agent': 'Mozilla/5.0'});
    expect(result.resolvedPages.pages, hasLength(2));
    expect(result.resolvedPages.isDownloadReady, isFalse);
    expect(result.resolvedPages.unresolvedPages, hasLength(1));
    expect(result.chapterData.images, ['https://cdn.example.com/1.webp']);
  });

  test('External or empty atHome reader reply marks not download-ready and returns null from GenericHttpSource.getChapterImages', () async {
    final externalMapped = NativeReaderResultMapper.fromEngineData(
      sourceId: 'mangadex',
      chapterId: 'https://mangaplus.shueisha.co.jp/viewer/100',
      data: const <String, Object?>{
        'chapterId': 'https://mangaplus.shueisha.co.jp/viewer/100',
        'isExternal': true,
        'pages': <Object?>[],
      },
    );
    expect(externalMapped.isUnavailableOrExternal, isTrue);
    expect(externalMapped.resolvedPages.isDownloadReady, isFalse);

    final channel = _ExternalReaderChannel();
    final client = NativeSourceHomeClient(channel: channel);
    final factory = GenericSourceFactory(
      dio: Dio(),
      logger: Logger(),
      nativeReaderExecutor: client,
      nativeReaderPolicy: const NativeReaderRoutePolicy(
        verificationEnabled: true,
        enrolledReaderKeys: {'mangadex@1.1.14:reader'},
      ),
    );
    final source = factory.create(<String, dynamic>{
      'source': 'mangadex',
      'version': '1.1.14',
      'baseUrl': 'https://api.mangadex.org',
      'api': <String, dynamic>{
        'images': <String, dynamic>{
          'mode': 'atHome',
          'atHomeEndpoint': '/at-home/server/{chapterId}',
        },
      },
    });
    final chapterData = await source.getChapterImages(
      'https://mangaplus.shueisha.co.jp/viewer/100',
    );
    expect(chapterData, isNull);
  });
}

class _ExternalReaderChannel extends SourceEngineChannel {
  @override
  Future<bool> configureSource({
    required String sourceId,
    required String configRevision,
    required Map<String, Object?> config,
  }) async => true;

  @override
  Future<SourceEngineReply> execute({
    required String requestId,
    required String sourceId,
    required String configRevision,
    required String operation,
    Map<String, Object?> params = const <String, Object?>{},
  }) async => SourceEngineReply(
    version: 1,
    requestId: requestId,
    status: SourceEngineStatus.ok,
    data: const <String, Object?>{
      'chapterId': 'https://mangaplus.shueisha.co.jp/viewer/100',
      'isExternal': true,
      'pages': <Object?>[],
    },
  );
}
