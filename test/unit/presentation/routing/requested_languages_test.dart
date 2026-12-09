import 'package:flutter_test/flutter_test.dart';
import 'package:nhasixapp/core/routing/app_router.dart';
import 'package:nhasixapp/presentation/detail/detail_screen.dart';

void main() {
  group('requested chapter languages', () {
    test('AppRouter parses the langs query parameter', () {
      expect(
        AppRouter.parseRequestedLanguagesForTesting('en,id'),
        const ['en', 'id'],
      );
      expect(
        AppRouter.parseRequestedLanguagesForTesting(' ID ,,EN '),
        const ['id', 'en'],
      );
      expect(AppRouter.parseRequestedLanguagesForTesting(null), isNull);
      expect(AppRouter.parseRequestedLanguagesForTesting('  '), isNull);
    });

    test('DetailScreen normalizes the requested language key', () {
      expect(
        DetailScreen.normalizeRequestedLanguage(const ['id']),
        'id',
      );
      expect(
        DetailScreen.normalizeRequestedLanguage(
          const ['Indonesian', 'en'],
        ),
        'id',
      );
      expect(
        DetailScreen.normalizeRequestedLanguage(const ['all']),
        isNull,
      );
      expect(
        DetailScreen.normalizeRequestedLanguage(null),
        isNull,
      );
      expect(
        DetailScreen.normalizeRequestedLanguage(const []),
        isNull,
      );
    });
  });
}
