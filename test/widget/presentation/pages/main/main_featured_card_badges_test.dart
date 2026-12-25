import 'package:bloc_test/bloc_test.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:logger/logger.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/services/language_service.dart';
import 'package:nhasixapp/domain/entities/download_status.dart';
import 'package:nhasixapp/domain/entities/history.dart';
import 'package:nhasixapp/domain/usecases/history/get_all_chapter_history_usecase.dart';
import 'package:nhasixapp/domain/usecases/history/get_history_usecase.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/downloads/state/download_bloc.dart';
import 'package:nhasixapp/presentation/pages/main/widgets/main_featured_card.dart';

class _MockDownloadBloc extends MockBloc<DownloadEvent, DownloadBlocState>
    implements DownloadBloc {}

class _MockGetHistoryUseCase extends Mock implements GetHistoryUseCase {}

class _MockGetAllChapterHistoryUseCase extends Mock
    implements GetAllChapterHistoryUseCase {}

// Separate file on purpose: ContentReadCache's static
// recent-history future binds to its creating test's fake-async
// zone and can never complete in a later test's zone, so the
// downloaded+read fixture must own a fresh isolate/file.
void main() {
  final getIt = GetIt.instance;

  setUp(() async {
    await getIt.reset();
    getIt.registerSingleton<ContentSourceRegistry>(ContentSourceRegistry());
    getIt.registerSingleton<LanguageService>(
      LanguageService(logger: Logger(level: Level.off)),
    );
    registerFallbackValue(const GetHistoryParams());
    final getHistory = _MockGetHistoryUseCase();
    when(() => getHistory(any())).thenAnswer(
      (_) async => [
        History(
          contentId: 'both-1',
          sourceId: 'test',
          lastViewed: DateTime(2026),
          lastPage: 5,
          totalPages: 10,
        ),
      ],
    );
    getIt.registerSingleton<GetHistoryUseCase>(getHistory);
    final getAllChapters = _MockGetAllChapterHistoryUseCase();
    when(() => getAllChapters(any()))
        .thenAnswer((_) async => const <History>[]);
    getIt.registerSingleton<GetAllChapterHistoryUseCase>(getAllChapters);
  });

  tearDown(() async {
    await getIt.reset();
  });

  testWidgets('downloaded+read badges stack inside stage at 2x text', (
    tester,
  ) async {
    final downloadBloc = _MockDownloadBloc();
    when(() => downloadBloc.state).thenReturn(
      DownloadLoaded(
        downloads: const [
          DownloadStatus(
            contentId: 'both-1',
            sourceId: 'test',
            state: DownloadState.completed,
            title: 'Both Title',
            totalPages: 10,
            downloadedPages: 10,
          ),
        ],
        settings: DownloadSettings.defaultSettings(),
        lastUpdated: DateTime.now(),
      ),
    );

    await tester.pumpWidget(
      BlocProvider<DownloadBloc>.value(
        value: downloadBloc,
        child: MaterialApp(
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: const [Locale('en')],
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2.0)),
            child: Scaffold(
              body: MainFeaturedCard(
                content: Content(
                  id: 'both-1',
                  sourceId: 'test',
                  title: 'Both Title',
                  coverUrl: '',
                  tags: const [],
                  artists: const [],
                  characters: const [],
                  parodies: const [],
                  groups: const [],
                  language: 'en',
                  pageCount: 10,
                  imageUrls: const [],
                  uploadDate: DateTime(2026),
                ),
                onTap: () {},
              ),
            ),
          ),
        ),
      ),
    );
    // AnimatedStatusBorderFrame animates continuously when both
    // badges apply, so pumpAndSettle would never settle.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));

    final offline = find.text('OFFLINE');
    final read = find.text('READ');
    expect(offline, findsOneWidget);
    expect(read, findsOneWidget);
    final offlineRect = tester.getRect(offline);
    final readRect = tester.getRect(read);
    final titleRect = tester.getRect(find.text('Both Title'));
    // Stacked vertically, capped inside the 128dp stage, and clear
    // of the info-column title even at 2x text scale.
    expect(offlineRect.bottom, lessThanOrEqualTo(readRect.top));
    expect(offlineRect.right, lessThanOrEqualTo(128));
    expect(readRect.right, lessThanOrEqualTo(128));
    expect(offlineRect.right, lessThanOrEqualTo(titleRect.left));
    expect(readRect.right, lessThanOrEqualTo(titleRect.left));
    expect(tester.takeException(), isNull);
    await downloadBloc.close();
  });
}
