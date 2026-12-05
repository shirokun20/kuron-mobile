// Reference tests for native-source-engine tasks 2.1/2.5 content taxonomy.
//
// Covers Home/Search cards and Detail for Nicomanga (Generic HTML,
// nicomanga-config.json 1.3.5) and MangaDex (Generic REST,
// mangadex-config.json 1.1.14): mixed genre/category/tag/language/creator
// kinds, same label across kinds, absent category, and source key mapping.
//
// These tests pin CURRENT Dart behavior in
// [GenericContentMapper]/[Content]/[Tag]. Tests marked GAP document where
// current behavior diverges from the native-source-engine design section
// "Content classification across cards and detail". They intentionally assert
// the current output: fixing the production behavior is owned by later
// migration tasks, not this reference file. No HTTP, no Dio, pure Dart.
library;

import 'dart:convert';
import 'dart:io';

import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/src/mappers/generic_content_mapper.dart';
import 'package:test/test.dart';

/// Field map shaped like the Nicomanga scraper detail extraction
/// (meta author multi, meta artist multi, Genres regex strings,
/// no category/language blocks).
Map<String, dynamic> nicomangaDetailFields() => {
  'id': '/manga1234/synthetic-taxonomy-case.html',
  'title': 'Synthetic Taxonomy Case',
  'coverUrl': 'https://s4.ihlv1.xyz/images4/20260302/taxonomy_cover.jpg',
  'author': ['Hanse', 'Jungeon Studio'],
  'tags': ['Action', 'Drama', 'Action'],
  'artist': ['Jungeon'],
  'status': 'Ongoing',
};

/// Tags shaped like the MangaDex REST detail output AFTER
/// `_applyConfiguredTagRelations` (generic_rest_adapter.dart): one [Tag] per
/// relationship, numeric id via `int.tryParse(relId) ?? 0`, raw source id
/// kept in `slug`. Same display label on two rows with different UUIDs.
List<Tag> mangadexDetailTags() => const [
  Tag(
    id: 0,
    name: 'Hanse',
    type: 'author',
    count: 0,
    slug: '12345678-1234-1234-1234-123456789012',
  ),
  Tag(
    id: 0,
    name: 'Jungeon',
    type: 'artist',
    count: 0,
    slug: '87654321-4321-4321-4321-210987654321',
  ),
  Tag(
    id: 0,
    name: 'Action',
    type: 'tag',
    count: 0,
    slug: 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee',
  ),
];

void main() {
  group('nicomanga taxonomy reference (HTML, 1.3.5)', () {
    test('artist role resolves; author keeps first multi value only', () {
      // `_str(fields, 'author')` takes the first list entry while artists go
      // through `_strListAny`, so co-authors are dropped but artists survive.
      final detail = GenericContentMapper.toDetail(
        'manga1234',
        nicomangaDetailFields(),
        sourceId: 'nicomanga',
      );
      expect(detail.tags.where((t) => t.type == 'author').map((t) => t.name), [
        'Hanse',
      ]);
      expect(detail.tags.where((t) => t.type == 'artist').map((t) => t.name), [
        'Jungeon',
      ]);
      expect(detail.artists, ['Jungeon']);
    });

    test(
      'GAP: genre strings arrive as untyped tag kind without source key',
      () {
        // Design wants kind `genre` plus the original source identifier and a
        // navigation target. The mapper only sees plain strings here, so every
        // genre becomes type `tag` with id 0 and no slug/url to navigate by.
        final detail = GenericContentMapper.toDetail(
          'manga1234',
          nicomangaDetailFields(),
          sourceId: 'nicomanga',
        );
        final genres = detail.tags.where((t) => t.type == 'tag').toList();
        expect(genres.map((t) => t.name), ['Action', 'Drama', 'Action']);
        for (final t in genres) {
          expect(t.id, 0, reason: 'no source key for ${t.name}');
          expect(t.slug, isNull);
          expect(t.url, isEmpty);
        }
        expect(detail.tags.any((t) => t.type == 'genre'), isFalse);
      },
    );

    test('GAP: absent category surfaces invented doujinshi fallback', () {
      // The fixture has no category block. Design 2.5 forbids fabricating a
      // category; `Content.category` currently returns 'doujinshi'.
      final detail = GenericContentMapper.toDetail(
        'manga1234',
        nicomangaDetailFields(),
        sourceId: 'nicomanga',
      );
      expect(detail.getTagsByType('category'), isEmpty);
      expect(detail.category, 'doujinshi');
    });

    test('GAP: absent language surfaces invented unknown fallback', () {
      // Design wants no usable value to stay explicitly unclassified, but
      // _resolveLanguage falls back to 'unknown' when the source supplies
      // no language (nicomanga has no language block at all).
      final detail = GenericContentMapper.toDetail(
        'manga1234',
        nicomangaDetailFields(),
        sourceId: 'nicomanga',
      );
      expect(detail.language, 'unknown');
    });

    test('card and detail agree on shared classifications', () {
      // toListItem carries only the shared genre strings; toDetail appends
      // author/artist entries. Shared entries must match in kind and order.
      final card = GenericContentMapper.toListItem(
        nicomangaDetailFields(),
        sourceId: 'nicomanga',
      );
      final detail = GenericContentMapper.toDetail(
        'manga1234',
        nicomangaDetailFields(),
        sourceId: 'nicomanga',
      );
      expect(
        card.tags.map((t) => '${t.type}:${t.name}'),
        detail.tags
            .where((t) => t.type == 'tag')
            .map((t) => '${t.type}:${t.name}'),
      );
      expect(card.artists, detail.artists);
    });
  });

  group('mangadex taxonomy reference (REST, 1.1.14)', () {
    test('same label across kinds stays distinct with source identity', () {
      // Entity equality includes `type`, so a genre-kind and tag-kind row
      // sharing a label never collapse at the mapper seam.
      final split = GenericContentMapper.splitTagObjects([
        {'id': 7, 'name': 'Action', 'type': 'genre', 'count': 0},
        {'id': 9, 'name': 'Action', 'type': 'tag', 'count': 0},
      ]);
      expect(split.tags.map((t) => '${t.type}:${t.id}'), ['genre:7', 'tag:9']);
    });

    test('GAP: UUID source keys fit neither id channel; slug carries them', () {
      // `_applyConfiguredTagRelations` maps MangaDex UUIDs to
      // `Tag(id: int.tryParse(relId) ?? 0, slug: relId)`, so every UUID
      // becomes numeric id 0 and only `slug` keeps the source identity.
      // The mapper seam below passes both through untouched.
      final detail = GenericContentMapper.toDetail(
        '11111111-2222-3333-4444-555555555555',
        {
          'id': '11111111-2222-3333-4444-555555555555',
          'title': 'Synthetic Taxonomy Case',
          'tags': mangadexDetailTags(),
          'originalLanguage': 'ja',
          'availableTranslatedLanguages': ['en'],
        },
        sourceId: 'mangadex',
      );
      for (final t in detail.tags.where(
        (t) => t.type == 'author' || t.type == 'artist' || t.type == 'tag',
      )) {
        expect(t.id, 0, reason: 'UUID key lost for ${t.type}:${t.name}');
        expect(t.slug, isNotNull, reason: 'slug keeps UUID for ${t.name}');
      }
      // Detail-injected derived tags carry no source key at all.
      for (final t in detail.tags.where(
        (t) => t.type != 'author' && t.type != 'artist' && t.type != 'tag',
      )) {
        expect(t.slug, isNull, reason: 'derived tag has no key: ${t.name}');
      }
    });

    test('GAP: same (type, name) rows collapse before the mapper seam', () {
      // The adapter `exists` check in `_applyConfiguredTagRelations` dedupes
      // on (type, name), so a second `Action` UUID never reaches the mapper.
      // Only one Action row survives in the adapter-shaped input below.
      final detail = GenericContentMapper.toDetail(
        '11111111-2222-3333-4444-555555555555',
        {
          'id': '11111111-2222-3333-4444-555555555555',
          'title': 'Synthetic Taxonomy Case',
          'tags': mangadexDetailTags(),
        },
        sourceId: 'mangadex',
      );
      expect(detail.tags.where((t) => t.name == 'Action'), hasLength(1));
    });

    test('GAP: names-only list extraction drops source identity', () {
      // The mangadex list `tags` selector keeps display names only
      // ($.attributes.tags[*].attributes.name.en), so list cards cannot carry
      // the group/id needed for typed navigation.
      final card = GenericContentMapper.toListItem({
        'id': '11111111-2222-3333-4444-555555555555',
        'title': 'Synthetic Taxonomy Case',
        'tags': ['Action', 'Drama'],
        'originalLanguage': 'ja',
      }, sourceId: 'mangadex');
      final actions = card.tags.where((t) => t.name == 'Action').toList();
      expect(actions, hasLength(1));
      expect(actions.single.id, 0);
    });

    test('language resolves from explicit fields, roles stay separate', () {
      final detail = GenericContentMapper.toDetail(
        '11111111-2222-3333-4444-555555555555',
        {
          'id': '11111111-2222-3333-4444-555555555555',
          'title': 'Synthetic Taxonomy Case',
          'tags': mangadexDetailTags(),
          'originalLanguage': 'ja',
          'availableTranslatedLanguages': ['en'],
        },
        sourceId: 'mangadex',
      );
      expect(detail.language, 'ja');
      expect(
        detail.tags
            .where((t) => t.type == 'available_language')
            .map((t) => t.name),
        ['en'],
      );
      expect(detail.tags.where((t) => t.type == 'author').map((t) => t.name), [
        'Hanse',
      ]);
      // The artist UUID lives on the typed tag (slug), not the artists
      // list, because List<Tag> passthrough leaves TagSplit.artists empty
      // and fields carry no separate artists key.
      expect(detail.artists, isEmpty);
      expect(
        detail.tags
            .where((t) => t.type == 'artist')
            .map((t) => '${t.name}:${t.slug}'),
        ['Jungeon:87654321-4321-4321-4321-210987654321'],
      );
    });
  });

  group('taxonomy fixtures are present and shaped as documented', () {
    test('nicomanga detail fixture has no category/language blocks', () {
      final html = File(
        'test/fixtures/native_source_engine/nicomanga_detail_taxonomy.html',
      ).readAsStringSync();
      expect(html, contains('Genres: Action, Drama, Action'));
      expect(html, isNot(contains('Category:')));
      expect(html, isNot(contains('itemprop="language"')));
    });

    test('mangadex detail fixture carries colliding labels and UUIDs', () {
      final payload = jsonDecode(
        File('test/fixtures/native_source_engine/mangadex_detail_taxonomy.json')
            .readAsStringSync(),
      ) as Map<String, dynamic>;
      final data = payload['data'] as Map<String, dynamic>;
      final attrs = data['attributes'] as Map<String, dynamic>;
      final tags = (attrs['tags'] as List).cast<Map<String, dynamic>>();
      expect(
        tags.map((t) => (t['attributes'] as Map)['name']['en']),
        containsAll(['Action', 'Drama']),
      );
      expect(
        tags.map((t) => t['id']).toSet(),
        hasLength(3),
        reason: 'same label Action must keep distinct source ids',
      );
    });
  });
}
