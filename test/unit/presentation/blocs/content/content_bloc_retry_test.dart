import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/domain/entities/entities.dart';
import 'package:get_it/get_it.dart';
import 'package:nhasixapp/domain/repositories/content_repository.dart';
import 'package:nhasixapp/domain/repositories/user_data_repository.dart';
import 'package:nhasixapp/domain/usecases/content/content_usecases.dart';
import 'package:nhasixapp/presentation/blocs/content/content_bloc.dart';

class MockGetContentListUseCase extends Mock implements GetContentListUseCase {}

class MockSearchContentUseCase extends Mock implements SearchContentUseCase {}

class MockGetContentByTagUseCase extends Mock
    implements GetContentByTagUseCase {}

class MockGetPopularContentUseCase extends Mock
    implements GetPopularContentUseCase {}

class MockLogger extends Mock implements Logger {}

class MockContent extends Mock implements Content {}

class MockUserDataRepository extends Mock implements UserDataRepository {}

// Name matches the data-layer typed exception exactly (strict 404 typing).
class ContentNotFoundException implements Exception {
  const ContentNotFoundException();
  @override
  String toString() => 'Content not found: https://example.test/x';
}

void main() {
  late ContentBloc contentBloc;
  late MockGetContentListUseCase mockGetContentListUseCase;
  late MockSearchContentUseCase mockSearchContentUseCase;
  late MockGetContentByTagUseCase mockGetContentByTagUseCase;
  late MockGetPopularContentUseCase mockGetPopularContentUseCase;
  late MockLogger mockLogger;

  setUp(() {
    mockGetContentListUseCase = MockGetContentListUseCase();
    mockSearchContentUseCase = MockSearchContentUseCase();
    mockGetContentByTagUseCase = MockGetContentByTagUseCase();
    mockGetPopularContentUseCase = MockGetPopularContentUseCase();
    mockLogger = MockLogger();

    contentBloc = ContentBloc(
      getContentListUseCase: mockGetContentListUseCase,
      searchContentUseCase: mockSearchContentUseCase,
      getContentByTagUseCase: mockGetContentByTagUseCase,
      getPopularContentUseCase: mockGetPopularContentUseCase,
      logger: mockLogger,
    );

    registerFallbackValue(const GetContentListParams());
    registerFallbackValue(const SearchFilter());
  });

  tearDown(() {
    contentBloc.close();
  });

  group('ContentBloc Retry Logic', () {
    const tPage = 3;
    const tSort = SortOption.newest;

    test('should extract page 3 from ContentEmpty and reload page 3', () async {
      // Arrange: Set initial state to ContentEmpty with page 3
      contentBloc.emit(
        const ContentEmpty(
          message: 'No content',
          currentPage: tPage,
          sortBy: tSort,
        ),
      );

      // Mock successful reload
      when(() => mockGetContentListUseCase(any())).thenAnswer(
        (_) async => const ContentListResult(
          contents: [],
          currentPage: tPage,
          totalPages: 5,
          totalCount: 0,
          hasNext: true,
          hasPrevious: true,
        ),
      );

      // Act
      contentBloc.add(const ContentRetryEvent());

      // Wait for event processing
      await Future.delayed(Duration.zero);

      // Assert
      // Verify that GetContentListUseCase was called with page 3
      verify(
        () => mockGetContentListUseCase(
          any(
            that: isA<GetContentListParams>()
                .having((p) => p.page, 'page', tPage)
                .having((p) => p.sortBy, 'sortBy', tSort),
          ),
        ),
      ).called(1);
    });
  });

  group('ContentBloc strict 404 classification', () {
    test(
      'typed ContentNotFoundException maps to notFound (retryable)',
      () async {
        when(
          () =>
              mockSearchContentUseCase(any(), onCancel: any(named: 'onCancel')),
        ).thenThrow(const ContentNotFoundException());

        contentBloc.add(ContentSearchEvent(const SearchFilter()));
        await Future<void>.delayed(const Duration(milliseconds: 30));

        final state = contentBloc.state;
        expect(state, isA<ContentError>());
        final error = state as ContentError;
        expect(error.errorType, ContentErrorType.notFound);
        expect(error.canRetry, isTrue);
      },
    );

    test(
      'unrelated strings containing 404/not found do not map to notFound',
      () async {
        when(
          () =>
              mockSearchContentUseCase(any(), onCancel: any(named: 'onCancel')),
        ).thenThrow(Exception('item 404404 not found in local cache'));

        contentBloc.add(ContentSearchEvent(const SearchFilter()));
        await Future<void>.delayed(const Duration(milliseconds: 30));

        final state = contentBloc.state;
        expect(state, isA<ContentError>());
        expect(
          (state as ContentError).errorType,
          isNot(ContentErrorType.notFound),
        );
      },
    );

    test('superseded successful search does not overwrite newer 404', () async {
      var calls = 0;
      when(
        () => mockSearchContentUseCase(any(), onCancel: any(named: 'onCancel')),
      ).thenAnswer((_) async {
        calls++;
        if (calls == 1) {
          // Older request resolves successfully (empty) after the newer
          // request has already failed with a typed 404.
          await Future<void>.delayed(const Duration(milliseconds: 60));
          return const ContentListResult(
            contents: [],
            currentPage: 1,
            totalPages: 1,
            totalCount: 0,
          );
        }
        throw const ContentNotFoundException();
      });

      contentBloc.add(ContentSearchEvent(const SearchFilter()));
      contentBloc.add(ContentSearchEvent(const SearchFilter()));
      await Future<void>.delayed(const Duration(milliseconds: 150));

      final state = contentBloc.state;
      expect(state, isA<ContentError>());
      expect((state as ContentError).errorType, ContentErrorType.notFound);
    });

    test(
      'stale pagination success does not overwrite newer typed 404',
      () async {
        final mockContent = MockContent();
        contentBloc.emit(
          ContentLoaded(
            contents: [mockContent],
            currentPage: 1,
            totalPages: 5,
            totalCount: 50,
            hasNext: true,
            hasPrevious: false,
            sortBy: SortOption.newest,
            searchFilter: const SearchFilter(),
          ),
        );

        var calls = 0;
        when(
          () =>
              mockSearchContentUseCase(any(), onCancel: any(named: 'onCancel')),
        ).thenAnswer((_) async {
          calls++;
          if (calls == 1) {
            // Pagination fetch: slow success (empty page).
            await Future<void>.delayed(const Duration(milliseconds: 60));
            return const ContentListResult(
              contents: [],
              currentPage: 2,
              totalPages: 5,
              totalCount: 50,
            );
          }
          throw const ContentNotFoundException();
        });

        contentBloc.add(const ContentNextPageEvent());
        contentBloc.add(ContentSearchEvent(const SearchFilter()));
        await Future<void>.delayed(const Duration(milliseconds: 150));

        final state = contentBloc.state;
        expect(state, isA<ContentError>());
        expect((state as ContentError).errorType, ContentErrorType.notFound);
      },
    );

    test(
      'stale clear-search success does not overwrite newer typed 404',
      () async {
        final repo = MockUserDataRepository();
        when(() => repo.clearSearchFilter(any())).thenAnswer((_) async {});
        if (!GetIt.instance.isRegistered<UserDataRepository>()) {
          GetIt.instance.registerSingleton<UserDataRepository>(repo);
        }
        addTearDown(() {
          if (GetIt.instance.isRegistered<UserDataRepository>()) {
            GetIt.instance.unregister<UserDataRepository>();
          }
        });

        // Clear-search fetch (list): slow success (empty).
        when(() => mockGetContentListUseCase(any())).thenAnswer((_) async {
          await Future<void>.delayed(const Duration(milliseconds: 60));
          return const ContentListResult(
            contents: [],
            currentPage: 1,
            totalPages: 1,
            totalCount: 0,
          );
        });
        // Newer search: immediate typed 404.
        when(
          () =>
              mockSearchContentUseCase(any(), onCancel: any(named: 'onCancel')),
        ).thenThrow(const ContentNotFoundException());

        contentBloc.add(const ContentClearSearchEvent(sourceId: 'src-1'));
        contentBloc.add(ContentSearchEvent(const SearchFilter()));
        await Future<void>.delayed(const Duration(milliseconds: 150));

        final state = contentBloc.state;
        expect(state, isA<ContentError>());
        expect((state as ContentError).errorType, ContentErrorType.notFound);
      },
    );

    test(
      'clear-search started before a newer search never allocates a fetch',
      () async {
        final repo = MockUserDataRepository();
        when(() => repo.clearSearchFilter(any())).thenAnswer((_) async {
          await Future<void>.delayed(const Duration(milliseconds: 60));
        });
        if (!GetIt.instance.isRegistered<UserDataRepository>()) {
          GetIt.instance.registerSingleton<UserDataRepository>(repo);
        }
        addTearDown(() {
          if (GetIt.instance.isRegistered<UserDataRepository>()) {
            GetIt.instance.unregister<UserDataRepository>();
          }
        });

        when(() => mockGetContentListUseCase(any())).thenAnswer(
          (_) async => const ContentListResult(
            contents: [],
            currentPage: 1,
            totalPages: 1,
            totalCount: 0,
          ),
        );
        when(
          () =>
              mockSearchContentUseCase(any(), onCancel: any(named: 'onCancel')),
        ).thenThrow(const ContentNotFoundException());

        contentBloc.add(const ContentClearSearchEvent(sourceId: 'src-1'));
        // Newer query starts while clear-search is still in its pref await.
        contentBloc.add(ContentSearchEvent(const SearchFilter()));
        await Future<void>.delayed(const Duration(milliseconds: 150));

        final state = contentBloc.state;
        expect(state, isA<ContentError>());
        expect((state as ContentError).errorType, ContentErrorType.notFound);
        // The older clear-search must abort after the pref await instead of
        // allocating a fresh generation that supersedes the newer search.
        verifyNever(() => mockGetContentListUseCase(any()));
      },
    );

    test(
      'superseded failing search does not emit stale ContentError',
      () async {
        var calls = 0;
        when(
          () =>
              mockSearchContentUseCase(any(), onCancel: any(named: 'onCancel')),
        ).thenAnswer((_) async {
          calls++;
          if (calls == 1) {
            await Future<void>.delayed(const Duration(milliseconds: 60));
            throw const ContentNotFoundException();
          }
          return const ContentListResult(
            contents: [],
            currentPage: 1,
            totalPages: 1,
            totalCount: 0,
          );
        });

        contentBloc.add(ContentSearchEvent(const SearchFilter()));
        contentBloc.add(ContentSearchEvent(const SearchFilter()));
        await Future<void>.delayed(const Duration(milliseconds: 150));

        expect(contentBloc.state, isA<ContentEmpty>());
      },
    );

    test(
      'PlatformException WEBVIEW_PROXY Timed out maps to network (retryable)',
      () async {
        when(
          () =>
              mockSearchContentUseCase(any(), onCancel: any(named: 'onCancel')),
        ).thenThrow(
          PlatformException(
            code: 'WEBVIEW_PROXY',
            message: 'Timed out waiting for WebView',
          ),
        );

        contentBloc.add(ContentSearchEvent(const SearchFilter()));
        await Future<void>.delayed(const Duration(milliseconds: 30));

        final state = contentBloc.state;
        expect(state, isA<ContentError>());
        final error = state as ContentError;
        expect(error.errorType, ContentErrorType.network);
        expect(error.canRetry, isTrue);
      },
    );
  });

  group('ContentBloc refresh preserves explicitSourceId', () {
    test('refresh event re-dispatches with explicit source intact', () async {
      contentBloc.emit(
        const ContentLoaded(
          contents: [],
          currentPage: 2,
          totalPages: 5,
          totalCount: 50,
          hasNext: true,
          hasPrevious: true,
          sortBy: SortOption.newest,
          searchFilter: SearchFilter(
            query: 'alice',
            page: 2,
            explicitSourceId: 'source-a',
          ),
        ),
      );
      when(
        () => mockSearchContentUseCase(any(), onCancel: any(named: 'onCancel')),
      ).thenAnswer(
        (_) async => const ContentListResult(
          contents: [],
          currentPage: 1,
          totalPages: 1,
          totalCount: 0,
        ),
      );

      contentBloc.add(const ContentRefreshEvent(currentPage: 1));
      await Future<void>.delayed(const Duration(milliseconds: 30));

      final captured = verify(
        () => mockSearchContentUseCase(
          captureAny(),
          onCancel: any(named: 'onCancel'),
        ),
      ).captured;
      expect((captured.single as SearchFilter).explicitSourceId, 'source-a');
    });
  });
}
