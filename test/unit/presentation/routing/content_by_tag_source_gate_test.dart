// Router gate for ContentByTag `src` deep links + SearchFilter json pin.
library;

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nhasixapp/core/routing/app_route.dart';
import 'package:kuron_core/kuron_core.dart' as core;
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/di/service_locator.dart' show getIt;
import 'package:nhasixapp/core/routing/app_router.dart';
import 'package:nhasixapp/domain/entities/entities.dart';
import 'package:nhasixapp/presentation/cubits/watch_hub/watch_hub_cubit.dart';
import 'package:nhasixapp/presentation/cubits/watch_hub/watch_hub_state.dart';

class _MockSource extends Mock implements core.ContentSource {}

class _MockWatchHubCubit extends MockCubit<WatchHubState>
    implements WatchHubCubit {}

void main() {
  group('AppRouter.resolveContentByTagSourceId', () {
    late core.ContentSourceRegistry registry;
    late _MockWatchHubCubit watchHub;

    setUp(() {
      registry = core.ContentSourceRegistry();
      final sourceA = _MockSource();
      when(() => sourceA.id).thenReturn('source-a');
      registry.register(sourceA);
      watchHub = _MockWatchHubCubit();
      when(() => watchHub.canAccessSource(any())).thenReturn(true);
      getIt.registerSingleton<core.ContentSourceRegistry>(registry);
      getIt.registerSingleton<WatchHubCubit>(watchHub);
    });

    tearDown(() async {
      await getIt.reset();
    });

    test('registered + accessible src is honored', () {
      expect(AppRouter.resolveContentByTagSourceId('source-a'), 'source-a');
    });

    test('unknown src falls back to active source', () {
      expect(AppRouter.resolveContentByTagSourceId('nope'), isNull);
      expect(AppRouter.resolveContentByTagSourceId(''), isNull);
      expect(AppRouter.resolveContentByTagSourceId(null), isNull);
    });

    test('locked src falls back to active source', () {
      when(() => watchHub.canAccessSource(any())).thenReturn(false);
      expect(AppRouter.resolveContentByTagSourceId('source-a'), isNull);
    });

    // Round trip: production goToContentByTag URL construction feeding
    // the production gate resolver over the same route path/params the
    // production GoRoute builder reads.
    testWidgets('goToContentByTag src survives push and gate resolution', (
      tester,
    ) async {
      String? capturedSrc;
      String? capturedQuery;
      final router = GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) => Scaffold(
              body: TextButton(
                onPressed: () => AppRouter.goToContentByTag(
                  context,
                  'uploader:alice',
                  displayLabel: 'Alice',
                  sourceId: 'source-a',
                ),
                child: const Text('go'),
              ),
            ),
          ),
          GoRoute(
            path: AppRoute.contentByTag,
            builder: (context, state) {
              capturedSrc = AppRouter.resolveContentByTagSourceId(
                state.uri.queryParameters['src'],
              );
              capturedQuery = state.uri.queryParameters['q'];
              return const Scaffold(body: Text('dest'));
            },
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();

      expect(find.text('dest'), findsOneWidget);
      expect(capturedQuery, 'uploader:alice');
      expect(capturedSrc, 'source-a');
    });
  });

  group('SearchFilter.explicitSourceId json', () {
    test('round-trips when set', () {
      const filter = SearchFilter(query: 'x', explicitSourceId: 'source-a');
      final restored = SearchFilter.fromJson(filter.toJson());
      expect(restored.explicitSourceId, 'source-a');
    });

    test('missing key decodes to null (old payloads)', () {
      final restored = SearchFilter.fromJson(
        const SearchFilter(query: 'x').toJson()..remove('explicitSourceId'),
      );
      expect(restored.explicitSourceId, isNull);
    });
  });
}
