import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart' show Content;
import 'package:logger/logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/config/source_video_profile_resolver.dart';
import 'package:nhasixapp/domain/entities/video_rail_section.dart';
import 'package:nhasixapp/domain/repositories/content_repository.dart';
import 'package:nhasixapp/presentation/cubits/video_home_rails/video_home_rails_cubit.dart';
import 'package:nhasixapp/presentation/cubits/video_home_rails/video_home_rails_state.dart';

class _MockContentRepository extends Mock implements ContentRepository {}

class _MockResolver extends Mock implements SourceVideoProfileResolver {}

Content _content(String sourceId, String id) => Content(
  id: id,
  sourceId: sourceId,
  title: 'title-$id',
  coverUrl: 'https://cdn.example.com/$id.jpg',
  tags: const [],
  artists: const [],
  characters: const [],
  parodies: const [],
  groups: const [],
  language: 'en',
  pageCount: 10,
  imageUrls: const [],
  uploadDate: DateTime(2026, 1, 1),
);

ContentListResult _result(List<Content> contents, {bool hasNext = false}) =>
    ContentListResult(
      contents: contents,
      currentPage: 1,
      totalPages: hasNext ? 2 : 1,
      totalCount: contents.length,
      hasNext: hasNext,
    );

VideoRailSpec _spec(
  String id, {
  String? patternKey,
  Map<String, List<String>> params = const {},
}) => VideoRailSpec(
  id: id,
  title: 'Rail $id',
  patternKey: patternKey ?? id,
  params: params,
);

void main() {
  setUpAll(() {
    registerFallbackValue(<String, dynamic>{});
  });

  late _MockContentRepository repo;
  late _MockResolver resolver;
  late VideoHomeRailsCubit cubit;

  setUp(() {
    repo = _MockContentRepository();
    resolver = _MockResolver();
    when(() => resolver.homeRailsFor(any()))
        .thenReturn(const <VideoRailSpec>[]);
    cubit = VideoHomeRailsCubit(
      contentRepository: repo,
      profileResolver: resolver,
      logger: Logger(level: Level.off),
    );
  });

  tearDown(() => cubit.close());

  group('VideoHomeRailsCubit', () {
    test('starts empty and idle', () {
      expect(cubit.state.sourceId, isNull);
      expect(cubit.state.rails, isEmpty);
      expect(cubit.state.isLoading, isFalse);
      expect(cubit.state.sections, isEmpty);
    });

    test('load with no rails emits an idle empty shell', () async {
      await cubit.load('samehadaku');

      expect(cubit.state.sourceId, 'samehadaku');
      expect(cubit.state.rails, isEmpty);
      expect(cubit.state.isLoading, isFalse);
      verifyNever(
        () => repo.browseRailForSource(
          sourceId: any(named: 'sourceId'),
          patternKey: any(named: 'patternKey'),
          params: any(named: 'params'),
          page: any(named: 'page'),
        ),
      );
    });

    test('load fetches each rail via the source-addressed method', () async {
      when(() => resolver.homeRailsFor('samehadaku')).thenReturn([
        _spec(
          'ongoing',
          params: const {
            'status': ['ongoing'],
          },
        ),
        _spec('completed'),
      ]);
      when(
        () => repo.browseRailForSource(
          sourceId: 'samehadaku',
          patternKey: 'ongoing',
          params: {
            'status': ['ongoing'],
          },
          page: 1,
          onCancel: any(named: 'onCancel'),
        ),
      ).thenAnswer(
        (_) async => _result([
          _content('samehadaku', 'c1'),
          _content('samehadaku', 'c2'),
        ], hasNext: true),
      );
      when(
        () => repo.browseRailForSource(
          sourceId: 'samehadaku',
          patternKey: 'completed',
          params: const {},
          page: 1,
          onCancel: any(named: 'onCancel'),
        ),
      ).thenAnswer((_) async => _result([]));

      await cubit.load('samehadaku');

      final rails = cubit.state.rails;
      expect(rails.keys, ['ongoing', 'completed']);
      expect(rails['ongoing']!.status, VideoRailStatus.loaded);
      expect(rails['ongoing']!.contents, hasLength(2));
      expect(rails['ongoing']!.hasNextPage, isTrue);
      expect(rails['completed']!.status, VideoRailStatus.empty);
      expect(cubit.state.isLoading, isFalse);
      // Only renderable sections are exposed.
      expect(cubit.state.sections, hasLength(2));
      expect(cubit.state.sections.map((s) => s.spec.id), [
        'ongoing',
        'completed',
      ]);
    });

    test('a failing rail stays isolated from healthy rails', () async {
      when(() => resolver.homeRailsFor('samehadaku'))
          .thenReturn([_spec('good'), _spec('bad')]);
      when(
        () => repo.browseRailForSource(
          sourceId: 'samehadaku',
          patternKey: 'good',
          params: const {},
          page: 1,
          onCancel: any(named: 'onCancel'),
        ),
      ).thenAnswer((_) async => _result([_content('samehadaku', 'c1')]));
      when(
        () => repo.browseRailForSource(
          sourceId: 'samehadaku',
          patternKey: 'bad',
          params: const {},
          page: 1,
          onCancel: any(named: 'onCancel'),
        ),
      ).thenThrow(Exception('boom'));

      await cubit.load('samehadaku');

      expect(cubit.state.rails['good']!.status, VideoRailStatus.loaded);
      expect(cubit.state.rails['bad']!.status, VideoRailStatus.error);
      expect(cubit.state.rails['bad']!.errorMessage, contains('boom'));
      expect(cubit.state.isLoading, isFalse);
      // Error entries are not renderable sections.
      expect(cubit.state.sections.map((s) => s.spec.id), ['good']);
    });

    test('stale completions from a superseded source are discarded', () async {
      when(() => resolver.homeRailsFor('source-a')).thenReturn([_spec('ra')]);
      when(() => resolver.homeRailsFor('source-b')).thenReturn([_spec('rb')]);
      final pendingA = Completer<ContentListResult>();
      when(
        () => repo.browseRailForSource(
          sourceId: 'source-a',
          patternKey: any(named: 'patternKey'),
          params: any(named: 'params'),
          page: any(named: 'page'),
          onCancel: any(named: 'onCancel'),
        ),
      ).thenAnswer((_) => pendingA.future);
      when(
        () => repo.browseRailForSource(
          sourceId: 'source-b',
          patternKey: any(named: 'patternKey'),
          params: any(named: 'params'),
          page: any(named: 'page'),
          onCancel: any(named: 'onCancel'),
        ),
      ).thenAnswer((_) async => _result([_content('source-b', 'cb')]));

      unawaited(cubit.load('source-a'));
      await cubit.load('source-b');
      expect(cubit.state.sourceId, 'source-b');
      expect(cubit.state.rails.keys, ['rb']);

      // The superseded fetch resolves late: it must not repaint the state.
      pendingA.complete(_result([_content('source-a', 'ca')]));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(cubit.state.sourceId, 'source-b');
      expect(cubit.state.rails.keys, ['rb']);
      expect(cubit.state.rails['rb']!.contents.single.id, 'cb');
    });

    test('rails are deduped by id and capped at four concurrent', () async {
      when(() => resolver.homeRailsFor('samehadaku')).thenReturn([
        _spec('r1'),
        _spec('r2'),
        _spec('r1'),
        _spec('r3'),
        _spec('r4'),
        _spec('r5'),
      ]);
      when(
        () => repo.browseRailForSource(
          sourceId: 'samehadaku',
          patternKey: any(named: 'patternKey'),
          params: any(named: 'params'),
          page: any(named: 'page'),
          onCancel: any(named: 'onCancel'),
        ),
      ).thenAnswer((_) async => _result([]));

      await cubit.load('samehadaku');

      expect(cubit.state.rails.keys, ['r1', 'r2', 'r3', 'r4']);
      verify(
        () => repo.browseRailForSource(
          sourceId: 'samehadaku',
          patternKey: any(named: 'patternKey'),
          params: any(named: 'params'),
          page: any(named: 'page'),
          onCancel: any(named: 'onCancel'),
        ),
      ).called(4);
    });

    test('retryRail reloads only the failed rail', () async {
      when(() => resolver.homeRailsFor('samehadaku'))
          .thenReturn([_spec('good'), _spec('flaky')]);
      when(
        () => repo.browseRailForSource(
          sourceId: 'samehadaku',
          patternKey: 'good',
          params: const {},
          page: 1,
          onCancel: any(named: 'onCancel'),
        ),
      ).thenAnswer((_) async => _result([_content('samehadaku', 'c1')]));
      var flakyCalls = 0;
      when(
        () => repo.browseRailForSource(
          sourceId: 'samehadaku',
          patternKey: 'flaky',
          params: const {},
          page: 1,
          onCancel: any(named: 'onCancel'),
        ),
      ).thenAnswer((_) async {
        flakyCalls++;
        if (flakyCalls == 1) throw Exception('transient');
        return _result([_content('samehadaku', 'c2')]);
      });

      await cubit.load('samehadaku');
      expect(cubit.state.rails['flaky']!.status, VideoRailStatus.error);

      await cubit.retryRail('flaky');

      expect(flakyCalls, 2);
      expect(cubit.state.rails['flaky']!.status, VideoRailStatus.loaded);
      expect(cubit.state.rails['flaky']!.contents.single.id, 'c2');
      expect(cubit.state.rails['good']!.status, VideoRailStatus.loaded);
    });

    test('same-source reload is a no-op without force', () async {
      when(() => resolver.homeRailsFor('samehadaku')).thenReturn([_spec('r1')]);
      when(
        () => repo.browseRailForSource(
          sourceId: any(named: 'sourceId'),
          patternKey: any(named: 'patternKey'),
          params: any(named: 'params'),
          page: any(named: 'page'),
          onCancel: any(named: 'onCancel'),
        ),
      ).thenAnswer((_) async => _result([_content('samehadaku', 'c1')]));

      await cubit.load('samehadaku');
      await cubit.load('samehadaku');

      verify(
        () => repo.browseRailForSource(
          sourceId: any(named: 'sourceId'),
          patternKey: any(named: 'patternKey'),
          params: any(named: 'params'),
          page: any(named: 'page'),
          onCancel: any(named: 'onCancel'),
        ),
      ).called(1);
    });

    test('invokes registered onCancel callbacks on close', () async {
      final completer = Completer<ContentListResult>();
      var cancelled = false;
      when(() => resolver.homeRailsFor('samehadaku')).thenReturn([_spec('r1')]);
      when(
        () => repo.browseRailForSource(
          sourceId: any(named: 'sourceId'),
          patternKey: any(named: 'patternKey'),
          params: any(named: 'params'),
          page: any(named: 'page'),
          onCancel: any(named: 'onCancel'),
        ),
      ).thenAnswer((inv) {
        final onCancel =
            inv.namedArguments[#onCancel] as void Function(void Function())?;
        onCancel?.call(() => cancelled = true);
        return completer.future;
      });

      final loadFuture = cubit.load('samehadaku');
      await Future<void>.delayed(Duration.zero);
      expect(cancelled, isFalse);

      await cubit.close();
      expect(cancelled, isTrue);

      completer.complete(_result(const []));
      await loadFuture;
    });
  });
}
