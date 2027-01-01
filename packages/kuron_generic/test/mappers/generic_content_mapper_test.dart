// Unit tests for [GenericContentMapper].
///
// These tests validate that raw field maps extracted from HTML / JSON are
// correctly converted into typed domain entities.  No HTTP calls, no Dio,
// no Flutter — pure Dart.
library;

import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/src/mappers/generic_content_mapper.dart';
import 'package:test/test.dart';

void main() {
  const sourceId = 'komiktap';

  // ─────────────────────────────────────────────────────────────────────────
  // toListItem
  // ─────────────────────────────────────────────────────────────────────────

  group('GenericContentMapper.toListItem', () {
    test('maps basic scalar fields correctly', () {
      final result = GenericContentMapper.toListItem({
        'id': 'manga-slug-1',
        'title': 'Great Manga',
        'coverUrl': 'https://cdn.example.com/cover.jpg',
        'language': 'indonesian',
      }, sourceId: sourceId);

      expect(result.id, 'manga-slug-1');
      expect(result.sourceId, sourceId);
      expect(result.title, 'Great Manga');
      expect(result.coverUrl, 'https://cdn.example.com/cover.jpg');
      expect(result.language, 'indonesian');
    });

    test('uses "Unknown" as title fallback when title is missing', () {
      final result = GenericContentMapper.toListItem({
        'id': 'slug',
        'coverUrl': '',
      }, sourceId: sourceId);
      expect(result.title, 'Unknown');
    });

    test('uses "unknown" as language fallback when language is missing', () {
      final result = GenericContentMapper.toListItem({
        'id': 'slug',
      }, sourceId: sourceId);
      expect(result.language, 'unknown');
    });

    test('empty map produces empty id and default values', () {
      final result = GenericContentMapper.toListItem({}, sourceId: sourceId);
      expect(result.id, '');
      expect(result.title, 'Unknown');
      expect(result.coverUrl, '');
      expect(result.pageCount, 0);
      expect(result.tags, isEmpty);
    });

    test('maps pageCount from int', () {
      final result = GenericContentMapper.toListItem({
        'id': 'x',
        'pageCount': 24,
      }, sourceId: sourceId);
      expect(result.pageCount, 24);
    });

    test('maps favorites from int', () {
      final result = GenericContentMapper.toListItem({
        'id': 'x',
        'favorites': 123,
      }, sourceId: sourceId);
      expect(result.favorites, 123);
    });

    test('maps pageCount from numeric string', () {
      final result = GenericContentMapper.toListItem({
        'id': 'x',
        'pageCount': '48',
      }, sourceId: sourceId);
      expect(result.pageCount, 48);
    });

    test('pageCount is 0 when not parseable', () {
      final result = GenericContentMapper.toListItem({
        'id': 'x',
        'pageCount': 'unknown',
      }, sourceId: sourceId);
      expect(result.pageCount, 0);
    });

    test('maps uploadDate from unix timestamp string', () {
      // 2024-01-01T00:00:00Z in seconds
      const ts = 1704067200;
      final result = GenericContentMapper.toListItem({
        'id': 'x',
        'uploadDate': ts.toString(),
      }, sourceId: sourceId);
      expect(result.uploadDate, DateTime.fromMillisecondsSinceEpoch(ts * 1000));
    });

    test('maps uploadDate from ISO 8601 string', () {
      final result = GenericContentMapper.toListItem({
        'id': 'x',
        'uploadDate': '2024-06-15T00:00:00Z',
      }, sourceId: sourceId);
      expect(result.uploadDate.year, 2024);
      expect(result.uploadDate.month, 6);
      expect(result.uploadDate.day, 15);
    });

    test('maps uploadDate from relative string', () {
      final before = DateTime.now();
      final result = GenericContentMapper.toListItem({
        'id': 'x',
        'uploadDate': '19 days ago',
      }, sourceId: sourceId);
      final after = DateTime.now();

      final minExpected = before.subtract(const Duration(days: 19, minutes: 1));
      final maxExpected = after.subtract(const Duration(days: 18, hours: 23));

      expect(result.uploadDate.isAfter(minExpected), isTrue);
      expect(result.uploadDate.isBefore(maxExpected), isTrue);
    });

    test('maps uploadDate from posted relative label', () {
      final before = DateTime.now();
      final result = GenericContentMapper.toListItem({
        'id': 'x',
        'uploadDate': 'Posted: 2 months ago',
      }, sourceId: sourceId);
      final after = DateTime.now();

      final minExpected = before.subtract(const Duration(days: 61));
      final maxExpected = after.subtract(const Duration(days: 59));

      expect(result.uploadDate.isAfter(minExpected), isTrue);
      expect(result.uploadDate.isBefore(maxExpected), isTrue);
    });

    test('maps tags as List<String> to List<Tag> with type "tag"', () {
      final result = GenericContentMapper.toListItem({
        'id': 'x',
        'tags': ['shounen', 'action', 'comedy'],
      }, sourceId: sourceId);
      expect(result.tags, hasLength(3));
      expect(result.tags[0].name, 'shounen');
      expect(result.tags[0].type, 'tag');
      expect(result.tags[1].name, 'action');
    });

    test('maps genre alias to tags when tags key is absent', () {
      final result = GenericContentMapper.toListItem({
        'id': 'x',
        'genre': ['isekai', 'fantasy'],
      }, sourceId: sourceId);
      expect(result.tags, hasLength(2));
      expect(
        result.tags.map((t) => t.name),
        containsAll(['isekai', 'fantasy']),
      );
    });

    test('maps artists/characters/parodies/groups as plain string lists', () {
      final result = GenericContentMapper.toListItem({
        'id': 'x',
        'artists': ['artist-a'],
        'characters': ['char-b'],
        'parodies': ['parody-c'],
        'groups': ['group-d'],
      }, sourceId: sourceId);
      expect(result.artists, ['artist-a']);
      expect(result.characters, ['char-b']);
      expect(result.parodies, ['parody-c']);
      expect(result.groups, ['group-d']);
    });

    test(
      'maps singular artist/publisher aliases and strips trailing counts',
      () {
        final result = GenericContentMapper.toListItem({
          'id': 'x',
          'artist': 'Satou Tomoyuki (6)',
          'publisher': 'Irodori Comics (2,622)',
        }, sourceId: sourceId);

        expect(result.artists, ['Satou Tomoyuki']);
        expect(result.groups, ['Irodori Comics']);
      },
    );

    group('with tagObjects (nhentai-style)', () {
      final tagObjects = [
        {'id': 1, 'name': 'english', 'type': 'language', 'count': 0},
        {'id': 2, 'name': 'translated', 'type': 'language', 'count': 0},
        {'id': 3, 'name': 'studio-x', 'type': 'group', 'count': 5},
        {'id': 4, 'name': 'artist-y', 'type': 'artist', 'count': 10},
        {'id': 5, 'name': 'char-z', 'type': 'character', 'count': 2},
        {'id': 6, 'name': 'parody-w', 'type': 'parody', 'count': 1},
        {'id': 7, 'name': 'school', 'type': 'tag', 'count': 99},
      ];

      late Content result;
      setUp(() {
        result = GenericContentMapper.toListItem({
          'id': 'x',
          'tagObjects': tagObjects,
        }, sourceId: sourceId);
      });

      test('picks language from tagObjects (excluding "translated")', () {
        expect(result.language, 'english');
      });

      test('populates artists from tagObjects', () {
        expect(result.artists, contains('artist-y'));
      });

      test('populates groups from tagObjects', () {
        expect(result.groups, contains('studio-x'));
      });

      test('populates characters from tagObjects', () {
        expect(result.characters, contains('char-z'));
      });

      test('populates parodies from tagObjects', () {
        expect(result.parodies, contains('parody-w'));
      });

      test('includes all tags types in result.tags', () {
        expect(
          result.tags,
          hasLength(tagObjects.length - 1),
        ); // excluding "translated"
        expect(result.tags.any((t) => t.name == 'school'), isTrue);
      });

      test('tagObjects override direct "artists" field', () {
        // Even if 'artists' field is set, tagObjects wins for artists list.
        final r = GenericContentMapper.toListItem({
          'id': 'x',
          'artists': ['wrong-artist'],
          'tagObjects': [
            {'id': 99, 'name': 'correct-artist', 'type': 'artist', 'count': 1},
          ],
        }, sourceId: sourceId);
        expect(r.artists, ['correct-artist']);
        expect(r.artists, isNot(contains('wrong-artist')));
      });
    });
  });

  // ─────────────────────────────────────────────────────────────────────────
  // toDetail
  // ─────────────────────────────────────────────────────────────────────────

  group('GenericContentMapper.toDetail', () {
    test('uses contentId param as id when field id is empty', () {
      final result = GenericContentMapper.toDetail('manga-slug-from-param', {
        'title': 'A Title',
      }, sourceId: sourceId);
      expect(result.id, 'manga-slug-from-param');
    });

    test('uses field id when it is non-empty', () {
      final result = GenericContentMapper.toDetail('param-id', {
        'id': 'field-id',
        'title': 'A Title',
      }, sourceId: sourceId);
      expect(result.id, 'field-id');
    });

    test('falls back coverUrl to first imageUrl when coverUrl is empty', () {
      final result = GenericContentMapper.toDetail(
        'x',
        {'title': 'T', 'coverUrl': ''},
        sourceId: sourceId,
        imageUrls: ['https://cdn.example.com/page-1.jpg'],
      );
      expect(result.coverUrl, 'https://cdn.example.com/page-1.jpg');
    });

    test('uses field coverUrl when non-empty (ignores imageUrls[0])', () {
      final result = GenericContentMapper.toDetail(
        'x',
        {'coverUrl': 'https://real-cover.com/c.jpg'},
        sourceId: sourceId,
        imageUrls: ['https://cdn.example.com/page-1.jpg'],
      );
      expect(result.coverUrl, 'https://real-cover.com/c.jpg');
    });

    test('imageUrls stored on result', () {
      final urls = [
        'https://cdn.example.com/1.jpg',
        'https://cdn.example.com/2.jpg',
      ];
      final result = GenericContentMapper.toDetail(
        'x',
        {},
        sourceId: sourceId,
        imageUrls: urls,
      );
      expect(result.imageUrls, urls);
    });

    test('pageCount = chapters.length when chapters provided', () {
      final chapters = [
        const Chapter(id: 'ch-1', title: 'Chapter 1', url: '/ch-1/'),
        const Chapter(id: 'ch-2', title: 'Chapter 2', url: '/ch-2/'),
      ];
      final result = GenericContentMapper.toDetail(
        'x',
        {'pageCount': '999'}, // should be ignored when chapters present
        sourceId: sourceId,
        chapters: chapters,
      );
      expect(result.pageCount, 2); // chapters.length
    });

    test(
      'pageCount = imageUrls.length when no chapters and no field pageCount',
      () {
        final result = GenericContentMapper.toDetail(
          'x',
          {},
          sourceId: sourceId,
          imageUrls: List.generate(18, (i) => 'img-$i.jpg'),
        );
        expect(result.pageCount, 18);
      },
    );

    test('pageCount from field when no chapters and no imageUrls', () {
      final result = GenericContentMapper.toDetail('x', {
        'pageCount': 42,
      }, sourceId: sourceId);
      expect(result.pageCount, 42);
    });

    test('chapters stored on result', () {
      final chapters = [
        const Chapter(id: 'ch-1', title: 'Chapter 1', url: '/ch-1/'),
      ];
      final result = GenericContentMapper.toDetail(
        'x',
        {},
        sourceId: sourceId,
        chapters: chapters,
      );
      expect(result.chapters, chapters);
    });

    test('maps englishTitle and japaneseTitle', () {
      final result = GenericContentMapper.toDetail('x', {
        'englishTitle': 'The English Title',
        'japaneseTitle': '日本語タイトル',
      }, sourceId: sourceId);
      expect(result.englishTitle, 'The English Title');
      expect(result.japaneseTitle, '日本語タイトル');
    });

    test('maps mediaId', () {
      final result = GenericContentMapper.toDetail('x', {
        'mediaId': '3456789',
      }, sourceId: sourceId);
      expect(result.mediaId, '3456789');
    });

    test('accepts object-based optional string fields without cast errors', () {
      final result = GenericContentMapper.toDetail('x', {
        'mediaId': 3456789,
        'englishTitle': {'en': 'The English Title'},
        'japaneseTitle': {'jp': '日本語タイトル'},
      }, sourceId: sourceId);

      expect(result.mediaId, '3456789');
      expect(result.englishTitle, 'The English Title');
      expect(result.japaneseTitle, '日本語タイトル');
    });

    test('maps favorites on detail', () {
      final result = GenericContentMapper.toDetail('x', {
        'favorites': '77',
      }, sourceId: sourceId);
      expect(result.favorites, 77);
    });

    test('detail supports singular artist/publisher aliases', () {
      final result = GenericContentMapper.toDetail('x', {
        'artist': 'Satou Tomoyuki (6)',
        'publisher': 'Irodori Comics (2,622)',
      }, sourceId: sourceId);

      expect(result.artists, ['Satou Tomoyuki']);
      expect(result.groups, ['Irodori Comics']);
    });

    test('detail maps genre alias into tags', () {
      final result = GenericContentMapper.toDetail('x', {
        'genre': ['romance', 'drama'],
      }, sourceId: sourceId);
      expect(result.tags, hasLength(2));
      expect(result.tags.map((t) => t.name), containsAll(['romance', 'drama']));
    });
  });

  // ─────────────────────────────────────────────────────────────────────────
  // toChapter
  // ─────────────────────────────────────────────────────────────────────────

  group('GenericContentMapper.toChapter', () {
    test('maps all fields correctly', () {
      final result = GenericContentMapper.toChapter({
        'id': 'manga-slug-chapter-1',
        'title': 'Chapter 1',
        'url': '/manga-slug-chapter-1/',
        'date': '2024-03-01T00:00:00Z',
        'language': 'en',
      });

      expect(result.id, 'manga-slug-chapter-1');
      expect(result.title, 'Chapter 1');
      expect(result.url, '/manga-slug-chapter-1/');
      expect(result.uploadDate?.year, 2024);
      expect(result.language, 'en');
    });

    test('falls back id to url when id is empty', () {
      final result = GenericContentMapper.toChapter({
        'id': '',
        'url': '/slug-chapter-5/',
        'title': 'Chapter 5',
      });
      expect(result.id, '/slug-chapter-5/');
    });

    test('date is null when not provided', () {
      final result = GenericContentMapper.toChapter({
        'id': 'ch-1',
        'title': 'Ch 1',
        'url': '/ch-1/',
      });
      expect(result.uploadDate, isNull);
    });

    test('date from unix timestamp string', () {
      const ts = 1704067200; // 2024-01-01T00:00:00Z
      final result = GenericContentMapper.toChapter({
        'id': 'ch-1',
        'url': '/ch-1/',
        'title': 'Ch 1',
        'date': ts.toString(),
      });
      expect(result.uploadDate, DateTime.fromMillisecondsSinceEpoch(ts * 1000));
    });

    test('date from named month format', () {
      final result = GenericContentMapper.toChapter({
        'id': 'ch-1',
        'url': '/ch-1/',
        'title': 'Ch 1',
        'date': 'April 11, 2026',
      });

      expect(result.uploadDate, DateTime(2026, 4, 11));
    });

    test('empty fields produce safe defaults', () {
      final result = GenericContentMapper.toChapter({});
      expect(result.id, ''); // both id and url are empty
      expect(result.title, 'Oneshot');
      expect(result.uploadDate, isNull);
    });

    test('external chapter maps externalUrl/pages/isUnavailable', () {
      final result = GenericContentMapper.toChapter({
        'id': 'db996812-7984-4d1d-bd8b-af76c5b083b3',
        'title': 'Ch.1.5',
        'url': 'db996812-7984-4d1d-bd8b-af76c5b083b3',
        'externalUrl': 'https://comikey.com/read/isekai-returnee-is-too-op-manga/kj2PPk/chapter-1-5/',
        'pages': 0,
        'isUnavailable': false,
      });
      expect(
        result.externalUrl,
        'https://comikey.com/read/isekai-returnee-is-too-op-manga/kj2PPk/chapter-1-5/',
      );
      expect(result.pages, isNull);
      expect(result.isUnavailable, isFalse);
      expect(result.isExternal, isTrue);
      expect(result.isReadableInApp, isFalse);
    });

    test('internal chapter maps pages and isReadableInApp true', () {
      final result = GenericContentMapper.toChapter({
        'id': 'fb164cb9-0d50-4ffd-9763-968d7862e209',
        'title': 'Ch.34',
        'url': 'fb164cb9-0d50-4ffd-9763-968d7862e209',
        'pages': 19,
      });
      expect(result.externalUrl, isNull);
      expect(result.pages, 19);
      expect(result.isExternal, isFalse);
      expect(result.isReadableInApp, isTrue);
    });

    test('missing externalUrl/pages fields default to null/false', () {
      final result = GenericContentMapper.toChapter({
        'id': 'legacy',
        'title': 'Ch.1',
        'url': '/legacy/',
      });
      expect(result.externalUrl, isNull);
      expect(result.pages, isNull);
      expect(result.isUnavailable, isFalse);
      expect(result.isExternal, isFalse);
      expect(result.isReadableInApp, isTrue);
    });

    test('isUnavailable=true is propagated', () {
      final result = GenericContentMapper.toChapter({
        'id': 'x',
        'title': 'Ch.1',
        'url': '/x/',
        'pages': 10,
        'isUnavailable': true,
      });
      expect(result.isUnavailable, isTrue);
      expect(result.isReadableInApp, isFalse);
    });
  });

  // ─────────────────────────────────────────────────────────────────────────
  // splitTagObjects
  // ─────────────────────────────────────────────────────────────────────────

  group('GenericContentMapper.splitTagObjects', () {
    test('splits mixed types into correct buckets', () {
      final split = GenericContentMapper.splitTagObjects([
        {'id': 1, 'name': 'english', 'type': 'language', 'count': 0},
        {'id': 2, 'name': 'artist-a', 'type': 'artist', 'count': 5},
        {'id': 3, 'name': 'group-b', 'type': 'group', 'count': 2},
        {'id': 4, 'name': 'char-c', 'type': 'character', 'count': 1},
        {'id': 5, 'name': 'parody-d', 'type': 'parody', 'count': 3},
        {'id': 6, 'name': 'romance', 'type': 'tag', 'count': 100},
      ]);

      expect(split.language, 'english');
      expect(split.artists, ['artist-a']);
      expect(split.groups, ['group-b']);
      expect(split.characters, ['char-c']);
      expect(split.parodies, ['parody-d']);
      expect(split.tags, hasLength(6)); // all tag types included in master list
    });

    test('"translated" language is excluded from language list', () {
      final split = GenericContentMapper.splitTagObjects([
        {'id': 1, 'name': 'translated', 'type': 'language', 'count': 0},
      ]);
      // "translated" goes into tags but NOT into languages list
      expect(split.language, '');
      expect(split.tags, hasLength(0)); // 'translated' is skipped entirely
    });

    test('first language wins when multiple languages present', () {
      final split = GenericContentMapper.splitTagObjects([
        {'id': 1, 'name': 'english', 'type': 'language', 'count': 0},
        {'id': 2, 'name': 'translated', 'type': 'language', 'count': 0},
        {'id': 3, 'name': 'chinese', 'type': 'language', 'count': 0},
      ]);
      expect(split.language, 'english');
    });

    test('entries with empty name are skipped', () {
      final split = GenericContentMapper.splitTagObjects([
        {'id': 1, 'name': '', 'type': 'tag', 'count': 5},
        {'id': 2, 'name': 'valid', 'type': 'tag', 'count': 5},
      ]);
      expect(split.tags, hasLength(1));
      expect(split.tags.first.name, 'valid');
    });

    test('unknown type defaults to "tag" bucket', () {
      final split = GenericContentMapper.splitTagObjects([
        {'id': 1, 'name': 'misc-item', 'type': 'unknown-type', 'count': 1},
      ]);
      expect(split.tags, hasLength(1));
      expect(split.tags.first.type, 'unknown-type');
      expect(split.artists, isEmpty);
    });

    test('empty list produces empty split', () {
      final split = GenericContentMapper.splitTagObjects([]);
      expect(split.tags, isEmpty);
      expect(split.artists, isEmpty);
      expect(split.language, '');
    });

    test('Tag objects carry correct id and count', () {
      final split = GenericContentMapper.splitTagObjects([
        {'id': 42, 'name': 'harem', 'type': 'tag', 'count': 1337},
      ]);
      expect(split.tags.first.id, 42);
      expect(split.tags.first.count, 1337);
    });

    test('mixed-case types are normalized to lowercase', () {
      final split = GenericContentMapper.splitTagObjects([
        {'id': 1, 'name': 'alice', 'type': 'Uploader', 'count': 1},
        {'id': 2, 'name': 'bob', 'type': 'ARTIST', 'count': 1},
        {'id': 3, 'name': 'carol', 'type': ' Author ', 'count': 1},
      ]);
      expect(split.tags.map((t) => t.type), ['uploader', 'artist', 'author']);
      expect(split.artists, ['bob']);
    });

    test('uploader tag lands in tags, not artists', () {
      final split = GenericContentMapper.splitTagObjects([
        {'id': 1, 'name': 'alice', 'type': 'uploader', 'count': 1},
      ]);
      expect(split.tags, hasLength(1));
      expect(split.tags.first.type, 'uploader');
      expect(split.artists, isEmpty);
    });

    test('_typedTags List<Tag> branch lowercases type', () {
      final result = GenericContentMapper.toListItem({
        'id': 'x',
        'tags': [const Tag(id: 1, name: 'alice', type: 'Uploader', count: 0)],
      }, sourceId: sourceId);
      expect(result.tags.first.type, 'uploader');
    });

    test('_typedTags mixed Tag entry branch lowercases type', () {
      final result = GenericContentMapper.toListItem({
        'id': 'x',
        'tags': <dynamic>[
          const Tag(id: 1, name: 'alice', type: 'Uploader', count: 0),
          'plain',
        ],
      }, sourceId: sourceId);
      expect(result.tags.first.type, 'uploader');
    });

    test('_typedTags map row type lowercases', () {
      final result = GenericContentMapper.toListItem({
        'id': 'x',
        'tags': [
          {'name': 'bob', 'type': 'ARTIST'},
        ],
      }, sourceId: sourceId);
      expect(result.tags.first.type, 'artist');
    });

    test('_typedTags List<String> control keeps lowercase const type', () {
      final result = GenericContentMapper.toListItem({
        'id': 'x',
        'tags': ['action'],
      }, sourceId: sourceId);
      expect(result.tags.first.type, 'tag');
    });
  });

  // ─────────────────────────────────────────────────────────────────────────
  // Tag resolution priority
  // ─────────────────────────────────────────────────────────────────────────

  group('Tag resolution priority', () {
    test('tagObjects take priority over plain tags list', () {
      final result = GenericContentMapper.toListItem({
        'id': 'x',
        // tagObjects should win
        'tagObjects': [
          {'id': 1, 'name': 'from-tagObjects', 'type': 'tag', 'count': 1},
        ],
        'tags': ['from-tags'],
      }, sourceId: sourceId);
      expect(result.tags.length, 1);
      expect(result.tags.first.name, 'from-tagObjects');
    });

    test('plain List<String> tags used when no tagObjects', () {
      final result = GenericContentMapper.toListItem({
        'id': 'x',
        'tags': ['action', 'drama'],
      }, sourceId: sourceId);
      expect(result.tags.map((t) => t.name), containsAll(['action', 'drama']));
      expect(result.tags.every((t) => t.type == 'tag'), isTrue);
    });
  });

  // ─────────────────────────────────────────────────────────────────────────
  // Title whitespace normalization (all mapping paths, all source types)
  // ─────────────────────────────────────────────────────────────────────────

  group('title whitespace normalization', () {
    const dirty = '  Komik\n   Indo   Chapter 1  ';
    const clean = 'Komik Indo Chapter 1';

    test('scalar title via _str is normalized', () {
      final item = GenericContentMapper.toListItem({
        'id': 'slug',
        'title': dirty,
      }, sourceId: sourceId);
      expect(item.title, clean);
    });

    test('API title map {en: ...} is normalized', () {
      final item = GenericContentMapper.toListItem({
        'id': 'uuid',
        'title': {'en': dirty},
      }, sourceId: sourceId);
      expect(item.title, clean);
    });

    test('altTitles {en: ...} is normalized', () {
      final item = GenericContentMapper.toListItem({
        'id': 'uuid',
        'title': {'ja': '日本語'},
        'altTitles': [
          {'en': dirty},
        ],
      }, sourceId: sourceId);
      expect(item.title, clean);
    });

    test('detail englishTitle and japaneseTitle are normalized', () {
      final detail = GenericContentMapper.toDetail('uuid', {
        'id': 'uuid',
        'title': dirty,
        'englishTitle': dirty,
        'japaneseTitle': '  \n 日本語  \n ',
      }, sourceId: sourceId);
      expect(detail.title, clean);
      expect(detail.englishTitle, clean);
      expect(detail.japaneseTitle, '日本語');
    });

    test('slug-based and real-ID sources normalize identically', () {
      for (final id in [
        'one-piece-chapter-1',
        '1234567',
        'f9c3d6a4-0000-4000-8000-000000000000',
      ]) {
        final item = GenericContentMapper.toListItem({
          'id': id,
          'title': dirty,
        }, sourceId: sourceId);
        expect(item.title, clean, reason: 'id=$id');
        expect(item.id, id); // raw id must never be rewritten
      }
    });
  });

  // ─────────────────────────────────────────────────────────────────────────
  // Taxonomy coexistence (source-declared genre / category / generic tag)
  // ─────────────────────────────────────────────────────────────────────────
  //
  // Sources with separate taxonomies (e.g. hentai4free `/hentai-genre/` vs
  // `/hentai-tag/`) declare genre, category and tag fields independently.
  // One label shared across all three must yield three distinct Tags —
  // collapsing them (or dropping category) breaks tagQueryMapping routing.

  group('taxonomy coexistence (genre / category / tag)', () {
    test('shared label across genre, category and tag stays distinct', () {
      final result = GenericContentMapper.toListItem({
        'id': 'x',
        'genres': ['Action'],
        'categories': ['Action'],
        'tags': ['Action'],
      }, sourceId: sourceId);

      expect(result.tags, hasLength(3));
      final byType = <String, List<Tag>>{};
      for (final tag in result.tags) {
        byType.putIfAbsent(tag.type, () => []).add(tag);
      }
      expect(byType.keys, containsAll(['genre', 'category', 'tag']));
      for (final type in ['genre', 'category', 'tag']) {
        expect(byType[type]!.map((t) => t.name), [
          'Action',
        ], reason: 'type=$type must keep the shared label');
      }
    });

    test('singular genre/category aliases are distinct taxonomies too', () {
      final result = GenericContentMapper.toListItem({
        'id': 'x',
        'genre': 'Action',
        'category': 'Action',
        'tag': 'Action',
      }, sourceId: sourceId);

      expect(result.tags.map((t) => t.type), ['tag', 'genre', 'category']);
    });

    test('resolved Tag values keep slug/url navigation identity per type', () {
      const genreTag = Tag(
        id: 11,
        name: 'Action',
        type: 'genre',
        count: 42,
        slug: 'action',
        url: '/genre/action/',
      );
      const categoryTag = Tag(
        id: 22,
        name: 'Action',
        type: 'category',
        count: 7,
        slug: 'action',
        url: '/category/action/',
      );
      const plainTag = Tag(
        id: 33,
        name: 'Action',
        type: 'tag',
        count: 99,
        slug: 'action',
        url: '/tag/action/',
      );

      final result = GenericContentMapper.toListItem({
        'id': 'x',
        'genres': [genreTag],
        'categories': [categoryTag],
        'tags': [plainTag],
      }, sourceId: sourceId);

      expect(result.tags, hasLength(3));
      final genre = result.tags.singleWhere((t) => t.type == 'genre');
      final category = result.tags.singleWhere((t) => t.type == 'category');
      final tag = result.tags.singleWhere((t) => t.type == 'tag');
      expect(genre.url, '/genre/action/');
      expect(genre.slug, 'action');
      expect(genre.id, 11);
      expect(category.url, '/category/action/');
      expect(category.slug, 'action');
      expect(category.id, 22);
      expect(tag.url, '/tag/action/');
      expect(tag.slug, 'action');
      expect(tag.id, 33);
    });

    test('tag-row maps keep navigation identity under their own type', () {
      final result = GenericContentMapper.toListItem({
        'id': 'x',
        'genres': [
          {
            'id': 5,
            'name': 'Action',
            'type': 'genre',
            'slug': 'action',
            'url': '/genre/action/',
            'count': 3,
          },
        ],
      }, sourceId: sourceId);

      expect(result.tags, hasLength(1));
      expect(result.tags.single.type, 'genre');
      expect(result.tags.single.url, '/genre/action/');
      expect(result.tags.single.slug, 'action');
    });

    test('toDetail injects studio field as studio tags (string and list)', () {
      final single = GenericContentMapper.toDetail('x', {
        'title': 'T',
        'studio': 'Studio A',
      }, sourceId: sourceId);
      expect(single.tags.where((t) => t.type == 'studio').map((t) => t.name), [
        'Studio A',
      ]);

      final multi = GenericContentMapper.toDetail('x', {
        'title': 'T',
        'studio': ['Studio A', 'Studio B'],
      }, sourceId: sourceId);
      expect(multi.tags.where((t) => t.type == 'studio').map((t) => t.name), [
        'Studio A',
        'Studio B',
      ]);
    });

    test('duration field maps on list and detail, formatted', () {
      final list = GenericContentMapper.toListItem({
        'id': 'x',
        'title': 'T',
        'duration': '01:02:15',
      }, sourceId: sourceId);
      expect(list.duration, '1:02:15');

      final detail = GenericContentMapper.toDetail('x', {
        'title': 'T',
        'duration': 754,
      }, sourceId: sourceId);
      expect(detail.duration, '12:34');

      final absent = GenericContentMapper.toDetail('x', {
        'title': 'T',
      }, sourceId: sourceId);
      expect(absent.duration, isNull);
    });

    test('toDetail keeps the three taxonomies distinct', () {
      final result = GenericContentMapper.toDetail('x', {
        'title': 'T',
        'genres': ['Action'],
        'categories': ['Action'],
        'tags': ['Action'],
      }, sourceId: sourceId);

      final taxonomy = result.tags
          .where((t) => ['genre', 'category', 'tag'].contains(t.type))
          .toList();
      expect(taxonomy, hasLength(3));
      expect(taxonomy.map((t) => t.type).toSet(), {'genre', 'category', 'tag'});
    });

    // Regression: materialized Tag objects in rebuilt field maps must keep
    // their display names — never the literal "Instance of 'Tag'".
    test('List<Tag> artists map to exact names, empties dropped', () {
      final result = GenericContentMapper.toListItem({
        'id': 'x',
        'title': 'T',
        'artists': [
          Tag(
            id: 7,
            name: 'Big Breasts',
            type: 'artist',
            count: 3,
            slug: 'big-breasts',
          ),
          Tag(id: 0, name: '  ', type: 'artist', count: 0),
          {'name': 'Map Artist'},
        ],
      }, sourceId: sourceId);

      expect(result.artists, ['Big Breasts', 'Map Artist']);
      expect(result.artists.join(','), isNot(contains('Instance of')));
    });

    test('List<Tag> tagObjects keep exact names and slugs', () {
      final result = GenericContentMapper.toDetail('x', {
        'title': 'T',
        'tagObjects': [
          Tag(
            id: 55,
            name: 'Big Breasts',
            type: 'genre',
            count: 55,
            slug: 'big-breasts',
          ),
          Tag(
            id: 9,
            name: 'Some Artist',
            type: 'artist',
            count: 1,
            slug: 'some-artist',
          ),
          {'name': 'Map Tag', 'type': 'tag', 'slug': 'map-tag'},
        ],
      }, sourceId: sourceId);

      final genre = result.tags.singleWhere((t) => t.type == 'genre');
      expect(genre.name, 'Big Breasts');
      expect(genre.slug, 'big-breasts');
      expect(result.artists, ['Some Artist']);
      expect(result.tags.map((t) => t.name), contains('Map Tag'));
      expect(
        result.tags.map((t) => t.name).join(','),
        isNot(contains('Instance of')),
      );
    });

    test('typed tag-row map with Tag-valued name keeps the real name', () {
      final result = GenericContentMapper.toDetail('x', {
        'title': 'T',
        'genres': [
          {
            'name': Tag(id: 0, name: 'Real Genre', type: 'genre', count: 0),
            'slug': 'real-genre',
          },
        ],
      }, sourceId: sourceId);

      final genre = result.tags.singleWhere((t) => t.type == 'genre');
      expect(genre.name, 'Real Genre');
      expect(genre.slug, 'real-genre');
    });

    test('scalar author/uploader/publisher accept Tag and name maps', () {
      final result = GenericContentMapper.toDetail('x', {
        'title': 'T',
        'author': Tag(id: 0, name: 'Some Author', type: 'author', count: 0),
        'uploader': {'name': 'Up Loader'},
        'publisher': Tag(
          id: 0,
          name: 'Some Publisher',
          type: 'publisher',
          count: 0,
        ),
      }, sourceId: sourceId);

      String nameOf(String type) =>
          result.tags.singleWhere((t) => t.type == type).name;
      expect(nameOf('author'), 'Some Author');
      expect(nameOf('uploader'), 'Up Loader');
      expect(nameOf('publisher'), 'Some Publisher');
    });
  });
}
