// ignore_for_file: prefer_initializing_formals
import '../../domain/value_objects/source_video_layout.dart';
import 'config_models.dart';
import 'remote_config_service.dart';

/// Resolves the presentation [SourceVideoLayout] for a given source ID.
///
/// Precedence:
/// 1. Explicit valid `ui.videoLayout` in the installed local config (including `none`).
/// 2. Explicit valid `meta.videoLayout` in the loaded manifest.
/// 3. Legacy Hanime catalog mode (`adapterConfig.mode == 'hanime_catalog_v11'`) -> `tube`.
/// 4. Manifest `meta.contentType == 'anime'` or audited legacy anime source IDs -> `poster`.
/// 5. Fallback -> `none`.
///
/// Note: having `reader.video` in raw config alone does NOT activate a video
/// profile, preserving mixed image/video sources such as mangadistrict,
/// cosplaytele, and mitaku.
class SourceVideoProfileResolver {
  SourceVideoProfileResolver({
    required RemoteConfigService remoteConfigService,
  }) : _remoteConfigService = remoteConfigService;

  final RemoteConfigService _remoteConfigService;

  /// Audited snapshot of legacy anime/video source IDs from `kuron-extensions`
  /// (`meta.contentType == 'anime'`) so offline installs, uninstalled sources,
  /// and unavailable registries still classify existing history/favorites rows.
  static const Set<String> legacyAnimeSourceIds = <String>{
    'aicuncao',
    'aidorama',
    'ailieyan',
    'aimiqin',
    'airugutv',
    'aiyemu',
    'anichin',
    'anihentai',
    'animeindo',
    'animexin',
    'anisail',
    'anoboy',
    'dutamovie21',
    'erodrama',
    'hanime',
    'hanime1',
    'hentaibros',
    'hentaigasm',
    'hentaihaven',
    'hentaimama',
    'hentaimoon',
    'hentaiocean',
    'hentaitube',
    'hentaiworld',
    'hstream',
    'javguru',
    'javtiful',
    'lk21',
    'missav',
    'ngefilm',
    'nontonanimeid',
    'oppaistream',
    'oploverz',
    'otakudesu',
    'pusatfilm21',
    'rule34video',
    'samehadaku',
    'sfmcompile',
    'sukebei',
    'underhentai',
  };

  /// Returns the resolved presentation layout for [sourceId].
  SourceVideoLayout layoutFor(String sourceId) {
    final normalizedId = sourceId.trim().toLowerCase();
    if (normalizedId.isEmpty) {
      return SourceVideoLayout.none;
    }

    // 1. Installed local config (typed UiConfig first, then raw ui.videoLayout).
    final config = _remoteConfigService.getConfig(sourceId) ??
        _remoteConfigService.getConfig(normalizedId);
    final typedLayout = config?.ui?.videoLayout;
    if (typedLayout != null) {
      return typedLayout;
    }

    final rawConfig = _remoteConfigService.getRawConfig(sourceId) ??
        _remoteConfigService.getRawConfig(normalizedId);
    final rawUi = rawConfig?['ui'];
    if (rawUi is Map) {
      final rawLayout = SourceVideoLayout.tryParse(rawUi['videoLayout']);
      if (rawLayout != null) {
        return rawLayout;
      }
    }

    // 2. Loaded manifest metadata.
    final manifestEntry = _findManifestEntry(normalizedId);
    final manifestLayout = manifestEntry?.meta?.videoLayout;
    if (manifestLayout != null) {
      return manifestLayout;
    }

    // 3. Legacy Hanime mode on installed config.
    final adapterConfig = rawConfig?['adapterConfig'];
    if (adapterConfig is Map) {
      final mode = adapterConfig['mode']?.toString().trim().toLowerCase();
      if (mode == 'hanime_catalog_v11') {
        return SourceVideoLayout.tube;
      }
    }

    // 4. Manifest contentType == 'anime' or legacy audited snapshot.
    final contentType =
        manifestEntry?.meta?.contentType?.trim().toLowerCase();
    if (contentType == 'anime' ||
        legacyAnimeSourceIds.contains(normalizedId)) {
      return SourceVideoLayout.poster;
    }

    // 5. Default reading layout.
    return SourceVideoLayout.none;
  }

  /// Convenience helper: whether [sourceId] resolves to a video layout.
  bool isVideoSource(String sourceId) => layoutFor(sourceId).isVideo;

  SourceManifestEntry? _findManifestEntry(String normalizedId) {
    final sources = _remoteConfigService.manifest?.installableSources;
    if (sources == null) return null;
    for (final entry in sources) {
      if (entry.id.trim().toLowerCase() == normalizedId) {
        return entry;
      }
    }
    return null;
  }
}
