import 'package:flutter_test/flutter_test.dart';
import 'package:nhasixapp/core/utils/source_shelf_badges.dart';
import 'package:nhasixapp/domain/value_objects/source_video_layout.dart';
import 'package:nhasixapp/domain/value_objects/watch_role.dart';

void main() {
  group('shelfCategoryFor', () {
    test('watch role or video layout wins the movie shelf', () {
      expect(
        shelfCategoryFor(sourceId: 'lk21', watchRole: WatchRole.movie),
        SourceShelfCategory.movie,
      );
      expect(
        shelfCategoryFor(
          sourceId: 'samehadaku',
          videoLayout: SourceVideoLayout.poster,
        ),
        SourceShelfCategory.movie,
      );
    });

    test('known hybrids and contentType all map to hybrid', () {
      expect(
        shelfCategoryFor(sourceId: 'mangadistrict'),
        SourceShelfCategory.hybrid,
      );
      expect(
        shelfCategoryFor(sourceId: 'nhentai', contentType: 'all'),
        SourceShelfCategory.hybrid,
      );
    });

    test('plain reading sources stay komik', () {
      expect(shelfCategoryFor(sourceId: 'nhentai'), SourceShelfCategory.komik);
    });

    test('explicit contentMode wins over watchRole and hybrid fallback', () {
      expect(
        shelfCategoryFor(
          sourceId: 'iwara',
          contentMode: 'hybrid',
          watchRole: WatchRole.adult,
        ),
        SourceShelfCategory.hybrid,
      );
      expect(
        shelfCategoryFor(sourceId: 'anichin', contentMode: 'stream'),
        SourceShelfCategory.movie,
      );
      expect(
        shelfCategoryFor(sourceId: 'mangadistrict', contentMode: 'read'),
        SourceShelfCategory.komik,
      );
    });
  });

  group('shelfSafetyFor', () {
    test('explicit exposure wins', () {
      expect(
        shelfSafetyFor(sourceId: 'x', exposure: WatchExposure.adult),
        SourceSafety.adult,
      );
      expect(
        shelfSafetyFor(sourceId: 'x', exposure: WatchExposure.mixedAdult),
        SourceSafety.mixed,
      );
      expect(
        shelfSafetyFor(sourceId: 'x', exposure: WatchExposure.sfw),
        SourceSafety.sfw,
      );
    });

    test('adult watch role and known adult manga sources are 18+', () {
      expect(
        shelfSafetyFor(sourceId: 'hanime', watchRole: WatchRole.adult),
        SourceSafety.adult,
      );
      expect(shelfSafetyFor(sourceId: 'nhentai'), SourceSafety.adult);
      expect(shelfSafetyFor(sourceId: 'ehentai'), SourceSafety.adult);
    });

    test('unverified video entries stay conservative mixed', () {
      expect(
        shelfSafetyFor(sourceId: 'lk21', watchRole: WatchRole.movie),
        SourceSafety.mixed,
      );
      expect(shelfSafetyFor(sourceId: 'mangadistrict'), SourceSafety.mixed);
    });

    test('plain komik defaults to sfw', () {
      expect(
        shelfSafetyFor(sourceId: 'komikcast', contentType: 'manga'),
        SourceSafety.sfw,
      );
    });

    test('doujinshi and explicit 18+ sources never fall through to sfw', () {
      expect(
        shelfSafetyFor(sourceId: 'asmhentai', contentType: 'doujinshi'),
        SourceSafety.adult,
      );
      expect(
        shelfSafetyFor(sourceId: 'customsite', contentType: 'doujinshi'),
        SourceSafety.adult,
      );
      expect(
        shelfSafetyFor(sourceId: 'customsite', contentType: '18+'),
        SourceSafety.adult,
      );
      expect(
        shelfSafetyFor(sourceId: 'customsite', contentType: 'nsfw'),
        SourceSafety.adult,
      );
      expect(
        shelfSafetyFor(sourceId: 'manga18free', contentType: 'manga'),
        SourceSafety.adult,
      );
      expect(
        shelfSafetyFor(sourceId: 'porntasia', contentType: 'anime'),
        SourceSafety.adult,
      );
      expect(
        shelfSafetyFor(sourceId: 'javguru', contentType: 'anime'),
        SourceSafety.adult,
      );
    });
  });
}
