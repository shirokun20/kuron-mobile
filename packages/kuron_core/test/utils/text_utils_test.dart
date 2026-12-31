import 'package:kuron_core/kuron_core.dart';
import 'package:test/test.dart';

void main() {
  group('normalizeWhitespace', () {
    test('returns empty string unchanged', () {
      expect(normalizeWhitespace(''), '');
    });

    test('collapses repeated spaces, tabs, newlines, and trims edges', () {
      expect(
        normalizeWhitespace('  Hello\t\tWorld\n  Foo\u00A0\u00A0Bar  '),
        'Hello World Foo Bar',
      );
    });
  });

  group('stripLeadingDecorativeEmoji', () {
    test('returns plain titles and empty/whitespace strings unchanged', () {
      expect(stripLeadingDecorativeEmoji(''), '');
      expect(stripLeadingDecorativeEmoji('   '), '   ');
      expect(stripLeadingDecorativeEmoji('One Piece'), 'One Piece');
      expect(stripLeadingDecorativeEmoji('進撃の巨人'), '進撃の巨人');
    });

    test('strips leading emoji and optional single separator', () {
      expect(stripLeadingDecorativeEmoji('🔥 Hot Title'), 'Hot Title');
      expect(stripLeadingDecorativeEmoji('✨ | Great Manga'), 'Great Manga');
      expect(stripLeadingDecorativeEmoji('📌: Pinned'), 'Pinned');
      expect(stripLeadingDecorativeEmoji('🔥 · 🆕 - Title'), 'Title');
    });

    test('strips leading regional indicator flags', () {
      expect(
        stripLeadingDecorativeEmoji('🇺🇸 English Title'),
        'English Title',
      );
      expect(stripLeadingDecorativeEmoji('🇯🇵 · Raw Title'), 'Raw Title');
    });

    test('strips leading variation selector and ZWJ emoji sequences', () {
      expect(stripLeadingDecorativeEmoji('❤️ Love Story'), 'Love Story');
      expect(stripLeadingDecorativeEmoji('👨‍💻 Dev Story'), 'Dev Story');
    });

    test('returns original value when stripping leaves nothing', () {
      expect(stripLeadingDecorativeEmoji('🔥✨'), '🔥✨');
      expect(stripLeadingDecorativeEmoji('🔥 · '), '🔥 · ');
      expect(stripLeadingDecorativeEmoji('🇺🇸'), '🇺🇸');
    });

    test('preserves emoji appearing after text', () {
      expect(
        stripLeadingDecorativeEmoji('Love ❤️ Story 🔥'),
        'Love ❤️ Story 🔥',
      );
    });

    test('preserves non-emoji symbols commonly used in titles', () {
      expect(stripLeadingDecorativeEmoji('※ Note Title'), '※ Note Title');
      expect(stripLeadingDecorativeEmoji('♪ Song Title'), '♪ Song Title');
      expect(stripLeadingDecorativeEmoji('★ Special'), '★ Special');
      expect(stripLeadingDecorativeEmoji('☆ Bonus'), '☆ Bonus');
      expect(stripLeadingDecorativeEmoji('♡ Sweet'), '♡ Sweet');
      expect(stripLeadingDecorativeEmoji('→ Next'), '→ Next');
      expect(stripLeadingDecorativeEmoji('🄀 Title'), '🄀 Title');
      expect(stripLeadingDecorativeEmoji('🄁 Title'), '🄁 Title');
    });

    test('terminates cleanly on repeated leading emoji and separators', () {
      final prefix = '🔥 · ' * 200;
      expect(
        stripLeadingDecorativeEmoji('${prefix}Final Title'),
        'Final Title',
      );
    });
  });

  group('formatContentDuration', () {
    test('colon strings normalize', () {
      expect(formatContentDuration('12:40'), '12:40');
      expect(formatContentDuration('01:02:15'), '1:02:15');
      expect(formatContentDuration(' 0:45 '), '0:45');
      expect(formatContentDuration('1:02:03'), '1:02:03');
    });

    test('numeric seconds (num and string) format', () {
      expect(formatContentDuration(754), '12:34');
      expect(formatContentDuration(754.5), '12:35');
      expect(formatContentDuration('754'), '12:34');
      expect(formatContentDuration(3723), '1:02:03');
      expect(formatContentDuration(45), '0:45');
    });

    test('unusable values return null', () {
      expect(formatContentDuration(null), isNull);
      expect(formatContentDuration(''), isNull);
      expect(formatContentDuration('abc'), isNull);
      expect(formatContentDuration(0), isNull);
      expect(formatContentDuration(-5), isNull);
      expect(formatContentDuration('12:99'), isNull);
      expect(formatContentDuration('1:99:00'), isNull);
      expect(formatContentDuration('1:2:3:4'), isNull);
      expect(formatContentDuration(999999999), isNull);
      expect(formatContentDuration('999999999999999999999999:01'), isNull);
      expect(formatContentDuration('4611686018427387904:01'), isNull);
      expect(formatContentDuration('999999:59:59'), isNull);
    });
  });
}
