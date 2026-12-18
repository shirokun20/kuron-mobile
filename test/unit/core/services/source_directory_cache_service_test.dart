import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:nhasixapp/core/services/source_directory_cache_service.dart';
import 'package:nhasixapp/data/models/content_model.dart';
import 'package:kuron_core/kuron_core.dart' show Content;

Content _content(String id, String title) => Content(
  id: id,
  sourceId: 'anichin',
  title: title,
  coverUrl: '',
  tags: const [],
  artists: const [],
  characters: const [],
  parodies: const [],
  groups: const [],
  language: 'en',
  pageCount: 0,
  imageUrls: const [],
  uploadDate: DateTime(2026, 1, 1),
);

void main() {
  late Directory tempDir;
  late SourceDirectoryCacheService cache;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('source-directory-cache');
    cache = SourceDirectoryCacheService(
      logger: Logger(level: Level.off),
      cacheDirOverride: tempDir,
    );
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('SourceDirectoryCacheService', () {
    test('fileNameFor sanitizes scope parts', () {
      expect(
        SourceDirectoryCacheService.fileNameFor(
          sourceId: ' AniChin ',
          patternKey: 'letterSearch',
          letter: 'S',
        ),
        'anichin__lettersearch__s.json',
      );
      expect(
        SourceDirectoryCacheService.fileNameFor(
          sourceId: 'a/b',
          patternKey: '',
          letter: '#',
        ),
        'a_b__x__x.json',
      );
    });

    test('write then read returns items (cache hit)', () async {
      final items = [
        ContentModel.fromEntity(_content('naruto', 'Naruto')),
        ContentModel.fromEntity(_content('solo-leveling', 'Solo Leveling')),
      ];
      await cache.write(
        sourceId: 'anichin',
        patternKey: 'letterSearch',
        letter: 'S',
        cacheTtlHours: 6,
        items: items,
      );

      final hit = await cache.read(
        sourceId: 'anichin',
        patternKey: 'letterSearch',
        letter: 'S',
        cacheTtlHours: 6,
      );
      expect(hit, isNotNull);
      expect(hit!.map((e) => e.id), ['naruto', 'solo-leveling']);
      expect(hit.first.title, 'Naruto');
    });

    test('read misses on unknown scope', () async {
      final miss = await cache.read(
        sourceId: 'anichin',
        patternKey: 'letterSearch',
        letter: 'Z',
        cacheTtlHours: 6,
      );
      expect(miss, isNull);
    });

    test('cacheTtlHours <= 0 disables reads and writes', () async {
      await cache.write(
        sourceId: 'anichin',
        patternKey: 'directory',
        cacheTtlHours: 0,
        items: [ContentModel.fromEntity(_content('a', 'A'))],
      );
      final miss = await cache.read(
        sourceId: 'anichin',
        patternKey: 'directory',
        cacheTtlHours: 0,
      );
      expect(miss, isNull);
      expect(
        Directory('${tempDir.path}/source_directory').existsSync(),
        isFalse,
      );
    });

    test('corrupt file reads as miss', () async {
      final dir = Directory('${tempDir.path}/source_directory');
      await dir.create(recursive: true);
      final file = File(
        '${dir.path}/${SourceDirectoryCacheService.fileNameFor(sourceId: 'anichin', patternKey: 'directory', letter: '')}',
      );
      await file.writeAsString('{not json');

      final miss = await cache.read(
        sourceId: 'anichin',
        patternKey: 'directory',
        cacheTtlHours: 24,
      );
      expect(miss, isNull);
    });

    test('invalidate scopes by source / pattern / letter', () async {
      Future<void> seed(String letter) => cache.write(
        sourceId: 'anichin',
        patternKey: 'letterSearch',
        letter: letter,
        cacheTtlHours: 24,
        items: [ContentModel.fromEntity(_content('a', 'A'))],
      );
      await seed('A');
      await seed('S');

      await cache.invalidate(
        sourceId: 'anichin',
        patternKey: 'letterSearch',
        letter: 'A',
      );
      Future<bool> has(String letter) async =>
          await cache.read(
            sourceId: 'anichin',
            patternKey: 'letterSearch',
            letter: letter,
            cacheTtlHours: 24,
          ) !=
          null;
      expect(await has('A'), isFalse);
      expect(await has('S'), isTrue);

      await cache.invalidate(sourceId: 'anichin');
      expect(await has('S'), isFalse);
    });
  });
}
