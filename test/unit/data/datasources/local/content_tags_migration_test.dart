import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:logger/logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/data/datasources/local/database_helper.dart';
import 'package:nhasixapp/data/datasources/local/local_data_source.dart';
import 'package:nhasixapp/domain/entities/content_tag.dart';
import 'package:sqflite/sqflite.dart';

class _MockDatabase extends Mock implements Database {}

class _MockBatch extends Mock implements Batch {}

class _MockDatabaseHelper extends Mock implements DatabaseHelper {}

void main() {
  setUpAll(() {
    if (!GetIt.instance.isRegistered<Logger>()) {
      GetIt.instance.registerSingleton<Logger>(Logger());
    }
  });

  group('content_tags v18 migration and identity', () {
    test(
      'DatabaseHelper v17->v18 upgrade preserves old records and adds type+source_key primary key',
      () async {
        final db = _MockDatabase();
        final batch = _MockBatch();
        final executedSql = <String>[];
        when(() => db.rawQuery(any())).thenAnswer((_) async => [
              {'name': 'id'},
              {'name': 'source_id'},
            ]);
        when(() => db.batch()).thenReturn(batch);
        when(() => batch.commit(noResult: true)).thenAnswer((_) async => []);
        when(() => db.execute(any())).thenAnswer((invocation) async {
          executedSql.add(invocation.positionalArguments.first as String);
        });

        await DatabaseHelper.instance.upgradeForTest(db, 17, 18);

        expect(
          executedSql.any(
            (sql) =>
                sql.contains('CREATE TABLE content_tags_v18') &&
                sql.contains('source_key TEXT NOT NULL DEFAULT') &&
                sql.contains(
                  'PRIMARY KEY (content_id, source_id, type, name, source_key)',
                ),
          ),
          isTrue,
        );
        expect(
          executedSql.any(
            (sql) =>
                sql.contains('INSERT OR IGNORE INTO content_tags_v18') &&
                sql.contains('FROM content_tags'),
          ),
          isTrue,
        );
        expect(executedSql, contains('DROP TABLE content_tags'));
        expect(
          executedSql,
          contains('ALTER TABLE content_tags_v18 RENAME TO content_tags'),
        );
      },
    );

    test(
      'ContentTag.seedsFromContent keeps same-label cross-kind and cross-sourceKey rows distinct',
      () {
        final content = Content(
          id: 'm1',
          sourceId: 'mangadex',
          title: 'Test',
          coverUrl: '',
          tags: const [
            Tag(
              id: 0,
              name: 'Action',
              type: 'genre',
              count: 0,
              sourceKey: 'aaaa-1111',
            ),
            Tag(
              id: 0,
              name: 'Action',
              type: 'tag',
              count: 0,
              sourceKey: 'ffff-2222',
            ),
            Tag(
              id: 0,
              name: 'Action',
              type: 'tag',
              count: 0,
              sourceKey: 'ffff-3333',
            ),
            Tag(
              id: 0,
              name: 'Action',
              type: 'tag',
              count: 0,
              sourceKey: 'ffff-3333',
            ),
          ],
          artists: const [],
          characters: const [],
          parodies: const [],
          groups: const [],
          language: '',
          pageCount: 0,
          imageUrls: const [],
          uploadDate: DateTime(2026),
          preserveAbsentMetadata: true,
        );

        final seeds = ContentTag.seedsFromContent(
          content: content,
          contentId: 'm1',
          sourceId: 'mangadex',
          origin: 'favorite',
        );

        expect(seeds, hasLength(3));
        expect(seeds[0].type, 'genre');
        expect(seeds[0].sourceKey, 'aaaa-1111');
        expect(seeds[1].type, 'tag');
        expect(seeds[1].sourceKey, 'ffff-2222');
        expect(seeds[2].type, 'tag');
        expect(seeds[2].sourceKey, 'ffff-3333');
      },
    );

    test('LocalDataSource.saveContentTags persists source_key column', () async {
      final db = _MockDatabase();
      final batch = _MockBatch();
      final helper = _MockDatabaseHelper();
      when(() => helper.database).thenAnswer((_) async => db);
      when(() => db.batch()).thenReturn(batch);
      when(() => batch.commit(noResult: true)).thenAnswer((_) async => []);

      final inserted = <Map<String, Object?>>[];
      when(
        () => batch.insert(
          'content_tags',
          any(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        ),
      ).thenAnswer((invocation) {
        inserted.add(invocation.positionalArguments[1] as Map<String, Object?>);
      });

      final local = LocalDataSource(helper);
      await local.saveContentTags(const [
        ContentTag(
          contentId: 'm1',
          sourceId: 'mangadex',
          name: 'action',
          type: 'genre',
          origin: 'favorite',
          sourceKey: 'aaaa-1111',
        ),
        ContentTag(
          contentId: 'm1',
          sourceId: 'mangadex',
          name: 'action',
          type: 'tag',
          origin: 'favorite',
          sourceKey: 'ffff-2222',
        ),
      ]);

      expect(inserted, hasLength(2));
      expect(inserted[0]['source_key'], 'aaaa-1111');
      expect(inserted[0]['type'], 'genre');
      expect(inserted[1]['source_key'], 'ffff-2222');
      expect(inserted[1]['type'], 'tag');
    });
  });
}
