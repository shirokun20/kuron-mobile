import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:nhasixapp/domain/entities/global_search_models.dart';
import 'package:nhasixapp/domain/repositories/global_search_repository.dart';
import 'package:nhasixapp/domain/usecases/search/global_search_usecase.dart';
import 'package:nhasixapp/presentation/search/state/global_search/global_search_cubit.dart';

class _FakeHandle implements GlobalSearchHandle {
  _FakeHandle({
    required this.totalEligibleCount,
    this.waveSize = 12,
    this.onLoadNextWave,
  }) : controller = StreamController<GlobalSourceResult>.broadcast();

  final StreamController<GlobalSourceResult> controller;
  @override
  final int waveSize;
  @override
  final int totalEligibleCount;
  @override
  int dispatchedCount = 0;
  @override
  int get remainingCount =>
      (totalEligibleCount - dispatchedCount).clamp(0, totalEligibleCount);
  @override
  List<GlobalSourceResult> get skippedResults => const [];
  @override
  int get skippedDisabledCount => 0;
  @override
  bool isRunning = true;

  bool cancelled = false;
  final bool Function()? onLoadNextWave;

  @override
  Stream<GlobalSourceResult> get stream => controller.stream;

  @override
  bool loadNextWave() {
    if (cancelled || remainingCount <= 0) return false;
    final next = onLoadNextWave?.call() ?? true;
    if (next) isRunning = true;
    return next;
  }

  @override
  void cancel() {
    cancelled = true;
    isRunning = false;
    if (!controller.isClosed) {
      unawaited(controller.close());
    }
  }
}

class _FakeRepo implements GlobalSearchRepository {
  final List<({String query, GlobalSearchFilter filter, _FakeHandle handle})>
  calls = [];
  _FakeHandle Function(String query, GlobalSearchFilter filter)? builder;

  @override
  void clearCache() {}

  @override
  GlobalSearchHandle search({
    required String query,
    GlobalSearchFilter filter = const GlobalSearchFilter(),
    int waveSize = GlobalSearchRepository.defaultWaveSize,
  }) {
    final handle =
        builder?.call(query, filter) ??
        _FakeHandle(totalEligibleCount: 1, waveSize: waveSize);
    calls.add((query: query, filter: filter, handle: handle));
    return handle;
  }
}

GlobalSourceResult _loaded(String sourceId) => GlobalSourceResult(
  sourceId: sourceId,
  displayName: sourceId.toUpperCase(),
  status: GlobalSourceStatus.loaded,
  items: [
    Content(
      id: '1',
      sourceId: sourceId,
      title: 'Title $sourceId',
      coverUrl: '',
      tags: const [],
      artists: const [],
      characters: const [],
      parodies: const [],
      groups: const [],
      language: 'en',
      pageCount: 1,
      imageUrls: const [],
      uploadDate: DateTime(2026),
    ),
  ],
);

void main() {
  group('GlobalSearchCubit', () {
    test('debounces query changes and cancels superseded handle', () async {
      final repo = _FakeRepo();
      final cubit = GlobalSearchCubit(
        globalSearchUseCase: GlobalSearchUseCase(repository: repo),
        debounceDuration: const Duration(milliseconds: 50),
      );

      cubit.onQueryChanged('n');
      cubit.onQueryChanged('na');
      cubit.onQueryChanged('naruto');
      await Future<void>.delayed(const Duration(milliseconds: 90));

      expect(repo.calls.length, equals(1));
      expect(repo.calls.single.query, equals('naruto'));

      final firstHandle = repo.calls.first.handle;
      cubit.setMode(GlobalSearchMode.stream);
      expect(firstHandle.cancelled, isTrue);
      expect(repo.calls.length, equals(2));
      expect(repo.calls.last.filter.mode, equals(GlobalSearchMode.stream));

      await cubit.close();
    });

    test(
      'loadNextWave dispatches remaining sources without restarting',
      () async {
        final repo = _FakeRepo();
        var wave2Triggered = false;
        repo.builder = (_, _) {
          final handle = _FakeHandle(
            totalEligibleCount: 14,
            waveSize: 12,
            onLoadNextWave: () {
              wave2Triggered = true;
              return true;
            },
          );
          handle.dispatchedCount = 12;
          return handle;
        };

        final cubit = GlobalSearchCubit(
          globalSearchUseCase: GlobalSearchUseCase(repository: repo),
        );
        cubit.submitQuery('gintama');
        final handle = repo.calls.single.handle;

        for (var i = 0; i < 12; i++) {
          handle.controller.add(_loaded('s$i'));
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));

        expect(cubit.state.completedCount, equals(12));
        expect(cubit.state.remainingSourcesCount, equals(2));
        expect(cubit.state.isSearching, isFalse);

        cubit.loadNextWave();
        expect(wave2Triggered, isTrue);
        expect(repo.calls.length, equals(1));

        await cubit.close();
      },
    );

    test('close mid-search cancels handle safely', () async {
      final repo = _FakeRepo();
      final cubit = GlobalSearchCubit(
        globalSearchUseCase: GlobalSearchUseCase(repository: repo),
      );
      cubit.submitQuery('berserk');
      final handle = repo.calls.single.handle;

      await cubit.close();
      expect(handle.cancelled, isTrue);
    });

    test(
      'keeps activeQuery separate from draft query during debounce',
      () async {
        final repo = _FakeRepo();
        var wave2Triggered = false;
        repo.builder = (_, _) {
          final handle = _FakeHandle(
            totalEligibleCount: 14,
            waveSize: 12,
            onLoadNextWave: () {
              wave2Triggered = true;
              return true;
            },
          );
          handle.dispatchedCount = 12;
          return handle;
        };

        final cubit = GlobalSearchCubit(
          globalSearchUseCase: GlobalSearchUseCase(repository: repo),
          debounceDuration: const Duration(milliseconds: 200),
        );
        cubit.submitQuery('old');
        final handle = repo.calls.single.handle;
        for (var i = 0; i < 12; i++) {
          handle.controller.add(_loaded('s$i'));
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));

        cubit.onQueryChanged('new');
        expect(cubit.state.query, equals('new'));
        expect(cubit.state.activeQuery, equals('old'));

        cubit.loadNextWave();
        expect(wave2Triggered, isFalse);

        await cubit.close();
      },
    );
  });
}
