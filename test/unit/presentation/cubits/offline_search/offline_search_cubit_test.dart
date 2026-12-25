import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:logger/logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nhasixapp/core/utils/offline_content_manager.dart';
import 'package:nhasixapp/domain/entities/download_status.dart';
import 'package:nhasixapp/domain/repositories/user_data_repository.dart';
import 'package:nhasixapp/presentation/cubits/offline_search/offline_search_cubit.dart';
import 'package:nhasixapp/presentation/models/content_group.dart';

class MockOfflineContentManager extends Mock implements OfflineContentManager {}

class MockUserDataRepository extends Mock implements UserDataRepository {}

class MockLogger extends Mock implements Logger {}

class MockSharedPreferences extends Mock implements SharedPreferences {}

void main() {
  late OfflineSearchCubit cubit;
  late MockOfflineContentManager mockOfflineContentManager;
  late MockUserDataRepository mockUserDataRepository;
  late MockLogger mockLogger;
  late MockSharedPreferences mockPrefs;

  setUp(() {
    mockOfflineContentManager = MockOfflineContentManager();
    mockUserDataRepository = MockUserDataRepository();
    mockLogger = MockLogger();
    mockPrefs = MockSharedPreferences();

    when(() => mockPrefs.getString(any())).thenReturn(null);
    when(() => mockPrefs.getBool(any())).thenReturn(null);
    when(() => mockPrefs.setString(any(), any())).thenAnswer((_) async => true);
    when(() => mockPrefs.remove(any())).thenAnswer((_) async => true);

    when(() => mockUserDataRepository.getDownloadCountsBySource())
        .thenAnswer((_) async => const <String, int>{});

    cubit = OfflineSearchCubit(
      offlineContentManager: mockOfflineContentManager,
      userDataRepository: mockUserDataRepository,
      logger: mockLogger,
      prefs: mockPrefs,
    );
  });

  tearDown(() {
    cubit.close();
  });

  test(
    'ContentGroup dedupes duplicate offline entries with same path/title',
    () {
      Content content(String id) => Content(
        id: id,
        title: '(GIF)First Meeting on Aocang[Ai generated] - Part 1',
        coverUrl: '/downloads/ehentai/aocang-part-1/images/page_001.webp',
        sourceId: 'ehentai',
        tags: const [],
        artists: const [],
        characters: const [],
        parodies: const [],
        groups: const [],
        language: '',
        pageCount: 12,
        imageUrls: const [],
        uploadDate: DateTime.fromMillisecondsSinceEpoch(0),
        favorites: 0,
      );

      final group = ContentGroup(
        baseTitle: '(GIF)First Meeting on Aocang[Ai generated]',
        items: [content('old-id'), content('new-id')],
        totalSize: 1,
      );

      expect(group.items, hasLength(1));
      expect(group.chapterCount, 1);
      expect(
        ContentGroup.dedupeItems([content('old-id'), content('new-id')]),
        hasLength(1),
      );
    },
  );

  group('OfflineSearchCubit Pagination', () {
    const tContentId = '123';
    const tDownloadStatus = DownloadStatus(
      contentId: tContentId,
      state: DownloadState.completed,
      title: 'Test Title',
      totalPages: 10,
      downloadPath: '/path/to/download',
      fileSize: 1024,
    );
    final tDownloadList = [tDownloadStatus];

    test('initial state is OfflineSearchInitial', () {
      expect(cubit.state, isA<OfflineSearchInitial>());
    });

    blocTest<OfflineSearchCubit, OfflineSearchState>(
      'getAllOfflineContent should load first page correctly',
      build: () {
        // Group-level pagination fetches all filtered rows at once.
        when(
          () => mockUserDataRepository.getAllDownloads(
            state: DownloadState.completed,
            limit: any(named: 'limit'),
            offset: any(named: 'offset'),
            sourceId: any(named: 'sourceId'),
          ),
        ).thenAnswer((_) async => tDownloadList);

        when(
          () => mockUserDataRepository.getDownloadsCount(
            state: DownloadState.completed,
            sourceId: any(named: 'sourceId'),
          ),
        ).thenAnswer((_) async => 1);

        when(
          () => mockOfflineContentManager.getOfflineFirstImagePath(
            any(),
            downloadPath: any(named: 'downloadPath'),
          ),
        ).thenAnswer((_) async => '/path/to/image.jpg');

        when(() => mockUserDataRepository.getHistoryEntry(any()))
            .thenAnswer((_) async => null);

        return cubit;
      },
      act: (cubit) => cubit.getAllOfflineContent(),
      expect: () => [
        isA<OfflineSearchLoading>(),
        isA<OfflineSearchLoaded>()
            .having((s) => s.results.length, 'results length', 1)
            .having((s) => s.totalResults, 'totalResults', 1)
            .having((s) => s.currentPage, 'currentPage', 1)
            .having((s) => s.hasMore, 'hasMore', false)
            .having((s) => s.availableSourceIds, 'availableSourceIds', [
              'nhentai',
            ]),
      ],
    );

    blocTest<OfflineSearchCubit, OfflineSearchState>(
      'filterBySource keeps source counts instead of dropping to bare loading',
      build: () {
        when(
          () => mockUserDataRepository.getAllDownloads(
            state: DownloadState.completed,
            limit: any(named: 'limit'),
            offset: any(named: 'offset'),
            sourceId: any(named: 'sourceId'),
          ),
        ).thenAnswer((_) async => tDownloadList);

        when(
          () => mockOfflineContentManager.getOfflineFirstImagePath(
            any(),
            downloadPath: any(named: 'downloadPath'),
          ),
        ).thenAnswer((_) async => '/path/to/image.jpg');

        when(() => mockUserDataRepository.getHistoryEntry(any()))
            .thenAnswer((_) async => null);

        return cubit;
      },
      seed: () => const OfflineSearchLoaded(
        query: '',
        results: [],
        totalResults: 0,
        availableSourceIds: ['nhentai'],
        sourceCounts: {'nhentai': 3},
      ),
      act: (cubit) => cubit.filterBySource('nhentai'),
      expect: () => [
        // No bare OfflineSearchLoading in between: the reload keeps the
        // payload and only flips isRefreshing.
        isA<OfflineSearchLoaded>().having(
          (s) => s.selectedSourceId,
          'selectedSourceId',
          'nhentai',
        ),
        isA<OfflineSearchLoaded>()
            .having((s) => s.isRefreshing, 'isRefreshing', true)
            .having((s) => s.sourceCounts, 'sourceCounts', {'nhentai': 3})
            .having((s) => s.availableSourceIds, 'buckets', ['nhentai']),
        // Final counts come from the scoped cache (1 group), not the
        // global DB query the seed held.
        isA<OfflineSearchLoaded>()
            .having((s) => s.isRefreshing, 'isRefreshing', false)
            .having((s) => s.sourceCounts, 'sourceCounts', {'nhentai': 1}),
      ],
    );

    blocTest<OfflineSearchCubit, OfflineSearchState>(
      'loadMoreContent should append items when hasMore is true',
      build: () {
        // Mock initial state as loaded
        final initialContentGroup = ContentGroup(
          baseTitle: 'Initial',
          items: [
            Content(
              id: 'initial',
              title: 'Initial',
              coverUrl: '',
              sourceId: 'nhentai',
              tags: [],
              artists: [],
              characters: [],
              parodies: [],
              groups: [],
              language: '',
              pageCount: 0,
              imageUrls: [],
              uploadDate: DateTime.now(),
              favorites: 0,
            ),
          ],
          totalSize: 0,
          readProgress: 0.0,
          isRead: false,
          isReading: false,
        );

        // Group pagination re-fetches the whole filtered set on loadMore,
        // so the mock returns the full dataset (initial + new row).
        const initialDownload = DownloadStatus(
          contentId: 'initial',
          state: DownloadState.completed,
          title: 'Initial',
          totalPages: 5,
          downloadPath: '/path/to/initial',
          fileSize: 512,
        );

        // Setup mocks for loadMore call
        when(
          () => mockUserDataRepository.getAllDownloads(
            state: DownloadState.completed,
            limit: any(named: 'limit'),
            offset: any(named: 'offset'),
            sourceId: any(named: 'sourceId'),
            orderBy: any(named: 'orderBy'),
            descending: any(named: 'descending'),
          ),
        ).thenAnswer((_) async => [initialDownload, ...tDownloadList]);

        when(
          () => mockUserDataRepository.getDownloadsCount(
            state: DownloadState.completed,
            sourceId: any(named: 'sourceId'),
          ),
        ).thenAnswer((_) async => 2); // Total 2 items

        when(
          () => mockOfflineContentManager.getOfflineFirstImagePath(
            any(),
            downloadPath: any(named: 'downloadPath'),
          ),
        ).thenAnswer((_) async => '/path/to/image.jpg');

        when(() => mockUserDataRepository.getHistoryEntry(any()))
            .thenAnswer((_) async => null);

        cubit.emit(
          OfflineSearchLoaded(
            query: '',
            results: [initialContentGroup],
            totalResults: 2,
            currentPage: 1,
            hasMore: true,
            isLoadingMore: false,
          ),
        );

        return cubit;
      },
      act: (cubit) => cubit.loadMoreContent(),
      expect: () => [
        isA<OfflineSearchLoaded>().having(
          (s) => s.isLoadingMore,
          'isLoadingMore',
          true,
        ),
        isA<OfflineSearchLoaded>()
            .having((s) => s.results.length, 'results length', 2)
            .having((s) => s.currentPage, 'currentPage', 1)
            .having((s) => s.hasMore, 'hasMore', false)
            .having((s) => s.isLoadingMore, 'isLoadingMore', false),
      ],
    );
  });

  group('OfflineSearchCubit Group Pagination (offline-ai-polish-pack)', () {
    DownloadStatus dl(String id, String title, {String? sourceId}) =>
        DownloadStatus(
          contentId: id,
          state: DownloadState.completed,
          title: title,
          totalPages: 10,
          downloadPath: '/dl/$id',
          fileSize: 100,
          sourceId: sourceId,
        );

    void stubCovers() {
      when(
        () => mockOfflineContentManager.getOfflineFirstImagePath(
          any(),
          downloadPath: any(named: 'downloadPath'),
        ),
      ).thenAnswer(
        (inv) => Future.value('/img/${inv.positionalArguments.first}.jpg'),
      );
    }

    /// Every `getAllDownloads` invocation, in order, so regressions can
    /// assert the exact cursor/sort the cubit requested.
    final getAllCalls = <({int offset, String? orderBy, bool? descending})>[];

    void stubGetAll(List<DownloadStatus> rows) {
      when(
        () => mockUserDataRepository.getAllDownloads(
          state: DownloadState.completed,
          limit: any(named: 'limit'),
          offset: any(named: 'offset'),
          sourceId: any(named: 'sourceId'),
          orderBy: any(named: 'orderBy'),
          descending: any(named: 'descending'),
        ),
      ).thenAnswer((inv) async {
        final sid = inv.namedArguments[#sourceId] as String?;
        final offset = inv.namedArguments[#offset] as int? ?? 0;
        final limit = inv.namedArguments[#limit] as int? ?? 100;
        final orderBy = inv.namedArguments[#orderBy] as String?;
        final descending = inv.namedArguments[#descending] as bool?;
        getAllCalls.add((
          offset: offset,
          orderBy: orderBy,
          descending: descending,
        ));
        var filtered = sid == null
            ? rows
            : rows.where((r) => (r.sourceId ?? 'nhentai') == sid).toList();
        // Honor requested ordering: title sorts by title (direction per
        // `descending`); other keys keep fixture order (stubbed
        // created_at order).
        if (orderBy == 'title') {
          final sorted = [...filtered]
            ..sort(
              (a, b) =>
                  (a.title ?? a.contentId).compareTo(b.title ?? b.contentId),
            );
          filtered = descending == false ? sorted : sorted.reversed.toList();
        }
        if (offset >= filtered.length) return [];
        return filtered.skip(offset).take(limit).toList();
      });
    }

    List<String> distinctWords(int count) {
      const words = [
        'Alpha',
        'Beta',
        'Gamma',
        'Delta',
        'Epsilon',
        'Zeta',
        'Eta',
        'Theta',
        'Iota',
        'Kappa',
        'Lambda',
        'Mu',
        'Nu',
        'Xi',
        'Omicron',
        'Pi',
        'Rho',
        'Sigma',
        'Tau',
        'Upsilon',
        'Phi',
        'Chi',
        'Psi',
        'Omega',
        'Prime',
        'Nova',
        'Vega',
        'Lyra',
        'Orion',
        'Draco',
      ];
      return words.take(count).toList();
    }

    test('25 distinct series paginate 20 + 5 with group counts', () async {
      final rows = [
        for (var i = 0; i < 25; i++)
          dl('c$i', 'Series ${distinctWords(25)[i]}'),
      ];
      stubCovers();
      stubGetAll(rows);

      await cubit.getAllOfflineContent();
      var loaded = cubit.state as OfflineSearchLoaded;
      expect(loaded.results.length, 20);
      expect(loaded.totalResults, 25);
      expect(loaded.currentPage, 1);
      expect(loaded.totalPages, 2);
      expect(loaded.hasMore, true);

      await cubit.loadMoreContent();
      loaded = cubit.state as OfflineSearchLoaded;
      expect(loaded.results.length, 25);
      expect(loaded.totalResults, 25);
      expect(loaded.currentPage, 2);
      expect(loaded.hasMore, false);
    });

    test(
      'single series with 20 chapters yields 1 group, hasMore false',
      () async {
        final rows = [
          for (var i = 1; i <= 20; i++) dl('ch$i', 'Epic Series Chapter $i'),
        ];
        stubCovers();
        stubGetAll(rows);

        await cubit.getAllOfflineContent();
        final loaded = cubit.state as OfflineSearchLoaded;
        expect(loaded.results.length, 1);
        expect(loaded.results.first.chapterCount, 20);
        expect(loaded.totalResults, 1);
        expect(loaded.hasMore, false);
      },
    );

    test('search results group first, then slice per page', () async {
      final words = distinctWords(30);
      final rows = [
        for (var i = 0; i < 30; i++)
          {
            'id': 's$i',
            'source_id': 'nhentai',
            'title': 'Hit ${words[i]}',
            'file_size': 50,
            'total_pages': 8,
            'download_path': '/dl/s$i',
          },
      ];
      stubCovers();
      when(
        () => mockUserDataRepository.searchDownloads(
          query: any(named: 'query'),
          state: DownloadState.completed,
          sourceId: any(named: 'sourceId'),
          limit: any(named: 'limit'),
          offset: any(named: 'offset'),
          orderBy: any(named: 'orderBy'),
          descending: any(named: 'descending'),
        ),
      ).thenAnswer((inv) async {
        final offset = inv.namedArguments[#offset] as int? ?? 0;
        final limit = inv.namedArguments[#limit] as int? ?? 100;
        if (offset >= rows.length) return [];
        return rows.skip(offset).take(limit).toList();
      });

      await cubit.searchOfflineContent('hit');
      var loaded = cubit.state as OfflineSearchLoaded;
      expect(loaded.results.length, 20);
      expect(loaded.totalResults, 30);
      expect(loaded.hasMore, true);

      await cubit.searchOfflineContent('hit', loadMore: true);
      loaded = cubit.state as OfflineSearchLoaded;
      expect(loaded.results.length, 30);
      expect(loaded.totalResults, 30);
      expect(loaded.hasMore, false);
    });

    test('source buckets listed, filter persists and keeps buckets', () async {
      final rows = [
        dl('h1', 'Hitomi One', sourceId: 'hitomi'),
        dl('h2', 'Hitomi Two', sourceId: 'hitomi'),
        dl('n1', 'Nhentai One', sourceId: 'nhentai'),
        dl('l1', 'Local One', sourceId: 'local'),
      ];
      stubCovers();
      stubGetAll(rows);

      await cubit.getAllOfflineContent();
      var loaded = cubit.state as OfflineSearchLoaded;
      expect(loaded.availableSourceIds, ['hitomi', 'local', 'nhentai']);

      await cubit.filterBySource('hitomi');
      loaded = cubit.state as OfflineSearchLoaded;
      expect(loaded.selectedSourceId, 'hitomi');
      expect(loaded.totalResults, 2);
      expect(
        loaded.results.every(
          (g) => g.representativeContent.sourceId == 'hitomi',
        ),
        true,
      );
      // Buckets survive filtering.
      expect(loaded.availableSourceIds, ['hitomi', 'local', 'nhentai']);
      verify(
        () => mockPrefs.setString('offline_selected_source_filter', 'hitomi'),
      ).called(1);
    });

    test('changing sort resets pagination to page 1', () async {
      final rows = [
        for (var i = 0; i < 25; i++)
          dl('c$i', 'Series ${distinctWords(25)[i]}'),
      ];
      stubCovers();
      stubGetAll(rows);

      await cubit.getAllOfflineContent();
      await cubit.loadMoreContent();
      var loaded = cubit.state as OfflineSearchLoaded;
      expect(loaded.results.length, 25);

      await cubit.changeSorting(orderBy: 'title', descending: false);
      loaded = cubit.state as OfflineSearchLoaded;
      expect(loaded.results.length, 20);
      expect(loaded.currentPage, 1);
      expect(loaded.hasMore, true);
    });

    test(
      'videos without manga images are not dropped; counts match list',
      () async {
        final rows = [
          dl('c1', 'Comic One'),
          const DownloadStatus(
            contentId: 'video_1',
            state: DownloadState.completed,
            title: 'Iwara Clip',
            totalPages: 1,
            downloadPath: '/dl/iwara/video_1.mp4',
            fileSize: 5000,
            sourceId: 'iwaraai',
            coverUrl: 'https://img.example/iwara.jpg',
          ),
          const DownloadStatus(
            contentId: 'h1v',
            state: DownloadState.completed,
            title: 'Hanime Clip',
            totalPages: 1,
            downloadPath: '/dl/hanime1/clip.mkv',
            fileSize: 7000,
            sourceId: 'hanime1',
          ),
        ];
        stubGetAll(rows);
        when(
          () => mockOfflineContentManager.getOfflineFirstImagePath(
            any(),
            downloadPath: any(named: 'downloadPath'),
          ),
        ).thenAnswer(
          (inv) async =>
              inv.positionalArguments.first == 'c1' ? '/img/c1.jpg' : null,
        );
        when(
          () => mockOfflineContentManager.getOfflineVideoThumbnailPath(
            any(),
            downloadPath: any(named: 'downloadPath'),
          ),
        ).thenAnswer((_) async => null);

        await cubit.getAllOfflineContent();
        final loaded = cubit.state as OfflineSearchLoaded;
        expect(loaded.results.length, 3);
        expect(loaded.totalResults, 3);
        final video = loaded.results.firstWhere(
          (g) => g.baseTitle == 'Iwara Clip',
        );
        expect(
          video.representativeContent.coverUrl,
          'https://img.example/iwara.jpg',
        );
        expect(
          video.representativeContent.imageUrls,
          contains('/dl/iwara/video_1.mp4'),
        );
        expect(loaded.videoSourceIds, containsAll(['iwaraai', 'hanime1']));
      },
    );

    test(
      'media scope filters list and counts; empty scope stays loaded',
      () async {
        final rows = [
          dl('c1', 'Comic One'),
          dl('c2', 'Comic Two'),
          const DownloadStatus(
            contentId: 'video_9',
            state: DownloadState.completed,
            title: 'Only Clip',
            totalPages: 1,
            downloadPath: '/dl/only/clip.mp4',
            fileSize: 9000,
            sourceId: 'iwaraai',
          ),
        ];
        stubGetAll(rows);
        stubCovers();
        when(
          () => mockOfflineContentManager.getOfflineVideoThumbnailPath(
            any(),
            downloadPath: any(named: 'downloadPath'),
          ),
        ).thenAnswer((_) async => null);

        await cubit.getAllOfflineContent();
        var loaded = cubit.state as OfflineSearchLoaded;
        expect(loaded.results.length, 3);
        expect(loaded.mediaScope, OfflineMediaScope.all);
        expect(loaded.comicCount, 2);
        expect(loaded.videoCount, 1);

        await cubit.setMediaScope(OfflineMediaScope.videos);
        loaded = cubit.state as OfflineSearchLoaded;
        expect(loaded.results.map((g) => g.baseTitle), ['Only Clip']);
        expect(loaded.totalResults, 1);
        expect(loaded.videoCount, 1);

        await cubit.setMediaScope(OfflineMediaScope.comics);
        loaded = cubit.state as OfflineSearchLoaded;
        expect(loaded.results.length, 2);
        expect(loaded.totalResults, 2);
      },
    );

    test(
      'scoped paging fills the page from later batches (bounded loop)',
      () async {
        final words = distinctWords(1000);
        final rows = <DownloadStatus>[
          for (var i = 0; i < 100; i++)
            dl(
              'c$i',
              'Comic ${words[i % words.length]} '
                  '${words[(i ~/ words.length) % words.length]}',
            ),
          for (var i = 0; i < 5; i++)
            DownloadStatus(
              contentId: 'video_$i',
              state: DownloadState.completed,
              title: 'Late Clip ${words[i]}',
              totalPages: 1,
              downloadPath: '/dl/late/clip$i.mp4',
              fileSize: 100,
              sourceId: 'iwaraai',
            ),
        ];
        stubGetAll(rows);
        stubCovers();
        when(
          () => mockOfflineContentManager.getOfflineVideoThumbnailPath(
            any(),
            downloadPath: any(named: 'downloadPath'),
          ),
        ).thenAnswer((_) async => null);

        await cubit.setMediaScope(OfflineMediaScope.videos);
        final loaded = cubit.state as OfflineSearchLoaded;
        expect(loaded.results.length, 5);
        expect(
          loaded.results.every((g) => g.baseTitle.startsWith('Late Clip')),
          isTrue,
        );
        expect(loaded.totalResults, 5);
        expect(loaded.videoCount, 5);
        expect(loaded.comicCount, 100);
      },
    );

    test('header == list == per-source counts at every scope', () async {
      final rows = [
        dl('c1', 'Comic One'),
        dl('c2', 'Comic Two', sourceId: 'hitomi'),
        const DownloadStatus(
          contentId: 'video_1',
          state: DownloadState.completed,
          title: 'Clip One',
          totalPages: 1,
          downloadPath: '/dl/a/clip.mp4',
          fileSize: 100,
          sourceId: 'iwaraai',
        ),
        const DownloadStatus(
          contentId: 'video_2',
          state: DownloadState.completed,
          title: 'Clip Two',
          totalPages: 1,
          downloadPath: '/dl/b/clip.mkv',
          fileSize: 100,
          sourceId: 'hanime1',
        ),
      ];
      stubGetAll(rows);
      stubCovers();
      when(
        () => mockOfflineContentManager.getOfflineVideoThumbnailPath(
          any(),
          downloadPath: any(named: 'downloadPath'),
        ),
      ).thenAnswer((_) async => null);

      int sumCounts(OfflineSearchLoaded s) =>
          s.sourceCounts.values.fold(0, (a, b) => a + b);

      await cubit.getAllOfflineContent();
      var loaded = cubit.state as OfflineSearchLoaded;
      expect(loaded.totalResults, 4);
      expect(sumCounts(loaded), loaded.totalResults);
      expect(loaded.sourceCounts, {
        'nhentai': 1,
        'hitomi': 1,
        'iwaraai': 1,
        'hanime1': 1,
      });

      await cubit.setMediaScope(OfflineMediaScope.videos);
      loaded = cubit.state as OfflineSearchLoaded;
      expect(loaded.totalResults, 2);
      expect(loaded.results.length, 2);
      expect(sumCounts(loaded), loaded.totalResults);
      expect(loaded.sourceCounts, {'iwaraai': 1, 'hanime1': 1});
      expect(loaded.availableSourceIds, ['hanime1', 'iwaraai']);

      await cubit.setMediaScope(OfflineMediaScope.comics);
      loaded = cubit.state as OfflineSearchLoaded;
      expect(loaded.totalResults, 2);
      expect(sumCounts(loaded), loaded.totalResults);
      expect(loaded.sourceCounts, {'nhentai': 1, 'hitomi': 1});
    });

    test('scoped empty state stays loaded with zero matching counts', () async {
      stubGetAll([dl('c1', 'Comic One'), dl('c2', 'Comic Two')]);
      stubCovers();
      await cubit.setMediaScope(OfflineMediaScope.videos);
      final loaded = cubit.state as OfflineSearchLoaded;
      expect(loaded.results, isEmpty);
      expect(loaded.totalResults, 0);
      expect(loaded.videoCount, 0);
      expect(loaded.comicCount, 2);
      expect(loaded.sourceCounts, isEmpty);
    });

    test(
      'structured folder rows classify as videos even with a first image',
      () async {
        final tmp = await Directory.systemTemp.createTemp('offline_struct');
        addTearDown(() async {
          if (await tmp.exists()) await tmp.delete(recursive: true);
        });
        final videoDir = Directory('${tmp.path}/video')..createSync();
        final clip = File('${videoDir.path}/ep1.mp4');
        await clip.writeAsBytes([0]);
        await File('${tmp.path}/metadata.json')
            .writeAsString(jsonEncode({'media_kind': 'video'}));
        await File('${tmp.path}/cover.jpg').writeAsBytes([1]);

        stubGetAll([
          DownloadStatus(
            contentId: 'struct1',
            state: DownloadState.completed,
            title: 'Structured Clip',
            totalPages: 1,
            downloadPath: tmp.path,
            fileSize: 42,
            sourceId: 'nhentai',
          ),
        ]);
        when(
          () => mockOfflineContentManager.getOfflineFirstImagePath(
            any(),
            downloadPath: any(named: 'downloadPath'),
          ),
        ).thenAnswer((_) async => '${tmp.path}/images/001.jpg');
        when(
          () => mockOfflineContentManager.getOfflineVideoThumbnailPath(
            any(),
            downloadPath: any(named: 'downloadPath'),
          ),
        ).thenAnswer((_) async => '${tmp.path}/cover.jpg');

        await cubit.getAllOfflineContent();
        var loaded = cubit.state as OfflineSearchLoaded;
        expect(loaded.videoCount, 1);
        // Probe resolves the entity root canonically, so the playable
        // path carries the resolved prefix (e.g. /private/var on macOS)
        // rather than the lexical temp path.
        expect(
          loaded.results.single.representativeContent.imageUrls,
          anyElement(endsWith('/video/ep1.mp4')),
        );

        await cubit.setMediaScope(OfflineMediaScope.comics);
        loaded = cubit.state as OfflineSearchLoaded;
        expect(loaded.results, isEmpty);
        expect(loaded.videoCount, 1);
      },
    );

    test('stale load cannot overwrite a newer scope load', () async {
      final firstFetch = Completer<List<DownloadStatus>>();
      var call = 0;
      when(
        () => mockUserDataRepository.getAllDownloads(
          state: DownloadState.completed,
          limit: any(named: 'limit'),
          offset: any(named: 'offset'),
          sourceId: any(named: 'sourceId'),
          orderBy: any(named: 'orderBy'),
          descending: any(named: 'descending'),
        ),
      ).thenAnswer((inv) async {
        call++;
        if (call == 1) return firstFetch.future;
        final offset = inv.namedArguments[#offset] as int? ?? 0;
        final rows = [
          const DownloadStatus(
            contentId: 'video_1',
            state: DownloadState.completed,
            title: 'New Clip',
            totalPages: 1,
            downloadPath: '/dl/new/clip.mp4',
            fileSize: 100,
            sourceId: 'iwaraai',
          ),
        ];
        return offset == 0 ? rows : <DownloadStatus>[];
      });
      stubCovers();
      when(
        () => mockOfflineContentManager.getOfflineVideoThumbnailPath(
          any(),
          downloadPath: any(named: 'downloadPath'),
        ),
      ).thenAnswer((_) async => null);

      final staleLoad = cubit.getAllOfflineContent();
      await cubit.setMediaScope(OfflineMediaScope.videos);
      var loaded = cubit.state as OfflineSearchLoaded;
      expect(loaded.mediaScope, OfflineMediaScope.videos);
      expect(loaded.results.map((g) => g.baseTitle), ['New Clip']);

      firstFetch.complete([dl('old1', 'Stale Comic')]);
      await staleLoad;
      await Future<void>.delayed(Duration.zero);

      loaded = cubit.state as OfflineSearchLoaded;
      expect(loaded.mediaScope, OfflineMediaScope.videos);
      expect(loaded.results.map((g) => g.baseTitle), ['New Clip']);
    });

    test(
      'loadMore fetches next window with cursor offset and caps results',
      () async {
        final rows = [
          for (var i = 0; i < 120; i++)
            dl('item_$i', 'DistinctSeries$i Chapter 1'),
        ];
        stubCovers();
        stubGetAll(rows);

        await cubit.getAllOfflineContent();
        var loaded = cubit.state as OfflineSearchLoaded;
        expect(loaded.results.length, 20);

        // Verify first fetch was offset 0, limit 100
        verify(
          () => mockUserDataRepository.getAllDownloads(
            state: DownloadState.completed,
            limit: 100,
            offset: 0,
            sourceId: any(named: 'sourceId'),
            orderBy: any(named: 'orderBy'),
            descending: any(named: 'descending'),
          ),
        ).called(1);

        // Consume groups until batch 1 runs out (5 pages of 20 = 100 groups)
        for (var p = 0; p < 4; p++) {
          await cubit.loadMoreContent();
        }
        loaded = cubit.state as OfflineSearchLoaded;
        expect(loaded.results.length, 100);

        // Now load 6th page: triggers cursor fetch at offset 100
        await cubit.loadMoreContent();
        verify(
          () => mockUserDataRepository.getAllDownloads(
            state: DownloadState.completed,
            limit: 100,
            offset: 100,
            sourceId: any(named: 'sourceId'),
            orderBy: any(named: 'orderBy'),
            descending: any(named: 'descending'),
          ),
        ).called(1);
      },
    );

    test('duplicate loadMore does not freeze isLoadingMore', () async {
      final rows = [
        for (var i = 0; i < 25; i++)
          dl('c$i', 'Series ${distinctWords(25)[i]}'),
      ];
      stubGetAll(rows);
      stubCovers();

      await cubit.getAllOfflineContent();
      final first = cubit.loadMoreContent();
      final duplicate = cubit.loadMoreContent();
      await duplicate;
      await first;

      final loaded = cubit.state as OfflineSearchLoaded;
      expect(loaded.isLoadingMore, isFalse);
      expect(loaded.results.length, 25);
      expect(loaded.hasMore, isFalse);
    });

    test(
      'exact-batch exhaustion keeps cached groups in scoped browse',
      () async {
        final rows = [
          for (var i = 0; i < 100; i++) dl('x$i', 'Exact W$i Chapter 1'),
        ];
        stubGetAll(rows);
        stubCovers();
        when(
          () => mockOfflineContentManager.getOfflineVideoThumbnailPath(
            any(),
            downloadPath: any(named: 'downloadPath'),
          ),
        ).thenAnswer((_) async => null);

        await cubit.setMediaScope(OfflineMediaScope.videos);
        var loaded = cubit.state as OfflineSearchLoaded;
        expect(loaded.results, isEmpty);
        expect(loaded.totalResults, 0);
        expect(loaded.comicCount, 100);
        expect(loaded.videoCount, 0);
        expect(loaded.hasMore, isFalse);

        await cubit.setMediaScope(OfflineMediaScope.all);
        loaded = cubit.state as OfflineSearchLoaded;
        expect(loaded.results.length, 20);
        expect(loaded.totalResults, 100);
        expect(loaded.hasMore, isTrue);
      },
    );

    test('browse scan cap preserves hasMore continuation', () async {
      final rows = <DownloadStatus>[
        for (var i = 0; i < 1000; i++) dl('cc$i', 'Comic W$i Chapter 1'),
        const DownloadStatus(
          contentId: 'video_late',
          state: DownloadState.completed,
          title: 'Late Clip',
          totalPages: 1,
          downloadPath: '/dl/late/clip.mp4',
          fileSize: 100,
          sourceId: 'iwaraai',
        ),
      ];
      stubGetAll(rows);
      stubCovers();
      when(
        () => mockOfflineContentManager.getOfflineVideoThumbnailPath(
          any(),
          downloadPath: any(named: 'downloadPath'),
        ),
      ).thenAnswer((_) async => null);

      await cubit.setMediaScope(OfflineMediaScope.videos);
      var loaded = cubit.state as OfflineSearchLoaded;
      expect(loaded.results, isEmpty);
      expect(loaded.hasMore, isTrue);
      expect(loaded.comicCount, 1000);

      await cubit.loadMoreContent();
      loaded = cubit.state as OfflineSearchLoaded;
      expect(loaded.results.map((g) => g.baseTitle), ['Late Clip']);
      expect(loaded.hasMore, isFalse);
      expect(loaded.videoCount, 1);
    });

    test('search scan cap preserves query and hasMore continuation', () async {
      final rows = <Map<String, dynamic>>[
        for (var i = 0; i < 1000; i++)
          {
            'id': 'sc$i',
            'source_id': 'nhentai',
            'title': 'Hit W$i',
            'file_size': 50,
            'total_pages': 8,
            'download_path': '/dl/sc$i',
          },
        {
          'id': 'video_slate',
          'source_id': 'iwaraai',
          'title': 'Late Hit Clip',
          'file_size': 60,
          'total_pages': 1,
          'download_path': '/dl/slate/clip.mp4',
        },
      ];
      stubCovers();
      when(
        () => mockOfflineContentManager.getOfflineVideoThumbnailPath(
          any(),
          downloadPath: any(named: 'downloadPath'),
        ),
      ).thenAnswer((_) async => null);
      when(
        () => mockUserDataRepository.searchDownloads(
          query: any(named: 'query'),
          state: DownloadState.completed,
          sourceId: any(named: 'sourceId'),
          limit: any(named: 'limit'),
          offset: any(named: 'offset'),
          orderBy: any(named: 'orderBy'),
          descending: any(named: 'descending'),
        ),
      ).thenAnswer((inv) async {
        final offset = inv.namedArguments[#offset] as int? ?? 0;
        final limit = inv.namedArguments[#limit] as int? ?? 100;
        if (offset >= rows.length) return [];
        return rows.skip(offset).take(limit).toList();
      });

      await cubit.searchOfflineContent(
        'hit',
        mediaScope: OfflineMediaScope.videos,
      );
      var loaded = cubit.state as OfflineSearchLoaded;
      expect(loaded.query, 'hit');
      expect(loaded.results, isEmpty);
      expect(loaded.hasMore, isTrue);

      await cubit.loadMoreSearchResults();
      loaded = cubit.state as OfflineSearchLoaded;
      expect(loaded.results.map((g) => g.baseTitle), ['Late Hit Clip']);
      expect(loaded.hasMore, isFalse);
    });

    test('mixed comic+video group counts and bytes follow the scope', () async {
      stubGetAll([
        dl('mc1', 'Mixed Tale Chapter 1'),
        const DownloadStatus(
          contentId: 'video_m1',
          state: DownloadState.completed,
          title: 'Mixed Tale',
          totalPages: 1,
          downloadPath: '/dl/mixed/clip.mp4',
          fileSize: 900,
          sourceId: 'nhentai',
        ),
      ]);
      when(
        () => mockOfflineContentManager.getOfflineFirstImagePath(
          any(),
          downloadPath: any(named: 'downloadPath'),
        ),
      ).thenAnswer(
        (inv) async =>
            inv.positionalArguments.first == 'mc1' ? '/img/mc1.jpg' : null,
      );
      when(
        () => mockOfflineContentManager.getOfflineVideoThumbnailPath(
          any(),
          downloadPath: any(named: 'downloadPath'),
        ),
      ).thenAnswer((_) async => null);

      await cubit.getAllOfflineContent();
      var loaded = cubit.state as OfflineSearchLoaded;
      expect(loaded.results, hasLength(1));
      expect(loaded.results.single.items, hasLength(2));
      expect(loaded.comicCount, 1);
      expect(loaded.videoCount, 1);
      expect(loaded.totalResults, 1);
      expect(loaded.storageUsage, 1000);

      await cubit.setMediaScope(OfflineMediaScope.comics);
      loaded = cubit.state as OfflineSearchLoaded;
      expect(loaded.results.single.items.map((i) => i.id), ['mc1']);
      expect(loaded.totalResults, 1);
      expect(loaded.comicCount, 1);
      expect(loaded.videoCount, 1);
      expect(loaded.storageUsage, 100);
      expect(loaded.sourceCounts, {'nhentai': 1});

      await cubit.setMediaScope(OfflineMediaScope.videos);
      loaded = cubit.state as OfflineSearchLoaded;
      expect(loaded.results.single.items.map((i) => i.id), ['video_m1']);
      expect(loaded.totalResults, 1);
      expect(loaded.storageUsage, 900);
    });

    test(
      'duplicate ids and titles across sources stay independent groups',
      () async {
        stubGetAll([
          const DownloadStatus(
            contentId: 'dup',
            state: DownloadState.completed,
            title: 'Shared Story',
            totalPages: 5,
            downloadPath: '/dl/shared/comic',
            fileSize: 100,
            sourceId: 'nhentai',
          ),
          const DownloadStatus(
            contentId: 'dup',
            state: DownloadState.completed,
            title: 'Shared Story',
            totalPages: 1,
            downloadPath: '/dl/shared/clip.mp4',
            fileSize: 200,
            sourceId: 'iwaraai',
          ),
        ]);
        when(
          () => mockOfflineContentManager.getOfflineFirstImagePath(
            any(),
            downloadPath: any(named: 'downloadPath'),
          ),
        ).thenAnswer((inv) async {
          final p = inv.namedArguments[#downloadPath] as String?;
          return (p ?? '').endsWith('.mp4') ? null : '/img/shared.jpg';
        });
        when(
          () => mockOfflineContentManager.getOfflineVideoThumbnailPath(
            any(),
            downloadPath: any(named: 'downloadPath'),
          ),
        ).thenAnswer((_) async => null);

        await cubit.getAllOfflineContent();
        var loaded = cubit.state as OfflineSearchLoaded;
        expect(loaded.results, hasLength(2));
        expect(loaded.comicCount, 1);
        expect(loaded.videoCount, 1);
        expect(loaded.totalResults, 2);

        await cubit.setMediaScope(OfflineMediaScope.comics);
        loaded = cubit.state as OfflineSearchLoaded;
        expect(loaded.results.map((g) => g.representativeContent.sourceId), [
          'nhentai',
        ]);

        await cubit.setMediaScope(OfflineMediaScope.videos);
        loaded = cubit.state as OfflineSearchLoaded;
        expect(loaded.results.map((g) => g.representativeContent.sourceId), [
          'iwaraai',
        ]);
      },
    );

    test('out-of-scope rows never resolve first-image covers', () async {
      final coverCalls = <String>[];
      stubGetAll([
        dl('oc1', 'Comic One'),
        const DownloadStatus(
          contentId: 'video_oc',
          state: DownloadState.completed,
          title: 'Clip One',
          totalPages: 1,
          downloadPath: '/dl/oc/clip.mp4',
          fileSize: 100,
          sourceId: 'iwaraai',
        ),
      ]);
      when(
        () => mockOfflineContentManager.getOfflineFirstImagePath(
          any(),
          downloadPath: any(named: 'downloadPath'),
        ),
      ).thenAnswer((inv) async {
        coverCalls.add(inv.positionalArguments.first as String);
        return '/img/${inv.positionalArguments.first}.jpg';
      });
      when(
        () => mockOfflineContentManager.getOfflineVideoThumbnailPath(
          any(),
          downloadPath: any(named: 'downloadPath'),
        ),
      ).thenAnswer((_) async => null);

      await cubit.setMediaScope(OfflineMediaScope.videos);
      final loaded = cubit.state as OfflineSearchLoaded;
      expect(loaded.results.map((g) => g.baseTitle), ['Clip One']);
      expect(coverCalls, isNot(contains('oc1')));
    });

    test('stale structured probe cannot leak classification', () async {
      final tmp = await Directory.systemTemp.createTemp('offline_stale_probe');
      addTearDown(() async {
        if (await tmp.exists()) await tmp.delete(recursive: true);
      });
      final videoDir = Directory('${tmp.path}/video')..createSync();
      // Pad the probe window: many entries for the bounded scan to step
      // through plus a near-limit metadata read, so the generation flip
      // below lands while the probe is still in flight.
      for (var i = 0; i < 3000; i++) {
        await File('${videoDir.path}/f$i.txt').writeAsBytes([0]);
      }
      await File('${videoDir.path}/ep1.mp4').writeAsBytes([0]);
      final pad = 'x' * (60 * 1024);
      await File('${tmp.path}/metadata.json')
          .writeAsString(jsonEncode({'media_kind': 'video', 'pad': pad}));

      const staleRow = DownloadStatus(
        contentId: 'struct1',
        state: DownloadState.completed,
        title: 'Structured Clip',
        totalPages: 1,
        downloadPath: '',
        fileSize: 42,
        sourceId: 'nhentai',
      );
      final staleDownload = DownloadStatus(
        contentId: staleRow.contentId,
        state: staleRow.state,
        title: staleRow.title,
        totalPages: staleRow.totalPages,
        downloadPath: tmp.path,
        fileSize: staleRow.fileSize,
        sourceId: staleRow.sourceId,
      );
      const freshRow = DownloadStatus(
        contentId: 'struct1',
        state: DownloadState.completed,
        title: 'Plain Comic',
        totalPages: 5,
        downloadPath: '/dl/plain1',
        fileSize: 10,
        sourceId: 'nhentai',
      );

      final gate = Completer<List<DownloadStatus>>();
      var call = 0;
      when(
        () => mockUserDataRepository.getAllDownloads(
          state: DownloadState.completed,
          limit: any(named: 'limit'),
          offset: any(named: 'offset'),
          sourceId: any(named: 'sourceId'),
          orderBy: any(named: 'orderBy'),
          descending: any(named: 'descending'),
        ),
      ).thenAnswer((_) {
        call++;
        return call == 1 ? Future.value([staleDownload]) : gate.future;
      });
      stubCovers();
      when(
        () => mockOfflineContentManager.getOfflineVideoThumbnailPath(
          any(),
          downloadPath: any(named: 'downloadPath'),
        ),
      ).thenAnswer((_) async => null);

      final staleLoad = cubit.getAllOfflineContent();
      // Let the stale load reach its structured-folder probe, then flip
      // ownership mid-probe (the fresh load bumps the generation and
      // clears shared classification state while the probe is in flight).
      await Future<void>.delayed(const Duration(milliseconds: 1));
      final freshLoad = cubit.getAllOfflineContent();
      await staleLoad;
      gate.complete([freshRow]);
      await freshLoad;

      final loaded = cubit.state as OfflineSearchLoaded;
      expect(loaded.comicCount, 1);
      expect(loaded.videoCount, 0);
      expect(loaded.results.map((g) => g.baseTitle), ['Plain Comic']);
    });

    test('symlinked video dir escaping the entity cannot classify', () async {
      final tmp = await Directory.systemTemp.createTemp('offline_symlink_vid');
      final outside = await Directory.systemTemp.createTemp('offline_out_vid');
      addTearDown(() async {
        if (await tmp.exists()) await tmp.delete(recursive: true);
        if (await outside.exists()) await outside.delete(recursive: true);
      });
      await File('${outside.path}/ep1.mp4').writeAsBytes([0]);
      await Link('${tmp.path}/video').create(outside.path);

      stubGetAll([
        DownloadStatus(
          contentId: 'esc1',
          state: DownloadState.completed,
          title: 'Escape Clip',
          totalPages: 3,
          downloadPath: tmp.path,
          fileSize: 42,
          sourceId: 'nhentai',
        ),
      ]);
      stubCovers();

      await cubit.getAllOfflineContent();
      final loaded = cubit.state as OfflineSearchLoaded;
      expect(loaded.videoCount, 0);
      expect(loaded.comicCount, 1);
    });

    test('external symlinked metadata cannot veto a real video', () async {
      final tmp = await Directory.systemTemp.createTemp('offline_symlink_meta');
      final outside = await Directory.systemTemp.createTemp('offline_out_meta');
      addTearDown(() async {
        if (await tmp.exists()) await tmp.delete(recursive: true);
        if (await outside.exists()) await outside.delete(recursive: true);
      });
      final videoDir = Directory('${tmp.path}/video')..createSync();
      await File('${videoDir.path}/ep1.mp4').writeAsBytes([0]);
      final metaTarget = File('${outside.path}/metadata.json');
      await metaTarget.writeAsString(jsonEncode({'media_kind': 'comic'}));
      await Link('${tmp.path}/metadata.json').create(metaTarget.path);

      stubGetAll([
        DownloadStatus(
          contentId: 'esc2',
          state: DownloadState.completed,
          title: 'Real Clip',
          totalPages: 1,
          downloadPath: tmp.path,
          fileSize: 42,
          sourceId: 'nhentai',
        ),
      ]);
      stubCovers();
      when(
        () => mockOfflineContentManager.getOfflineVideoThumbnailPath(
          any(),
          downloadPath: any(named: 'downloadPath'),
        ),
      ).thenAnswer((_) async => null);

      await cubit.getAllOfflineContent();
      final loaded = cubit.state as OfflineSearchLoaded;
      expect(loaded.videoCount, 1);
    });

    test(
      'browse cap continuation preserves non-default sort end to end',
      () async {
        final rows = <DownloadStatus>[
          for (var i = 0; i < 1000; i++) dl('cc$i', 'Comic W$i Chapter 1'),
          const DownloadStatus(
            contentId: 'video_b',
            state: DownloadState.completed,
            title: 'Late Clip B',
            totalPages: 1,
            downloadPath: '/dl/late/clip_b.mp4',
            fileSize: 100,
            sourceId: 'iwaraai',
          ),
          const DownloadStatus(
            contentId: 'video_a',
            state: DownloadState.completed,
            title: 'Late Clip A',
            totalPages: 1,
            downloadPath: '/dl/late/clip_a.mp4',
            fileSize: 100,
            sourceId: 'iwaraai',
          ),
        ];
        stubGetAll(rows);
        stubCovers();
        when(
          () => mockOfflineContentManager.getOfflineVideoThumbnailPath(
            any(),
            downloadPath: any(named: 'downloadPath'),
          ),
        ).thenAnswer((_) async => null);

        await cubit.getAllOfflineContent();
        await cubit.changeSorting(orderBy: 'title', descending: false);
        getAllCalls.clear();

        await cubit.setMediaScope(OfflineMediaScope.videos);
        var loaded = cubit.state as OfflineSearchLoaded;
        // The empty cap-hit state must carry the active sort forward:
        // loadMore restores ordering from state, so dropping it here
        // advances the cursor under the wrong sort.
        expect(loaded.orderBy, 'title');
        expect(loaded.descending, isFalse);
        expect(loaded.results, isEmpty);
        expect(loaded.hasMore, isTrue);
        expect(loaded.totalResults, 0);
        expect(loaded.comicCount, 1000);
        expect(getAllCalls, hasLength(10));
        expect(
          getAllCalls.every(
            (c) => c.orderBy == 'title' && c.descending == false,
          ),
          isTrue,
        );

        await cubit.loadMoreContent();
        loaded = cubit.state as OfflineSearchLoaded;
        expect(loaded.results.map((g) => g.baseTitle), [
          'Late Clip A',
          'Late Clip B',
        ]);
        expect(loaded.orderBy, 'title');
        expect(loaded.descending, isFalse);
        expect(loaded.hasMore, isFalse);
        final continuation = getAllCalls.last;
        expect(continuation.offset, 1000);
        expect(continuation.orderBy, 'title');
        expect(continuation.descending, isFalse);
      },
    );

    test(
      'search cap continuation preserves non-default sort end to end',
      () async {
        final rows = <Map<String, dynamic>>[
          for (var i = 0; i < 1000; i++)
            {
              'id': 'sc$i',
              'source_id': 'nhentai',
              'title': 'Hit W$i',
              'file_size': 50,
              'total_pages': 8,
              'download_path': '/dl/sc$i',
            },
          {
            'id': 'video_sb',
            'source_id': 'iwaraai',
            'title': 'Late Hit Clip B',
            'file_size': 60,
            'total_pages': 1,
            'download_path': '/dl/slate/clip_b.mp4',
          },
          {
            'id': 'video_sa',
            'source_id': 'iwaraai',
            'title': 'Late Hit Clip A',
            'file_size': 60,
            'total_pages': 1,
            'download_path': '/dl/slate/clip_a.mp4',
          },
        ];
        final searchCalls =
            <({int offset, String? orderBy, bool? descending})>[];
        stubCovers();
        when(
          () => mockOfflineContentManager.getOfflineVideoThumbnailPath(
            any(),
            downloadPath: any(named: 'downloadPath'),
          ),
        ).thenAnswer((_) async => null);
        when(
          () => mockUserDataRepository.searchDownloads(
            query: any(named: 'query'),
            state: DownloadState.completed,
            sourceId: any(named: 'sourceId'),
            limit: any(named: 'limit'),
            offset: any(named: 'offset'),
            orderBy: any(named: 'orderBy'),
            descending: any(named: 'descending'),
          ),
        ).thenAnswer((inv) async {
          final offset = inv.namedArguments[#offset] as int? ?? 0;
          final limit = inv.namedArguments[#limit] as int? ?? 100;
          final orderBy = inv.namedArguments[#orderBy] as String?;
          final descending = inv.namedArguments[#descending] as bool?;
          searchCalls.add((
            offset: offset,
            orderBy: orderBy,
            descending: descending,
          ));
          var sorted = rows;
          if (orderBy == 'title') {
            sorted = [...rows]
              ..sort(
                (a, b) =>
                    (a['title'] as String).compareTo(b['title'] as String),
              );
            if (descending != false) sorted = sorted.reversed.toList();
          }
          if (offset >= sorted.length) return [];
          return sorted.skip(offset).take(limit).toList();
        });

        cubit.emit(
          const OfflineSearchLoaded(
            query: 'hit',
            results: [],
            totalResults: 0,
            orderBy: 'title',
            descending: false,
            hasMore: true,
          ),
        );

        await cubit.searchOfflineContent(
          'hit',
          mediaScope: OfflineMediaScope.videos,
        );
        var loaded = cubit.state as OfflineSearchLoaded;
        expect(loaded.orderBy, 'title');
        expect(loaded.descending, isFalse);
        expect(loaded.results, isEmpty);
        expect(loaded.hasMore, isTrue);
        expect(
          searchCalls.every(
            (c) => c.orderBy == 'title' && c.descending == false,
          ),
          isTrue,
        );

        await cubit.loadMoreSearchResults();
        loaded = cubit.state as OfflineSearchLoaded;
        expect(loaded.results.map((g) => g.baseTitle), [
          'Late Hit Clip A',
          'Late Hit Clip B',
        ]);
        expect(loaded.orderBy, 'title');
        expect(loaded.hasMore, isFalse);
        final continuation = searchCalls.last;
        expect(continuation.offset, 1000);
        expect(continuation.orderBy, 'title');
        expect(continuation.descending, isFalse);
      },
    );

    test(
      'repeated toggleViewMode flips serialize through pref writes',
      () async {
        final writes = <bool>[];
        final gates = [Completer<bool>(), Completer<bool>()];
        var writeIndex = 0;
        when(() => mockPrefs.setBool(any(), any())).thenAnswer((inv) async {
          writes.add(inv.positionalArguments[1] as bool);
          return gates[writeIndex++].future;
        });
        cubit.emit(
          const OfflineSearchLoaded(
            query: '',
            results: [],
            totalResults: 0,
            isListMode: false,
          ),
        );

        final first = cubit.toggleViewMode();
        final second = cubit.toggleViewMode();
        gates[0].complete(true);
        gates[1].complete(true);
        await Future.wait([first, second]);

        expect(writes, [true, false]);
        expect((cubit.state as OfflineSearchLoaded).isListMode, isFalse);
      },
    );
  });
}
