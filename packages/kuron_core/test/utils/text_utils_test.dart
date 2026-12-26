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
}
