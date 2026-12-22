import 'package:flutter_test/flutter_test.dart';

import 'package:nhasixapp/domain/entities/user_preferences.dart';
import 'package:nhasixapp/presentation/cubits/settings/settings_cubit.dart';

void main() {
  group('SettingsLoaded equality', () {
    test('ignores lastUpdated so timestamp-only emits do not rebuild', () {
      const prefs = UserPreferences(theme: 'dark');
      final a = SettingsLoaded(
        preferences: prefs,
        lastUpdated: DateTime(2026, 1, 1, 10),
      );
      final b = SettingsLoaded(
        preferences: prefs,
        lastUpdated: DateTime(2026, 1, 1, 11),
      );

      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
    });

    test('still differs when a preference field changes', () {
      final a = SettingsLoaded(
        preferences: const UserPreferences(blurThumbnails: true),
        lastUpdated: DateTime(2026, 1, 1, 10),
      );
      final b = SettingsLoaded(
        preferences: const UserPreferences(blurThumbnails: false),
        lastUpdated: DateTime(2026, 1, 1, 10),
      );

      expect(a, isNot(equals(b)));
    });
  });
}
