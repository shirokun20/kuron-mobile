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

  test('E-Hentai completed Part 2 reply preserves navigation, positions, and download-ready state', () {
    // Wire shape mirrors EhentaiPartResultMapper.map ok output for
    // __ehpart__:123:abc:1 (KPIs: ordered pages 3-4, prev/next parts).
    // NOTE: the wire `chapterTitle` ('Part 2') is currently unread by
    // NativeReaderResultMapper.fromEngineData — neither ChapterData nor
    // ResolvedChapterPages carries a title slot. Wire `downloadReady` is
    // likewise recomputed from page readiness rather than passed through;
    // the outcome matches for this wire (all directImage => ready).
    final result = NativeReaderResultMapper.fromEngineData(
      sourceId: 'ehentai',
      chapterId: '__ehpart__:123:abc:1',
      data: const <String, Object?>{
        'chapterId': '__ehpart__:123:abc:1',
        'chapterTitle': 'Part 2',
        'referer': 'https://e-hentai.org/g/123/abc/?p=1',
        'globalHeaders': <String, Object?>{'User-Agent': 'Mozilla/5.0'},
        'downloadReady': true,
        'prevChapterId': '__ehpart__:123:abc:0',
        'prevChapterTitle': 'Part 1',
        'nextChapterId': '__ehpart__:123:abc:2',
        'nextChapterTitle': 'Part 3',
        'pages': <Object?>[
          <String, Object?>{
            'pageNumber': 3,
            'url': 'https://cdn.e-hentai.org/img/abc123.jpg',
            'kind': 'directImage',
          },
          <String, Object?>{
            'pageNumber': 4,
            'url': 'https://cdn.e-hentai.org/img/abc124.jpg',
            'kind': 'directImage',
          },
        ],
      },
    );

    expect(result.isUnavailableOrExternal, isFalse);
    expect(result.chapterData.images, [
      'https://cdn.e-hentai.org/img/abc123.jpg',
      'https://cdn.e-hentai.org/img/abc124.jpg',
    ]);
    expect(result.chapterData.prevChapterId, '__ehpart__:123:abc:0');
    expect(result.chapterData.prevChapterTitle, 'Part 1');
    expect(result.chapterData.nextChapterId, '__ehpart__:123:abc:2');
    expect(result.chapterData.nextChapterTitle, 'Part 3');

    expect(result.resolvedPages.chapterId, '__ehpart__:123:abc:1');
    expect(result.resolvedPages.referer, 'https://e-hentai.org/g/123/abc/?p=1');
    expect(result.resolvedPages.globalHeaders, {'User-Agent': 'Mozilla/5.0'});
    expect(result.resolvedPages.pages.map((p) => p.pageNumber), [3, 4]);
    expect(result.resolvedPages.isDownloadReady, isTrue);
    expect(result.resolvedPages.unresolvedPages, isEmpty);
  });

  test(
    'E-Hentai partial Part 2 reply keeps valid position and blocks download',
    () {
      // Wire shape mirrors EhentaiPartResultMapper.map partial output: image 4
      // unresolved, so only position 3 stays usable and download must wait.
      final result = NativeReaderResultMapper.fromEngineData(
        sourceId: 'ehentai',
        chapterId: '__ehpart__:123:abc:1',
        data: const <String, Object?>{
          'chapterId': '__ehpart__:123:abc:1',
          'chapterTitle': 'Part 2',
          'referer': 'https://e-hentai.org/g/123/abc/?p=1',
          'globalHeaders': <String, Object?>{'User-Agent': 'Mozilla/5.0'},
          'downloadReady': false,
          'prevChapterId': '__ehpart__:123:abc:0',
          'prevChapterTitle': 'Part 1',
          'nextChapterId': '__ehpart__:123:abc:2',
          'nextChapterTitle': 'Part 3',
          'pages': <Object?>[
            <String, Object?>{
              'pageNumber': 3,
              'url': 'https://cdn.e-hentai.org/img/abc123.jpg',
              'kind': 'directImage',
            },
            <String, Object?>{
              'pageNumber': 4,
              'url': null,
              'kind': 'unresolved',
            },
          ],
        },
      );

      expect(result.chapterData.images, [
        'https://cdn.e-hentai.org/img/abc123.jpg',
      ]);
      expect(result.chapterData.prevChapterId, '__ehpart__:123:abc:0');
      expect(result.chapterData.nextChapterId, '__ehpart__:123:abc:2');

      expect(result.resolvedPages.pages.map((p) => p.pageNumber), [3, 4]);
      expect(result.resolvedPages.isDownloadReady, isFalse);
      expect(result.resolvedPages.unresolvedPages, hasLength(1));
      expect(result.resolvedPages.unresolvedPages.single.pageNumber, 4);
    },
  );

  test(
    'Wire downloadReady=false blocks download even when every page is direct',
    () {
      Map<String, Object?> wire({Object? downloadReady}) {
        final map = <String, Object?>{
          'chapterId': '__ehpart__:123:abc:1',
          'referer': 'https://e-hentai.org/g/123/abc/?p=1',
          'pages': const <Object?>[
            <String, Object?>{
              'pageNumber': 3,
              'url': 'https://cdn.e-hentai.org/img/abc123.jpg',
              'kind': 'directImage',
            },
            <String, Object?>{
              'pageNumber': 4,
              'url': 'https://cdn.e-hentai.org/img/abc124.jpg',
              'kind': 'directImage',
            },
          ],
        };
        if (downloadReady != null) {
          map['downloadReady'] = downloadReady;
        }
        return map;
      }

      final blocked = NativeReaderResultMapper.fromEngineData(
        sourceId: 'ehentai',
        chapterId: '__ehpart__:123:abc:1',
        data: wire(downloadReady: false),
      );
      expect(blocked.chapterData.images, hasLength(2));
      expect(blocked.resolvedPages.unresolvedPages, isEmpty);
      expect(blocked.resolvedPages.isDownloadReady, isFalse);
      expect(blocked.resolvedPages.toJson()['downloadReady'], isFalse);

      final copied = blocked.resolvedPages.copyWith();
      expect(copied.isDownloadReady, isFalse);
      expect(copied, blocked.resolvedPages);

      final unflagged = NativeReaderResultMapper.fromEngineData(
        sourceId: 'ehentai',
        chapterId: '__ehpart__:123:abc:1',
        data: wire(),
      );
      expect(unflagged.resolvedPages.isDownloadReady, isTrue);
      expect(unflagged.resolvedPages == blocked.resolvedPages, isFalse);

      final nonBool = NativeReaderResultMapper.fromEngineData(
        sourceId: 'ehentai',
        chapterId: '__ehpart__:123:abc:1',
        data: wire(downloadReady: 'yes'),
      );
      expect(nonBool.resolvedPages.isDownloadReady, isTrue);
    },
  );

  test('Wire downloadReady=true never overrides unresolved pages', () {
    final result = NativeReaderResultMapper.fromEngineData(
      sourceId: 'ehentai',
      chapterId: '__ehpart__:123:abc:1',
      data: const <String, Object?>{
        'chapterId': '__ehpart__:123:abc:1',
        'referer': 'https://e-hentai.org/g/123/abc/?p=1',
        'downloadReady': true,
        'pages': <Object?>[
          <String, Object?>{
            'pageNumber': 3,
            'url': 'https://cdn.e-hentai.org/img/abc123.jpg',
            'kind': 'directImage',
          },
          <String, Object?>{'pageNumber': 4, 'url': null, 'kind': 'unresolved'},
        ],
      },
    );

    expect(result.resolvedPages.isDownloadReady, isFalse);
    expect(result.resolvedPages.unresolvedPages, hasLength(1));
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

  test('MangaKatana 1.0.0 scriptArrayRegex protocol regression preserves order, duplicates, nav IDs, and partial incomplete state', () async {
    final channel = _MangaKatanaReaderChannel();
    final client = NativeSourceHomeClient(channel: channel);
    final factory = GenericSourceFactory(
      dio: Dio(),
      logger: Logger(),
      nativeReaderExecutor: client,
      nativeReaderPolicy: const NativeReaderRoutePolicy(
        verificationEnabled: true,
        enrolledReaderKeys: {'mangakatana@1.0.0:reader'},
      ),
    );

    final rawMangaKatanaConfig = <String, dynamic>{
      'source': 'mangakatana',
      'version': '1.0.0',
      'baseUrl': 'https://mangakatana.com',
      'network': <String, dynamic>{
        'headers': <String, dynamic>{
          'Referer': 'https://mangakatana.com/',
          'User-Agent': 'Mozilla/5.0',
        },
        'imageHeaders': <String, dynamic>{
          'Referer': 'https://mangakatana.com/',
        },
      },
      'scraper': <String, dynamic>{
        'urlPatterns': <String, dynamic>{'chapter': '/manga/{id}'},
        'selectors': <String, dynamic>{
          'reader': <String, dynamic>{
            'scriptArrayRegex': r'var\s+thzq\s*=\s*\[(.*?)\]\s*;',
          },
        },
      },
    };

    final source = factory.create(rawMangaKatanaConfig);
    final chapterData = await source.getChapterImages(
      'kindergarten-wars.26652/c149',
    );

    expect(channel.configureCalls, 1);
    expect(channel.lastRevision, '1.0.0');
    expect(channel.lastParams?['chapterId'], 'kindergarten-wars.26652/c149');
    expect(chapterData, isNotNull);
    expect(chapterData!.images, [
      'https://i1.mangakatana.com/token/0.jpg',
      'https://i1.mangakatana.com/token/spacer.jpg',
      'https://i1.mangakatana.com/token/spacer.jpg',
    ]);
    expect(chapterData.resolvedPages?.isDownloadReady, isFalse);
    expect(chapterData.prevChapterId, 'kindergarten-wars.26652/c148');
    expect(chapterData.nextChapterId, 'kindergarten-wars.26652/c150');

    final directResult = await client.fetchReader(
      sourceId: 'mangakatana',
      configRevision: '1.0.0',
      config: rawMangaKatanaConfig,
      chapterId: 'kindergarten-wars.26652/c149',
    );
    expect(directResult.resolvedPages.pages, hasLength(4));
    expect(directResult.resolvedPages.isDownloadReady, isFalse);
    expect(directResult.resolvedPages.unresolvedPages, hasLength(1));
    expect(
      directResult.resolvedPages.globalHeaders['Referer'],
      'https://mangakatana.com/',
    );
  });
}

class _MangaKatanaReaderChannel extends SourceEngineChannel {
  int configureCalls = 0;
  String? lastRevision;
  Map<String, Object?>? lastParams;

  @override
  Future<bool> configureSource({
    required String sourceId,
    required String configRevision,
    required Map<String, Object?> config,
  }) async {
    configureCalls++;
    lastRevision = configRevision;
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
    lastParams = params;
    return SourceEngineReply(
      version: 1,
      requestId: requestId,
      status: SourceEngineStatus.partial,
      data: const <String, Object?>{
        'chapterId': 'kindergarten-wars.26652/c149',
        'referer': 'https://mangakatana.com/manga/kindergarten-wars.26652/c149',
        'globalHeaders': <String, Object?>{
          'Referer': 'https://mangakatana.com/',
          'User-Agent': 'Mozilla/5.0',
        },
        'prevChapterId': 'kindergarten-wars.26652/c148',
        'nextChapterId': 'kindergarten-wars.26652/c150',
        'pages': <Object?>[
          <String, Object?>{
            'pageNumber': 1,
            'url': 'https://i1.mangakatana.com/token/0.jpg',
            'kind': 'directImage',
          },
          <String, Object?>{
            'pageNumber': 2,
            'url': 'https://i1.mangakatana.com/token/spacer.jpg',
            'kind': 'directImage',
          },
          <String, Object?>{'pageNumber': 3, 'url': null, 'kind': 'unresolved'},
          <String, Object?>{
            'pageNumber': 4,
            'url': 'https://i1.mangakatana.com/token/spacer.jpg',
            'kind': 'directImage',
          },
        ],
      },
      error: const SourceEngineError(
        code: 'parseFailure',
        retryable: false,
        diagnostics: <String, String>{'message': '1 unresolved page'},
      ),
    );
  }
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
