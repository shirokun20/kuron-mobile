import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/domain/entities/watch_progress.dart';
import 'package:nhasixapp/domain/usecases/base_usecase.dart';
import 'package:nhasixapp/domain/usecases/history/watch_progress_usecases.dart';
import 'package:nhasixapp/presentation/cubits/watch_history/watch_history_cubit.dart';
import 'package:nhasixapp/presentation/cubits/watch_history/watch_history_state.dart';

class MockGetWatchHistoryUseCase extends Mock
    implements GetWatchHistoryUseCase {}

class MockRemoveWatchHistoryUseCase extends Mock
    implements RemoveWatchHistoryUseCase {}

class MockClearWatchHistoryUseCase extends Mock
    implements ClearWatchHistoryUseCase {}

class MockLogger extends Mock implements Logger {}

WatchProgress _progress(
  String contentId, {
  String sourceId = 'lk21',
  String chapterId = 'ep1',
  int positionMs = 734000,
  int? durationMs = 1440000,
  bool isCompleted = false,
}) {
  return WatchProgress(
    sourceId: sourceId,
    contentId: contentId,
    chapterId: chapterId,
    chapterTitle: 'Episode 1',
    title: 'Title $contentId',
    coverUrl: 'https://example.com/$contentId.jpg',
    positionMs: positionMs,
    durationMs: durationMs,
    lastViewed: DateTime(2026, 12, 8),
    isCompleted: isCompleted,
  );
}

void main() {
  late WatchHistoryCubit cubit;
  late MockGetWatchHistoryUseCase mockGetHistory;
  late MockRemoveWatchHistoryUseCase mockRemove;
  late MockClearWatchHistoryUseCase mockClear;
  late MockLogger mockLogger;

  setUpAll(() {
    registerFallbackValue(const GetWatchHistoryParams(sourceId: null));
    registerFallbackValue(
      const RemoveWatchHistoryParams(sourceId: 's', contentId: 'c'),
    );
    registerFallbackValue(const NoParams());
  });

  setUp(() {
    mockGetHistory = MockGetWatchHistoryUseCase();
    mockRemove = MockRemoveWatchHistoryUseCase();
    mockClear = MockClearWatchHistoryUseCase();
    mockLogger = MockLogger();
    cubit = WatchHistoryCubit(
      getWatchHistoryUseCase: mockGetHistory,
      removeWatchHistoryUseCase: mockRemove,
      clearWatchHistoryUseCase: mockClear,
      logger: mockLogger,
    );
  });

  tearDown(() {
    cubit.close();
  });

  test('initial state is empty and global', () {
    expect(cubit.state.items, isEmpty);
    expect(cubit.state.activeSourceId, isNull);
    expect(cubit.state.inProgressSeriesOnly, isFalse);
    expect(cubit.state.hasReachedMax, isTrue);
  });

  blocTest<WatchHistoryCubit, WatchHistoryState>(
    'load fetches page 1 for the requested scope',
    build: () {
      when(() => mockGetHistory(any()))
          .thenAnswer((_) async => [_progress('a'), _progress('b')]);
      return cubit;
    },
    act: (cubit) =>
        cubit.load(sourceId: 'lk21', inProgressSeriesOnly: true, limit: 10),
    expect: () => [
      isA<WatchHistoryState>()
          .having((s) => s.isLoading, 'isLoading', isTrue)
          .having((s) => s.activeSourceId, 'source', 'lk21')
          .having((s) => s.inProgressSeriesOnly, 'inProgress', isTrue),
      isA<WatchHistoryState>()
          .having((s) => s.isLoading, 'isLoading', isFalse)
          .having((s) => s.items.length, 'items', 2)
          .having((s) => s.hasReachedMax, 'max', isTrue)
          .having((s) => s.currentPage, 'page', 1),
    ],
    verify: (_) {
      final params =
          verify(() => mockGetHistory(captureAny())).captured.single
              as GetWatchHistoryParams;
      expect(params.sourceId, 'lk21');
      expect(params.inProgressSeriesOnly, isTrue);
      expect(params.page, 1);
      expect(params.limit, 10);
    },
  );

  test(
    'stale load after source switch is discarded (generation fencing)',
    () async {
      final firstGate = Completer<List<WatchProgress>>();
      var calls = 0;
      when(() => mockGetHistory(any())).thenAnswer((_) {
        calls++;
        if (calls == 1) return firstGate.future;
        return Future.value([_progress('hanime-item', sourceId: 'hanime')]);
      });

      final pending = cubit.load(sourceId: 'lk21');
      await Future<void>.delayed(Duration.zero);
      await cubit.load(sourceId: 'hanime', force: true);
      firstGate.complete([_progress('stale', sourceId: 'lk21')]);
      await pending;

      expect(cubit.state.activeSourceId, 'hanime');
      expect(cubit.state.items.single.contentId, 'hanime-item');
      expect(calls, 2);
    },
  );

  blocTest<WatchHistoryCubit, WatchHistoryState>(
    'refresh reloads the current scope',
    build: () {
      when(() => mockGetHistory(any()))
          .thenAnswer((_) async => [_progress('a')]);
      return cubit;
    },
    act: (cubit) async {
      await cubit.load(sourceId: 'lk21');
      await cubit.refresh();
    },
    verify: (_) {
      verify(() => mockGetHistory(any())).called(2);
    },
  );

  test('loadMore appends the next page', () async {
    var calls = 0;
    when(() => mockGetHistory(any())).thenAnswer((invocation) async {
      calls++;
      final params =
          invocation.positionalArguments.single as GetWatchHistoryParams;
      if (params.page == 1) {
        return List.generate(2, (i) => _progress('p1-$i'));
      }
      return [_progress('p2')];
    });

    await cubit.load(limit: 2);
    expect(cubit.state.items.length, 2);
    expect(cubit.state.hasReachedMax, isFalse);
    await cubit.loadMore();

    expect(calls, 2);
    expect(cubit.state.items.length, 3);
    expect(cubit.state.currentPage, 2);
    expect(cubit.state.items.last.contentId, 'p2');
  });

  blocTest<WatchHistoryCubit, WatchHistoryState>(
    'removeItem drops the series from the list',
    build: () {
      when(() => mockGetHistory(any()))
          .thenAnswer((_) async => [_progress('a'), _progress('b')]);
      when(() => mockRemove(any())).thenAnswer((_) async {});
      return cubit;
    },
    act: (cubit) async {
      await cubit.load();
      await cubit.removeItem(sourceId: 'lk21', contentId: 'a');
    },
    expect: () => [
      isA<WatchHistoryState>().having((s) => s.isLoading, 'loading', isTrue),
      isA<WatchHistoryState>().having((s) => s.items.length, 'loaded', 2),
      isA<WatchHistoryState>()
          .having((s) => s.items.length, 'removed', 1)
          .having((s) => s.items.single.contentId, 'kept', 'b'),
    ],
  );

  blocTest<WatchHistoryCubit, WatchHistoryState>(
    'clear empties the watching list',
    build: () {
      when(() => mockGetHistory(any()))
          .thenAnswer((_) async => [_progress('a')]);
      when(() => mockClear(any())).thenAnswer((_) async {});
      return cubit;
    },
    act: (cubit) async {
      await cubit.load();
      await cubit.clear();
    },
    expect: () => [
      isA<WatchHistoryState>().having((s) => s.isLoading, 'loading', isTrue),
      isA<WatchHistoryState>().having((s) => s.items.length, 'loaded', 1),
      isA<WatchHistoryState>().having((s) => s.isLoading, 'clearing', isTrue),
      isA<WatchHistoryState>()
          .having((s) => s.items, 'cleared', isEmpty)
          .having((s) => s.isLoading, 'done', isFalse),
    ],
  );

  blocTest<WatchHistoryCubit, WatchHistoryState>(
    'load failure surfaces errorMessage',
    build: () {
      when(() => mockGetHistory(any())).thenThrow(Exception('db down'));
      return cubit;
    },
    act: (cubit) => cubit.load(),
    expect: () => [
      isA<WatchHistoryState>().having((s) => s.isLoading, 'loading', isTrue),
      isA<WatchHistoryState>()
          .having((s) => s.isLoading, 'done', isFalse)
          .having((s) => s.errorMessage, 'error', contains('db down')),
    ],
  );
}
