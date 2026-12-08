import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:logger/logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/data/datasources/local/database_helper.dart';
import 'package:nhasixapp/data/datasources/local/local_data_source.dart';
import 'package:nhasixapp/data/repositories/user_data_repository_impl.dart';
import 'package:nhasixapp/domain/entities/watch_progress.dart';
import 'package:sqflite/sqflite.dart';

class _MockDatabaseHelper extends Mock implements DatabaseHelper {}

class _MockDatabase extends Mock implements Database {}

class _MockTransaction extends Mock implements Transaction {}

/// Minimal in-memory `watch_history` table harness implementing the subset of
/// sqflite [Database] / [Transaction] calls used by [LocalDataSource].
class _InMemoryWatchDb {
  final Map<String, Map<String, Object?>> rows =
      <String, Map<String, Object?>>{};
  final List<String> executedSql = <String>[];
  bool throwOnNextOp = false;

  String _key(String sourceId, String contentId, String chapterId) =>
      '$sourceId\u0000$contentId\u0000$chapterId';

  void attachTo(_MockDatabase db, _MockTransaction txn) {
    when(() => db.transaction<void>(any())).thenAnswer((inv) async {
      if (throwOnNextOp) throw StateError('simulated DB failure');
      final action =
          inv.positionalArguments[0] as Future<void> Function(Transaction);
      return action(txn);
    });

    Future<List<Map<String, Object?>>> handleQuery(Invocation inv) async {
      if (throwOnNextOp) throw StateError('simulated DB failure');
      final table = inv.positionalArguments[0] as String;
      if (table != 'watch_history') return <Map<String, Object?>>[];
      final where = inv.namedArguments[#where] as String?;
      final whereArgs = inv.namedArguments[#whereArgs] as List<Object?>?;
      final orderBy = inv.namedArguments[#orderBy] as String?;
      final limit = inv.namedArguments[#limit] as int?;
      final offset = inv.namedArguments[#offset] as int? ?? 0;

      var matched = rows.values.toList();
      if (where == 'source_id = ? AND content_id = ? AND chapter_id = ?' &&
          whereArgs != null) {
        matched = matched
            .where((r) =>
                r['source_id'] == whereArgs[0] &&
                r['content_id'] == whereArgs[1] &&
                r['chapter_id'] == whereArgs[2])
            .toList();
      } else if (where == 'source_id = ? AND content_id = ?' &&
          whereArgs != null) {
        matched = matched
            .where((r) =>
                r['source_id'] == whereArgs[0] &&
                r['content_id'] == whereArgs[1])
            .toList();
      }

      if (orderBy != null && orderBy.contains('last_viewed DESC')) {
        matched.sort(_compareWatchRows);
      }

      final sliced = matched.skip(offset);
      return (limit != null ? sliced.take(limit) : sliced)
          .map((e) => Map<String, Object?>.from(e))
          .toList();
    }

    Future<int> handleInsert(Invocation inv) async {
      if (throwOnNextOp) throw StateError('simulated DB failure');
      final table = inv.positionalArguments[0] as String;
      final values =
          Map<String, Object?>.from(inv.positionalArguments[1] as Map);
      if (table == 'watch_history') {
        final key = _key(
          values['source_id'] as String,
          values['content_id'] as String,
          values['chapter_id'] as String,
        );
        rows[key] = values;
      }
      return 1;
    }

    Future<int> handleDelete(Invocation inv) async {
      if (throwOnNextOp) throw StateError('simulated DB failure');
      final table = inv.positionalArguments[0] as String;
      if (table != 'watch_history') return 0;
      final where = inv.namedArguments[#where] as String?;
      final whereArgs = inv.namedArguments[#whereArgs] as List<Object?>?;
      if (where == null) {
        final count = rows.length;
        rows.clear();
        return count;
      }
      if (where == 'source_id = ? AND content_id = ?' && whereArgs != null) {
        final before = rows.length;
        rows.removeWhere((_, r) =>
            r['source_id'] == whereArgs[0] && r['content_id'] == whereArgs[1]);
        return before - rows.length;
      }
      return 0;
    }

    for (final target in <DatabaseExecutor>[db, txn]) {
      when(
        () => target.query(
          any(),
          columns: any(named: 'columns'),
          where: any(named: 'where'),
          whereArgs: any(named: 'whereArgs'),
          orderBy: any(named: 'orderBy'),
          limit: any(named: 'limit'),
          offset: any(named: 'offset'),
        ),
      ).thenAnswer(handleQuery);

      when(
        () => target.insert(
          any(),
          any(),
          conflictAlgorithm: any(named: 'conflictAlgorithm'),
        ),
      ).thenAnswer(handleInsert);

      when(
        () => target.delete(
          any(),
          where: any(named: 'where'),
          whereArgs: any(named: 'whereArgs'),
        ),
      ).thenAnswer(handleDelete);
    }

    when(() => db.rawQuery(any(), any())).thenAnswer((inv) async {
      if (throwOnNextOp) throw StateError('simulated DB failure');
      final sql = inv.positionalArguments[0] as String;
      final args = inv.positionalArguments[1] as List<Object?>? ?? const [];
      if (sql.contains('COUNT(*)')) {
        return <Map<String, Object?>>[
          <String, Object?>{'count': rows.length},
        ];
      }
      if (sql.contains('latest_per_series')) {
        String? sourceFilter;
        int limit;
        int offset;
        if (sql.contains('WHERE source_id = ?')) {
          sourceFilter = args[0] as String;
          limit = args[1] as int;
          offset = args[2] as int;
        } else {
          limit = args[0] as int;
          offset = args[1] as int;
        }
        final inProgressOnly =
            sql.contains('position_ms > 0 AND is_completed = 0');

        final bySeries = <String, List<Map<String, Object?>>>{};
        for (final r in rows.values) {
          if (sourceFilter != null && r['source_id'] != sourceFilter) continue;
          final seriesKey = '${r['source_id']}\u0000${r['content_id']}';
          (bySeries[seriesKey] ??= <Map<String, Object?>>[]).add(r);
        }

        final latestPerSeries = <Map<String, Object?>>[];
        for (final eps in bySeries.values) {
          eps.sort(_compareWatchRows);
          final latest = eps.first;
          if (inProgressOnly) {
            final pos = (latest['position_ms'] as num?)?.toInt() ?? 0;
            final completed = (latest['is_completed'] as num?)?.toInt() ?? 0;
            if (pos <= 0 || completed != 0) continue;
          }
          latestPerSeries.add(Map<String, Object?>.from(latest));
        }

        latestPerSeries.sort(_compareWatchRows);
        return latestPerSeries.skip(offset).take(limit).toList();
      }
      return <Map<String, Object?>>[];
    });
  }

  static int _compareWatchRows(Map<String, Object?> a, Map<String, Object?> b) {
    final lv =
        ((b['last_viewed'] as num?)?.toInt() ?? 0)
            .compareTo((a['last_viewed'] as num?)?.toInt() ?? 0);
    if (lv != 0) return lv;
    final src = (a['source_id'] as String).compareTo(b['source_id'] as String);
    if (src != 0) return src;
    final cid = (a['content_id'] as String).compareTo(b['content_id'] as String);
    if (cid != 0) return cid;
    return (a['chapter_id'] as String).compareTo(b['chapter_id'] as String);
  }
}

void main() {
  late _MockDatabaseHelper mockHelper;
  late _MockDatabase mockDb;
  late _MockTransaction mockTxn;
  late _InMemoryWatchDb harness;
  late UserDataRepositoryImpl repository;

  setUpAll(() {
    if (!GetIt.instance.isRegistered<Logger>()) {
      GetIt.instance.registerSingleton<Logger>(Logger(level: Level.off));
    }
  });

  setUp(() {
    mockHelper = _MockDatabaseHelper();
    mockDb = _MockDatabase();
    mockTxn = _MockTransaction();
    harness = _InMemoryWatchDb()..attachTo(mockDb, mockTxn);
    when(() => mockHelper.database).thenAnswer((_) async => mockDb);

    repository = UserDataRepositoryImpl(
      localDataSource: LocalDataSource(mockHelper),
      logger: Logger(level: Level.off),
    );
  });

  group('DB v18 DDL & migration', () {
    test('applyV18Migration creates watch_history, indexes, and favorites.media_kind', () async {
      final db = _MockDatabase();
      final executed = <String>[];
      when(() => db.execute(any())).thenAnswer((inv) async {
        executed.add(inv.positionalArguments[0] as String);
      });
      when(() => db.rawQuery('PRAGMA table_info(favorites)')).thenAnswer(
        (_) async => <Map<String, Object?>>[
          <String, Object?>{'name': 'id'},
          <String, Object?>{'name': 'source_id'},
        ],
      );

      await DatabaseHelper.applyV18Migration(db);

      expect(executed.any((s) => s.contains('CREATE TABLE IF NOT EXISTS watch_history')), isTrue);
      expect(executed.any((s) => s.contains('idx_watch_history_series_latest')), isTrue);
      expect(executed.any((s) => s.contains('idx_watch_history_latest')), isTrue);
      expect(executed.any((s) => s.contains("ALTER TABLE favorites ADD COLUMN media_kind TEXT NULL CHECK(media_kind IN ('reading', 'video'))")), isTrue);
      expect(executed.any((s) => s.contains('idx_favorites_media_kind_added_at')), isTrue);
    });
  });

  group('UserDataRepositoryImpl watch_history', () {
    test('separates colliding contentId/chapterId across different sources', () async {
      final t = DateTime.fromMillisecondsSinceEpoch(100000);
      await repository.saveWatchProgress(WatchProgress(
        sourceId: 'lk21',
        contentId: '123',
        chapterId: 'ep-1',
        positionMs: 10000,
        durationMs: 60000,
        lastViewed: t,
      ));
      await repository.saveWatchProgress(WatchProgress(
        sourceId: 'otakudesu',
        contentId: '123',
        chapterId: 'ep-1',
        positionMs: 25000,
        durationMs: 90000,
        lastViewed: t,
      ));

      final a = await repository.getWatchProgress('lk21', '123', 'ep-1');
      final b = await repository.getWatchProgress('otakudesu', '123', 'ep-1');
      expect(a?.positionMs, 10000);
      expect(b?.positionMs, 25000);
    });

    test('accepts backward seek with newer timestamp and ignores older snapshot', () async {
      await repository.saveWatchProgress(WatchProgress(
        sourceId: 'lk21',
        contentId: 's1',
        chapterId: 'ep-1',
        positionMs: 50000,
        durationMs: 100000,
        lastViewed: DateTime.fromMillisecondsSinceEpoch(2000),
      ));

      // Seek backwards at newer timestamp -> accepted
      await repository.saveWatchProgress(WatchProgress(
        sourceId: 'lk21',
        contentId: 's1',
        chapterId: 'ep-1',
        positionMs: 15000,
        durationMs: 100000,
        lastViewed: DateTime.fromMillisecondsSinceEpoch(3000),
      ));
      expect(
        (await repository.getWatchProgress('lk21', 's1', 'ep-1'))?.positionMs,
        15000,
      );

      // Older stale snapshot -> ignored
      await repository.saveWatchProgress(WatchProgress(
        sourceId: 'lk21',
        contentId: 's1',
        chapterId: 'ep-1',
        positionMs: 99000,
        durationMs: 100000,
        lastViewed: DateTime.fromMillisecondsSinceEpoch(1000),
      ));
      expect(
        (await repository.getWatchProgress('lk21', 's1', 'ep-1'))?.positionMs,
        15000,
      );
    });

    test('normalizes unknown/non-positive duration to null', () async {
      await repository.saveWatchProgress(WatchProgress(
        sourceId: 'hanime',
        contentId: 'vid-1',
        chapterId: 'vid-1',
        positionMs: 734000,
        durationMs: 0,
        lastViewed: DateTime.fromMillisecondsSinceEpoch(5000),
      ));

      final loaded = await repository.getWatchProgress('hanime', 'vid-1', 'vid-1');
      expect(loaded?.durationMs, isNull);
      expect(loaded?.positionMs, 734000);
    });

    test('getWatchHistory groups latest episode per series then filters inProgress', () async {
      // Series A: ep-1 in progress (older), ep-2 completed (newer) -> excluded from rail
      await repository.saveWatchProgress(WatchProgress(
        sourceId: 'lk21',
        contentId: 'series-a',
        chapterId: 'ep-1',
        positionMs: 12000,
        durationMs: 60000,
        lastViewed: DateTime.fromMillisecondsSinceEpoch(1000),
        isCompleted: false,
      ));
      await repository.saveWatchProgress(WatchProgress(
        sourceId: 'lk21',
        contentId: 'series-a',
        chapterId: 'ep-2',
        positionMs: 60000,
        durationMs: 60000,
        lastViewed: DateTime.fromMillisecondsSinceEpoch(2000),
        isCompleted: true,
      ));

      // Series B: ep-1 in progress -> included in rail
      await repository.saveWatchProgress(WatchProgress(
        sourceId: 'lk21',
        contentId: 'series-b',
        chapterId: 'ep-1',
        positionMs: 30000,
        durationMs: 60000,
        lastViewed: DateTime.fromMillisecondsSinceEpoch(1500),
        isCompleted: false,
      ));

      final allSeries = await repository.getWatchHistory();
      expect(allSeries.length, 2);
      expect(allSeries.first.contentId, 'series-a');
      expect(allSeries.first.chapterId, 'ep-2');

      final rail = await repository.getWatchHistory(inProgressSeriesOnly: true);
      expect(rail.length, 1);
      expect(rail.single.contentId, 'series-b');

      // Export returns all 3 episode rows without grouping
      final exported = await repository.getWatchProgressForExport(page: 1, limit: 50);
      expect(exported.length, 3);
    });

    test('removeWatchHistory and clearWatchHistory scope deletions cleanly', () async {
      await repository.saveWatchProgress(WatchProgress(
        sourceId: 'lk21',
        contentId: 's1',
        chapterId: 'ep-1',
        positionMs: 1000,
        lastViewed: DateTime.fromMillisecondsSinceEpoch(1000),
      ));
      await repository.saveWatchProgress(WatchProgress(
        sourceId: 'otakudesu',
        contentId: 's1',
        chapterId: 'ep-1',
        positionMs: 1000,
        lastViewed: DateTime.fromMillisecondsSinceEpoch(1000),
      ));

      await repository.removeWatchHistory('lk21', 's1');
      expect(await repository.getWatchProgress('lk21', 's1', 'ep-1'), isNull);
      expect(await repository.getWatchProgress('otakudesu', 's1', 'ep-1'), isNotNull);

      await repository.clearWatchHistory();
      expect(await repository.getWatchHistoryCount(), 0);
    });

    test('propagates DB failures to caller', () async {
      harness.throwOnNextOp = true;
      await expectLater(
        () => repository.getWatchHistory(),
        throwsA(isA<StateError>()),
      );
    });
  });
}
