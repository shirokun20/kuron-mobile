import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:kuron_native/kuron_native.dart';
import 'package:logger/logger.dart';
import 'package:nhasixapp/data/datasources/remote/native_source_client.dart';

class _RecordingDetailChannel extends SourceEngineChannel {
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
        'id': 'manga1/test-series.html',
        'sourceId': 'nicomanga',
        'title': 'Test Series',
        'coverUrl': 'https://nicomanga.com/cover.jpg',
        'classifications': <Object?>[
          <String, Object?>{
            'kind': 'genre',
            'label': 'Fantasy',
            'sourceKey': 'fantasy',
            'target': <String, Object?>{
              'filterKind': 'genre',
              'value': 'fantasy',
            },
          },
          <String, Object?>{
            'kind': 'author',
            'label': 'Toki Hayama',
            'sourceKey': 'toki-hayama',
            'target': <String, Object?>{
              'filterKind': 'author',
              'value': 'toki-hayama',
            },
          },
        ],
        'chapters': <Object?>[
          <String, Object?>{
            'id': 'ch-1',
            'title': 'Chapter 1',
            'url': 'https://nicomanga.com/ch-1.html',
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
      'urlPatterns': <String, dynamic>{'detail': '/{id}'},
    },
  };

  test('GenericSourceFactory wires NativeSourceHomeClient for enrolled Detail, preserving identity, taxonomy, and cancellation', () async {
    final channel = _RecordingDetailChannel();
    final client = NativeSourceHomeClient(channel: channel);
    final factory = GenericSourceFactory(
      dio: Dio(),
      logger: Logger(),
      nativeDetailExecutor: client,
      nativeDetailPolicy: const NativeDetailRoutePolicy(
        verificationEnabled: true,
        enrolledDetailKeys: {'nicomanga@1.3.5:detail'},
      ),
    );

    final source = factory.create(rawNicomangaConfig);
    void Function()? cancelHook;
    final content = await source.getDetail(
      'manga1/test-series.html',
      onCancel: (hook) => cancelHook = hook,
    );

    expect(channel.configureCalls, 1);
    expect(channel.operations, ['detail']);
    expect(channel.lastParams?['contentId'], 'manga1/test-series.html');

    expect(content.id, 'manga1/test-series.html');
    expect(content.sourceId, 'nicomanga');
    expect(content.title, 'Test Series');
    expect(content.chapters, hasLength(1));

    expect(content.tags, hasLength(2));
    expect(content.tags[0].type, 'genre');
    expect(content.tags[0].name, 'Fantasy');
    expect(content.tags[0].targetFilterKind, 'genre');
    expect(content.tags[0].targetValue, 'fantasy');
    expect(content.tags[1].type, 'author');
    expect(content.tags[1].name, 'Toki Hayama');

    expect(cancelHook, isNotNull);
    cancelHook!();
    expect(channel.cancelledRequestIds, hasLength(1));
    expect(
      channel.cancelledRequestIds.single,
      startsWith('nse-nicomanga-detail-'),
    );
  });
}
