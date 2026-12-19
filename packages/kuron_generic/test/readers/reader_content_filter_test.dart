// Declarative ad-slot filter: bounded schema, fail-closed validation,
// real-DOM proof that the exact slots match and chapter content survives.
import 'dart:io';

import 'package:html/parser.dart' as html_parser;
import 'package:kuron_generic/kuron_generic.dart';
import 'package:test/test.dart';

void main() {
  group('ReaderContentFilter.parse', () {
    test('accepts the exact confirmed slots', () {
      final filter = ReaderContentFilter.parse(const {
        'hideSelectors': ['.chapter_top_adv', 'ins.pubadx-slot'],
      });
      expect(filter, isNotNull);
      expect(filter!.hideSelectors, ['.chapter_top_adv', 'ins.pubadx-slot']);
    });

    test('absent or mistyped contentFilter disables filtering', () {
      expect(ReaderContentFilter.parse(null), isNull);
      expect(ReaderContentFilter.parse(const {}), isNull);
      expect(ReaderContentFilter.parse('hide me'), isNull);
      expect(ReaderContentFilter.parse(const {'hideSelectors': null}), isNull);
    });

    test('empty, oversized or overlong lists disable filtering', () {
      expect(ReaderContentFilter.parse(const {'hideSelectors': []}), isNull);
      expect(
        ReaderContentFilter.parse({'hideSelectors': List.filled(9, '.adv')}),
        isNull,
      );
      expect(
        ReaderContentFilter.parse({
          'hideSelectors': ['.${'a' * 64}'],
        }),
        isNull,
      );
    });

    test('non-selector grammar disables the whole filter', () {
      for (final bad in [
        '*',
        '#chapter_top_adv',
        'div',
        'div > .adv',
        '.adv:hover',
        'img[src="x"]',
        '',
        'ins .pubadx-slot',
        '.chapter_top_adv ',
        7,
      ]) {
        expect(
          ReaderContentFilter.parse({
            'hideSelectors': ['.chapter_top_adv', bad],
          }),
          isNull,
          reason: 'must fail closed on $bad',
        );
      }
    });

    test('non-string entries disable the whole filter', () {
      expect(
        ReaderContentFilter.parse({
          'hideSelectors': ['.chapter_top_adv', null],
        }),
        isNull,
      );
    });
  });

  group('sanitized visible-reader fixture', () {
    late String page;

    setUpAll(() {
      // Repo-root invocation first, package invocation second — the same
      // order as the adapter fixture convention; no recursive search.
      const candidates = [
        'packages/kuron_generic/test/fixtures/reader_content_filter_page.html',
        'test/fixtures/reader_content_filter_page.html',
      ];
      final found = candidates.where((p) => File(p).existsSync()).toList();
      if (found.isEmpty) {
        fail(
          'Missing committed fixture; searched ${candidates.join(' and ')}.',
        );
      }
      page = File(found.first).readAsStringSync();
    });

    test('fixture carries the confirmed slots and preserved nodes', () {
      expect(page, contains('chapter_top_adv'));
      expect(page, contains('pubadx-slot'));
      expect(page, contains('next_page'));
      expect(page, contains('dropdown-menu-page'));
      expect(page, contains('<img'));
      expect(page, contains('<script'));
    });

    test('exact slots match only ad nodes in a real DOM', () {
      final document = html_parser.parse(page);
      expect(
        document.querySelectorAll('.chapter_top_adv'),
        hasLength(1),
        reason: 'only the ad slot matches',
      );
      expect(
        document.querySelectorAll('ins.pubadx-slot'),
        hasLength(1),
        reason: 'only the ad slot matches',
      );
    });

    test('filtering preserves images, pagination and scripts', () {
      final document = html_parser.parse(page);
      // Simulate the native fixed program: remove only slot matches.
      for (final selector in ['.chapter_top_adv', 'ins.pubadx-slot']) {
        for (final node in document.querySelectorAll(selector)) {
          node.remove();
        }
      }
      expect(document.querySelectorAll('.reader-area img'), hasLength(2));
      expect(document.querySelectorAll('a.next_page'), hasLength(1));
      expect(document.querySelectorAll('#dropdown-menu-page a'), hasLength(1));
      expect(document.querySelectorAll('script'), hasLength(2));
      expect(document.querySelectorAll('.chapter_top_adv'), isEmpty);
      expect(document.querySelectorAll('ins.pubadx-slot'), isEmpty);
    });
  });
}
