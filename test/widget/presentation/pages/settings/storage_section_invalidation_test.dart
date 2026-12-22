import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nhasixapp/core/services/preferences_service.dart';
import 'package:nhasixapp/core/utils/storage_settings.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/cubits/settings/settings_cubit.dart';
import 'package:nhasixapp/presentation/pages/settings/settings_theme_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final quietLogger = Logger(level: Level.off);

  setUp(() {
    StorageSettings.resetCacheForTesting();
  });

  tearDown(() {
    StorageSettings.resetCacheForTesting();
  });

  testWidgets('Reset All invalidates the displayed storage path', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'custom_storage_root': '/old/storage/path',
    });
    // Create + load the cubit inside runAsync: creating it in the
    // fake-async zone traps its load microtasks until a pump, and
    // awaiting the Loaded event there deadlocks the test.
    late final SettingsCubit cubit;
    await tester.runAsync(() async {
      final prefs = await SharedPreferences.getInstance();
      cubit = SettingsCubit(
        preferencesService: PreferencesService(prefs, logger: quietLogger),
        logger: quietLogger,
      );
      await cubit.stream.firstWhere((state) => state is SettingsLoaded);
    });
    addTearDown(cubit.close);

    await tester.pumpWidget(
      BlocProvider<SettingsCubit>.value(
        value: cubit,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: const [Locale('en')],
          home: const Scaffold(body: SettingsStorageSection()),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('/old/storage/path'), findsOneWidget);

    final l10n = AppLocalizations.of(
      tester.element(find.byType(SettingsStorageSection)),
    )!;

    await tester.runAsync(() => cubit.resetToDefaults());
    // Let the real-zone storage future settle before pumping the
    // fake-zone tree (test-only synchronization).
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));

    expect(
      find.text('/old/storage/path'),
      findsNothing,
      reason: 'stale cached path must disappear after Reset All',
    );
    expect(find.text(l10n.defaultStorage), findsOneWidget);
  });

  testWidgets('external set path write refreshes a mounted section', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'custom_storage_root': '/old/storage/path',
    });
    late final SettingsCubit cubit;
    await tester.runAsync(() async {
      final prefs = await SharedPreferences.getInstance();
      cubit = SettingsCubit(
        preferencesService: PreferencesService(prefs, logger: quietLogger),
        logger: quietLogger,
      );
      await cubit.stream.firstWhere((state) => state is SettingsLoaded);
    });
    addTearDown(cubit.close);

    await tester.pumpWidget(
      BlocProvider<SettingsCubit>.value(
        value: cubit,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: const [Locale('en')],
          home: const Scaffold(body: SettingsStorageSection()),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('/old/storage/path'), findsOneWidget);

    // External writer changes the stored path (same seam the picker
    // success path uses to update the cache).
    StorageSettings.setCustomRootForTesting('/new/storage/path');

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('/new/storage/path'), findsOneWidget);
    expect(find.text('/old/storage/path'), findsNothing);
  });
}
