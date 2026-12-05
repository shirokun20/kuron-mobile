import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:kuron_native/kuron_native.dart';
import 'package:kuron_special/kuron_special.dart';
import 'package:logger/logger.dart';
import 'package:nhasixapp/data/datasources/remote/native_source_client.dart';

class _RecordingEhentaiDetailChannel extends SourceEngineChannel {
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
        code: 'parseFailure',
        retryable: false,
        diagnostics: <String, String>{'message': 'simulated native detail failure'},
      );
    }

    return SourceEngineReply(
      version: 1,
      requestId: requestId,
      status: SourceEngineStatus.ok,
      data: const <String, Object?>{
        'id': '123/abc',
        'sourceId': 'ehentai',
        'title': 'Part Mode Sample',
        'coverUrl': 'https://ehgt.org/t/123.jpg',
        'uploadDate': '2026-03-24T03:00:00',
        'pageCount': 6,
        'classifications': <Object?>[
          <String, Object?>{
            'kind': 'uploader',
            'label': 'test_uploader',
            'sourceKey': 'test_uploader',
          },
        ],
        'chapters': <Object?>[
          <String, Object?>{
            'id': '__ehpart__:123:abc:0',
            'title': 'Part 1',
            'url': '/g/123/abc/?p=0',
          },
          <String, Object?>{
            'id': '__ehpart__:123:abc:1',
            'title': 'Part 2',
            'url': '/g/123/abc/?p=1',
          },
          <String, Object?>{
            'id': '__ehpart__:123:abc:2',
            'title': 'Part 3',
            'url': '/g/123/abc/?p=2',
          },
        ],
      },
    );
  }
}

void main() {
  const partModeDetailPage0Html = '''
<html><body>
  <h1 id="gn">Dart Fallback Sample</h1>
  <td class="gdt2">2 pages</td>
  <div id="gdt">
    <a href="/s/hash-a/123-1">p1</a>
    <a href="/s/hash-b/123-2">p2</a>
  </div>
</body></html>
''';

  Map<String, dynamic> buildConfig({bool preferExhentai = false}) =>
      <String, dynamic>{
        'source': 'ehentai',
        'version': '1.0.0',
        'baseUrl': 'https://e-hentai.org',
        'network': <String, dynamic>{
          'exBaseUrl': 'https://exhentai.org',
        },
        'auth': <String, dynamic>{
          'preferExhentai': preferExhentai,
        },
        'scraper': <String, dynamic>{
          'urlPatterns': <String, dynamic>{
            'detail': '/g/{id}/',
          },
        },
      };

  test(
    'EHentaiSourceFactory routes enrolled Dev normal Detail through NativeSourceHomeClient with ordered parts and no post-dispatch fallback',
    () async {
      final channel = _RecordingEhentaiDetailChannel();
      final client = NativeSourceHomeClient(channel: channel);
      final dio = Dio();

      final factory = EHentaiSourceFactory(
        dio: dio,
        cookieJar: PersistCookieJar(),
        logger: Logger(),
        nativeDetailExecutor: client,
        nativeDetailPolicy: const NativeDetailRoutePolicy(
          verificationEnabled: true,
          enrolledDetailKeys: {'ehentai@1.0.0:detail'},
        ),
      );

      final source = factory.create(buildConfig());
      final detail = await source.getDetail('123/abc');

      expect(channel.operations, ['detail']);
      expect(channel.paramsHistory.single['contentId'], '123/abc');
      expect(detail.id, '123/abc');
      expect(detail.sourceId, 'ehentai');
      expect(detail.title, 'Part Mode Sample');
      expect(detail.pageCount, 6);
      expect(detail.uploadDate, DateTime(2026, 3, 24, 3, 0));
      expect(
        detail.tags.any((t) => t.type == 'uploader' && t.name == 'test_uploader'),
        isTrue,
      );
      expect(detail.chapters, isNotNull);
      expect(
        detail.chapters!.map((c) => c.id).toList(),
        [
          '__ehpart__:123:abc:0',
          '__ehpart__:123:abc:1',
          '__ehpart__:123:abc:2',
        ],
      );
      expect(
        detail.chapters!.map((c) => c.title).toList(),
        ['Part 1', 'Part 2', 'Part 3'],
      );

      channel.throwOnExecute = true;
      await expectLater(
        () => source.getDetail('123/abc'),
        throwsA(isA<SourceEngineException>()),
      );
    },
  );

  test(
    'EHentaiSourceFactory falls back before dispatch when verification is off or preferExhentai session is active',
    () async {
      final channel = _RecordingEhentaiDetailChannel();
      final client = NativeSourceHomeClient(channel: channel);
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            handler.resolve(
              Response<String>(
                requestOptions: options,
                data: partModeDetailPage0Html,
                statusCode: 200,
              ),
            );
          },
        ),
      );

      final factoryOff = EHentaiSourceFactory(
        dio: dio,
        cookieJar: PersistCookieJar(),
        logger: Logger(),
        nativeDetailExecutor: client,
        nativeDetailPolicy: const NativeDetailRoutePolicy(
          verificationEnabled: false,
          enrolledDetailKeys: {'ehentai@1.0.0:detail'},
        ),
      );

      final offResult = await factoryOff.create(buildConfig()).getDetail('123/abc');
      expect(channel.operations, isEmpty);
      expect(offResult.title, 'Dart Fallback Sample');
      expect(offResult.chapters!.single.id, '__ehpart__:123:abc:0');

      final factoryEx = EHentaiSourceFactory(
        dio: dio,
        cookieJar: PersistCookieJar(),
        logger: Logger(),
        nativeDetailExecutor: client,
        nativeDetailPolicy: const NativeDetailRoutePolicy(
          verificationEnabled: true,
          enrolledDetailKeys: {'ehentai@1.0.0:detail'},
        ),
      );

      final exResult = await factoryEx
          .create(buildConfig(preferExhentai: true))
          .getDetail('123/abc');
      expect(channel.operations, isEmpty);
      expect(exResult.title, 'Dart Fallback Sample');
      expect(exResult.chapters!.single.id, '__ehpart__:123:abc:0');
    },
  );

  test(
    'NativeDetailResultMapper preserves absent uploadDate/uploader and keeps chapter-count pageCount for series sources',
    () {
      final ehentaiWithoutOptional = NativeDetailResultMapper.detailFromEngineData(
        data: const <String, Object?>{
          'id': '321/xyz',
          'sourceId': 'ehentai',
          'title': 'Minimal Public Gallery',
          'pageCount': 2,
          'chapters': <Object?>[
            <String, Object?>{
              'id': '__ehpart__:321:xyz:0',
              'title': 'Part 1',
              'url': '/g/321/xyz/?p=0',
            },
          ],
        },
        sourceId: 'ehentai',
        contentId: '321/xyz',
      );
      expect(ehentaiWithoutOptional.content.pageCount, 2);
      expect(ehentaiWithoutOptional.content.chapters, hasLength(1));
      expect(
        ehentaiWithoutOptional.content.uploadDate,
        DateTime.fromMillisecondsSinceEpoch(0),
      );
      expect(ehentaiWithoutOptional.content.tags, isEmpty);

      final seriesDetail = NativeDetailResultMapper.detailFromEngineData(
        data: const <String, Object?>{
          'id': 'series-1',
          'sourceId': 'nicomanga',
          'title': 'Series Sample',
          'chapters': <Object?>[
            <String, Object?>{'id': 'c1', 'title': 'Ch 1', 'url': '/c1'},
            <String, Object?>{'id': 'c2', 'title': 'Ch 2', 'url': '/c2'},
          ],
        },
        sourceId: 'nicomanga',
        contentId: 'series-1',
      );
      expect(seriesDetail.content.pageCount, 2);
    },
  );
}
