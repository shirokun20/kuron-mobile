import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:nhasixapp/core/utils/source_config_display_utils.dart';
import 'package:nhasixapp/data/repositories/global_search_repository_impl.dart';
import 'package:nhasixapp/domain/entities/global_search_models.dart';
import 'package:nhasixapp/domain/value_objects/watch_role.dart';

class _FakeContentSource implements ContentSource {
  _FakeContentSource({
    required this.id,
    this.displayName = '',
    this.priority = 100,
    this.onSearch,
  });

  @override
  final String id;

  @override
  final String displayName;

  final int priority;
  final Future<ContentListResult> Function(
    SearchFilter filter,
    OnCancelRegister? onCancel,
  )?
  onSearch;

  int searchCalls = 0;
  int cancelCalls = 0;

  @override
  String get baseUrl => 'https://$id.example';

  @override
  String get iconPath => '';

  @override
  bool get participatesInGlobalSearch => true;

  @override
  int get globalSearchPriority => priority;

  @override
  int get globalSearchMaxResults => 5;

  @override
  bool canHandleGlobalQuery(String query) => true;

  @override
  Future<ContentListResult> search(
    SearchFilter filter, {
    OnCancelRegister? onCancel,
  }) async {
    searchCalls++;
    onCancel?.call(() {
      cancelCalls++;
    });
    if (onSearch != null) return onSearch!(filter, onCancel);
    return ContentListResult(
      contents: [
        Content(
          id: '1',
          sourceId: id,
          title: '$id result',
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
      currentPage: 1,
      totalPages: 1,
      totalCount: 1,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Content _makeContent(String sourceId, String id, String title) => Content(
  id: id,
  sourceId: sourceId,
  title: title,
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
);

ContentListResult _makeResult(List<Content> items) => ContentListResult(
  contents: items,
  currentPage: 1,
  totalPages: 1,
  totalCount: items.length,
);

void main() {
  group('GlobalSearchRepositoryImpl', () {
    test('enforces max concurrency <= 3 across a wave', () async {
      final registry = ContentSourceRegistry();
      var active = 0;
      var peak = 0;

      for (var i = 0; i < 8; i++) {
        registry.register(
          _FakeContentSource(
            id: 'src_$i',
            displayName: 'Source $i',
            onSearch: (_, _) async {
              active++;
              if (active > peak) peak = active;
              await Future<void>.delayed(const Duration(milliseconds: 25));
              active--;
              return _makeResult([_makeContent('src_$i', '$i', 'Item $i')]);
            },
          ),
        );
      }

      final repo = GlobalSearchRepositoryImpl(registry: registry);
      final handle = repo.search(query: 'naruto');
      final events = await handle.stream.toList();

      expect(peak, lessThanOrEqualTo(3));
      expect(peak, equals(3));
      expect(
        events.where((e) => e.status == GlobalSourceStatus.loaded).length,
        equals(8),
      );
    });

    test('fast source emits before slow timing-out source finishes', () async {
      final registry = ContentSourceRegistry();
      final slowCompleter = Completer<ContentListResult>();

      registry.register(
        _FakeContentSource(
          id: 'fast',
          displayName: 'Fast',
          priority: 1,
          onSearch: (_, _) async =>
              _makeResult([_makeContent('fast', '1', 'Fast Item')]),
        ),
      );
      registry.register(
        _FakeContentSource(
          id: 'slow',
          displayName: 'Slow',
          priority: 2,
          onSearch: (_, _) => slowCompleter.future,
        ),
      );

      final repo = GlobalSearchRepositoryImpl(
        registry: registry,
        perSourceTimeout: const Duration(milliseconds: 80),
      );
      final handle = repo.search(query: 'test');
      final order = <String>[];
      await for (final event in handle.stream) {
        if (event.status != GlobalSourceStatus.loading) {
          order.add('${event.sourceId}:${event.status.name}');
        }
      }

      expect(order, equals(['fast:loaded', 'slow:timeout']));
      if (!slowCompleter.isCompleted) {
        slowCompleter.complete(_makeResult(const []));
      }
    });

    test('wave top-N (12) executes first wave and loadNextWave continues without re-searching wave 1', () async {
      final registry = ContentSourceRegistry();
      final sources = <_FakeContentSource>[];

      for (var i = 0; i < 16; i++) {
        final src = _FakeContentSource(
          id: 's${i.toString().padLeft(2, '0')}',
          displayName: 'Source ${i.toString().padLeft(2, '0')}',
          priority: i,
        );
        sources.add(src);
        registry.register(src);
      }

      final repo = GlobalSearchRepositoryImpl(registry: registry);
      final handle = repo.search(query: 'one piece', waveSize: 12);

      expect(handle.totalEligibleCount, equals(16));
      expect(handle.remainingCount, equals(4));

      final received = <GlobalSourceResult>[];
      final done = Completer<void>();
      final sub = handle.stream.listen((event) {
        received.add(event);
        if (event.status == GlobalSourceStatus.loaded &&
            received
                    .where((r) => r.status == GlobalSourceStatus.loaded)
                    .length ==
                12) {
          if (!done.isCompleted) done.complete();
        }
      });

      await done.future;
      // Wait a tick for wave 1 future completion flag.
      await Future<void>.delayed(const Duration(milliseconds: 10));

      for (var i = 0; i < 12; i++) {
        expect(sources[i].searchCalls, equals(1));
      }
      for (var i = 12; i < 16; i++) {
        expect(sources[i].searchCalls, equals(0));
      }

      expect(handle.loadNextWave(), isTrue);
      await sub.asFuture<void>();
      await sub.cancel();

      for (final src in sources) {
        expect(src.searchCalls, equals(1));
      }
      expect(handle.remainingCount, equals(0));
    });

    test('cancel aborts in-flight OnCancelRegister callbacks', () async {
      final registry = ContentSourceRegistry();
      final completer = Completer<ContentListResult>();
      final src = _FakeContentSource(
        id: 'hang',
        displayName: 'Hang',
        onSearch: (_, _) => completer.future,
      );
      registry.register(src);

      final repo = GlobalSearchRepositoryImpl(
        registry: registry,
        perSourceTimeout: const Duration(seconds: 5),
      );
      final handle = repo.search(query: 'bleach');
      final loaded = <GlobalSourceResult>[];
      final sub = handle.stream.listen((event) {
        if (event.status == GlobalSourceStatus.loaded) loaded.add(event);
      });

      await Future<void>.delayed(const Duration(milliseconds: 10));
      handle.cancel();
      completer.complete(_makeResult([_makeContent('hang', '99', 'Late')]));
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(src.cancelCalls, equals(1));
      expect(loaded, isEmpty);
      await sub.cancel();
    });

    test('composite dedupe keeps sourceA:123 and sourceB:123 distinct and dedupes duplicates inside same source', () async {
      final registry = ContentSourceRegistry();
      registry.register(
        _FakeContentSource(
          id: 'sourceA',
          displayName: 'Source A',
          onSearch: (_, _) async => _makeResult([
            _makeContent('sourceA', '123', 'A1'),
            _makeContent('sourceA', '123', 'A1 duplicate'),
          ]),
        ),
      );
      registry.register(
        _FakeContentSource(
          id: 'sourceB',
          displayName: 'Source B',
          onSearch: (_, _) async =>
              _makeResult([_makeContent('sourceB', '123', 'B1')]),
        ),
      );

      final repo = GlobalSearchRepositoryImpl(registry: registry);
      final results = await repo.search(query: 'same').stream.toList();
      final loaded = results
          .where((r) => r.status == GlobalSourceStatus.loaded)
          .toList();

      expect(loaded.length, equals(2));
      expect(
        loaded.firstWhere((r) => r.sourceId == 'sourceA').items.length,
        equals(1),
      );
      expect(
        loaded.firstWhere((r) => r.sourceId == 'sourceB').items.length,
        equals(1),
      );
    });

    test('skips disabled, maintenance, searchDisabled, bypass opt-out, and locked NSFW before search()', () async {
      final registry = ContentSourceRegistry();
      final disabled = _FakeContentSource(
        id: 'disabled',
        displayName: 'Disabled',
      );
      final maintenance = _FakeContentSource(id: 'maint', displayName: 'Maint');
      final noSearch = _FakeContentSource(
        id: 'nosearch',
        displayName: 'NoSearch',
      );
      final bypass = _FakeContentSource(id: 'cf', displayName: 'CF');
      final locked = _FakeContentSource(id: 'nsfw', displayName: 'NSFW');
      final allowed = _FakeContentSource(id: 'ok', displayName: 'OK');

      for (final s in [
        disabled,
        maintenance,
        noSearch,
        bypass,
        locked,
        allowed,
      ]) {
        registry.register(s);
      }

      final repo = GlobalSearchRepositoryImpl(
        registry: registry,
        displayInfoProvider: (id) => SourceConfigDisplayInfo(
          sourceId: id,
          isEnabled: id != 'disabled',
          requiresBypass: id == 'cf',
          exposure: id == 'nsfw' ? WatchExposure.adult : WatchExposure.sfw,
        ),
        isUnderMaintenance: (id) => id == 'maint',
        isSearchFeatureEnabled: (id) => id != 'nosearch',
        canAccessSource: (id) => id != 'nsfw',
      );

      final handle = repo.search(query: 'check');
      final events = await handle.stream.toList();

      expect(disabled.searchCalls, equals(0));
      expect(maintenance.searchCalls, equals(0));
      expect(noSearch.searchCalls, equals(0));
      expect(bypass.searchCalls, equals(0));
      expect(locked.searchCalls, equals(0));
      expect(allowed.searchCalls, equals(1));
      expect(handle.skippedDisabledCount, equals(1));
      expect(
        events.where((e) => e.status == GlobalSourceStatus.loaded).length,
        equals(1),
      );
    });

    test('LRU cache serves repeat query and clearCache invalidates', () async {
      final registry = ContentSourceRegistry();
      final src = _FakeContentSource(id: 'cached', displayName: 'Cached');
      registry.register(src);

      var now = DateTime(2026, 1, 1, 12, 0);
      final repo = GlobalSearchRepositoryImpl(
        registry: registry,
        clock: () => now,
      );

      await repo.search(query: 'frieren').stream.toList();
      expect(src.searchCalls, equals(1));

      await repo.search(query: 'frieren').stream.toList();
      expect(src.searchCalls, equals(1));

      repo.clearCache();
      await repo.search(query: 'frieren').stream.toList();
      expect(src.searchCalls, equals(2));
    });

    test(
      'shared semaphore caps concurrency <= 3 across overlapping handles',
      () async {
        final registry = ContentSourceRegistry();
        var active = 0;
        var peak = 0;

        for (var i = 0; i < 6; i++) {
          registry.register(
            _FakeContentSource(
              id: 'ov_$i',
              displayName: 'Overlap $i',
              onSearch: (_, _) async {
                active++;
                if (active > peak) peak = active;
                await Future<void>.delayed(const Duration(milliseconds: 25));
                active--;
                return _makeResult([_makeContent('ov_$i', '$i', 'Item $i')]);
              },
            ),
          );
        }

        final repo = GlobalSearchRepositoryImpl(registry: registry);
        final h1 = repo.search(query: 'alpha');
        final h2 = repo.search(query: 'beta');

        await Future.wait([h1.stream.toList(), h2.stream.toList()]);
        expect(peak, lessThanOrEqualTo(3));
      },
    );

    test(
      're-checks live eligibility before dispatching queued wave 2 source',
      () async {
        final registry = ContentSourceRegistry();
        final sources = <_FakeContentSource>[];
        for (var i = 0; i < 3; i++) {
          final s = _FakeContentSource(
            id: 'q$i',
            displayName: 'Q$i',
            priority: i,
          );
          sources.add(s);
          registry.register(s);
        }

        var revokedQ2 = false;
        final repo = GlobalSearchRepositoryImpl(
          registry: registry,
          canAccessSource: (id) => !(revokedQ2 && id == 'q2'),
        );
        final handle = repo.search(query: 'live', waveSize: 2);
        final events = <GlobalSourceResult>[];
        final done = Completer<void>();
        final sub = handle.stream.listen((e) {
          events.add(e);
          if (events
                  .where((r) => r.status == GlobalSourceStatus.loaded)
                  .length ==
              2) {
            if (!done.isCompleted) done.complete();
          }
        });

        await done.future;
        await Future<void>.delayed(const Duration(milliseconds: 10));

        revokedQ2 = true;
        expect(handle.loadNextWave(), isTrue);
        await sub.asFuture<void>();
        await sub.cancel();

        expect(sources[2].searchCalls, equals(0));
        expect(
          events.any(
            (e) => e.sourceId == 'q2' && e.status == GlobalSourceStatus.skipped,
          ),
          isTrue,
        );
      },
    );

    test(
      'pure cache hit does not extend TTL and clearCache blocks stale write',
      () async {
        final registry = ContentSourceRegistry();
        final src = _FakeContentSource(id: 'ttl', displayName: 'TTL');
        registry.register(src);

        var now = DateTime(2026, 1, 1, 12, 0);
        final repo = GlobalSearchRepositoryImpl(
          registry: registry,
          cacheTtl: const Duration(minutes: 2),
          clock: () => now,
        );

        await repo.search(query: 'vinland').stream.toList();
        expect(src.searchCalls, equals(1));

        // Read at +1m30s (cache hit, must NOT reset cachedAt).
        now = DateTime(2026, 1, 1, 12, 1, 30);
        await repo.search(query: 'vinland').stream.toList();
        expect(src.searchCalls, equals(1));

        // At +2m01s from original write, entry must be expired.
        now = DateTime(2026, 1, 1, 12, 2, 1);
        await repo.search(query: 'vinland').stream.toList();
        expect(src.searchCalls, equals(2));
      },
    );

    test('synchronous throw in source.search emits error cleanly', () async {
      final registry = ContentSourceRegistry();
      registry.register(_SyncThrowSource(id: 'boom', displayName: 'Boom'));

      final repo = GlobalSearchRepositoryImpl(registry: registry);
      final events = await repo.search(query: 'kaboom').stream.toList();
      expect(
        events.any(
          (e) => e.sourceId == 'boom' && e.status == GlobalSourceStatus.error,
        ),
        isTrue,
      );
    });

    test(
      'late error after timeout does not leak uncaught async error',
      () async {
        final registry = ContentSourceRegistry();
        final completer = Completer<ContentListResult>();
        registry.register(
          _FakeContentSource(
            id: 'late_err',
            displayName: 'LateErr',
            onSearch: (_, _) => completer.future,
          ),
        );

        final repo = GlobalSearchRepositoryImpl(
          registry: registry,
          perSourceTimeout: const Duration(milliseconds: 40),
        );
        final events = await repo.search(query: 'late').stream.toList();
        expect(
          events.any(
            (e) =>
                e.sourceId == 'late_err' &&
                e.status == GlobalSourceStatus.timeout,
          ),
          isTrue,
        );

        completer.completeError(StateError('late network error'));
        await Future<void>.delayed(const Duration(milliseconds: 20));
      },
    );

    test('hard cap stays <= 3 while hanging calls stay unresolved and waiter times out cleanly', () async {
      final registry = ContentSourceRegistry();
      final never = Completer<ContentListResult>();
      var active = 0;
      var peak = 0;
      for (var i = 0; i < 4; i++) {
        registry.register(
          _FakeContentSource(
            id: 'hang_$i',
            displayName: 'Hang $i',
            onSearch: (_, _) {
              active++;
              if (active > peak) peak = active;
              return never.future.whenComplete(() {
                active--;
              });
            },
          ),
        );
      }
      final repo = GlobalSearchRepositoryImpl(
        registry: registry,
        perSourceTimeout: const Duration(milliseconds: 50),
      );
      final h1 = repo.search(query: 'sat1');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      h1.cancel();
      expect(h1.isRunning, isFalse);

      // Even while the 3 hanging futures remain unresolved, a new search MUST
      // NOT dispatch a 4th concurrent call; its waiter times out cleanly.
      final fresh = _FakeContentSource(
        id: 'fresh',
        displayName: 'Fresh',
        onSearch: (_, _) async {
          active++;
          if (active > peak) peak = active;
          try {
            return _makeResult([_makeContent('fresh', '1', 'Fresh')]);
          } finally {
            active--;
          }
        },
      );
      registry.register(fresh);
      final events = await repo.search(query: 'sat2').stream.toList();
      expect(peak, lessThanOrEqualTo(3));
      expect(fresh.searchCalls, equals(0));
      expect(
        events.any(
          (e) =>
              e.sourceId == 'fresh' && e.status == GlobalSourceStatus.timeout,
        ),
        isTrue,
      );
    });

    test(
      'cache expiry between waves fetches fresh data instead of snapshot',
      () async {
        final registry = ContentSourceRegistry();
        final s0 = _FakeContentSource(id: 'w0', displayName: 'W0', priority: 0);
        final s1 = _FakeContentSource(id: 'w1', displayName: 'W1', priority: 1);
        registry
          ..register(s0)
          ..register(s1);

        var now = DateTime(2026, 1, 1, 12, 0);
        final repo = GlobalSearchRepositoryImpl(
          registry: registry,
          cacheTtl: const Duration(minutes: 2),
          clock: () => now,
        );

        // Prime cache with both sources.
        await repo.search(query: 'wave_ttl').stream.toList();
        expect(s0.searchCalls, equals(1));
        expect(s1.searchCalls, equals(1));

        // Start wave 1 within TTL (hits cache for w0).
        final h = repo.search(query: 'wave_ttl', waveSize: 1);
        final done = Completer<void>();
        final events = <GlobalSourceResult>[];
        final sub = h.stream.listen((e) {
          events.add(e);
          if (e.sourceId == 'w0' && e.status == GlobalSourceStatus.loaded) {
            if (!done.isCompleted) done.complete();
          }
        });
        await done.future;
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(s0.searchCalls, equals(1));

        // Advance clock past TTL before loading wave 2 — w1 must fetch fresh.
        now = DateTime(2026, 1, 1, 12, 3);
        expect(h.loadNextWave(), isTrue);
        await sub.asFuture<void>();
        await sub.cancel();
        expect(s1.searchCalls, equals(2));
      },
    );

    test(
      'hasValidCfClearanceHeader validates cookie name boundary and value',
      () {
        expect(hasValidCfClearanceHeader(null), isFalse);
        expect(hasValidCfClearanceHeader(''), isFalse);
        expect(hasValidCfClearanceHeader('cf_clearance='), isFalse);
        expect(hasValidCfClearanceHeader('not_cf_clearance=abc'), isFalse);
        expect(hasValidCfClearanceHeader('cf_clearance=abc123'), isTrue);
        expect(
          hasValidCfClearanceHeader('__cf_bm=foo; cf_clearance=abc123; sid=1'),
          isTrue,
        );
      },
    );

    test('sanitizeGlobalSearchError uses allowlisted labels only', () {
      expect(sanitizeGlobalSearchError(null), isNull);
      expect(sanitizeGlobalSearchError('   '), isNull);
      expect(
        sanitizeGlobalSearchError(
          'DioException [bad response]: 403 missing_token at https://secret.example/api?token=xyz',
        ),
        '403 missing_token',
      );
      expect(
        sanitizeGlobalSearchError(
          '<html><body>302 Redirect https://cf.example/chk cookie=abc</body></html>',
        ),
        'HTTP 302',
      );
      expect(
        sanitizeGlobalSearchError(
          'Oops <b>bad</b> https://evil.example/x token=secret123',
        ),
        isNull,
      );
      expect(
        sanitizeGlobalSearchError(
          'Auth failed Bearer eyJhbGciOiJIUzI1NiJ9.secret //cdn.example/path',
        ),
        isNull,
      );
      expect(
        sanitizeGlobalSearchError(
          '<html><body>secret internal trace</body></html>',
        ),
        isNull,
      );
      expect(
        sanitizeGlobalSearchError('{"token": "quoted_secret_value"}'),
        isNull,
      );
      expect(sanitizeGlobalSearchError('<p>private server detail</p>'), isNull);
      expect(
        sanitizeGlobalSearchError('Cookie: sid=one; session_secret=two'),
        isNull,
      );
      expect(
        sanitizeGlobalSearchError(
          'SocketException: Connection refused https://example.com:443/search',
        ),
        'Network error',
      );
      expect(
        sanitizeGlobalSearchError(
          'SocketException: Connection refused, port = 443',
        ),
        'Network error',
      );
      for (final label in [
        '403 missing_token',
        'CF challenge',
        'HTTP 302',
        'Timeout',
        'Network error',
        'SSL error',
      ]) {
        expect(sanitizeGlobalSearchError(label), label);
      }
    });

    test(
      'CF source without cached clearance fast-skips in 0ms as cfRequired',
      () async {
        final registry = ContentSourceRegistry();
        final cfSource = _FakeContentSource(
          id: 'cf_missing',
          displayName: 'CF Missing',
        );
        final okSource = _FakeContentSource(
          id: 'normal',
          displayName: 'Normal',
        );
        registry
          ..register(cfSource)
          ..register(okSource);

        final repo = GlobalSearchRepositoryImpl(
          registry: registry,
          displayInfoProvider: (id) => SourceConfigDisplayInfo(
            sourceId: id,
            requiresBypass: id == 'cf_missing',
          ),
          hasBypassClearance: (_) => false,
        );

        final handle = repo.search(
          query: 'test',
          filter: const GlobalSearchFilter(includeBypass: true),
        );
        final cfSkip = handle.skippedResults.singleWhere(
          (r) => r.sourceId == 'cf_missing',
        );
        expect(cfSkip.status, GlobalSourceStatus.cfRequired);
        expect(cfSkip.skipReason, GlobalSearchSkipReason.requiresBypass);

        final events = await handle.stream.toList();
        expect(cfSource.searchCalls, equals(0));
        expect(okSource.searchCalls, equals(1));
        expect(events.any((e) => e.sourceId == 'cf_missing'), isFalse);
      },
    );

    test(
      'CF source with cached clearance proceeds normally when includeBypass',
      () async {
        final registry = ContentSourceRegistry();
        final cfSource = _FakeContentSource(
          id: 'cf_valid',
          displayName: 'CF Valid',
        );
        registry.register(cfSource);

        final repo = GlobalSearchRepositoryImpl(
          registry: registry,
          displayInfoProvider: (id) => SourceConfigDisplayInfo(
            sourceId: id,
            requiresBypass: id == 'cf_valid',
          ),
          hasBypassClearance: (id) => id == 'cf_valid',
        );

        final handle = repo.search(
          query: 'test',
          filter: const GlobalSearchFilter(includeBypass: true),
        );
        expect(handle.skippedResults, isEmpty);

        final events = await handle.stream.toList();
        expect(cfSource.searchCalls, equals(1));
        expect(
          events.any(
            (e) =>
                e.sourceId == 'cf_valid' &&
                e.status == GlobalSourceStatus.loaded,
          ),
          isTrue,
        );
      },
    );

    test(
      'includeBypass false skips bypass source as skipped even with clearance',
      () async {
        final registry = ContentSourceRegistry();
        final cfSource = _FakeContentSource(
          id: 'cf_opt_out',
          displayName: 'CF Opt Out',
        );
        registry.register(cfSource);

        final repo = GlobalSearchRepositoryImpl(
          registry: registry,
          displayInfoProvider: (id) =>
              SourceConfigDisplayInfo(sourceId: id, requiresBypass: true),
          hasBypassClearance: (_) => true,
        );

        final handle = repo.search(
          query: 'test',
          filter: const GlobalSearchFilter(includeBypass: false),
        );
        final skipped = handle.skippedResults.singleWhere(
          (r) => r.sourceId == 'cf_opt_out',
        );
        expect(skipped.status, GlobalSourceStatus.skipped);
        expect(skipped.skipReason, GlobalSearchSkipReason.requiresBypass);
        await handle.stream.toList();
        expect(cfSource.searchCalls, equals(0));
      },
    );
  });
}

class _SyncThrowSource implements ContentSource {
  _SyncThrowSource({required this.id, required this.displayName});

  @override
  final String id;
  @override
  final String displayName;
  @override
  String get baseUrl => 'https://$id.example';
  @override
  String get iconPath => '';
  @override
  bool get participatesInGlobalSearch => true;
  @override
  int get globalSearchPriority => 100;
  @override
  int get globalSearchMaxResults => 5;
  @override
  bool canHandleGlobalQuery(String query) => true;

  @override
  Future<ContentListResult> search(
    SearchFilter filter, {
    OnCancelRegister? onCancel,
  }) {
    throw StateError('sync failure');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
