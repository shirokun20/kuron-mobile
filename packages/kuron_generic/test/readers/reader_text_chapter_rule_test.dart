import 'package:html/parser.dart' as html_parser;
import 'package:kuron_generic/kuron_generic.dart';
import 'package:test/test.dart';

void main() {
  group('ReaderTextChapterRule.tryParse', () {
    test('accepts bounded selector and tsReaderFlag configuration', () {
      final rule = ReaderTextChapterRule.tryParse(const {
        'selector': '#readerarea.novel-reader',
        'tsReaderFlag': 'is_novel',
      });

      expect(rule, isNotNull);
      expect(rule!.selectors, ['#readerarea.novel-reader']);
      expect(rule.tsReaderFlag, 'is_novel');
    });

    test('accepts selector list up to maxSelectors', () {
      final rule = ReaderTextChapterRule.tryParse(const {
        'selector': ['.novel-reader', '#chapter-prose'],
      });

      expect(rule, isNotNull);
      expect(rule!.selectors, ['.novel-reader', '#chapter-prose']);
      expect(rule.tsReaderFlag, isNull);
    });

    test('fails closed on missing, mistyped, empty, or malformed input', () {
      expect(ReaderTextChapterRule.tryParse(null), isNull);
      expect(ReaderTextChapterRule.tryParse(true), isNull);
      expect(ReaderTextChapterRule.tryParse('novel'), isNull);
      expect(ReaderTextChapterRule.tryParse(const {}), isNull);
      expect(ReaderTextChapterRule.tryParse(const {'selector': ''}), isNull);
      expect(ReaderTextChapterRule.tryParse(const {'selector': '   '}), isNull);
      expect(
        ReaderTextChapterRule.tryParse(const {'tsReaderFlag': ''}),
        isNull,
      );
      expect(
        ReaderTextChapterRule.tryParse(const {'tsReaderFlag': 'bad.path'}),
        isNull,
      );
      expect(ReaderTextChapterRule.tryParse({'tsReaderFlag': 123}), isNull);
      expect(
        ReaderTextChapterRule.tryParse({
          'selector': List.filled(5, '.novel-reader'),
        }),
        isNull,
      );
      expect(
        ReaderTextChapterRule.tryParse({'selector': '.${'a' * 130}'}),
        isNull,
      );
      expect(
        ReaderTextChapterRule.tryParse(const {
          'selector': ['.novel-reader', ''],
        }),
        isNull,
      );
    });
  });

  group('ReaderTextChapterRule.matches', () {
    test('matches explicit boolean tsReaderFlag == true', () {
      final rule = ReaderTextChapterRule.tryParse(const {
        'tsReaderFlag': 'is_novel',
      })!;
      final doc = html_parser.parse('<html><body></body></html>');

      expect(
        rule.matches(doc: doc, tsReaderData: const {'is_novel': true}),
        isTrue,
      );
      expect(
        rule.matches(doc: doc, tsReaderData: const {'is_novel': false}),
        isFalse,
      );
      expect(
        rule.matches(doc: doc, tsReaderData: const {'is_novel': 'true'}),
        isFalse,
      );
      expect(rule.matches(doc: doc), isFalse);
    });

    test(
      'matches selector only when matched DOM contains real non-empty text',
      () {
        final rule = ReaderTextChapterRule.tryParse(const {
          'selector': '#readerarea.novel-reader',
        })!;

        final withProse = html_parser.parse('''
        <html><body>
          <div id="readerarea" class="rdminimal novel-reader">
            <p>Line of novel prose.</p>
          </div>
        </body></html>
      ''');
        final emptyShell = html_parser.parse('''
        <html><body>
          <div id="readerarea" class="rdminimal novel-reader">   </div>
        </body></html>
      ''');
        final ordinaryComic = html_parser.parse('''
        <html><body>
          <div id="readerarea" class="rdminimal"></div>
        </body></html>
      ''');

        expect(rule.matches(doc: withProse), isTrue);
        expect(rule.matches(doc: emptyShell), isFalse);
        expect(rule.matches(doc: ordinaryComic), isFalse);
      },
    );
  });
}
