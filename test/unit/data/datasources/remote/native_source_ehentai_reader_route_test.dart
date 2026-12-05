import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:kuron_native/kuron_native.dart';
import 'package:kuron_special/kuron_special.dart';
import 'package:logger/logger.dart';
import 'package:nhasixapp/data/datasources/remote/native_source_client.dart';

class _RecordingEhentaiReaderChannel extends SourceEngineChannel {
  final List<String> operations = [];
  final List<Map<String, Object?>> paramsHistory = [];
  bool throwOnExecute = false;
  bool returnPartial = false;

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
  }) async {
    operations.add(operation);
    paramsHistory.add(Map<String, Object?>.from(params));

    if (throwOnExecute) {
      throw const SourceEngineException(
        code: 'parseFailure',
        retryable: false,
        diagnostics: <String, String>{
          'message': 'simulated native reader failure',
        },
      );
    }

    if (returnPartial) {
      return SourceEngineReply(
        version: 1,
        requestId: requestId,
        status: SourceEngineStatus.partial,
        data: const <String, Object?>{
          'chapterId': '__ehpart__:123:abc:1',
          'chapterTitle': 'Part 2',
          'referer': 'https://e-hentai.org/g/123/abc/?p=1',
          'globalHeaders': <String, Object?>{'User-Agent': 'KuronTest/1.0'},
          'downloadReady': false,
          'prevChapterId': '__ehpart__:123:abc:0',
          'prevChapterTitle': 'Part 1',
          'nextChapterId': '__ehpart__:123:abc:2',
          'nextChapterTitle': 'Part 3',
          'pages': <Object?>[
            <String, Object?>{
              'pageNumber': 41,
              'kind': 'directImage',
              'url': 'https://cdn.e-hentai.org/img/p41.jpg',
            },
            <String, Object?>{
              'pageNumber': 42,
              'kind': 'unresolved',
              'url': null,
            },
          ],
        },
        error: const SourceEngineError(
          code: 'parseFailure',
          retryable: true,
          diagnostics: <String, String>{
            'message': 'Part __ehpart__:123:abc:1 missing 1 required page(s)',
          },
        ),
      );
    }

    return SourceEngineReply(
      version: 1,
      requestId: requestId,
      status: SourceEngineStatus.ok,
      data: const <String, Object?>{
        'chapterId': '__ehpart__:123:abc:1',
        'chapterTitle': 'Part 2',
        'referer': 'https://e-hentai.org/g/123/abc/?p=1',
        'globalHeaders': <String, Object?>{
          'User-Agent': 'KuronTest/1.0',
          'Referer': 'https://e-hentai.org/',
        },
        'downloadReady': true,
        'prevChapterId': '__ehpart__:123:abc:0',
        'prevChapterTitle': 'Part 1',
        'nextChapterId': '__ehpart__:123:abc:2',
        'nextChapterTitle': 'Part 3',
        'pages': <Object?>[
          <String, Object?>{
            'pageNumber': 41,
            'kind': 'directImage',
            'url': 'https://cdn.e-hentai.org/img/p41.jpg',
          },
          <String, Object?>{
            'pageNumber': 42,
            'kind': 'directImage',
            'url': 'https://cdn.e-hentai.org/img/p42.jpg',
          },
          <String, Object?>{
            'pageNumber': 43,
            'kind': 'directImage',
            'url': 'https://cdn.e-hentai.org/img/p41.jpg',
          },
        ],
      },
    );
  }
}

void main() {
  const legacyGalleryHtml = '''
<html><body>
  <h1 id="gn">Dart Legacy Gallery</h1>
  <div id="gdt">
    <a href="https://e-hentai.org/s/hash-a/123-1">p1</a>
  </div>
</body></html>
''';

  const legacyImagePageHtml = '''
<html><body>
  <img id="img" src="https://cdn.e-hentai.org/legacy/p1.jpg" />
</body></html>
''';

  Map<String, dynamic> buildConfig({
    bool preferExhentai = false,
    bool contentWarningBypass = false,
  }) => <String, dynamic>{
    'source': 'ehentai',
    'version': '1.0.0',
    'baseUrl': 'https://e-hentai.org',
    'network': <String, dynamic>{'exBaseUrl': 'https://exhentai.org'},
    'auth': <String, dynamic>{
      'preferExhentai': preferExhentai,
      'contentWarningBypass': contentWarningBypass,
    },
    'scraper': <String, dynamic>{
      'urlPatterns': <String, dynamic>{'detail': '/g/{id}/'},
    },
  };

  Dio buildMockedLegacyDio() {
    final dio = Dio();
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          final uri = options.uri.toString();
          if (uri.contains('/s/')) {
            handler.resolve(
              Response<String>(
                requestOptions: options,
                data: legacyImagePageHtml,
                statusCode: 200,
              ),
            );
            return;
          }
          handler.resolve(
            Response<String>(
              requestOptions: options,
              data: legacyGalleryHtml,
              statusCode: 200,
            ),
          );
        },
      ),
    );
    return dio;
  }

  test('EHentaiSourceFactory routes enrolled Dev __ehpart__ Reader through NativeSourceHomeClient preserving ordered pages, positions, nav IDs, and no post-dispatch fallback', () async {
    final channel = _RecordingEhentaiReaderChannel();
    final client = NativeSourceHomeClient(channel: channel);

    final factory = EHentaiSourceFactory(
      dio: buildMockedLegacyDio(),
      cookieJar: PersistCookieJar(),
      logger: Logger(level: Level.off),
      nativeReaderExecutor: client,
      nativeReaderPolicy: const NativeReaderRoutePolicy(
        verificationEnabled: true,
        enrolledReaderKeys: {'ehentai@1.0.0:reader'},
      ),
    );

    final source = factory.create(buildConfig());
    final chapterData = await source.getChapterImages('__ehpart__:123:abc:1');

    expect(chapterData, isNotNull);
    expect(channel.operations, ['reader']);
    expect(channel.paramsHistory.single['chapterId'], '__ehpart__:123:abc:1');

    expect(chapterData!.images, [
      'https://cdn.e-hentai.org/img/p41.jpg',
      'https://cdn.e-hentai.org/img/p42.jpg',
      'https://cdn.e-hentai.org/img/p41.jpg',
    ]);
    expect(chapterData.prevChapterId, '__ehpart__:123:abc:0');
    expect(chapterData.prevChapterTitle, 'Part 1');
    expect(chapterData.nextChapterId, '__ehpart__:123:abc:2');
    expect(chapterData.nextChapterTitle, 'Part 3');

    final resolved = chapterData.resolvedPages;
    expect(resolved, isNotNull);
    expect(resolved!.isDownloadReady, isTrue);
    expect(resolved.pages.map((p) => p.pageNumber).toList(), [41, 42, 43]);
    expect(resolved.referer, 'https://e-hentai.org/g/123/abc/?p=1');
    expect(resolved.globalHeaders, {
      'User-Agent': 'KuronTest/1.0',
      'Referer': 'https://e-hentai.org/',
    });

    channel.throwOnExecute = true;
    await expectLater(
      () => source.getChapterImages('__ehpart__:123:abc:1'),
      throwsA(isA<SourceEngineException>()),
    );
  });

  test('EHentaiSourceFactory preserves partial __ehpart__ Reader result with incomplete download readiness', () async {
    final channel = _RecordingEhentaiReaderChannel()..returnPartial = true;
    final client = NativeSourceHomeClient(channel: channel);

    final factory = EHentaiSourceFactory(
      dio: buildMockedLegacyDio(),
      cookieJar: PersistCookieJar(),
      logger: Logger(level: Level.off),
      nativeReaderExecutor: client,
      nativeReaderPolicy: const NativeReaderRoutePolicy(
        verificationEnabled: true,
        enrolledReaderKeys: {'ehentai@1.0.0:reader'},
      ),
    );

    final source = factory.create(buildConfig());
    final chapterData = await source.getChapterImages('__ehpart__:123:abc:1');

    expect(chapterData, isNotNull);
    expect(channel.operations, ['reader']);
    expect(chapterData!.images, ['https://cdn.e-hentai.org/img/p41.jpg']);
    expect(chapterData.prevChapterId, '__ehpart__:123:abc:0');
    expect(chapterData.nextChapterId, '__ehpart__:123:abc:2');

    final resolved = chapterData.resolvedPages;
    expect(resolved, isNotNull);
    expect(resolved!.isDownloadReady, isFalse);
    expect(resolved.pages.map((p) => p.pageNumber).toList(), [41, 42]);
    expect(resolved.unresolvedPages.map((p) => p.pageNumber).toList(), [42]);
  });

  test('EHentaiSourceFactory routes enrolled Dev __ehchunk__ Reader through NativeSourceHomeClient translating wire ID and preserving chunk nav, ordered pages, duplicate URLs, headers, and no post-dispatch fallback', () async {
    final channel = _RecordingEhentaiReaderChannel();
    final client = NativeSourceHomeClient(channel: channel);

    final factory = EHentaiSourceFactory(
      dio: buildMockedLegacyDio(),
      cookieJar: PersistCookieJar(),
      logger: Logger(level: Level.off),
      nativeReaderExecutor: client,
      nativeReaderPolicy: const NativeReaderRoutePolicy(
        verificationEnabled: true,
        enrolledReaderKeys: {'ehentai@1.0.0:reader'},
      ),
    );

    final source = factory.create(buildConfig());
    final chapterData = await source.getChapterImages('__ehchunk__:123:abc:1');

    expect(chapterData, isNotNull);
    expect(channel.operations, ['reader']);
    expect(channel.paramsHistory.single['chapterId'], '__ehpart__:123:abc:1');

    expect(chapterData!.images, [
      'https://cdn.e-hentai.org/img/p41.jpg',
      'https://cdn.e-hentai.org/img/p42.jpg',
      'https://cdn.e-hentai.org/img/p41.jpg',
    ]);
    expect(chapterData.prevChapterId, '__ehchunk__:123:abc:0');
    expect(chapterData.prevChapterTitle, 'Part 1');
    expect(chapterData.nextChapterId, '__ehchunk__:123:abc:2');
    expect(chapterData.nextChapterTitle, 'Part 3');

    final resolved = chapterData.resolvedPages;
    expect(resolved, isNotNull);
    expect(resolved!.chapterId, '__ehchunk__:123:abc:1');
    expect(resolved.contentId, '__ehchunk__:123:abc:1');
    expect(resolved.isDownloadReady, isTrue);
    expect(resolved.pages.map((p) => p.pageNumber).toList(), [41, 42, 43]);
    expect(resolved.referer, 'https://e-hentai.org/g/123/abc/?p=1');
    expect(resolved.globalHeaders, {
      'User-Agent': 'KuronTest/1.0',
      'Referer': 'https://e-hentai.org/',
    });

    channel.throwOnExecute = true;
    await expectLater(
      () => source.getChapterImages('__ehchunk__:123:abc:1'),
      throwsA(isA<SourceEngineException>()),
    );
  });

  test('EHentaiSourceFactory preserves partial __ehchunk__ Reader result with incomplete download readiness', () async {
    final channel = _RecordingEhentaiReaderChannel()..returnPartial = true;
    final client = NativeSourceHomeClient(channel: channel);

    final factory = EHentaiSourceFactory(
      dio: buildMockedLegacyDio(),
      cookieJar: PersistCookieJar(),
      logger: Logger(level: Level.off),
      nativeReaderExecutor: client,
      nativeReaderPolicy: const NativeReaderRoutePolicy(
        verificationEnabled: true,
        enrolledReaderKeys: {'ehentai@1.0.0:reader'},
      ),
    );

    final source = factory.create(buildConfig());
    final chapterData = await source.getChapterImages('__ehchunk__:123:abc:1');

    expect(chapterData, isNotNull);
    expect(channel.operations, ['reader']);
    expect(channel.paramsHistory.single['chapterId'], '__ehpart__:123:abc:1');
    expect(chapterData!.images, ['https://cdn.e-hentai.org/img/p41.jpg']);
    expect(chapterData.prevChapterId, '__ehchunk__:123:abc:0');
    expect(chapterData.nextChapterId, '__ehchunk__:123:abc:2');

    final resolved = chapterData.resolvedPages;
    expect(resolved, isNotNull);
    expect(resolved!.chapterId, '__ehchunk__:123:abc:1');
    expect(resolved.isDownloadReady, isFalse);
    expect(resolved.pages.map((p) => p.pageNumber).toList(), [41, 42]);
    expect(resolved.unresolvedPages.map((p) => p.pageNumber).toList(), [42]);
  });

  test('EHentaiSourceFactory falls back with zero native dispatch for ineligible IDs, verification off, ExHentai, and content-warning bypass', () async {
    final channel = _RecordingEhentaiReaderChannel();
    final client = NativeSourceHomeClient(channel: channel);

    final enrolledFactory = EHentaiSourceFactory(
      dio: buildMockedLegacyDio(),
      cookieJar: PersistCookieJar(),
      logger: Logger(level: Level.off),
      nativeReaderExecutor: client,
      nativeReaderPolicy: const NativeReaderRoutePolicy(
        verificationEnabled: true,
        enrolledReaderKeys: {'ehentai@1.0.0:reader'},
      ),
    );

    final gallerySource = enrolledFactory.create(buildConfig());

    final wholeGallery = await gallerySource.getChapterImages('123/abc');
    expect(channel.operations, isEmpty);
    expect(wholeGallery, isNotNull);
    expect(wholeGallery!.images, ['https://e-hentai.org/s/hash-a/123-1']);
    expect(wholeGallery.resolvedPages, isNull);

    final malformedChunk = await gallerySource.getChapterImages(
      '__ehchunk__:bad:abc:0',
    );
    expect(channel.operations, isEmpty);
    expect(malformedChunk, isNotNull);
    expect(malformedChunk!.resolvedPages, isNull);

    final truncatedChunk = await gallerySource.getChapterImages(
      '__ehchunk__:123:abc',
    );
    expect(channel.operations, isEmpty);
    expect(truncatedChunk, isNotNull);
    expect(truncatedChunk!.resolvedPages, isNull);

    final disabledFactory = EHentaiSourceFactory(
      dio: buildMockedLegacyDio(),
      cookieJar: PersistCookieJar(),
      logger: Logger(level: Level.off),
      nativeReaderExecutor: client,
      nativeReaderPolicy: const NativeReaderRoutePolicy(
        verificationEnabled: false,
        enrolledReaderKeys: {'ehentai@1.0.0:reader'},
      ),
    );
    final offPart = await disabledFactory
        .create(buildConfig())
        .getChapterImages('__ehpart__:123:abc:0');
    expect(channel.operations, isEmpty);
    expect(offPart, isNotNull);
    expect(offPart!.resolvedPages, isNull);

    final offChunk = await disabledFactory
        .create(buildConfig())
        .getChapterImages('__ehchunk__:123:abc:0');
    expect(channel.operations, isEmpty);
    expect(offChunk, isNotNull);
    expect(offChunk!.resolvedPages, isNull);

    final exHentaiPart = await enrolledFactory
        .create(buildConfig(preferExhentai: true))
        .getChapterImages('__ehpart__:123:abc:0');
    expect(channel.operations, isEmpty);
    expect(exHentaiPart, isNotNull);
    expect(exHentaiPart!.resolvedPages, isNull);

    final exHentaiChunk = await enrolledFactory
        .create(buildConfig(preferExhentai: true))
        .getChapterImages('__ehchunk__:123:abc:0');
    expect(channel.operations, isEmpty);
    expect(exHentaiChunk, isNotNull);
    expect(exHentaiChunk!.resolvedPages, isNull);

    final warningBypassPart = await enrolledFactory
        .create(buildConfig(contentWarningBypass: true))
        .getChapterImages('__ehpart__:123:abc:0');
    expect(channel.operations, isEmpty);
    expect(warningBypassPart, isNotNull);
    expect(warningBypassPart!.resolvedPages, isNull);

    final warningBypassChunk = await enrolledFactory
        .create(buildConfig(contentWarningBypass: true))
        .getChapterImages('__ehchunk__:123:abc:0');
    expect(channel.operations, isEmpty);
    expect(warningBypassChunk, isNotNull);
    expect(warningBypassChunk!.resolvedPages, isNull);
  });

  test('GenericHttpSource skips native Reader dispatch and keeps legacy transform fallback when ImageUrlTransformPlugin is registered', () async {
    const pluginId = 'plugin.hentainexus.imageTransform';
    final channel = _RecordingEhentaiReaderChannel();
    final client = NativeSourceHomeClient(channel: channel);

    SourcePluginRegistry.instance.register(
      const _FakeImageTransformPlugin(pluginId),
    );
    addTearDown(() => SourcePluginRegistry.instance.unregister(pluginId));

    final source = GenericHttpSource(
      rawConfig: <String, dynamic>{
        'source': 'hentainexus',
        'version': '1.0.0',
        'baseUrl': 'https://hentainexus.com',
      },
      dio: Dio(),
      logger: Logger(level: Level.off),
      adapterOverride: _FakeTransformAdapter(),
      nativeReaderExecutor: client,
      nativeReaderPolicy: const NativeReaderRoutePolicy(
        verificationEnabled: true,
        enrolledReaderKeys: {'hentainexus@1.0.0:reader'},
      ),
    );

    final chapterData = await source.getChapterImages('view/123');
    expect(channel.operations, isEmpty);
    expect(chapterData, isNotNull);
    expect(chapterData!.images, ['https://cdn.example.com/transformed/1.jpg']);
    expect(chapterData.resolvedPages, isNull);
  });
}

class _FakeImageTransformPlugin implements ImageUrlTransformPlugin {
  const _FakeImageTransformPlugin(this.capability);

  @override
  final String capability;

  @override
  Future<List<String>> transformImageUrls({
    required List<String> rawUrls,
    required Map<String, Object?> rawConfig,
    required Map<String, String> sessionHeaders,
  }) async {
    return rawUrls
        .map((url) => url.replaceFirst('/raw/', '/transformed/'))
        .toList();
  }
}

class _FakeTransformAdapter implements GenericAdapter {
  @override
  Duration get detailTimeout => const Duration(seconds: 30);

  @override
  Future<ChapterData?> fetchChapterImages(
    String chapterId,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) async {
    return const ChapterData(images: ['https://cdn.example.com/raw/1.jpg']);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
