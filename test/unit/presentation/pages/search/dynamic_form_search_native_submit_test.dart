import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:kuron_native/kuron_native.dart';
import 'package:logger/logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/config/config_models.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/data/datasources/remote/native_source_client.dart';
import 'package:nhasixapp/data/datasources/remote/search/dynamic_form_remote_option_datasource.dart';
import 'package:nhasixapp/domain/repositories/user_data_repository.dart';
import 'package:nhasixapp/presentation/pages/search/dynamic_form_search_ui.dart';

class _MockRemoteOptionDataSource extends Mock
    implements DynamicFormRemoteOptionDataSource {}

class _MockUserDataRepository extends Mock implements UserDataRepository {}

class _MockRemoteConfigService extends Mock implements RemoteConfigService {}

class _RecordingSourceEngineChannel extends SourceEngineChannel {
  final List<String> operations = [];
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
  Future<SourceEngineReply> execute({
    required String requestId,
    required String sourceId,
    required String configRevision,
    required String operation,
    Map<String, Object?> params = const <String, Object?>{},
  }) async {
    operations.add(operation);
    lastParams = params;
    if (operation == 'searchForm') {
      return SourceEngineReply(
        version: 1,
        requestId: requestId,
        status: SourceEngineStatus.ok,
        data: const <String, Object?>{
          'urlPattern': 'search',
          'fields': <Object?>[
            <String, Object?>{
              'id': 'query',
              'kind': 'text',
              'queryParam': 'n',
              'placeholder': 'Search manga...',
            },
          ],
        },
      );
    }
    if (operation == 'submitForm') {
      final values = params['values'] as Map? ?? const {};
      final q = values['n']?.toString().trim() ?? '';
      if (sourceId == 'nicomanga' && q.isEmpty) {
        return SourceEngineReply(
          version: 1,
          requestId: requestId,
          status: SourceEngineStatus.ok,
          data: const <String, Object?>{
            'valid': false,
            'fieldErrors': <String, Object?>{'query': 'Required field'},
          },
        );
      }
      return SourceEngineReply(
        version: 1,
        requestId: requestId,
        status: SourceEngineStatus.ok,
        data: <String, Object?>{
          'items': <Object?>[
            <String, Object?>{
              'id': 'manga1/one.html',
              'title': 'One Piece',
              'sourceId': sourceId,
            },
          ],
          'pagination': const <String, Object?>{
            'hasNext': true,
            'currentPage': 1,
          },
        },
      );
    }
    return SourceEngineReply(
      version: 1,
      requestId: requestId,
      status: SourceEngineStatus.ok,
      data: <String, Object?>{
        'items': <Object?>[
          <String, Object?>{
            'id': 'manga2/two.html',
            'title': 'Page Two',
            'sourceId': sourceId,
          },
        ],
        'pagination': const <String, Object?>{
          'hasNext': false,
          'currentPage': 2,
        },
      },
    );
  }
}

// Focused regression test for the task 2.1 verification-only native submit
// path in `_onSearch`: encoded query parts convert to single-value engine
// maps, multi-value submissions stay on the legacy raw: path, and engine
// field errors join into the localized snackbar wrapper input.
void main() {
  group('DynamicFormSearchUI.nativeSubmitValues', () {
    test('single values map by query param', () {
      expect(DynamicFormSearchUI.nativeSubmitValues(['n=one%20piece', 'p=2']), {
        'n': 'one piece',
        'p': '2',
      });
    });

    test('empty parts yield an empty map so required errors still surface', () {
      expect(DynamicFormSearchUI.nativeSubmitValues([]), isEmpty);
    });

    test('malformed parts without equals are skipped', () {
      expect(DynamicFormSearchUI.nativeSubmitValues(['n=bleach', 'oops']), {
        'n': 'bleach',
      });
    });

    test('repeated param preserves ordered list for native submission', () {
      expect(
        DynamicFormSearchUI.nativeSubmitValues([
          'genre=Action',
          'genre=Slice%20of%20Life',
        ]),
        {
          'genre': ['Action', 'Slice of Life'],
        },
      );
    });
  });

  group('DynamicFormSearchUI.formatNativeFieldErrors', () {
    test('joins field errors for the localized wrapper', () {
      expect(
        DynamicFormSearchUI.formatNativeFieldErrors({
          'status': 'Required field',
          'mc': 'Must be >= 1',
        }),
        'status: Required field; mc: Must be >= 1',
      );
    });

    test('empty errors format to empty input', () {
      expect(DynamicFormSearchUI.formatNativeFieldErrors({}), isEmpty);
    });
  });

  group('Native form end-to-end cubit + single-fetch regression', () {
    final rawNicomangaConfig = <String, dynamic>{
      'source': 'nicomanga',
      'version': '1.3.5',
      'baseUrl': 'https://nicomanga.com',
      'searchForm': <String, dynamic>{
        'urlPattern': 'search',
        'params': <String, dynamic>{
          'query': <String, dynamic>{
            'queryParam': 'n',
            'type': 'text',
            'placeholder': 'Search manga...',
          },
        },
      },
    };

    test('valid submitForm stages page 1 so fetchSearch consumes it with one native request', () async {
      final channel = _RecordingSourceEngineChannel();
      final client = NativeSourceHomeClient(channel: channel);

      final submitData = await client.submitForm(
        sourceId: 'nicomanga',
        configRevision: '1.3.5',
        config: rawNicomangaConfig,
        values: const <String, Object?>{'n': 'one piece'},
        page: 1,
      );
      final outcome = NativeSearchFormMapper.fromSubmitData(
        data: submitData,
        sourceId: 'nicomanga',
        page: 1,
      );
      expect(outcome.valid, isTrue);
      expect(channel.operations, ['submitForm']);

      // Popping back to results consumes page 1 without a duplicate channel call.
      final p1 = await client.fetchSearch(
        sourceId: 'nicomanga',
        configRevision: '1.3.5',
        config: rawNicomangaConfig,
        filter: const SearchFilter(query: 'raw:n=one%20piece', page: 1),
      );
      expect(p1.items.single.id, 'manga1/one.html');
      expect(channel.operations, ['submitForm']);

      // Page 2 issues a fresh native search call.
      final p2 = await client.fetchSearch(
        sourceId: 'nicomanga',
        configRevision: '1.3.5',
        config: rawNicomangaConfig,
        filter: const SearchFilter(query: 'raw:n=one%20piece', page: 2),
      );
      expect(p2.items.single.id, 'manga2/two.html');
      expect(channel.operations, ['submitForm', 'search']);
    });

    test('DynamicFormSearchCubit loads native schema when enrolled and returns field errors on invalid submit', () async {
      final channel = _RecordingSourceEngineChannel();
      final client = NativeSourceHomeClient(channel: channel);
      final remoteConfig = _MockRemoteConfigService();
      final userData = _MockUserDataRepository();
      when(() => remoteConfig.getRawConfig('nicomanga'))
          .thenReturn(rawNicomangaConfig);
      when(() => userData.getLastSearchFilter('nicomanga'))
          .thenAnswer((_) async => null);

      final cubit = DynamicFormSearchCubit(
        remoteOptionDataSource: _MockRemoteOptionDataSource(),
        userDataRepository: userData,
        remoteConfigService: remoteConfig,
        logger: Logger(),
        nativeSearchExecutor: client,
        nativeSearchPolicy: const NativeHomeRoutePolicy(
          verificationEnabled: true,
          enrolledSearchFormKeys: {'nicomanga@1.3.5:searchForm'},
        ),
      );

      await cubit.initialize(
        sourceId: 'nicomanga',
        config: SearchFormConfig(urlPattern: 'search', params: const {}),
      );

      expect(channel.operations, ['searchForm']);
      expect(cubit.state.rawSearchForm?['urlPattern'], 'search');
      expect(
        (cubit.state.rawSearchForm?['params'] as Map?)?.containsKey('query'),
        isTrue,
      );

      final invalid = await cubit.submitNativeFormForSource(
        sourceId: 'nicomanga',
        values: const <String, Object?>{'n': '   '},
      );
      expect(invalid?.valid, isFalse);
      expect(invalid?.fieldErrors['query'], 'Required field');
      expect(channel.operations, ['searchForm', 'submitForm']);
      await cubit.close();
    });

    test('staged result is reused at most once for identical inputs', () async {
      final channel = _RecordingSourceEngineChannel();
      final client = NativeSourceHomeClient(channel: channel);

      await client.submitForm(
        sourceId: 'nicomanga',
        configRevision: '1.3.5',
        config: rawNicomangaConfig,
        values: const <String, Object?>{'n': 'one piece'},
        page: 1,
      );
      expect(channel.operations, ['submitForm']);

      final first = await client.fetchSearch(
        sourceId: 'nicomanga',
        configRevision: '1.3.5',
        config: rawNicomangaConfig,
        filter: const SearchFilter(query: 'raw:n=one%20piece', page: 1),
      );
      expect(first.items.single.id, 'manga1/one.html');
      expect(channel.operations, ['submitForm']);

      // Second fetchSearch with identical inputs must NOT reuse staged entry.
      final second = await client.fetchSearch(
        sourceId: 'nicomanga',
        configRevision: '1.3.5',
        config: rawNicomangaConfig,
        filter: const SearchFilter(query: 'raw:n=one%20piece', page: 1),
      );
      expect(second.items.single.id, 'manga2/two.html');
      expect(channel.operations, ['submitForm', 'search']);
    });

    test('revision change discards staged result and prevents reuse', () async {
      final channel = _RecordingSourceEngineChannel();
      final client = NativeSourceHomeClient(channel: channel);

      await client.submitForm(
        sourceId: 'nicomanga',
        configRevision: '1.3.5',
        config: rawNicomangaConfig,
        values: const <String, Object?>{'n': 'one piece'},
        page: 1,
      );

      final updatedConfig = <String, dynamic>{
        ...rawNicomangaConfig,
        'version': '1.3.6',
      };
      final nextRevResult = await client.fetchSearch(
        sourceId: 'nicomanga',
        configRevision: '1.3.6',
        config: updatedConfig,
        filter: const SearchFilter(query: 'raw:n=one%20piece', page: 1),
      );
      expect(nextRevResult.items.single.id, 'manga2/two.html');
      expect(channel.operations, ['submitForm', 'search']);

      // Even switching back to 1.3.5 must not resurrect the discarded entry.
      final oldRevAgain = await client.fetchSearch(
        sourceId: 'nicomanga',
        configRevision: '1.3.5',
        config: rawNicomangaConfig,
        filter: const SearchFilter(query: 'raw:n=one%20piece', page: 1),
      );
      expect(oldRevAgain.items.single.id, 'manga2/two.html');
      expect(channel.operations, ['submitForm', 'search', 'search']);
    });

    test('structured staged key prevents key/value and source/revision delimiter collisions', () async {
      final channel = _RecordingSourceEngineChannel();
      final client = NativeSourceHomeClient(channel: channel);

      // Value containing `&` and `=` must not collide with separate params.
      await client.submitForm(
        sourceId: 'nicomanga',
        configRevision: '1.3.5',
        config: rawNicomangaConfig,
        values: const <String, Object?>{'n': '1&b=2'},
        page: 1,
      );
      final separateParams = await client.fetchSearch(
        sourceId: 'nicomanga',
        configRevision: '1.3.5',
        config: rawNicomangaConfig,
        filter: const SearchFilter(query: 'raw:n=1&b=2', page: 1),
      );
      expect(separateParams.items.single.id, 'manga2/two.html');
      expect(channel.operations, ['submitForm', 'search']);

      // Exact matching encoded value still consumes the staged result.
      final exactValue = await client.fetchSearch(
        sourceId: 'nicomanga',
        configRevision: '1.3.5',
        config: rawNicomangaConfig,
        filter: const SearchFilter(query: 'raw:n=1%26b%3D2', page: 1),
      );
      expect(exactValue.items.single.id, 'manga1/one.html');
      expect(channel.operations, ['submitForm', 'search']);

      // Pipe delimiter in sourceId vs configRevision must not collide.
      await client.submitForm(
        sourceId: 'nico|1',
        configRevision: '2',
        config: rawNicomangaConfig,
        values: const <String, Object?>{'n': 'bleach'},
        page: 1,
      );
      final crossBoundary = await client.fetchSearch(
        sourceId: 'nico',
        configRevision: '1|2',
        config: rawNicomangaConfig,
        filter: const SearchFilter(query: 'raw:n=bleach', page: 1),
      );
      expect(crossBoundary.items.single.id, 'manga2/two.html');
      expect(channel.operations, [
        'submitForm',
        'search',
        'submitForm',
        'search',
      ]);
    });

    test('in-flight cancellation, post-submit cancellation, and superseded submits never reuse staged results', () async {
      final channel = _ControllableSourceEngineChannel();
      final client = NativeSourceHomeClient(channel: channel);

      // 1) In-flight cancellation: channel still resolves with items, but
      // cancelled submit must not stage.
      void Function()? cancelInFlight;
      final firstFuture = client.submitForm(
        sourceId: 'nicomanga',
        configRevision: '1.3.5',
        config: rawNicomangaConfig,
        values: const <String, Object?>{'n': 'naruto'},
        page: 1,
        onCancel: (hook) => cancelInFlight = hook,
      );
      await channel.waitUntilExecuteCount(1);
      cancelInFlight!();
      channel.completeSubmit(0, 'naruto-item');
      await firstFuture;

      final afterInFlightCancel = await client.fetchSearch(
        sourceId: 'nicomanga',
        configRevision: '1.3.5',
        config: rawNicomangaConfig,
        filter: const SearchFilter(query: 'raw:n=naruto', page: 1),
      );
      expect(afterInFlightCancel.items.single.id, 'search-fallback');

      // 2) Post-submit cancellation (before pop/consumption): staged entry
      // must be discarded when cancel hook fires.
      void Function()? cancelPostSubmit;
      final secondFuture = client.submitForm(
        sourceId: 'nicomanga',
        configRevision: '1.3.5',
        config: rawNicomangaConfig,
        values: const <String, Object?>{'n': 'bleach'},
        page: 1,
        onCancel: (hook) => cancelPostSubmit = hook,
      );
      await channel.waitUntilExecuteCount(2);
      channel.completeSubmit(1, 'bleach-item');
      await secondFuture;
      cancelPostSubmit!();

      final afterPostCancel = await client.fetchSearch(
        sourceId: 'nicomanga',
        configRevision: '1.3.5',
        config: rawNicomangaConfig,
        filter: const SearchFilter(query: 'raw:n=bleach', page: 1),
      );
      expect(afterPostCancel.items.single.id, 'search-fallback');

      // 3) Superseded in-flight submit: older submit finishing after newer
      // submit started must not stage its stale result.
      final staleFuture = client.submitForm(
        sourceId: 'nicomanga',
        configRevision: '1.3.5',
        config: rawNicomangaConfig,
        values: const <String, Object?>{'n': 'stale'},
        page: 1,
      );
      await channel.waitUntilExecuteCount(3);

      final newerFuture = client.submitForm(
        sourceId: 'nicomanga',
        configRevision: '1.3.5',
        config: rawNicomangaConfig,
        values: const <String, Object?>{'n': 'fresh'},
        page: 1,
      );
      await channel.waitUntilExecuteCount(4);
      channel.completeSubmit(3, 'fresh-item');
      await newerFuture;
      channel.completeSubmit(2, 'stale-item');
      await staleFuture;

      final staleFetch = await client.fetchSearch(
        sourceId: 'nicomanga',
        configRevision: '1.3.5',
        config: rawNicomangaConfig,
        filter: const SearchFilter(query: 'raw:n=stale', page: 1),
      );
      expect(staleFetch.items.single.id, 'search-fallback');

      final freshFetch = await client.fetchSearch(
        sourceId: 'nicomanga',
        configRevision: '1.3.5',
        config: rawNicomangaConfig,
        filter: const SearchFilter(query: 'raw:n=fresh', page: 1),
      );
      expect(freshFetch.items.single.id, 'fresh-item');
    });

    test('staged cache is bounded and evicts oldest obsolete entries', () async {
      final channel = _RecordingSourceEngineChannel();
      final client = NativeSourceHomeClient(channel: channel);

      for (var i = 0; i < 10; i++) {
        await client.submitForm(
          sourceId: 'nicomanga',
          configRevision: '1.3.5',
          config: rawNicomangaConfig,
          values: <String, Object?>{'n': 'q$i'},
          page: 1,
        );
      }
      expect(channel.operations.length, 10);

      // Oldest entry q0 was evicted when bounded capacity (8) was exceeded.
      final evicted = await client.fetchSearch(
        sourceId: 'nicomanga',
        configRevision: '1.3.5',
        config: rawNicomangaConfig,
        filter: const SearchFilter(query: 'raw:n=q0', page: 1),
      );
      expect(evicted.items.single.id, 'manga2/two.html');
      expect(channel.operations.length, 11);

      // Newest entry q9 is retained and consumed without an extra search call.
      final retained = await client.fetchSearch(
        sourceId: 'nicomanga',
        configRevision: '1.3.5',
        config: rawNicomangaConfig,
        filter: const SearchFilter(query: 'raw:n=q9', page: 1),
      );
      expect(retained.items.single.id, 'manga1/one.html');
      expect(channel.operations.length, 11);
    });

    test('fetchSearch extracts title/q from raw: query params for REST search parity', () async {
      final channel = _RecordingSourceEngineChannel();
      final client = NativeSourceHomeClient(channel: channel);

      await client.fetchSearch(
        sourceId: 'nicomanga',
        configRevision: '1.3.5',
        config: rawNicomangaConfig,
        filter: const SearchFilter(query: 'raw:title=chainsaw', page: 1),
      );
      expect(channel.operations, ['search']);
      expect(channel.lastParams?['query'], 'chainsaw');
    });
  });

  group('Repeated-value native form regressions', () {
    final rawMangapillConfig = <String, dynamic>{
      'source': 'mangapill',
      'version': '1.0.5',
      'baseUrl': 'https://mangapill.com',
      'scraper': <String, dynamic>{
        'urlPatterns': <String, dynamic>{
          'search': <String, dynamic>{'url': '/search?q={query}'},
        },
      },
      'searchForm': <String, dynamic>{
        'urlPattern': 'search',
        'params': <String, dynamic>{
          'query': <String, dynamic>{'queryParam': 'q', 'type': 'text'},
          'type': <String, dynamic>{'queryParam': 'type', 'type': 'select'},
          'genre': <String, dynamic>{'queryParam': 'genre', 'type': 'checkbox'},
        },
      },
    };

    test('one repeated field stages page 1 once and forwards ordered values on page 2', () async {
      final channel = _RecordingSourceEngineChannel();
      final client = NativeSourceHomeClient(channel: channel);

      final values = DynamicFormSearchUI.nativeSubmitValues(const [
        'genre=Action',
        'genre=Slice%20of%20Life',
      ])!;
      expect(values, {
        'genre': ['Action', 'Slice of Life'],
      });

      final submitData = await client.submitForm(
        sourceId: 'mangapill',
        configRevision: '1.0.5',
        config: rawMangapillConfig,
        values: values,
        page: 1,
      );
      expect(
        NativeSearchFormMapper.fromSubmitData(
          data: submitData,
          sourceId: 'mangapill',
          page: 1,
        ).valid,
        isTrue,
      );
      expect(channel.operations, ['submitForm']);

      final p1 = await client.fetchSearch(
        sourceId: 'mangapill',
        configRevision: '1.0.5',
        config: rawMangapillConfig,
        filter: const SearchFilter(
          query: 'raw:genre=Action&genre=Slice%20of%20Life',
          page: 1,
        ),
      );
      expect(p1.items.single.id, 'manga1/one.html');
      expect(channel.operations, ['submitForm']);

      final p2 = await client.fetchSearch(
        sourceId: 'mangapill',
        configRevision: '1.0.5',
        config: rawMangapillConfig,
        filter: const SearchFilter(
          query: 'raw:genre=Action&genre=Slice%20of%20Life',
          page: 2,
        ),
      );
      expect(p2.items.single.id, 'manga2/two.html');
      expect(channel.operations, ['submitForm', 'search']);
      expect(channel.lastParams?['values'], {
        'genre': ['Action', 'Slice of Life'],
      });
    });

    test(
      'mixed scalar and repeated fields round-trip through staged handoff',
      () async {
        final channel = _RecordingSourceEngineChannel();
        final client = NativeSourceHomeClient(channel: channel);

        final values = DynamicFormSearchUI.nativeSubmitValues(const [
          'q=naruto',
          'type=manga',
          'genre=Action',
          'genre=Comedy',
        ])!;
        expect(values, {
          'q': 'naruto',
          'type': 'manga',
          'genre': ['Action', 'Comedy'],
        });

        await client.submitForm(
          sourceId: 'mangapill',
          configRevision: '1.0.5',
          config: rawMangapillConfig,
          values: values,
          page: 1,
        );
        final p1 = await client.fetchSearch(
          sourceId: 'mangapill',
          configRevision: '1.0.5',
          config: rawMangapillConfig,
          filter: const SearchFilter(
            query: 'raw:q=naruto&type=manga&genre=Action&genre=Comedy',
            page: 1,
          ),
        );
        expect(p1.items.single.id, 'manga1/one.html');
        expect(channel.operations, ['submitForm']);
      },
    );

    test('empty selection stages and consumes once', () async {
      final channel = _RecordingSourceEngineChannel();
      final client = NativeSourceHomeClient(channel: channel);

      final values = DynamicFormSearchUI.nativeSubmitValues(const [])!;
      expect(values, isEmpty);

      await client.submitForm(
        sourceId: 'mangapill',
        configRevision: '1.0.5',
        config: rawMangapillConfig,
        values: values,
        page: 1,
      );
      final p1 = await client.fetchSearch(
        sourceId: 'mangapill',
        configRevision: '1.0.5',
        config: rawMangapillConfig,
        filter: const SearchFilter(query: 'raw:', page: 1),
      );
      expect(p1.items.single.id, 'manga1/one.html');
      expect(channel.operations, ['submitForm']);
    });

    test('handoff isolates reordered repeated values, list-vs-string collisions, and revision changes', () async {
      final channel = _RecordingSourceEngineChannel();
      final client = NativeSourceHomeClient(channel: channel);

      await client.submitForm(
        sourceId: 'mangapill',
        configRevision: '1.0.5',
        config: rawMangapillConfig,
        values: const <String, Object?>{
          'genre': ['Action', 'Comedy'],
        },
        page: 1,
      );

      // Reordered list must NOT consume ['Action', 'Comedy'].
      final reordered = await client.fetchSearch(
        sourceId: 'mangapill',
        configRevision: '1.0.5',
        config: rawMangapillConfig,
        filter: const SearchFilter(
          query: 'raw:genre=Comedy&genre=Action',
          page: 1,
        ),
      );
      expect(reordered.items.single.id, 'manga2/two.html');

      // Literal string "[Action, Comedy]" must NOT collide with list.
      final literalString = await client.fetchSearch(
        sourceId: 'mangapill',
        configRevision: '1.0.5',
        config: rawMangapillConfig,
        filter: const SearchFilter(
          query: 'raw:genre=%5BAction%2C%20Comedy%5D',
          page: 1,
        ),
      );
      expect(literalString.items.single.id, 'manga2/two.html');

      // Original order still consumes its staged entry once.
      final exact = await client.fetchSearch(
        sourceId: 'mangapill',
        configRevision: '1.0.5',
        config: rawMangapillConfig,
        filter: const SearchFilter(
          query: 'raw:genre=Action&genre=Comedy',
          page: 1,
        ),
      );
      expect(exact.items.single.id, 'manga1/one.html');
      expect(channel.operations, ['submitForm', 'search', 'search']);
    });

    test('unsupported or ambiguous configs return null before dispatch with zero executor calls', () async {
      final channel = _RecordingSourceEngineChannel();
      final client = NativeSourceHomeClient(channel: channel);
      final remoteConfig = _MockRemoteConfigService();
      final userData = _MockUserDataRepository();

      final restConfig = <String, dynamic>{
        'source': 'mangadex',
        'version': '1.1.14',
        'api': <String, dynamic>{'url': 'https://api.mangadex.org'},
        'searchForm': <String, dynamic>{
          'urlPattern': 'search',
          'params': <String, dynamic>{
            'includedTag': <String, dynamic>{
              'queryParam': 'includedTags[]',
              'type': 'tag',
            },
          },
        },
      };
      final postConfig = <String, dynamic>{
        'source': 'rawkuma',
        'version': '1.0.0',
        'scraper': <String, dynamic>{
          'urlPatterns': <String, dynamic>{
            'search': <String, dynamic>{'url': '/search', 'method': 'POST'},
          },
        },
        'searchForm': <String, dynamic>{
          'urlPattern': 'search',
          'params': <String, dynamic>{
            'genre': <String, dynamic>{
              'queryParam': 'genre[]',
              'type': 'checkbox',
            },
          },
        },
      };
      final fieldPatternConfig = <String, dynamic>{
        'source': 'hentairox',
        'version': '1.0.8',
        'scraper': <String, dynamic>{
          'urlPatterns': <String, dynamic>{
            'search': <String, dynamic>{'url': '/search/?key={query}'},
          },
        },
        'searchForm': <String, dynamic>{
          'urlPattern': 'search',
          'params': <String, dynamic>{
            'genre': <String, dynamic>{
              'queryParam': 'genre',
              'type': 'tag',
              'urlPattern': 'genreSearch',
            },
          },
        },
      };

      when(() => remoteConfig.getRawConfig('mangadex')).thenReturn(restConfig);
      when(() => remoteConfig.getRawConfig('rawkuma')).thenReturn(postConfig);
      when(() => remoteConfig.getRawConfig('hentairox'))
          .thenReturn(fieldPatternConfig);

      final cubit = DynamicFormSearchCubit(
        remoteOptionDataSource: _MockRemoteOptionDataSource(),
        userDataRepository: userData,
        remoteConfigService: remoteConfig,
        logger: Logger(),
        nativeSearchExecutor: client,
        nativeSearchPolicy: const NativeHomeRoutePolicy(
          verificationEnabled: true,
          enrolledSearchFormKeys: {
            'mangadex@1.1.14:searchForm',
            'rawkuma@1.0.0:searchForm',
            'hentairox@1.0.8:searchForm',
          },
        ),
      );

      expect(
        await cubit.submitNativeFormForSource(
          sourceId: 'mangadex',
          values: const <String, Object?>{
            'includedTags[]': ['t1', 't2'],
          },
        ),
        isNull,
      );
      expect(
        await cubit.submitNativeFormForSource(
          sourceId: 'rawkuma',
          values: const <String, Object?>{
            'genre[]': ['action', 'drama'],
          },
        ),
        isNull,
      );
      expect(
        await cubit.submitNativeFormForSource(
          sourceId: 'hentairox',
          values: const <String, Object?>{'genre': 'manga'},
        ),
        isNull,
      );
      expect(channel.operations, isEmpty);
      await cubit.close();
    });
  });
}

class _ControllableSourceEngineChannel extends SourceEngineChannel {
  final List<(String requestId, Completer<SourceEngineReply> completer)>
  _pendingSubmits = [];
  Completer<void>? _executeWaiter;
  int _executeCount = 0;

  @override
  Future<bool> configureSource({
    required String sourceId,
    required String configRevision,
    required Map<String, Object?> config,
  }) async => true;

  @override
  Future<bool> cancel({required String requestId}) async => true;

  Future<void> waitUntilExecuteCount(int count) async {
    while (_executeCount < count) {
      _executeWaiter = Completer<void>();
      await _executeWaiter!.future;
    }
  }

  void completeSubmit(int index, String itemId) {
    final (requestId, completer) = _pendingSubmits[index];
    completer.complete(
      SourceEngineReply(
        version: 1,
        requestId: requestId,
        status: SourceEngineStatus.ok,
        data: <String, Object?>{
          'items': <Object?>[
            <String, Object?>{
              'id': itemId,
              'title': itemId,
              'sourceId': 'nicomanga',
            },
          ],
          'pagination': <String, Object?>{'hasNext': false, 'currentPage': 1},
        },
      ),
    );
  }

  @override
  Future<SourceEngineReply> execute({
    required String requestId,
    required String sourceId,
    required String configRevision,
    required String operation,
    Map<String, Object?> params = const <String, Object?>{},
  }) {
    if (operation == 'submitForm') {
      final completer = Completer<SourceEngineReply>();
      _pendingSubmits.add((requestId, completer));
      _executeCount++;
      _executeWaiter?.complete();
      _executeWaiter = null;
      return completer.future;
    }
    return Future.value(
      SourceEngineReply(
        version: 1,
        requestId: requestId,
        status: SourceEngineStatus.ok,
        data: const <String, Object?>{
          'items': <Object?>[
            <String, Object?>{
              'id': 'search-fallback',
              'title': 'Fallback',
              'sourceId': 'nicomanga',
            },
          ],
          'pagination': <String, Object?>{'hasNext': false, 'currentPage': 1},
        },
      ),
    );
  }
}
