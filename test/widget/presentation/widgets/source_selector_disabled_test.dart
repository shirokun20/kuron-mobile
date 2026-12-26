import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:logger/logger.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/config/config_models.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/cubits/source/source_cubit.dart';
import 'package:nhasixapp/presentation/cubits/source_installer/source_installer_cubit.dart';
import 'package:nhasixapp/presentation/cubits/source_installer/source_installer_state.dart';
import 'package:nhasixapp/presentation/widgets/common/source_selector.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockRemoteConfigService extends Mock implements RemoteConfigService {}

class _MockContentSource extends Mock implements ContentSource {}

class _MockSourceInstallerCubit extends Mock implements SourceInstallerCubit {}

void main() {
  testWidgets(
    'SourceSelector flags disabled active source without crashing and prevents switching back to disabled source',
    (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'selected_source_id': 'manhwanex',
      });
      final prefs = await SharedPreferences.getInstance();
      final registry = ContentSourceRegistry();

      final disabledSource = _MockContentSource();
      when(() => disabledSource.id).thenReturn('manhwanex');
      when(() => disabledSource.displayName).thenReturn('Manhwanex');
      when(() => disabledSource.iconPath).thenReturn('');

      final enabledSource = _MockContentSource();
      when(() => enabledSource.id).thenReturn('komikcast');
      when(() => enabledSource.displayName).thenReturn('Komikcast');
      when(() => enabledSource.iconPath).thenReturn('');

      registry
        ..register(disabledSource)
        ..register(enabledSource);

      final sourceCubit = SourceCubit(
        registry: registry,
        prefs: prefs,
        logger: Logger(level: Level.off),
      );
      addTearDown(sourceCubit.close);

      final remoteConfig = _MockRemoteConfigService();
      when(() => remoteConfig.manifest).thenReturn(null);
      when(() => remoteConfig.getConfig('manhwanex')).thenReturn(
        SourceConfig(source: 'manhwanex', version: '1.0.5', enabled: false),
      );
      when(() => remoteConfig.getRawConfig('manhwanex'))
          .thenReturn({'source': 'manhwanex', 'enabled': false});
      when(() => remoteConfig.getConfig('komikcast')).thenReturn(
        SourceConfig(source: 'komikcast', version: '1.2.0', enabled: true),
      );
      when(() => remoteConfig.getRawConfig('komikcast'))
          .thenReturn({'source': 'komikcast', 'enabled': true});

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: BlocProvider.value(
              value: sourceCubit,
              child: SourceSelector(remoteConfigService: remoteConfig),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Active disabled source is flagged without crashing.
      expect(sourceCubit.state.activeSource?.id, 'manhwanex');
      expect(find.text('Manhwanex'), findsOneWidget);
      expect(find.text('Disabled'), findsOneWidget);

      // Open switcher bottom sheet and switch away to enabled source.
      await tester.tap(find.text('Manhwanex'));
      await tester.pumpAndSettle();

      expect(find.text('Komikcast'), findsOneWidget);
      expect(find.text('Disabled'), findsWidgets);

      await tester.tap(find.text('Komikcast'));
      await tester.pumpAndSettle();
      expect(sourceCubit.state.activeSource?.id, 'komikcast');

      // Re-open switcher and verify tapping the disabled source is a no-op.
      await tester.tap(find.text('Komikcast'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Manhwanex'));
      await tester.pumpAndSettle();
      expect(sourceCubit.state.activeSource?.id, 'komikcast');
    },
  );

  testWidgets(
    'SourceSelector respects disabledSourceIds from SourceInstallerCubit even when local config is enabled',
    (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'selected_source_id': 's2readcom',
      });
      final prefs = await SharedPreferences.getInstance();
      final registry = ContentSourceRegistry();

      final source = _MockContentSource();
      when(() => source.id).thenReturn('s2readcom');
      when(() => source.displayName).thenReturn('S2Read');
      when(() => source.iconPath).thenReturn('');
      registry.register(source);

      final sourceCubit = SourceCubit(
        registry: registry,
        prefs: prefs,
        logger: Logger(level: Level.off),
      );
      addTearDown(sourceCubit.close);

      final installerCubit = _MockSourceInstallerCubit();
      const installerState = SourceInstallerState(
        disabledSourceIds: {'s2readcom'},
      );
      when(() => installerCubit.state).thenReturn(installerState);
      when(() => installerCubit.stream)
          .thenAnswer((_) => const Stream<SourceInstallerState>.empty());

      final remoteConfig = _MockRemoteConfigService();
      when(() => remoteConfig.manifest).thenReturn(null);
      when(() => remoteConfig.getConfig('s2readcom')).thenReturn(
        SourceConfig(source: 's2readcom', version: '1.0.6', enabled: true),
      );
      when(() => remoteConfig.getRawConfig('s2readcom'))
          .thenReturn({'source': 's2readcom', 'enabled': true});

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: MultiBlocProvider(
              providers: [
                BlocProvider.value(value: sourceCubit),
                BlocProvider<SourceInstallerCubit>.value(value: installerCubit),
              ],
              child: SourceSelector(remoteConfigService: remoteConfig),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('S2Read'), findsOneWidget);
      expect(find.text('Disabled'), findsOneWidget);
    },
  );
}
