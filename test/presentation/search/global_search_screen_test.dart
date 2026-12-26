import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nhasixapp/domain/entities/global_search_models.dart';
import 'package:nhasixapp/domain/repositories/global_search_repository.dart';
import 'package:nhasixapp/domain/usecases/search/global_search_usecase.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/search/global_search_screen.dart';
import 'package:nhasixapp/presentation/search/state/global_search/global_search_cubit.dart';

class _TestHandle implements GlobalSearchHandle {
  _TestHandle({
    required this.totalEligibleCount,
    this.waveSize = 12,
    this.skippedResults = const [],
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
  final List<GlobalSourceResult> skippedResults;
  @override
  int get skippedDisabledCount => skippedResults
      .where((r) => r.skipReason == GlobalSearchSkipReason.disabled)
      .length;
  @override
  bool isRunning = true;
  bool cancelled = false;
  final void Function(_TestHandle handle)? onLoadNextWave;

  @override
  Stream<GlobalSourceResult> get stream => controller.stream;

  @override
  bool loadNextWave() {
    if (cancelled || remainingCount <= 0) return false;
    onLoadNextWave?.call(this);
    return true;
  }

  @override
  void cancel() {
    cancelled = true;
    isRunning = false;
    if (!controller.isClosed) unawaited(controller.close());
  }
}

class _TestRepo implements GlobalSearchRepository {
  final List<GlobalSearchFilter> filters = [];
  _TestHandle? lastHandle;
  _TestHandle Function(String query, GlobalSearchFilter filter)? builder;

  @override
  void clearCache() {}

  @override
  GlobalSearchHandle search({
    required String query,
    GlobalSearchFilter filter = const GlobalSearchFilter(),
    int waveSize = GlobalSearchRepository.defaultWaveSize,
  }) {
    filters.add(filter);
    final handle =
        builder?.call(query, filter) ??
        _TestHandle(totalEligibleCount: 2, waveSize: waveSize);
    lastHandle = handle;
    return handle;
  }
}

GlobalSourceResult _result({
  required String sourceId,
  required String displayName,
  required GlobalSourceStatus status,
  GlobalSearchMode category = GlobalSearchMode.read,
  List<Content> items = const [],
  String? errorMessage,
  GlobalSearchSkipReason? skipReason,
  bool requiresBypass = false,
}) => GlobalSourceResult(
  sourceId: sourceId,
  displayName: displayName,
  status: status,
  category: category,
  items: items,
  errorMessage: errorMessage,
  skipReason: skipReason,
  requiresBypass: requiresBypass,
);

Content _item(String sourceId, String id, String title) => Content(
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

Widget _buildHost({
  required GlobalSearchCubit cubit,
  Size size = const Size(320, 720),
  bool isAdultUnlocked = false,
  void Function(String sourceId, String query)? onSeeAllTap,
}) {
  return MediaQuery(
    data: MediaQueryData(size: size),
    child: MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: BlocProvider<GlobalSearchCubit>.value(
        value: cubit,
        child: GlobalSearchScreen(
          isAdultUnlockedOverride: isAdultUnlocked,
          onSeeAllTap: onSeeAllTap,
        ),
      ),
    ),
  );
}

void main() {
  testWidgets(
    'shows progressive emission, see-all tap, wave button, and collapsed issues footer without 320dp overflow',
    (tester) async {
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      String? seeAllSource;
      String? seeAllQuery;
      var wave2Called = false;

      final repo = _TestRepo();
      repo.builder = (_, _) {
        final handle = _TestHandle(
          totalEligibleCount: 14,
          waveSize: 12,
          skippedResults: [
            _result(
              sourceId: 'off_src',
              displayName: 'Off Source',
              status: GlobalSourceStatus.skipped,
              skipReason: GlobalSearchSkipReason.disabled,
            ),
          ],
          onLoadNextWave: (_) {
            wave2Called = true;
          },
        );
        handle.dispatchedCount = 12;
        return handle;
      };

      final cubit = GlobalSearchCubit(
        globalSearchUseCase: GlobalSearchUseCase(repository: repo),
        debounceDuration: const Duration(milliseconds: 20),
      );
      addTearDown(cubit.close);

      await tester.pumpWidget(
        _buildHost(
          cubit: cubit,
          onSeeAllTap: (sourceId, query) {
            seeAllSource = sourceId;
            seeAllQuery = query;
          },
        ),
      );

      // Verify adult chips hidden when locked (SFW chip exists inside the
      // horizontally scrollable chip strip at 320dp).
      expect(
        find.byKey(const Key('globalSearchSafetyAdult'), skipOffstage: false),
        findsNothing,
      );
      await tester.drag(
        find.byKey(const Key('globalSearchModeAll')),
        const Offset(-200, 0),
      );
      await tester.pump();
      expect(find.byKey(const Key('globalSearchSafetySfw')), findsOneWidget);
      await tester.drag(
        find.byKey(const Key('globalSearchSafetySfw')),
        const Offset(200, 0),
      );
      await tester.pump();

      await tester.enterText(
        find.byKey(const Key('globalSearchInput')),
        'naruto',
      );
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();

      final handle = repo.lastHandle!;
      // Emit one fast loaded source while others are still loading.
      handle.controller.add(
        _result(
          sourceId: 'alpha',
          displayName: 'Alpha Comics',
          status: GlobalSourceStatus.loaded,
          items: [_item('alpha', '1', 'Naruto Vol 1')],
        ),
      );
      await tester.pump();

      expect(find.text('Alpha Comics'), findsOneWidget);
      expect(find.text('Naruto Vol 1'), findsOneWidget);

      // Complete wave 1 with empty/timeout/error statuses.
      handle.controller.add(
        _result(
          sourceId: 'beta',
          displayName: 'Beta Empty',
          status: GlobalSourceStatus.empty,
        ),
      );
      handle.controller.add(
        _result(
          sourceId: 'gamma',
          displayName: 'Gamma Timeout',
          status: GlobalSourceStatus.timeout,
        ),
      );
      for (var i = 3; i < 12; i++) {
        handle.controller.add(
          _result(
            sourceId: 'e$i',
            displayName: 'E$i',
            status: GlobalSourceStatus.empty,
          ),
        );
      }
      handle.isRunning = false;
      await tester.pump();

      // Tap "See all".
      await tester.tap(find.byKey(const Key('globalSearchSeeAll_alpha')));
      await tester.pump();
      expect(seeAllSource, equals('alpha'));
      expect(seeAllQuery, equals('naruto'));

      // Tap "Search 2 more sources".
      final moreBtn = find.byKey(const Key('globalSearchMoreSourcesButton'));
      await tester.ensureVisible(moreBtn);
      await tester.tap(moreBtn);
      await tester.pump();
      expect(wave2Called, isTrue);

      // Expand collapsed Empty / Errors footer.
      final footer = find.byKey(const Key('globalSearchIssuesFooter'));
      await tester.ensureVisible(footer);
      await tester.tap(footer);
      await tester.pumpAndSettle();

      expect(find.text('Beta Empty'), findsOneWidget);
      expect(find.text('Gamma Timeout'), findsOneWidget);
      expect(find.textContaining('1 disabled'), findsOneWidget);

      // Filter chip re-triggers search.
      await tester.tap(find.byKey(const Key('globalSearchModeStream')));
      await tester.pump();
      expect(repo.filters.last.mode, equals(GlobalSearchMode.stream));

      // No overflow or framework errors.
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('disposes cleanly while search is still in flight', (
    tester,
  ) async {
    final repo = _TestRepo();
    final cubit = GlobalSearchCubit(
      globalSearchUseCase: GlobalSearchUseCase(repository: repo),
    );
    await tester.pumpWidget(_buildHost(cubit: cubit));
    cubit.submitQuery('in-flight');
    await tester.pump();

    await tester.pumpWidget(const SizedBox.shrink());
    await cubit.close();
    expect(repo.lastHandle?.cancelled, isTrue);
  });

  testWidgets(
    'collapsed footer shows CF Required badge and sanitized error labels at 320dp',
    (tester) async {
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final repo = _TestRepo();
      repo.builder = (_, _) {
        final handle = _TestHandle(
          totalEligibleCount: 2,
          waveSize: 12,
          skippedResults: [
            _result(
              sourceId: 'cf_one',
              displayName: 'MangaFire Source',
              status: GlobalSourceStatus.cfRequired,
              skipReason: GlobalSearchSkipReason.requiresBypass,
              requiresBypass: true,
            ),
          ],
        );
        handle.dispatchedCount = 2;
        return handle;
      };
      final cubit = GlobalSearchCubit(
        globalSearchUseCase: GlobalSearchUseCase(repository: repo),
      );
      addTearDown(cubit.close);

      await tester.pumpWidget(_buildHost(cubit: cubit));
      cubit.submitQuery('naruto');
      await tester.pump();

      final handle = repo.lastHandle!;
      handle.controller.add(
        _result(
          sourceId: 'err_tok',
          displayName: 'MangaFire Error',
          status: GlobalSourceStatus.error,
          errorMessage: 'DioException: 403 missing_token https://secret.example/api?token=abc',
        ),
      );
      handle.controller.add(
        _result(
          sourceId: 'err_302',
          displayName: 'MangaDex Redirect',
          status: GlobalSourceStatus.error,
          errorMessage: '<html>302 https://cf.example/chk cookie=xyz</html>',
        ),
      );
      handle.isRunning = false;
      await tester.pumpAndSettle();

      // Visible while footer is still collapsed.
      expect(find.text('CF Required (1)'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Expand footer and verify CF row + sanitized short error labels.
      final footer = find.byKey(const Key('globalSearchIssuesFooter'));
      await tester.ensureVisible(footer);
      await tester.tap(footer);
      await tester.pumpAndSettle();

      expect(find.text('MangaFire Source'), findsOneWidget);
      expect(find.text('CF Required'), findsOneWidget);
      expect(find.text('403 missing_token'), findsOneWidget);
      expect(find.text('HTTP 302'), findsOneWidget);
      expect(find.textContaining('https://'), findsNothing);
      expect(find.textContaining('token=abc'), findsNothing);
      expect(find.textContaining('<html>'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
