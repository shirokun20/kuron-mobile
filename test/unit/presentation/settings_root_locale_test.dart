import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';

import 'package:nhasixapp/domain/entities/user_preferences.dart';
import 'package:nhasixapp/main.dart';
import 'package:nhasixapp/presentation/cubits/settings/settings_cubit.dart';

void main() {
  SettingsLoaded loadedWithLanguage(String language) => SettingsLoaded(
    preferences: UserPreferences(defaultLanguage: language),
    lastUpdated: DateTime(2026, 1, 1),
  );

  test('localeForSettingsState maps persisted languages', () {
    expect(
      localeForSettingsState(loadedWithLanguage('indonesian')),
      const Locale('id'),
    );
    expect(
      localeForSettingsState(loadedWithLanguage('chinese')),
      const Locale('zh'),
    );
    expect(
      localeForSettingsState(loadedWithLanguage('english')),
      const Locale('en'),
    );
    expect(
      localeForSettingsState(loadedWithLanguage('unknown')),
      const Locale('en'),
    );
  });

  test('localeForSettingsState defaults before settings load', () {
    expect(localeForSettingsState(const SettingsInitial()), const Locale('en'));
  });

  test('non-locale preference changes keep the same locale value', () {
    final before = loadedWithLanguage('english');
    final after = SettingsLoaded(
      preferences: before.preferences.copyWith(blurThumbnails: false),
      lastUpdated: DateTime(2026, 1, 2),
    );

    expect(
      localeForSettingsState(after),
      localeForSettingsState(before),
      reason: 'root selector must ignore non-locale fields',
    );
  });
}
