import 'package:flutter_test/flutter_test.dart';
import 'package:nhasixapp/domain/entities/user_preferences.dart';

void main() {
  group('UserPreferences.videoOrientationMode', () {
    test('defaults to auto', () {
      expect(const UserPreferences().videoOrientationMode, 'auto');
    });

    test('fromJson falls back to auto for missing values', () {
      expect(UserPreferences.fromJson({}).videoOrientationMode, 'auto');
    });

    test('fromJson falls back to auto for unknown or wrong-typed values', () {
      for (final bad in ['sensor', 'AUTO-ROTATE', '', 42, true, null]) {
        expect(
          UserPreferences.fromJson({'videoOrientationMode': bad})
              .videoOrientationMode,
          'auto',
          reason: 'input: $bad',
        );
      }
    });

    test('fromJson keeps known modes, case- and whitespace-insensitive', () {
      expect(
        UserPreferences.fromJson({'videoOrientationMode': 'portrait'})
            .videoOrientationMode,
        'portrait',
      );
      expect(
        UserPreferences.fromJson({'videoOrientationMode': ' Landscape '})
            .videoOrientationMode,
        'landscape',
      );
      expect(
        UserPreferences.fromJson({'videoOrientationMode': 'AUTO'})
            .videoOrientationMode,
        'auto',
      );
    });

    test('round-trips through toJson', () {
      for (final mode in ['auto', 'portrait', 'landscape']) {
        final prefs = UserPreferences.fromJson({'videoOrientationMode': mode});
        expect(prefs.toJson()['videoOrientationMode'], mode);
        expect(
          UserPreferences.fromJson(prefs.toJson()).videoOrientationMode,
          mode,
        );
      }
    });

    test('copyWith normalizes unknown values to the current mode', () {
      const prefs = UserPreferences(videoOrientationMode: 'portrait');
      expect(
        prefs.copyWith(videoOrientationMode: 'landscape').videoOrientationMode,
        'landscape',
      );
      // A bogus value never corrupts stored prefs; the current mode is kept.
      expect(
        prefs.copyWith(videoOrientationMode: 'sensor').videoOrientationMode,
        'portrait',
      );
      expect(prefs.copyWith().videoOrientationMode, 'portrait');
    });

    test('normalizeVideoOrientationMode rejects non-strings', () {
      expect(UserPreferences.normalizeVideoOrientationMode(null), isNull);
      expect(UserPreferences.normalizeVideoOrientationMode(1), isNull);
      expect(UserPreferences.normalizeVideoOrientationMode(''), isNull);
      expect(
        UserPreferences.normalizeVideoOrientationMode('portrait'),
        'portrait',
      );
    });
  });
}
