import 'package:bloc_test/bloc_test.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/config/config_models.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/utils/source_config_display_utils.dart';
import 'package:nhasixapp/domain/value_objects/source_video_layout.dart';
import 'package:nhasixapp/domain/value_objects/watch_role.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/cubits/combined_home/combined_home_cubit.dart';
import 'package:nhasixapp/presentation/cubits/combined_home/combined_home_state.dart';
import 'package:nhasixapp/presentation/pages/main/widgets/combined_home_list.dart';

class _MockCombinedHomeCubit extends MockCubit<CombinedHomeState>
    implements CombinedHomeCubit {}

class _MockRemoteConfigService extends Mock implements RemoteConfigService {}

Content _makeContent(
  String sourceId,
  String id, {
  ContentType contentType = ContentType.doujinshi,
  List<Tag> tags = const <Tag>[],
  String? duration,
}) => Content(
  id: id,
  sourceId: sourceId,
  title: 'Title $id',
  coverUrl: 'https://cdn.example.com/$id.jpg',
  tags: tags,
  artists: const [],
  characters: const [],
  parodies: const [],
  groups: const [],
  language: 'en',
  pageCount: 10,
  imageUrls: const [],
  uploadDate: DateTime(2026, 1, 1),
  contentType: contentType,
  duration: duration,
);

void main() {
  tearDown(() async {
    await GetIt.instance.reset();
  });

  group('CombinedHomeGridCard.resolveContentTypeLabel', () {
    test('maps stream anime and video sources away from Doujinshi', () async {
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));

      final hanimeContent = _makeContent('hanime1', 'h1');
      const hanimeInfo = SourceConfigDisplayInfo(
        sourceId: 'hanime1',
        contentMode: 'stream',
        watchRole: WatchRole.anime,
        videoLayout: SourceVideoLayout.poster,
      );
      expect(
        CombinedHomeGridCard.resolveContentTypeLabel(
          l10n,
          hanimeContent,
          hanimeInfo,
        ),
        'Anime',
      );

      final iwaraContent = _makeContent('iwaraai', 'i1');
      const iwaraInfo = SourceConfigDisplayInfo(
        sourceId: 'iwaraai',
        contentMode: 'stream',
        watchRole: WatchRole.adult,
        videoLayout: SourceVideoLayout.tube,
      );
      expect(
        CombinedHomeGridCard.resolveContentTypeLabel(
          l10n,
          iwaraContent,
          iwaraInfo,
        ),
        'Video',
      );
    });

    test('maps read/manga source and explicit tags correctly', () async {
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));

      final cocomiccoContent = _makeContent('cocomicco', 'c1');
      const cocomiccoInfo = SourceConfigDisplayInfo(
        sourceId: 'cocomicco',
        contentMode: 'read',
        contentType: 'manga',
      );
      expect(
        CombinedHomeGridCard.resolveContentTypeLabel(
          l10n,
          cocomiccoContent,
          cocomiccoInfo,
        ),
        'Manga',
      );

      final manhwaContent = _makeContent(
        'cocomicco',
        'c2',
        tags: const [Tag(id: 1, type: 'category', name: 'manhwa', count: 1)],
      );
      expect(
        CombinedHomeGridCard.resolveContentTypeLabel(
          l10n,
          manhwaContent,
          cocomiccoInfo,
        ),
        'Manhwa',
      );
    });

    test('keeps Doujinshi for explicit doujin source', () async {
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));

      final doujinContent = _makeContent('nhentai', 'n1');
      const doujinInfo = SourceConfigDisplayInfo(
        sourceId: 'nhentai',
        contentMode: 'read',
        contentType: 'doujinshi',
      );
      expect(
        CombinedHomeGridCard.resolveContentTypeLabel(
          l10n,
          doujinContent,
          doujinInfo,
        ),
        'Doujinshi',
      );
    });
  });

  testWidgets('video card shows duration pill; read card does not', (
    tester,
  ) async {
    Widget card({required bool video, String? duration}) => MaterialApp(
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [Locale('en')],
      home: Scaffold(
        body: SizedBox(
          width: 168,
          child: CombinedHomeGridCard(
            content: _makeContent('hanime1', 'd1', duration: duration),
            sourceInfo: SourceConfigDisplayInfo(
              sourceId: 'hanime1',
              videoLayout: video ? SourceVideoLayout.tube : null,
            ),
          ),
        ),
      ),
    );

    await tester.pumpWidget(card(video: true, duration: '12:40'));
    await tester.pump();
    expect(find.text('12:40'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(card(video: false, duration: '12:40'));
    await tester.pump();
    expect(find.text('12:40'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'CombinedHomeList resolves source metadata once per distinct sourceId',
    (tester) async {
      final remoteConfig = _MockRemoteConfigService();
      when(() => remoteConfig.manifest).thenReturn(null);
      when(() => remoteConfig.getConfig('hanime1')).thenReturn(
        SourceConfig(
          source: 'hanime1',
          version: '1.0.0',
          ui: UiConfig(
            displayName: 'Hanime1',
            iconPath: '',
            watchRole: WatchRole.anime,
            videoLayout: SourceVideoLayout.poster,
          ),
        ),
      );
      when(() => remoteConfig.getRawConfig('hanime1')).thenReturn({
        'source': 'hanime1',
        'meta': {'contentMode': 'stream'},
      });
      when(() => remoteConfig.getConfig('cocomicco'))
          .thenReturn(SourceConfig(source: 'cocomicco', version: '1.0.0'));
      when(() => remoteConfig.getRawConfig('cocomicco')).thenReturn({
        'source': 'cocomicco',
        'meta': {'contentMode': 'read', 'contentType': 'manga'},
      });
      GetIt.instance.registerSingleton<RemoteConfigService>(remoteConfig);

      final state = CombinedHomeState(
        status: CombinedHomeStatus.loaded,
        contents: [
          _makeContent('hanime1', 'h1'),
          _makeContent('hanime1', 'h2'),
          _makeContent('cocomicco', 'c1'),
        ],
      );
      final cubit = _MockCombinedHomeCubit();
      whenListen(
        cubit,
        const Stream<CombinedHomeState>.empty(),
        initialState: state,
      );
      addTearDown(cubit.close);

      await tester.pumpWidget(
        BlocProvider<CombinedHomeCubit>.value(
          value: cubit,
          child: MaterialApp(
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: const [Locale('en')],
            home: Scaffold(
              body: CombinedHomeList(remoteConfigService: remoteConfig),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('Anime'), findsNWidgets(2));
      expect(find.text('Manga'), findsOneWidget);
      expect(find.text('Doujinshi'), findsNothing);
      verify(() => remoteConfig.getConfig('hanime1')).called(1);
      verify(() => remoteConfig.getConfig('cocomicco')).called(1);
    },
  );
}
