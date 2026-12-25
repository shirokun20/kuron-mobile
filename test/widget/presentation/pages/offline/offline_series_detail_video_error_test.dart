import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/services/offline_series_detail_service.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/cubits/offline_search/offline_search_cubit.dart';
import 'package:nhasixapp/presentation/downloads/state/download_bloc.dart';
import 'package:nhasixapp/presentation/models/content_group.dart';
import 'package:flutter/services.dart' show MethodChannel, PlatformException;
import 'package:kuron_native/src/jni/kuron_jni_bridge.dart';
import 'package:nhasixapp/presentation/pages/offline/offline_series_detail_screen.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

class _MockService extends Mock implements OfflineSeriesDetailService {}

class _MockOfflineSearchCubit extends MockCubit<OfflineSearchState>
    implements OfflineSearchCubit {}

class _MockDownloadBloc extends MockBloc<DownloadEvent, DownloadBlocState>
    implements DownloadBloc {}

void main() {
  testWidgets(
    'video episode whose playback throws shows a graceful error snackbar',
    (tester) async {
      // Host seam: without this the native bridge attempts JNI in the
      // fake-async zone and the playback future never completes.
      KuronJniBridge.useJni = false;
      addTearDown(() => KuronJniBridge.useJni = true);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel('kuron_native'),
        (call) async => throw PlatformException(code: 'unavailable'),
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          const MethodChannel('kuron_native'),
          null,
        ),
      );
      final service = _MockService();
      final cubit = _MockOfflineSearchCubit();
      final downloadBloc = _MockDownloadBloc();
      when(() => service.getReadingProgress(any()))
          .thenAnswer((_) async => null);
      when(() => cubit.state).thenReturn(const OfflineSearchInitial());
      // content:// passes the existence pre-check, so the native player
      // call runs and throws MissingPluginException in this harness;
      // the screen must convert that into a user-facing error.
      when(() => downloadBloc.state).thenReturn(const DownloadInitial());

      final group = ContentGroup(
        baseTitle: 'Clip Series',
        items: [
          Content(
            id: 'video_1',
            title: 'Missing Episode',
            coverUrl: '',
            sourceId: 'iwaraai',
            tags: const [],
            artists: const [],
            characters: const [],
            parodies: const [],
            groups: const [],
            language: 'en',
            pageCount: 1,
            imageUrls: const ['content://media/4242'],
            uploadDate: DateTime(2026),
            favorites: 0,
          ),
        ],
        totalSize: 100,
      );

      await tester.pumpWidget(
        MultiBlocProvider(
          providers: [
            BlocProvider<DownloadBloc>.value(value: downloadBloc),
            BlocProvider<OfflineSearchCubit>.value(value: cubit),
          ],
          child: MaterialApp(
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: const [Locale('en')],
            home: OfflineSeriesDetailScreen(
              sourceId: 'iwaraai',
              baseTitle: 'Clip Series',
              initialContentGroup: group,
              service: service,
              offlineSearchCubit: cubit,
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.ensureVisible(find.text('Missing Episode'));
      await tester.tap(find.text('Missing Episode'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Video file not found'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
