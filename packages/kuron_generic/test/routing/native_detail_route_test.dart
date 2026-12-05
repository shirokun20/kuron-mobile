// Focused regression test for OpenSpec `native-source-engine` task 2.2.
//
// Pins the normal Dart `ContentSource.getDetail` integration for the
// enrolled Nicomanga Detail route (`nicomanga@1.3.5:detail`) against the
// landed Kotlin wire contract (`HtmlDetailExtractor.extractStatic` +
// secondary detail payload): stable content/chapter IDs, document order,
// canonical taxonomy (same-label cross-kind stays distinct), absent
// metadata stays absent, cancellation binds to the native request, and an
// engine failure never falls back to the Dart adapter post-dispatch.
//
// Run: `fvm flutter test packages/kuron_generic/test/routing/native_detail_route_test.dart`
library;

import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/src/adapters/generic_adapter.dart';
import 'package:kuron_generic/src/generic_http_source.dart';
import 'package:kuron_generic/src/routing/native_detail_route.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

/// Kotlin-exact Detail wire data for Nicomanga 1.3.5 detail
/// (`/{id}` → `manga2122/a189649f.html`): `extractStatic` emits `id`,
/// `sourceId`, trimmed `title`/`coverUrl`/`description`/`status`,
/// `classifications` from the `tags`/`author`/`artist` fields, and
/// document-order `chapters` rows.
Map<String, Object?> kotlinDetailData() => <String, Object?>{
  'id': 'manga2122/a189649f.html',
  'sourceId': 'nicomanga',
  'title': 'WARE NI CHEAT O TSUKATTE NARUAGARI',
  'coverUrl': 'https://s4.ihlv1.xyz/images4/cov.jpg',
  'description': 'A cheat story.',
  'status': 'Ongoing',
  'classifications': <Object?>[
    <String, Object?>{'kind': 'tag', 'label': 'Fantasy'},
    <String, Object?>{
      'kind': 'genre',
      'label': 'Fantasy',
      'sourceKey': 'fantasy',
      'target': <String, Object?>{'filterKind': 'genre', 'value': 'fantasy'},
    },
    <String, Object?>{'kind': 'author', 'label': 'Someone'},
  ],
  'chapters': <Object?>[
    <String, Object?>{
      'id':
          'https://nicomanga.com/manga2122/a189649f/chapter-c75.3i301466.html',
      'title': 'Chapter 75.3',
      'url':
          'https://nicomanga.com/manga2122/a189649f/chapter-c75.3i301466.html',
      'date': '2026-11-01',
    },
    <String, Object?>{
      'id':
          'https://nicomanga.com/manga2122/a189649f/chapter-c75.2i301465.html',
      'title': 'Chapter 75.2',
      'url':
          'https://nicomanga.com/manga2122/a189649f/chapter-c75.2i301465.html',
    },
  ],
};

Content legacyContent() => Content(
  id: 'manga2122/a189649f.html',
  sourceId: 'nicomanga',
  title: 'Legacy title',
  coverUrl: '',
  tags: const [],
  artists: const [],
  characters: const [],
  parodies: const [],
  groups: const [],
  language: '',
  pageCount: 0,
  imageUrls: const [],
  uploadDate: DateTime.fromMillisecondsSinceEpoch(0),
);

class FakeDetailExecutor implements NativeDetailExecutor {
  int calls = 0;
  String? lastContentId;
  String? lastRevision;
  bool sawCancel = false;
  Future<AdapterDetailResult> Function()? behavior;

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
    calls++;
    lastContentId = contentId;
    lastRevision = configRevision;
    if (onCancel != null) {
      onCancel(() => sawCancel = true);
    }
    if (behavior != null) return behavior!();
    return NativeDetailResultMapper.detailFromEngineData(
      data: kotlinDetailData(),
      sourceId: sourceId,
      contentId: contentId,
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
  }) async => const NativeChaptersResult(chapters: <Chapter>[]);
}

class FakeLegacyAdapter implements GenericAdapter {
  int detailCalls = 0;

  @override
  Duration get detailTimeout => const Duration(seconds: 30);

  @override
  Future<AdapterDetailResult> fetchDetail(
    String contentId,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) async {
    detailCalls++;
    return AdapterDetailResult(content: legacyContent(), imageUrls: const []);
  }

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
  }) => Future.value(const <Chapter>[]);

  @override
  Future<AdapterSearchResult> search(
    SearchFilter filter,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) => Future.value(const AdapterSearchResult(items: [], hasNextPage: false));

  @override
  Future<List<Content>> fetchRelated(
    String contentId,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) => Future.value(const []);

  @override
  Future<List<Comment>> fetchComments(
    String contentId,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) => Future.value(const []);

  @override
  Future<ChapterData?> fetchChapterImages(
    String chapterId,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) => Future.value(null);
}

GenericHttpSource newSource({
  required FakeDetailExecutor executor,
  required FakeLegacyAdapter legacy,
  required NativeDetailRoutePolicy policy,
  String version = '1.3.5',
}) => GenericHttpSource(
  rawConfig: <String, dynamic>{
    'source': 'nicomanga',
    'version': version,
    'baseUrl': 'https://nicomanga.com',
  },
  dio: Dio(),
  logger: Logger(),
  adapterOverride: legacy,
  nativeDetailExecutor: executor,
  nativeDetailPolicy: policy,
);

void main() {
  group('native Detail route (nicomanga@1.3.5:detail)', () {
    test('enrolled detail normalizes ids, order and taxonomy', () async {
      final executor = FakeDetailExecutor();
      final legacy = FakeLegacyAdapter();
      final source = newSource(
        executor: executor,
        legacy: legacy,
        policy: const NativeDetailRoutePolicy(
          verificationEnabled: true,
          enrolledDetailKeys: {'nicomanga@1.3.5:detail'},
        ),
      );

      final content = await source.getDetail('manga2122/a189649f.html');

      expect(executor.calls, 1);
      expect(executor.lastContentId, 'manga2122/a189649f.html');
      expect(executor.lastRevision, '1.3.5');
      expect(legacy.detailCalls, 0);
      expect(content.id, 'manga2122/a189649f.html');
      expect(content.sourceId, 'nicomanga');
      expect(content.title, 'WARE NI CHEAT O TSUKATTE NARUAGARI');
      expect(content.coverUrl, 'https://s4.ihlv1.xyz/images4/cov.jpg');
      expect(content.subTitle, 'A cheat story.');
      expect(content.status, ContentStatus.ongoing);
      // Same label under two kinds stays distinct with navigation intact.
      final fantasy = content.tags.where((t) => t.name == 'Fantasy').toList();
      expect(fantasy.map((t) => t.type).toSet(), {'tag', 'genre'});
      expect(
        fantasy.firstWhere((t) => t.type == 'genre').targetValue,
        'fantasy',
      );
      // Chapter identity and document order are preserved verbatim.
      expect(content.chapters, hasLength(2));
      expect(content.chapters![0].title, 'Chapter 75.3');
      expect(
        content.chapters![0].url,
        'https://nicomanga.com/manga2122/a189649f/chapter-c75.3i301466.html',
      );
      expect(content.chapters![1].title, 'Chapter 75.2');
      expect(content.pageCount, 2);
      // Absent category/language are not fabricated.
      expect(content.language, isEmpty);
      expect(content.preserveAbsentMetadata, isTrue);
    });

    test('screen cancellation binds to the native request', () async {
      final executor = FakeDetailExecutor();
      final source = newSource(
        executor: executor,
        legacy: FakeLegacyAdapter(),
        policy: const NativeDetailRoutePolicy(
          verificationEnabled: true,
          enrolledDetailKeys: {'nicomanga@1.3.5:detail'},
        ),
      );

      void Function()? captured;
      await source.getDetail(
        'manga2122/a189649f.html',
        onCancel: (hook) => captured = hook,
      );

      expect(captured, isNotNull);
      captured!();
      expect(executor.sawCancel, isTrue);
    });

    test('unenrolled revision keeps the legacy route', () async {
      final executor = FakeDetailExecutor();
      final legacy = FakeLegacyAdapter();
      final source = newSource(
        executor: executor,
        legacy: legacy,
        policy: const NativeDetailRoutePolicy(
          verificationEnabled: true,
          enrolledDetailKeys: {'nicomanga@1.3.5:detail'},
        ),
        version: '9.9.9',
      );

      final content = await source.getDetail('manga2122/a189649f.html');

      expect(executor.calls, 0);
      expect(legacy.detailCalls, 1);
      expect(content.title, 'Legacy title');
    });

    test('disabled verification keeps the legacy route', () async {
      final executor = FakeDetailExecutor();
      final legacy = FakeLegacyAdapter();
      final source = newSource(
        executor: executor,
        legacy: legacy,
        policy: const NativeDetailRoutePolicy(),
      );

      await source.getDetail('manga2122/a189649f.html');

      expect(executor.calls, 0);
      expect(legacy.detailCalls, 1);
    });

    test('engine failure propagates with no post-dispatch fallback', () async {
      final executor = FakeDetailExecutor()
        ..behavior = () => throw StateError('native detail: network');
      final legacy = FakeLegacyAdapter();
      final source = newSource(
        executor: executor,
        legacy: legacy,
        policy: const NativeDetailRoutePolicy(
          verificationEnabled: true,
          enrolledDetailKeys: {'nicomanga@1.3.5:detail'},
        ),
      );

      await expectLater(
        source.getDetail('manga2122/a189649f.html'),
        throwsStateError,
      );
      expect(legacy.detailCalls, 0);
    });
  });
}
