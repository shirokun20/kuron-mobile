import 'package:bloc_test/bloc_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:logger/logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/services/language_service.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/downloads/state/download_bloc.dart';
import 'package:nhasixapp/domain/entities/download_status.dart';
import 'package:nhasixapp/domain/entities/history.dart';
import 'package:nhasixapp/domain/usecases/history/get_all_chapter_history_usecase.dart';
import 'package:nhasixapp/domain/usecases/history/get_history_usecase.dart';
import 'package:nhasixapp/presentation/pages/main/widgets/main_featured_card.dart';
import 'package:nhasixapp/presentation/widgets/ambient_cover_stage.dart';

class _MockDownloadBloc extends MockBloc<DownloadEvent, DownloadBlocState>
    implements DownloadBloc {}

class _MockGetHistoryUseCase extends Mock implements GetHistoryUseCase {}

class _MockGetAllChapterHistoryUseCase extends Mock
    implements GetAllChapterHistoryUseCase {}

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
    when(() => getHistory(any())).thenAnswer((_) async => const <History>[]);
    getIt.registerSingleton<GetHistoryUseCase>(getHistory);
    final getAllChapters = _MockGetAllChapterHistoryUseCase();
    when(() => getAllChapters(any()))
        .thenAnswer((_) async => const <History>[]);
    getIt.registerSingleton<GetAllChapterHistoryUseCase>(getAllChapters);
  });

  tearDown(() async {
    await getIt.reset();
  });

  testWidgets('renders a featured card with an empty language', (tester) async {
    final downloadBloc = _MockDownloadBloc();
    when(() => downloadBloc.state).thenReturn(const DownloadInitial());

    await tester.pumpWidget(
      BlocProvider<DownloadBloc>.value(
        value: downloadBloc,
        child: MaterialApp(
          localizationsDelegates: [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: [Locale('en')],
          home: Scaffold(
            body: SizedBox(
              width: 360,
              height: 160,
              child: MainFeaturedCard(
                content: Content(
                  id: 'empty-language',
                  sourceId: 'test',
                  title: 'Empty language',
                  coverUrl: '',
                  tags: const [],
                  artists: const [],
                  characters: const [],
                  parodies: const [],
                  groups: const [],
                  language: '',
                  pageCount: 0,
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
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('-- '), findsOneWidget);

    await downloadBloc.close();
  });
  testWidgets(
    'DownloadBloc emit for other content does NOT trigger card rebuild',
    (tester) async {
      final downloadBloc = _MockDownloadBloc();
      when(() => downloadBloc.state).thenReturn(const DownloadInitial());

      int buildCount = 0;
      await tester.pumpWidget(
        BlocProvider<DownloadBloc>.value(
          value: downloadBloc,
          child: MaterialApp(
            localizationsDelegates: [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: [Locale('en')],
            home: Scaffold(
              body: Builder(
                builder: (context) {
                  buildCount++;
                  return SizedBox(
                    width: 360,
                    height: 160,
                    child: MainFeaturedCard(
                      content: Content(
                        id: 'my-content',
                        sourceId: 'test',
                        title: 'My Title',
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
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('My Title'), findsOneWidget);

      // Now emit DownloadLoaded for an unrelated content
      when(() => downloadBloc.state).thenReturn(
        DownloadLoaded(
          downloads: const [
            DownloadStatus(
              contentId: 'other-content',
              state: DownloadState.completed,
              title: 'Other',
              totalPages: 5,
            ),
          ],
          settings: const DownloadSettings(),
          lastUpdated: DateTime.now(),
        ),
      );

      // Pump a frame
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(buildCount, 1);

      await downloadBloc.close();
    },
  );

  testWidgets('L1 shelf: contained foreground, no fixed 160 height, '
      'emoji-stripped title, blacklisted blur gate', (tester) async {
    final downloadBloc = _MockDownloadBloc();
    when(() => downloadBloc.state).thenReturn(const DownloadInitial());
    Content sample({String? subTitle}) => Content(
      id: 'shelf-1',
      sourceId: 'test',
      title: '🎬 Shelf Title',
      subTitle: subTitle,
      coverUrl: 'https://example.invalid/c.jpg',
      tags: const [],
      artists: const [],
      characters: const [],
      parodies: const [],
      groups: const [],
      language: 'en',
      pageCount: 3,
      imageUrls: const [],
      uploadDate: DateTime(2026),
    );
    Future<void> pump(Content c, {bool blacklisted = false}) async {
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
            home: Scaffold(
              body: MainFeaturedCard(
                content: c,
                onTap: () {},
                isBlacklisted: blacklisted,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }

    await pump(sample(subTitle: 'Chapter 1'));
    expect(find.byType(AmbientCoverStage), findsOneWidget);
    expect(find.text('Shelf Title'), findsOneWidget);
    expect(find.byType(ImageFiltered), findsNothing);
    expect(find.byType(BackdropFilter), findsNothing);
    final withSub = tester.getSize(find.byType(MainFeaturedCard)).height;
    final containers160 = find.byWidgetPredicate(
      (w) => w is Container && w.constraints?.maxHeight == 160,
    );
    expect(containers160, findsNothing);
    await pump(sample());
    final withoutSub = tester.getSize(find.byType(MainFeaturedCard)).height;
    expect(withoutSub, lessThanOrEqualTo(withSub));
    expect(withSub, isNot(160));

    await pump(sample(), blacklisted: true);
    expect(find.byType(ImageFiltered), findsOneWidget);
    expect(find.byType(BackdropFilter), findsNothing);
    expect(tester.takeException(), isNull);
    await downloadBloc.close();
  });
}
