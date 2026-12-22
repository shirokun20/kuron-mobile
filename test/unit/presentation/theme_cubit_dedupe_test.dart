import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nhasixapp/core/services/preferences_service.dart';
import 'package:nhasixapp/presentation/cubits/settings/settings_cubit.dart';
import 'package:nhasixapp/presentation/cubits/theme/theme_cubit.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final quietLogger = Logger(level: Level.off);

  test('non-theme settings changes do not re-emit ThemeState', () async {
    SharedPreferences.setMockInitialValues({'theme': 'dark'});
    final prefs = await SharedPreferences.getInstance();
    final settings = SettingsCubit(
      preferencesService: PreferencesService(prefs, logger: quietLogger),
      logger: quietLogger,
    );
    await settings.stream.firstWhere((state) => state is SettingsLoaded);
    final themeCubit = ThemeCubit(settingsCubit: settings, logger: quietLogger);
    addTearDown(() async {
      await themeCubit.close();
      await settings.close();
    });

    final emissions = <ThemeState>[];
    final sub = themeCubit.stream.listen(emissions.add);
    addTearDown(sub.cancel);

    // Non-theme change: blur toggle must not rebuild the app root theme.
    await settings.updateBlurThumbnails(false);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(
      emissions,
      isEmpty,
      reason: 'blur toggle must not emit a new ThemeState',
    );

    // Actual theme change still propagates exactly once.
    await settings.updateTheme('light');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(emissions.length, 1);
    expect(emissions.single.currentTheme, 'light');
  });
}
