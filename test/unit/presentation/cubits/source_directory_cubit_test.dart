import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart' show Content;
import 'package:logger/logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/services/source_directory_cache_service.dart';
import 'package:nhasixapp/data/models/content_model.dart';
import 'package:nhasixapp/domain/entities/search_filter.dart';
import 'package:nhasixapp/domain/entities/video_rail_section.dart';
import 'package:nhasixapp/domain/repositories/content_repository.dart';
import 'package:nhasixapp/presentation/cubits/source_directory/source_directory_cubit.dart';

class MockContentRepository extends Mock implements ContentRepository {}

ContentListResult _result(List<Content> items, {bool hasNext = false}) =>
    ContentListResult(
      contents: items,
      currentPage: 1,
      totalPages: hasNext ? 2 : 1,
      totalCount: items.length,
      hasNext: hasNext,
    );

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

const _azIndex = DirectorySpec(
  sourceId: 'anichin',
  title: 'A-Z List',
  patternKey: 'directory',
  mode: 'azIndex',
  layout: 'text',
  cacheTtlHours: 24,
);

const _letter = DirectorySpec(
  sourceId: 'anichin',
  title: 'A-Z List',
  patternKey: 'directory',
  letterPatternKey: 'letterSearch',
  mode: 'letter',
  layout: 'text',
  cacheTtlHours: 6,
  letters: ['A', 'B', 'S'],
);

const _paginated = DirectorySpec(
  sourceId: 'samehadaku',
  title: 'Anime Directory',
  patternKey: 'directory',
  mode: 'paginated',
  layout: 'card',
  cacheTtlHours: 0,
);

void main() {
  setUpAll(() {
    registerFallbackValue(SearchFilter());
    registerFallbackValue(<String, dynamic>{});
    registerFallbackValue(
      ContentListResult(
        contents: const [],
        currentPage: 1,
        totalPages: 1,
        totalCount: 0,
      ),
    );
  });

  late MockContentRepository repo;
  late Directory tempDir;
  late SourceDirectoryCacheService cache;
  late SourceDirectoryCubit cubit;

  setUp(() {
    repo = MockContentRepository();
    return Future(() async {
      tempDir = await Directory.systemTemp.createTemp('directory-cubit');
      cache = SourceDirectoryCacheService(
        logger: Logger(level: Level.off),
        cacheDirOverride: tempDir,
      );
      cubit = SourceDirectoryCubit(
        contentRepository: repo,
        cacheService: cache,
        logger: Logger(level: Level.off),
      );
    });
  });

  tearDown(() async {
    await cubit.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('SourceDirectoryCubit', () {
    test('cache hit serves items without network', () async {
      await cache.write(
        sourceId: 'anichin',
        patternKey: 'directory',
        cacheTtlHours: 24,
        items: [ContentModel.fromEntity(_content('naruto', 'Naruto'))],
      );

      await cubit.load(_azIndex);
      expect(cubit.state.items.map((e) => e.id), ['naruto']);
      expect(cubit.state.isLoading, isFalse);
      verifyNever(
        () => repo.browseRailForSource(
          sourceId: any(named: 'sourceId'),
          patternKey: any(named: 'patternKey'),
          params: any(named: 'params'),
          page: any(named: 'page'),
        ),
      );
    });

    test('cache miss fetches and writes through', () async {
      when(
        () => repo.browseRailForSource(
          sourceId: any(named: 'sourceId'),
          patternKey: any(named: 'patternKey'),
          params: any(named: 'params'),
          page: any(named: 'page'),
        ),
      ).thenAnswer(
        (_) async => _result([
          _content('naruto', 'Naruto'),
          _content('solo-leveling', 'Solo Leveling'),
        ]),
      );

      await cubit.load(_azIndex);
      expect(cubit.state.items, hasLength(2));
      expect(cubit.state.filteredItems, hasLength(2));
      expect(cubit.state.errorMessage, isNull);

      final cached = await cache.read(
        sourceId: 'anichin',
        patternKey: 'directory',
        cacheTtlHours: 24,
      );
      expect(cached!.map((e) => e.id), ['naruto', 'solo-leveling']);
    });

    test('setSearchQuery filters locally without network', () async {
      when(
        () => repo.browseRailForSource(
          sourceId: any(named: 'sourceId'),
          patternKey: any(named: 'patternKey'),
          params: any(named: 'params'),
          page: any(named: 'page'),
        ),
      ).thenAnswer(
        (_) async => _result([
          _content('naruto', 'Naruto'),
          _content('solo-leveling', 'Solo Leveling'),
        ]),
      );
      await cubit.load(_azIndex);
      clearInteractions(repo);

      cubit.setSearchQuery('solo');
      expect(cubit.state.items, hasLength(2));
      expect(cubit.state.filteredItems.map((e) => e.id), ['solo-leveling']);
      verifyNever(
        () => repo.browseRailForSource(
          sourceId: any(named: 'sourceId'),
          patternKey: any(named: 'patternKey'),
          params: any(named: 'params'),
          page: any(named: 'page'),
        ),
      );

      cubit.setSearchQuery('');
      expect(cubit.state.filteredItems, hasLength(2));
    });

    test(
      'letter mode uses letterPatternKey + first letter, then switches',
      () async {
        final seen = <String>[];
        when(
          () => repo.browseRailForSource(
            sourceId: any(named: 'sourceId'),
            patternKey: any(named: 'patternKey'),
            params: any(named: 'params'),
            page: any(named: 'page'),
          ),
        ).thenAnswer((invocation) async {
          final patternKey =
              invocation.namedArguments[const Symbol('patternKey')] as String;
          final params =
              invocation.namedArguments[const Symbol('params')]
                  as Map<String, dynamic>;
          seen.add('$patternKey:${params['letter']}');
          return _result([_content('a-one', 'A One')]);
        });

        await cubit.load(_letter);
        expect(cubit.state.selectedLetter, 'A');
        expect(seen, ['letterSearch:A']);

        await cubit.selectLetter('S');
        expect(cubit.state.selectedLetter, 'S');
        expect(seen, ['letterSearch:A', 'letterSearch:S']);
      },
    );

    test('paginated mode loadMore appends pages', () async {
      var calls = 0;
      when(
        () => repo.browseRailForSource(
          sourceId: any(named: 'sourceId'),
          patternKey: any(named: 'patternKey'),
          params: any(named: 'params'),
          page: any(named: 'page'),
        ),
      ).thenAnswer((invocation) async {
        calls++;
        final page = invocation.namedArguments[const Symbol('page')] as int;
        return _result([_content('id-$page', 'Title $page')], hasNext: true);
      });

      await cubit.load(_paginated);
      expect(cubit.state.currentPage, 1);
      expect(cubit.state.hasNextPage, isTrue);

      await cubit.loadMore();
      expect(cubit.state.items.map((e) => e.id), ['id-1', 'id-2']);
      expect(cubit.state.currentPage, 2);
      expect(calls, 2);
    });

    test('fetch error surfaces errorMessage', () async {
      when(
        () => repo.browseRailForSource(
          sourceId: any(named: 'sourceId'),
          patternKey: any(named: 'patternKey'),
          params: any(named: 'params'),
          page: any(named: 'page'),
        ),
      ).thenThrow(Exception('boom'));

      await cubit.load(_azIndex);
      expect(cubit.state.isLoading, isFalse);
      expect(cubit.state.errorMessage, contains('boom'));
    });

    test('close fences in-flight fetch (dispose safety)', () async {
      final gate = Completer<ContentListResult>();
      when(
        () => repo.browseRailForSource(
          sourceId: any(named: 'sourceId'),
          patternKey: any(named: 'patternKey'),
          params: any(named: 'params'),
          page: any(named: 'page'),
        ),
      ).thenAnswer((_) => gate.future);

      final pending = cubit.load(_paginated);
      await cubit.close();
      gate.complete(_result([_content('late', 'Late')]));
      await pending;
      // Late completion is discarded, never emitted post-close.
      expect(cubit.state.items, isEmpty);
    });

    test('selectLetter interrupts an in-flight load (never stuck)', () async {
      final gateA = Completer<ContentListResult>();
      final seenPatterns = <String>[];
      when(
        () => repo.browseRailForSource(
          sourceId: any(named: 'sourceId'),
          patternKey: any(named: 'patternKey'),
          params: any(named: 'params'),
          page: any(named: 'page'),
        ),
      ).thenAnswer((invocation) async {
        final params =
            invocation.namedArguments[const Symbol('params')]
                as Map<String, dynamic>;
        if (params['letter'] == 'A') return gateA.future;
        seenPatterns.add(params['letter'] as String);
        return _result([_content('s-one', 'S One')]);
      });

      // Start loading A but leave it hanging, then switch to S.
      unawaited(cubit.load(_letter));
      await Future<void>.delayed(Duration.zero);
      await cubit.selectLetter('S');

      gateA.complete(_result([_content('a-one', 'A One')]));
      await Future<void>.delayed(Duration.zero);

      // The stale A completion is fenced out; S wins.
      expect(cubit.state.selectedLetter, 'S');
      expect(cubit.state.items.map((e) => e.id), ['s-one']);
      expect(cubit.state.isLoading, isFalse);
      expect(seenPatterns, ['S']);
    });

    test('loadMore paginates the server query without browse rows', () async {
      final browsedPages = <int>[];
      when(
        () => repo.browseRailForSource(
          sourceId: any(named: 'sourceId'),
          patternKey: any(named: 'patternKey'),
          params: any(named: 'params'),
          page: any(named: 'page'),
        ),
      ).thenAnswer((invocation) async {
        browsedPages.add(
          invocation.namedArguments[const Symbol('page')] as int,
        );
        return _result(const [], hasNext: false);
      });
      final searchedPages = <int>[];
      when(() => repo.searchContent(any())).thenAnswer((invocation) async {
        final filter = invocation.positionalArguments.first as SearchFilter;
        searchedPages.add(filter.page);
        return _result([
          _content('srv-${filter.page}', 'Server ${filter.page}'),
        ], hasNext: filter.page < 2);
      });

      await cubit.load(_paginated);
      await cubit.searchOnServer('bleach');
      expect(cubit.state.serverQuery, 'bleach');
      expect(cubit.state.hasNextPage, isTrue);

      await cubit.loadMore();
      expect(searchedPages, [1, 2]);
      expect(browsedPages, [1]);
      expect(cubit.state.items.map((e) => e.id), ['srv-1', 'srv-2']);
      expect(cubit.state.hasNextPage, isFalse);
    });

    test('typing after a server search exits server mode cleanly', () async {
      when(
        () => repo.browseRailForSource(
          sourceId: any(named: 'sourceId'),
          patternKey: any(named: 'patternKey'),
          params: any(named: 'params'),
          page: any(named: 'page'),
        ),
      ).thenAnswer((_) async => _result(const [], hasNext: false));
      when(() => repo.searchContent(any())).thenAnswer(
        (_) async =>
            _result([_content('bleach-1', 'Bleach One')], hasNext: true),
      );

      await cubit.load(_paginated);
      await cubit.searchOnServer('bleach');
      expect(cubit.state.serverQuery, 'bleach');

      cubit.setSearchQuery('ble');
      expect(cubit.state.serverQuery, isEmpty);
      expect(cubit.state.hasNextPage, isFalse);
      // Rows stay visible as the local filter over loaded items.
      expect(cubit.state.filteredItems.map((e) => e.id), ['bleach-1']);
    });

    test('server search failure keeps previously shown rows', () async {
      when(
        () => repo.browseRailForSource(
          sourceId: any(named: 'sourceId'),
          patternKey: any(named: 'patternKey'),
          params: any(named: 'params'),
          page: any(named: 'page'),
        ),
      ).thenAnswer((_) async => _result([_content('one-piece', 'One Piece')]));
      when(() => repo.searchContent(any())).thenThrow(Exception('offline'));

      await cubit.load(_paginated);
      await cubit.searchOnServer('bleach');
      expect(cubit.state.items.map((e) => e.id), ['one-piece']);
      expect(cubit.state.errorMessage, isNull);
      expect(cubit.state.isLoading, isFalse);
    });

    test('searchOnServer queries the repository', () async {
      when(
        () => repo.browseRailForSource(
          sourceId: any(named: 'sourceId'),
          patternKey: any(named: 'patternKey'),
          params: any(named: 'params'),
          page: any(named: 'page'),
        ),
      ).thenAnswer((_) async => _result(const []));
      when(() => repo.searchContent(any()))
          .thenAnswer((_) async => _result([_content('found', 'Found Title')]));

      await cubit.load(_paginated);
      await cubit.searchOnServer('found');
      expect(cubit.state.items.map((e) => e.id), ['found']);
      verify(() => repo.searchContent(any())).called(1);
    });
  });
}
