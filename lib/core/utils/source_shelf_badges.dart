import '../../domain/entities/reader_badge.dart' show isHentaiSource;
import '../../domain/value_objects/source_video_layout.dart';
import '../../domain/value_objects/watch_role.dart';

/// Shelf category for the Source Installer lists: which filter chip a source
/// belongs to and which category badge it shows.
enum SourceShelfCategory { komik, hybrid, movie }

/// Safety boundary shown as an explicit badge on EVERY source row.
enum SourceSafety { sfw, mixed, adult }

/// Sources shipping both manga and video catalogs (never pure-watching).
const Set<String> hybridWatchSourceIds = <String>{
  'mangadistrict',
  'cosplaytele',
  'mitaku',
};

/// Category for a source row. `watchRole`/video layout win (movie shelf);
/// explicit hybrids and `contentType: all` fall to hybrid; everything else
/// is Komik (reading).
SourceShelfCategory shelfCategoryFor({
  required String sourceId,
  WatchRole? watchRole,
  SourceVideoLayout? videoLayout,
  String? contentType,
}) {
  final normalizedId = sourceId.trim().toLowerCase();
  if (watchRole != null || (videoLayout != null && videoLayout.isVideo)) {
    return SourceShelfCategory.movie;
  }
  if (hybridWatchSourceIds.contains(normalizedId)) {
    return SourceShelfCategory.hybrid;
  }
  final ct = contentType?.trim().toLowerCase() ?? '';
  if (ct == 'all' || ct.contains('all')) {
    return SourceShelfCategory.hybrid;
  }
  return SourceShelfCategory.komik;
}

/// Safety badge for a source row. Explicit `exposure` wins; otherwise the
/// watch role decides (adult role = 18+), known adult manga sources
/// ([isHentaiSource]) and adult-flavored content types are 18+, video-shelf
/// entries without an explicit exposure stay conservative (`mixed`), plain
/// komik defaults to `sfw`.
SourceSafety shelfSafetyFor({
  required String sourceId,
  WatchRole? watchRole,
  WatchExposure? exposure,
  SourceVideoLayout? videoLayout,
  String? contentType,
}) {
  if (exposure != null) {
    return switch (exposure) {
      WatchExposure.sfw => SourceSafety.sfw,
      WatchExposure.mixedAdult => SourceSafety.mixed,
      WatchExposure.adult => SourceSafety.adult,
    };
  }
  if (watchRole == WatchRole.adult) return SourceSafety.adult;
  if (isHentaiSource(sourceId)) return SourceSafety.adult;
  final ct = contentType?.trim().toLowerCase() ?? '';
  final explicitAdult =
      ct.contains('hentai') ||
      ct.contains('adult') ||
      ct.contains('18+') ||
      (ct.contains('doujin') && ct.contains('video'));
  if (explicitAdult) return SourceSafety.adult;
  final isVideo =
      watchRole != null || (videoLayout != null && videoLayout.isVideo);
  if (isVideo || hybridWatchSourceIds.contains(sourceId.trim().toLowerCase())) {
    return SourceSafety.mixed;
  }
  return SourceSafety.sfw;
}
