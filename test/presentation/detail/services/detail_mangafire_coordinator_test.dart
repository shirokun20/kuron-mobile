import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:nhasixapp/presentation/detail/state/detail_cubit.dart';
import 'package:nhasixapp/presentation/detail/services/detail_mangafire_coordinator.dart';

class MockDetailCubit extends Mock implements DetailCubit {}

void main() {
  late MockDetailCubit mockDetailCubit;
  late DetailMangaFireCoordinator coordinator;

  setUp(() {
    mockDetailCubit = MockDetailCubit();
    when(() => mockDetailCubit.state).thenReturn(const DetailInitial());
    coordinator = DetailMangaFireCoordinator(detailCubit: mockDetailCubit);
  });

  group('DetailMangaFireCoordinator', () {
    test('initial state is correct', () {
      expect(coordinator.selectedType, 'Chapter');
      expect(coordinator.isLoadingLane, isFalse);
    });

    test('extractAvailableLanguageKeys sorts and removes empty keys', () {
      final content = Content(
        id: '1',
        title: 'Test Content',
        sourceId: 'mangafire',
        url: '',
        coverUrl: '',
        artists: const [],
        characters: const [],
        parodies: const [],
        groups: const [],
        language: '',
        pageCount: 0,
        imageUrls: const [],
        uploadDate: DateTime(2020),
        tags: [
          const Tag(
            id: 1,
            count: 0,
            name: 'en',
            type: '__mangafire_chapter_language',
          ),
          const Tag(
            id: 1,
            count: 0,
            name: 'fr',
            type: '__mangafire_chapter_language',
          ),
          const Tag(
            id: 1,
            count: 0,
            name: '',
            type: '__mangafire_chapter_language',
          ), // Should be ignored
        ],
      );

      final keys = coordinator.extractAvailableLanguageKeys(content);
      expect(keys, ['en', 'fr', 'unknown']);
    });

    test('hasGroup returns true if group is present in tags', () {
      final content = Content(
        id: '1',
        title: 'Test Content',
        sourceId: 'mangafire',
        url: '',
        coverUrl: '',
        artists: const [],
        characters: const [],
        parodies: const [],
        groups: const [],
        language: '',
        pageCount: 0,
        imageUrls: const [],
        uploadDate: DateTime(2020),
        tags: [
          const Tag(
            id: 1,
            count: 0,
            name: 'Volume',
            type: '__mangafire_chapter_group',
          ),
        ],
      );

      expect(coordinator.hasGroup(content, 'Volume'), isTrue);
      expect(coordinator.hasGroup(content, 'Chapter'), isFalse);
    });

    test('resolveSelectedLanguage falls back to en if available', () {
      final content = Content(
        id: '1',
        title: 'Test',
        sourceId: 'mangafire',
        url: '',
        coverUrl: '',
        artists: const [],
        characters: const [],
        parodies: const [],
        groups: const [],
        language: 'it',
        pageCount: 0,
        imageUrls: const [],
        uploadDate: DateTime(2020),
        tags: [
          const Tag(
            id: 1,
            count: 0,
            name: 'en',
            type: '__mangafire_chapter_language',
          ),
          const Tag(
            id: 1,
            count: 0,
            name: 'fr',
            type: '__mangafire_chapter_language',
          ),
        ],
      );

      final lang = coordinator.resolveSelectedLanguage(content);
      expect(lang, 'en');
    });

    test('resolveSelectedLanguage defaults to en even when content.language is another language', () {
      final content = Content(
        id: '1',
        title: 'Test',
        sourceId: 'mangafire',
        url: '',
        coverUrl: '',
        artists: const [],
        characters: const [],
        parodies: const [],
        groups: const [],
        language: 'es-la',
        pageCount: 0,
        imageUrls: const [],
        uploadDate: DateTime(2020),
        tags: [
          const Tag(
            id: 1,
            count: 0,
            name: 'es-la',
            type: '__mangafire_chapter_language',
          ),
          const Tag(
            id: 1,
            count: 0,
            name: 'en',
            type: '__mangafire_chapter_language',
          ),
        ],
      );

      final lang = coordinator.resolveSelectedLanguage(content);
      expect(lang, 'en');
    });

    test(
      'loadLaneIfNeeded calls loadChapterLane and updates loading state',
      () async {
        when(
          () => mockDetailCubit.loadChapterLane(
            language: any(named: 'language'),
            scanGroup: any(named: 'scanGroup'),
          ),
        ).thenAnswer((_) async {});

        final content = Content(
          id: '1',
          title: 'Test Content',
          sourceId: 'mangafire',
          url: '',
          coverUrl: '',
          artists: const [],
          characters: const [],
          parodies: const [],
          groups: const [],
          language: '',
          pageCount: 0,
          imageUrls: const [],
          uploadDate: DateTime(2020),
          chapters: const [],
          tags: const [],
        );

        // We don't await immediately to check loading state
        final future = coordinator.loadLaneIfNeeded(
          content: content,
          languageKey: 'en',
          scanGroup: 'Chapter',
        );

        expect(coordinator.isLoadingLane, isTrue);
        await future;
        expect(coordinator.isLoadingLane, isFalse);

        verify(
          () => mockDetailCubit.loadChapterLane(
            language: 'en',
            scanGroup: 'Chapter',
          ),
        ).called(1);
      },
    );

    test('loadLaneIfNeeded queues latest distinct request while another lane is in flight', () async {
      final firstCompleter = Completer<void>();
      var callCount = 0;
      when(
        () => mockDetailCubit.loadChapterLane(
          language: any(named: 'language'),
          scanGroup: any(named: 'scanGroup'),
        ),
      ).thenAnswer((invocation) async {
        callCount++;
        if (callCount == 1) {
          await firstCompleter.future;
        }
      });

      final content = Content(
        id: '1',
        title: 'Test Content',
        sourceId: 'mangafire',
        url: '',
        coverUrl: '',
        artists: const [],
        characters: const [],
        parodies: const [],
        groups: const [],
        language: '',
        pageCount: 0,
        imageUrls: const [],
        uploadDate: DateTime(2020),
        chapters: const [],
        tags: const [],
      );

      final first = coordinator.loadLaneIfNeeded(
        content: content,
        languageKey: 'en',
        scanGroup: 'Volume',
      );
      expect(coordinator.isLoadingLane, isTrue);

      // Switch to Chapter while Volume is still in flight — must NOT drop!
      await coordinator.loadLaneIfNeeded(
        content: content,
        languageKey: 'en',
        scanGroup: 'Chapter',
      );

      firstCompleter.complete();
      await first;

      verify(
        () => mockDetailCubit.loadChapterLane(
          language: 'en',
          scanGroup: 'Volume',
        ),
      ).called(1);
      verify(
        () => mockDetailCubit.loadChapterLane(
          language: 'en',
          scanGroup: 'Chapter',
        ),
      ).called(1);
      expect(coordinator.isLoadingLane, isFalse);
    });

    test(
      'onTypeSelected mid-fetch queues full bounded ordered language selection',
      () async {
        final firstCompleter = Completer<void>();
        final calls = <String>[];
        when(
          () => mockDetailCubit.loadChapterLane(
            language: any(named: 'language'),
            scanGroup: any(named: 'scanGroup'),
          ),
        ).thenAnswer((invocation) async {
          final lang = invocation.namedArguments[#language] as String;
          final group = invocation.namedArguments[#scanGroup] as String;
          calls.add('$group:$lang');
          if (calls.length == 1) {
            await firstCompleter.future;
          }
        });

        final content = Content(
          id: '1',
          title: 'Test Content',
          sourceId: 'mangafire',
          url: '',
          coverUrl: '',
          artists: const [],
          characters: const [],
          parodies: const [],
          groups: const [],
          language: '',
          pageCount: 0,
          imageUrls: const [],
          uploadDate: DateTime(2020),
          chapters: const [],
          tags: const [
            Tag(
              id: 1,
              count: 0,
              name: 'en',
              type: '__mangafire_chapter_language',
            ),
            Tag(
              id: 2,
              count: 0,
              name: 'es-la',
              type: '__mangafire_chapter_language',
            ),
            Tag(
              id: 3,
              count: 0,
              name: 'ja',
              type: '__mangafire_chapter_language',
            ),
          ],
        );

        final first = coordinator.loadLaneIfNeeded(
          content: content,
          languageKey: 'en',
          scanGroup: 'Chapter',
        );
        expect(coordinator.isLoadingLane, isTrue);

        await coordinator.onTypeSelected(content, 'Volume');
        firstCompleter.complete();
        await first;

        expect(calls, ['Chapter:en', 'Volume:en', 'Volume:es-la', 'Volume:ja']);
        expect(coordinator.isLoadingLane, isFalse);
      },
    );
  });
}
