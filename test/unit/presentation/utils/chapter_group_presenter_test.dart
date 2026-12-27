import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart' show Chapter;
import 'package:nhasixapp/presentation/utils/chapter_group_presenter.dart';

void main() {
  Chapter ch(
    String id,
    String title, {
    String? language,
    String? scanGroup,
    String? url,
  }) => Chapter(
    id: id,
    title: title,
    url: url ?? '/$id',
    language: language,
    scanGroup: scanGroup,
  );

  group('ChapterGroupPresenter.groupByNumber', () {
    test('groups same chapter number across same and multiple languages', () {
      final groups = ChapterGroupPresenter.groupByNumber([
        ch('en-raw', 'Chapter 62 (RAW)', language: 'en', scanGroup: 'RawTeam'),
        ch('en-tl', 'Chapter 62: Battle', language: 'en', scanGroup: 'TLGroup'),
        ch('id-1', 'Ch. 62', language: 'id', scanGroup: 'IndoScans'),
        ch('en-61', 'Chapter 61', language: 'en'),
      ]);

      expect(groups.length, 2);
      expect(groups[0].label, 'Chapter 62');
      expect(groups[0].isMultiVariant, isTrue);
      expect(groups[0].variants.map((c) => c.id).toList(), [
        'en-raw',
        'en-tl',
        'id-1',
      ]);
      expect(groups[0].languageCodes, ['EN', 'ID']);

      expect(groups[1].label, 'Chapter 61');
      expect(groups[1].isMultiVariant, isFalse);
      expect(groups[1].variants.single.id, 'en-61');
    });

    test('separates decimal chapters like 62.5 and 62 while normalizing', () {
      final groups = ChapterGroupPresenter.groupByNumber([
        ch('a', 'Chapter 062.0', language: 'en'),
        ch('b', 'Chapter 62', language: 'id'),
        ch('c', 'Chapter 62.50', language: 'en'),
        ch('d', 'Ch. 62.5: Extra', language: 'es-LA'),
      ]);

      expect(groups.length, 2);
      expect(groups[0].label, 'Chapter 62');
      expect(groups[0].numberLabel, '62');
      expect(groups[0].variants.length, 2);

      expect(groups[1].label, 'Chapter 62.5');
      expect(groups[1].numberLabel, '62.5');
      expect(groups[1].languageCodes, ['EN', 'ES-LA']);
    });

    test('preserves ascending and descending natural numeric order', () {
      final asc = ChapterGroupPresenter.groupByNumber([
        ch('2', 'Chapter 2'),
        ch('10', 'Chapter 10'),
        ch('1', 'Chapter 1'),
        ch('100', 'Chapter 100'),
      ]);
      expect(asc.map((g) => g.numberLabel).toList(), ['1', '2', '10', '100']);

      final desc = ChapterGroupPresenter.groupByNumber([
        ch('63', 'Chapter 63'),
        ch('62', 'Chapter 62'),
        ch('62.5', 'Chapter 62.5'),
        ch('61', 'Chapter 61'),
      ]);
      expect(desc.map((g) => g.numberLabel).toList(), [
        '63',
        '62.5',
        '62',
        '61',
      ]);
    });

    test('keeps MangaFire Chapter and Volume entries separate', () {
      final groups = ChapterGroupPresenter.groupByNumber([
        ch('ch-1', 'Chapter 1', language: 'en', scanGroup: 'Chapter'),
        ch('vol-1', 'Volume 1', language: 'en', scanGroup: 'Volume'),
        ch('ch-1-id', 'Chapter 1', language: 'id', scanGroup: 'Chapter'),
        ch('vol-1-id', '1', language: 'id', scanGroup: 'Volume'),
      ]);

      expect(groups.length, 2);
      expect(groups[0].kind, ChapterGroupKind.chapter);
      expect(groups[0].label, 'Chapter 1');
      expect(groups[0].variants.map((c) => c.id).toList(), ['ch-1', 'ch-1-id']);

      expect(groups[1].kind, ChapterGroupKind.volume);
      expect(groups[1].label, 'Volume 1');
      expect(groups[1].variants.map((c) => c.id).toList(), [
        'vol-1',
        'vol-1-id',
      ]);
    });

    test('handles Vol X Ch Y as chapter number Y', () {
      final groups = ChapterGroupPresenter.groupByNumber([
        ch('a', 'Vol. 3 Ch. 12', language: 'en'),
        ch('b', 'Chapter 12', language: 'id'),
      ]);

      expect(groups.length, 1);
      expect(groups.single.kind, ChapterGroupKind.chapter);
      expect(groups.single.label, 'Chapter 12');
      expect(groups.single.variants.length, 2);
    });

    test('handles unnumbered and empty-titled chapters safely', () {
      final groups = ChapterGroupPresenter.groupByNumber([
        ch('one-en', 'Oneshot', language: 'en'),
        ch('one-id', 'Oneshot', language: 'id'),
        ch('extra', 'Special Extra', language: 'en'),
        ch('empty-1', '', language: 'en'),
        ch('empty-2', '', language: 'en'),
      ]);

      expect(groups.length, 4);
      final oneshot = groups.firstWhere((g) => g.label == 'Oneshot');
      expect(oneshot.variants.length, 2);

      final emptyGroups = groups.where((g) => g.label == 'Chapter').toList();
      expect(emptyGroups.length, 2);
    });

    test('deduplicates exact duplicate chapter ids within same kind', () {
      final groups = ChapterGroupPresenter.groupByNumber([
        ch('dup-1', 'Chapter 62', language: 'en'),
        ch('dup-1', 'Chapter 62', language: 'en'),
        ch('other-1', 'Chapter 62', language: 'id'),
      ]);

      expect(groups.length, 1);
      expect(groups.single.variants.map((c) => c.id).toList(), [
        'dup-1',
        'other-1',
      ]);
    });

    test('keeps descending order across concatenated multi-language lanes', () {
      final groups = ChapterGroupPresenter.groupByNumber([
        ch('en-100', 'Chapter 100', language: 'en'),
        ch('en-99', 'Chapter 99', language: 'en'),
        ch('id-101', 'Chapter 101', language: 'id'),
        ch('id-100', 'Chapter 100', language: 'id'),
      ]);

      expect(groups.map((g) => g.numberLabel).toList(), ['101', '100', '99']);
    });

    test('infers chapter and volume ordering independently', () {
      final groups = ChapterGroupPresenter.groupByNumber([
        ch('ch-10', 'Chapter 10', language: 'en', scanGroup: 'Chapter'),
        ch('ch-9', 'Chapter 9', language: 'en', scanGroup: 'Chapter'),
        ch('vol-1', 'Volume 1', language: 'en', scanGroup: 'Volume'),
        ch('vol-2', 'Volume 2', language: 'en', scanGroup: 'Volume'),
      ]);

      expect(groups.map((g) => g.label).toList(), [
        'Chapter 10',
        'Chapter 9',
        'Volume 1',
        'Volume 2',
      ]);
    });

    test('blank-title chapter and volume do not collide on identical id', () {
      final groups = ChapterGroupPresenter.groupByNumber([
        ch('shared', '', language: 'en', scanGroup: 'Chapter'),
        ch('shared', '', language: 'en', scanGroup: 'Volume'),
      ]);

      expect(groups.length, 2);
      expect(groups[0].kind, ChapterGroupKind.chapter);
      expect(groups[1].kind, ChapterGroupKind.volume);
    });
  });

  group('ChapterGroupPresenter metadata helpers', () {
    test('meaningfulScanGroup skips internal MangaFire discriminators', () {
      expect(
        ChapterGroupPresenter.meaningfulScanGroup(
          ch('1', 'Ch 1', scanGroup: 'Chapter'),
        ),
        isNull,
      );
      expect(
        ChapterGroupPresenter.meaningfulScanGroup(
          ch('2', 'Vol 1', scanGroup: 'volume'),
        ),
        isNull,
      );
      expect(
        ChapterGroupPresenter.meaningfulScanGroup(
          ch('3', 'Ch 1', scanGroup: '  Chapters '),
        ),
        isNull,
      );
      expect(
        ChapterGroupPresenter.meaningfulScanGroup(
          ch('4', 'Ch 1', scanGroup: 'MangaTeam'),
        ),
        'MangaTeam',
      );
    });

    test(
      'isRawChapter detects genuine RAW markers without false positives',
      () {
        expect(
          ChapterGroupPresenter.isRawChapter(ch('1', 'Chapter 62 (RAW)')),
          isTrue,
        );
        expect(
          ChapterGroupPresenter.isRawChapter(ch('2', 'Chapter 62 [raw]')),
          isTrue,
        );
        expect(
          ChapterGroupPresenter.isRawChapter(
            ch('3', 'Chapter 62', scanGroup: 'JP Raws'),
          ),
          isTrue,
        );
        expect(
          ChapterGroupPresenter.isRawChapter(ch('4', 'How to Draw Manga')),
          isFalse,
        );
        expect(
          ChapterGroupPresenter.isRawChapter(ch('5', 'Strawberry Fields')),
          isFalse,
        );
        expect(
          ChapterGroupPresenter.isRawChapter(
            ch('6', 'Chapter 5: Raw Emotions'),
          ),
          isFalse,
        );
        expect(
          ChapterGroupPresenter.isRawChapter(ch('7', 'A Raw Deal')),
          isFalse,
        );
        expect(
          ChapterGroupPresenter.isRawChapter(ch('8', 'Chapter 62 - RAW')),
          isTrue,
        );
        expect(
          ChapterGroupPresenter.isRawChapter(ch('9', 'Chapter 62 RAW')),
          isTrue,
        );
        expect(
          ChapterGroupPresenter.isRawChapter(ch('10', 'Chapter 5: Born Raw')),
          isFalse,
        );
      },
    );

    test('displayTitle avoids leaking empty/slug ids', () {
      expect(
        ChapterGroupPresenter.displayTitle(
          ch('slug-abc-123', ''),
          fallbackLabel: 'Chapter 62',
        ),
        'Chapter 62',
      );
      expect(
        ChapterGroupPresenter.displayTitle(
          ch('slug-abc-123', '  Real Title  '),
          fallbackLabel: 'Chapter 62',
        ),
        'Real Title',
      );
    });

    test('shortLanguageBadge normalizes regional tags', () {
      expect(ChapterGroupPresenter.shortLanguageBadge('english'), 'EN');
      expect(ChapterGroupPresenter.shortLanguageBadge('pt-BR'), 'PT-BR');
      expect(ChapterGroupPresenter.shortLanguageBadge('es_la'), 'ES-LA');
      expect(ChapterGroupPresenter.shortLanguageBadge(null), isNull);
      expect(ChapterGroupPresenter.shortLanguageBadge('unknown'), isNull);
    });

    test('groupVariantsByLanguage groups by normalized language and orders unknown last', () {
      expect(ChapterGroupPresenter.groupVariantsByLanguage(const []), isEmpty);

      final result = ChapterGroupPresenter.groupVariantsByLanguage([
        ch('u-1', 'Chapter 62 Unknown', language: null),
        ch('en-1', 'Chapter 62 (RAW)', language: 'english'),
        ch('id-1', 'Chapter 62 ID', language: 'id'),
        ch('en-2', 'Chapter 62 TL', language: 'en-US'),
        ch('es-1', 'Chapter 62 ES', language: 'es_la'),
      ]);

      expect(result.map((g) => g.languageKey).toList(), [
        'en',
        'id',
        'es-la',
        'unknown',
      ]);
      expect(result.map((g) => g.languageCode).toList(), [
        'EN',
        'ID',
        'ES-LA',
        null,
      ]);
      expect(result[0].variants.map((c) => c.id).toList(), ['en-1', 'en-2']);
      expect(result[1].variants.map((c) => c.id).toList(), ['id-1']);
      expect(result[2].variants.map((c) => c.id).toList(), ['es-1']);
      expect(result[3].variants.map((c) => c.id).toList(), ['u-1']);
    });
  });
}
