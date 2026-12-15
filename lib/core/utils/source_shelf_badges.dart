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

const List<String> _explicitAdultIdTokens = <String>[
  'hentai',
  'hanime',
  'doujin',
  '18',
  'porn',
  'xxx',
  'nsfw',
  'adult',
  'jav',
  'dewasa',
];

/// Category for a source row. Explicit [contentMode] (`read` | `stream` |
/// `hybrid`) wins; otherwise `watchRole`/video layout map to `movie` (Stream),
/// explicit hybrids and `contentType: all` fall to `hybrid`, and everything
/// else stays `komik` (Read).
SourceShelfCategory shelfCategoryFor({
  required String sourceId,
  String? contentMode,
  WatchRole? watchRole,
  SourceVideoLayout? videoLayout,
  String? contentType,
}) {
  final mode = contentMode?.trim().toLowerCase();
  if (mode == 'read') return SourceShelfCategory.komik;
  if (mode == 'stream') return SourceShelfCategory.movie;
  if (mode == 'hybrid') return SourceShelfCategory.hybrid;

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
/// watch role decides (`adult` = 18+), known adult manga sources
/// ([isHentaiSource]), `doujinshi` / explicit 18+ content types and IDs map to
/// `adult` (never falling through to `sfw`), unverified video/hybrid entries
/// stay conservative (`mixed`), and plain komik defaults to `sfw`.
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
  final normalizedId = sourceId.trim().toLowerCase();
  if (isHentaiSource(normalizedId)) return SourceSafety.adult;
  final ct = contentType?.trim().toLowerCase() ?? '';
  final explicitAdultType =
      ct.contains('hentai') ||
      ct.contains('adult') ||
      ct.contains('18+') ||
      ct.contains('nsfw') ||
      ct.contains('doujin');
  if (explicitAdultType) return SourceSafety.adult;
  if (_explicitAdultIdTokens.any(normalizedId.contains)) {
    return SourceSafety.adult;
  }
  final isVideo =
      watchRole != null || (videoLayout != null && videoLayout.isVideo);
  if (isVideo || hybridWatchSourceIds.contains(normalizedId)) {
    return SourceSafety.mixed;
  }
  return SourceSafety.sfw;
}
