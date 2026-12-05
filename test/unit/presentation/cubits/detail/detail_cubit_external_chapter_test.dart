import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:logger/logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/services/image_metadata_service.dart';
import 'package:nhasixapp/core/services/language_service.dart';
import 'package:nhasixapp/core/services/source_auth_service.dart';
import 'package:nhasixapp/core/utils/offline_content_manager.dart';
import 'package:nhasixapp/domain/repositories/repositories.dart';
import 'package:nhasixapp/domain/usecases/usecases.dart';
import 'package:nhasixapp/presentation/cubits/comments/comments_cubit.dart';
import 'package:nhasixapp/presentation/cubits/detail/detail_cubit.dart';

class _MockGetContentDetailUseCase extends Mock
    implements GetContentDetailUseCase {}

class _MockGetRelatedContentUseCase extends Mock
    implements GetRelatedContentUseCase {}

class _MockGetContentChaptersUseCase extends Mock
    implements GetContentChaptersUseCase {}

class _MockAddToFavoritesUseCase extends Mock
    implements AddToFavoritesUseCase {}

class _MockRemoveFromFavoritesUseCase extends Mock
    implements RemoveFromFavoritesUseCase {}

class _MockUserDataRepository extends Mock implements UserDataRepository {}

class _MockImageMetadataService extends Mock implements ImageMetadataService {}

class _MockContentSourceRegistry extends Mock
    implements ContentSourceRegistry {}

class _MockOfflineContentManager extends Mock
    implements OfflineContentManager {}

class _MockSourceAuthService extends Mock implements SourceAuthService {}

class _MockRemoteConfigService extends Mock implements RemoteConfigService {}

class _MockLanguageService extends Mock implements LanguageService {}

class _MockCommentsCubit extends Mock implements CommentsCubit {}

class _MockContentSource extends Mock implements ContentSource {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const urlLauncherChannel = MethodChannel('plugins.flutter.io/url_launcher');
  final launchedUrls = <String>[];

  setUp(() {
    launchedUrls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(urlLauncherChannel, (MethodCall call) async {
          if (call.method == 'canLaunch') {
            return true;
          }
          if (call.method == 'launch' || call.method == 'launchUrl') {
            final args = call.arguments as Map<Object?, Object?>;
            final url = args['url']?.toString();
            if (url != null) launchedUrls.add(url);
            return true;
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(urlLauncherChannel, null);
  });

  test('DetailCubit.openChapter launches externalUrl with zero atHome/download calls, while internal chapter uses getChapterImages', () async {
    final registry = _MockContentSourceRegistry();
    final source = _MockContentSource();
    final offline = _MockOfflineContentManager();
    when(() => offline.isContentAvailableOffline(any()))
        .thenAnswer((_) async => false);
    when(() => registry.getSource('mangadex')).thenReturn(source);
    when(() => source.getChapterImages('uuid-internal')).thenAnswer(
      (_) async => const ChapterData(
        images: ['https://uploads.mangadex.org/data/abc/01.jpg'],
      ),
    );

    final cubit = DetailCubit(
      getContentDetailUseCase: _MockGetContentDetailUseCase(),
      getRelatedContentUseCase: _MockGetRelatedContentUseCase(),
      getContentChaptersUseCase: _MockGetContentChaptersUseCase(),
      addToFavoritesUseCase: _MockAddToFavoritesUseCase(),
      removeFromFavoritesUseCase: _MockRemoveFromFavoritesUseCase(),
      userDataRepository: _MockUserDataRepository(),
      imageMetadataService: _MockImageMetadataService(),
      contentSourceRegistry: registry,
      offlineContentManager: offline,
      sourceAuthService: _MockSourceAuthService(),
      remoteConfigService: _MockRemoteConfigService(),
      languageService: _MockLanguageService(),
      commentsCubitFactory: () => _MockCommentsCubit(),
      logger: Logger(),
    );

    const externalChapter = Chapter(
      id: 'uuid-ext',
      title: 'Vol.1 Ch.144',
      url: 'https://mangaplus.shueisha.co.jp/viewer/1030916',
      language: 'en',
      externalUrl: 'https://mangaplus.shueisha.co.jp/viewer/1030916',
      pages: 0,
    );
    const internalChapter = Chapter(
      id: 'uuid-internal',
      title: 'Vol.1 Ch.42',
      url: 'uuid-internal',
      language: 'fr',
      pages: 48,
    );

    final content = Content(
      id: '6b958848-c885-4735-9201-12ee77abcb3c',
      sourceId: 'mangadex',
      title: 'SPY x FAMILY',
      coverUrl: 'https://mangadex.org/covers/spy.jpg',
      tags: const [],
      artists: const [],
      characters: const [],
      parodies: const [],
      groups: const [],
      language: 'ja',
      pageCount: 0,
      imageUrls: const [],
      uploadDate: DateTime(2025, 1, 1),
      chapters: const [externalChapter, internalChapter],
    );

    cubit.emit(
      DetailLoaded(
        content: content,
        isFavorited: false,
        lastUpdated: DateTime(2025, 1, 1),
      ),
    );

    // 1) Tap external chapter -> launches external URL, zero getChapterImages / atHome calls.
    await cubit.openChapter(externalChapter);
    expect(launchedUrls, ['https://mangaplus.shueisha.co.jp/viewer/1030916']);
    verifyNever(() => registry.getSource(any()));
    verifyNever(() => source.getChapterImages(any()));
    expect(cubit.state, isA<DetailLoaded>());

    // 2) Tap internal chapter -> calls source.getChapterImages (atHome) and emits DetailReaderReady.
    await cubit.openChapter(internalChapter);
    verify(() => source.getChapterImages('uuid-internal')).called(1);
    expect(launchedUrls, hasLength(1));
    expect(cubit.state, isA<DetailReaderReady>());

    await cubit.close();
  });
}
