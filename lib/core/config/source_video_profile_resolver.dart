// ignore_for_file: prefer_initializing_formals
import '../../domain/entities/video_rail_section.dart';
import '../../domain/value_objects/source_video_layout.dart';
import '../../domain/value_objects/watch_role.dart';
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
    String? Function(String url)? bypassUserAgentForUrl,
  }) : _remoteConfigService = remoteConfigService,
       _bypassUserAgentForUrl = bypassUserAgentForUrl;

  final RemoteConfigService _remoteConfigService;

  /// Stored bypass-session UA lookup (Item #242 Fix A), wired in DI to
  /// `WebViewSessionAdapter.getCachedUserAgentForUrl`. Null in tests /
  /// layout-only callers: `requiresBypass` sources then resolve to the
  /// stock WebView UA (config desktop UA stripped), never the config UA.
  final String? Function(String url)? _bypassUserAgentForUrl;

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
    final config =
        _remoteConfigService.getConfig(sourceId) ??
        _remoteConfigService.getConfig(normalizedId);
    final typedLayout = config?.ui?.videoLayout;
    if (typedLayout != null) {
      return typedLayout;
    }

    final rawConfig =
        _remoteConfigService.getRawConfig(sourceId) ??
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
    final contentType = manifestEntry?.meta?.contentType?.trim().toLowerCase();
    if (contentType == 'anime' || legacyAnimeSourceIds.contains(normalizedId)) {
      return SourceVideoLayout.poster;
    }

    // 5. Default reading layout.
    return SourceVideoLayout.none;
  }

  /// Convenience helper: whether [sourceId] resolves to a video layout.
  bool isVideoSource(String sourceId) => layoutFor(sourceId).isVideo;

  /// Sources excluded from the pure-watching flow even if a config someday
  /// declares a watch role for them: image/video hybrids plus the
  /// non-streaming torrent index (no video-only browse/playback contract).
  static const Set<String> excludedWatchSourceIds = <String>{
    'mangadistrict',
    'cosplaytele',
    'mitaku',
    'sukebei',
  };

  /// Audited watch-role fallback for the 39 pure-watching sources
  /// (2026-12-08 live audit). Explicit `ui.watchRole` / `meta.watchRole`
  /// always wins over this snapshot.
  static const Map<String, WatchRole> _auditedWatchRoles = <String, WatchRole>{
    // SFW anime (9).
    'nontonanimeid': WatchRole.anime,
    'samehadaku': WatchRole.anime,
    'otakudesu': WatchRole.anime,
    'anichin': WatchRole.anime,
    'animexin': WatchRole.anime,
    'anisail': WatchRole.anime,
    'anoboy': WatchRole.anime,
    'oploverz': WatchRole.anime,
    'animeindo': WatchRole.anime,
    // SFW / clean-home movies & drama (5).
    'lk21': WatchRole.movie,
    'dutamovie21': WatchRole.movie,
    'ngefilm': WatchRole.movie,
    'pusatfilm21': WatchRole.movie,
    'aidorama': WatchRole.movie,
    // Adult-exposing movie/drama (6): catalog domain is still movies,
    // but exposure gates them behind the adult unlock.
    'erodrama': WatchRole.movie,
    'airugutv': WatchRole.movie,
    'aicuncao': WatchRole.movie,
    'aiyemu': WatchRole.movie,
    'aimiqin': WatchRole.movie,
    'ailieyan': WatchRole.movie,
    // Adult video (19 pure streaming).
    'hanime': WatchRole.adult,
    'hanime1': WatchRole.adult,
    'hentaihaven': WatchRole.adult,
    'hentaimama': WatchRole.adult,
    'hentaimoon': WatchRole.adult,
    'hentaiworld': WatchRole.adult,
    'underhentai': WatchRole.adult,
    'hstream': WatchRole.adult,
    'oppaistream': WatchRole.adult,
    'rule34video': WatchRole.adult,
    'sfmcompile': WatchRole.adult,
    'javguru': WatchRole.adult,
    'javtiful': WatchRole.adult,
    'missav': WatchRole.adult,
    'anihentai': WatchRole.adult,
    'hentaibros': WatchRole.adult,
    'hentaigasm': WatchRole.adult,
    'hentaiocean': WatchRole.adult,
    'hentaitube': WatchRole.adult,
  };

  /// Audited exposure fallback (same audit). Unlisted IDs fall back to
  /// [WatchExposure.mixedAdult] when they look like watch candidates and to
  /// [WatchExposure.sfw] otherwise — see [exposureFor].
  static const Set<String> _auditedSfwSourceIds = <String>{
    'nontonanimeid',
    'samehadaku',
    'otakudesu',
    'anichin',
    'animexin',
    'anisail',
    'anoboy',
    'oploverz',
    'animeindo',
    'lk21',
    'dutamovie21',
    'ngefilm',
    'pusatfilm21',
    'aidorama',
  };

  static const Set<String> _auditedAdultSourceIds = <String>{
    'erodrama',
    'hanime',
    'hanime1',
    'hentaihaven',
    'hentaimama',
    'hentaimoon',
    'hentaiworld',
    'underhentai',
    'hstream',
    'oppaistream',
    'rule34video',
    'sfmcompile',
    'javguru',
    'javtiful',
    'missav',
    'anihentai',
    'hentaibros',
    'hentaigasm',
    'hentaiocean',
    'hentaitube',
  };

  static const Set<String> _auditedMixedAdultSourceIds = <String>{
    'airugutv',
    'aicuncao',
    'aiyemu',
    'aimiqin',
    'ailieyan',
  };

  /// Positive pure-watching classification: `true` only for sources with a
  /// resolved [WatchRole]. Mixed hybrids and `sukebei` always return `false`.
  bool isPureWatchingSource(String sourceId) => roleFor(sourceId) != null;

  /// Resolved catalog domain for [sourceId], or `null` when the source is
  /// outside the pure-watching flow.
  ///
  /// Precedence: explicit exclusion (always `null`) -> installed
  /// `ui.watchRole` (typed, then raw) -> manifest `meta.watchRole` ->
  /// audited snapshot -> `null`.
  WatchRole? roleFor(String sourceId) {
    final normalizedId = sourceId.trim().toLowerCase();
    if (normalizedId.isEmpty || excludedWatchSourceIds.contains(normalizedId)) {
      return null;
    }

    final config =
        _remoteConfigService.getConfig(sourceId) ??
        _remoteConfigService.getConfig(normalizedId);
    final typedRole = config?.ui?.watchRole;
    if (typedRole != null) return typedRole;

    final rawConfig =
        _remoteConfigService.getRawConfig(sourceId) ??
        _remoteConfigService.getRawConfig(normalizedId);
    final rawUi = rawConfig?['ui'];
    if (rawUi is Map) {
      final rawRole = WatchRole.tryParse(rawUi['watchRole']);
      if (rawRole != null) return rawRole;
    }

    final manifestRole = _findManifestEntry(normalizedId)?.meta?.watchRole;
    if (manifestRole != null) return manifestRole;

    return _auditedWatchRoles[normalizedId];
  }

  /// Resolved age-rating boundary for [sourceId].
  ///
  /// Precedence: installed `ui.exposure` (typed, then raw) ->
  /// manifest `meta.exposure` -> audited snapshot. Conservative fallback:
  /// excluded hybrids/indexes and any other watch candidate
  /// (resolved role, legacy anime ID, or video layout) default to
  /// [WatchExposure.mixedAdult] (gated); pure reading sources default to
  /// [WatchExposure.sfw] so the watch gate never locks reading.
  WatchExposure exposureFor(String sourceId) {
    final normalizedId = sourceId.trim().toLowerCase();
    if (normalizedId.isEmpty) return WatchExposure.sfw;

    final config =
        _remoteConfigService.getConfig(sourceId) ??
        _remoteConfigService.getConfig(normalizedId);
    final typedExposure = config?.ui?.exposure;
    if (typedExposure != null) return typedExposure;

    final rawConfig =
        _remoteConfigService.getRawConfig(sourceId) ??
        _remoteConfigService.getRawConfig(normalizedId);
    final rawUi = rawConfig?['ui'];
    if (rawUi is Map) {
      final rawExposure = WatchExposure.tryParse(rawUi['exposure']);
      if (rawExposure != null) return rawExposure;
    }

    final manifestExposure = _findManifestEntry(normalizedId)?.meta?.exposure;
    if (manifestExposure != null) return manifestExposure;

    if (_auditedSfwSourceIds.contains(normalizedId)) {
      return WatchExposure.sfw;
    }
    if (_auditedAdultSourceIds.contains(normalizedId)) {
      return WatchExposure.adult;
    }
    if (_auditedMixedAdultSourceIds.contains(normalizedId) ||
        excludedWatchSourceIds.contains(normalizedId)) {
      return WatchExposure.mixedAdult;
    }

    final isWatchCandidate =
        _auditedWatchRoles.containsKey(normalizedId) ||
        legacyAnimeSourceIds.contains(normalizedId) ||
        layoutFor(sourceId).isVideo;
    return isWatchCandidate ? WatchExposure.mixedAdult : WatchExposure.sfw;
  }

  /// Curated home rails for [sourceId], read from the installed config's
  /// `ui.homeRails` only (typed DTOs first, then raw JSON). Invalid entries
  /// (blank id/title/patternKey) are skipped. Never synthesized.
  List<VideoRailSpec> homeRailsFor(String sourceId) {
    final normalizedId = sourceId.trim().toLowerCase();
    if (normalizedId.isEmpty) return const [];

    final config =
        _remoteConfigService.getConfig(sourceId) ??
        _remoteConfigService.getConfig(normalizedId);
    final typedRails = config?.ui?.homeRails;
    if (typedRails != null && typedRails.isNotEmpty) {
      return _specsFromDtos(typedRails);
    }

    final rawConfig =
        _remoteConfigService.getRawConfig(sourceId) ??
        _remoteConfigService.getRawConfig(normalizedId);
    final rawUi = rawConfig?['ui'];
    if (rawUi is Map) {
      final rawRails = rawUi['homeRails'];
      if (rawRails is List) {
        final dtos = <VideoRailConfigDto>[];
        for (final entry in rawRails) {
          if (entry is Map<String, dynamic>) {
            try {
              dtos.add(VideoRailConfigDto.fromJson(entry));
            } catch (_) {
              // Skip malformed rail entries; one bad rail must not kill
              // the whole home.
            }
          }
        }
        if (dtos.isNotEmpty) return _specsFromDtos(dtos);
      }
    }
    return const [];
  }

  List<VideoRailSpec> _specsFromDtos(List<VideoRailConfigDto> dtos) {
    final specs = <VideoRailSpec>[];
    for (final dto in dtos) {
      if (!dto.isValid) continue;
      specs.add(
        VideoRailSpec(
          id: dto.id.trim(),
          title: dto.title.trim(),
          patternKey: dto.patternKey.trim(),
          params: _normalizeRailParams(dto.params),
          paginated: dto.paginated,
        ),
      );
    }
    return specs;
  }

  /// Normalizes rail params (`string -> string | list<string>`) into
  /// multi-value form. Non-string scalars are dropped; empty keys/values
  /// are omitted so the raw query builder stays clean.
  static Map<String, List<String>> _normalizeRailParams(
    Map<String, dynamic>? params,
  ) {
    if (params == null || params.isEmpty) return const {};
    final normalized = <String, List<String>>{};
    for (final entry in params.entries) {
      final key = entry.key.trim();
      if (key.isEmpty) continue;
      final value = entry.value;
      if (value is String) {
        final v = value.trim();
        if (v.isNotEmpty) normalized[key] = <String>[v];
      } else if (value is List) {
        final values = <String>[];
        for (final item in value) {
          if (item is String) {
            final v = item.trim();
            if (v.isNotEmpty) values.add(v);
          }
        }
        if (values.isNotEmpty) normalized[key] = values;
      }
    }
    return normalized;
  }

  /// Returns declarative WebView player overrides from `scraper.selectors.reader.video`.
  WebPlayerConfig webPlayerConfigFor(String sourceId) {
    final normalizedId = sourceId.trim().toLowerCase();
    if (normalizedId.isEmpty) return const WebPlayerConfig();
    final rawConfig =
        _remoteConfigService.getRawConfig(sourceId) ??
        _remoteConfigService.getRawConfig(normalizedId);
    return WebPlayerConfig.fromRawConfig(
      rawConfig,
      bypassUserAgent: _bypassUaFor(rawConfig),
    );
  }

  String? _bypassUaFor(Map<String, dynamic>? rawConfig) {
    final lookup = _bypassUserAgentForUrl;
    final baseUrl = rawConfig?['baseUrl']?.toString().trim() ?? '';
    if (lookup == null || baseUrl.isEmpty) return null;
    try {
      return lookup(baseUrl);
    } catch (_) {
      return null;
    }
  }

  /// Searchable side-menu directory list for [sourceId], read from the
  /// installed config's `ui.directory` only (typed DTO first, then raw
  /// JSON). Returns `null` when absent, disabled, or missing a usable
  /// `patternKey` — callers treat `null` as "no directory entry".
  /// Never synthesized: the config must declare it.
  DirectorySpec? directoryFor(String sourceId) {
    final normalizedId = sourceId.trim().toLowerCase();
    if (normalizedId.isEmpty) return null;

    final config =
        _remoteConfigService.getConfig(sourceId) ??
        _remoteConfigService.getConfig(normalizedId);
    final typed = config?.ui?.directory;
    if (typed != null) {
      if (!typed.isValid) return null;
      return DirectorySpec(
        sourceId: normalizedId,
        title: typed.title.trim(),
        icon: typed.icon?.trim(),
        patternKey: typed.patternKey.trim(),
        letterPatternKey: typed.letterPatternKey?.trim(),
        mode: typed.effectiveMode,
        layout: typed.effectiveLayout,
        cacheTtlHours: typed.cacheTtlHours,
        letters: typed.effectiveLetters,
      );
    }

    final rawConfig =
        _remoteConfigService.getRawConfig(sourceId) ??
        _remoteConfigService.getRawConfig(normalizedId);
    final rawUi = rawConfig?['ui'];
    if (rawUi is Map) {
      final rawDir = rawUi['directory'];
      if (rawDir is Map<String, dynamic>) {
        try {
          final dto = DirectoryConfigDto.fromJson(rawDir);
          if (!dto.isValid) return null;
          return DirectorySpec(
            sourceId: normalizedId,
            title: dto.title.trim(),
            icon: dto.icon?.trim(),
            patternKey: dto.patternKey.trim(),
            letterPatternKey: dto.letterPatternKey?.trim(),
            mode: dto.effectiveMode,
            layout: dto.effectiveLayout,
            cacheTtlHours: dto.cacheTtlHours,
            letters: dto.effectiveLetters,
          );
        } catch (_) {
          return null;
        }
      }
    }
    return null;
  }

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

/// Optional declarative WebView fallback settings read from
/// `scraper.selectors.reader.video`.
class WebPlayerConfig {
  const WebPlayerConfig({
    this.sourceStripSelector,
    this.sourceHostKeywords = const <String>[],
    this.extraAdHosts = const <String>[],
    this.webAllowedHosts = const <String>[],
    this.webHeaders = const <String, String>{},
    this.webBaseHost,
    this.webBaseOrigin,
    this.requiresBypass = false,
    this.bypassUserAgent,
  });

  final String? sourceStripSelector;
  final List<String> sourceHostKeywords;
  final List<String> extraAdHosts;

  /// Extra hosts permitted in the `VideoPlayerActivity` WebView fallback
  /// (e.g. `abyss.to`, `iamcdn.net`, `acek-cdn.com`), read from
  /// `reader.video.allowedHosts` alongside the sniff gate and merged with
  /// `network.allowedHosts` (rotated/CDN hosts declared there must work in
  /// Web Page mode too, not only in the sniff gate). `extraAdHosts` still
  /// wins over this list on the native side.
  final List<String> webAllowedHosts;

  /// Sanitized `network.headers` (e.g. desktop `User-Agent`, `Cookie`)
  /// forwarded to the WebView fallback initial load. Blank/control-char
  /// entries are dropped here and again natively (defense in depth).
  ///
  /// Item #242 Fix A: for `requiresBypass` sources the config desktop
  /// `User-Agent` is REMOVED here — replaced by [bypassUserAgent] when a
  /// bypass session UA exists, otherwise absent so the stock Android
  /// WebView UA applies (matching the bypass WebView, which opens with
  /// `userAgent: null`). Non-bypass sources keep their config UA.
  final Map<String, String> webHeaders;

  /// True when the source config declares `network.requiresBypass`
  /// (or legacy `network.cloudflare.bypassEnabled`). Forwarded natively
  /// so the Web Page player never re-applies a per-entry config UA over
  /// the bypass/stock UA.
  final bool requiresBypass;

  /// Winning bypass-session UA for `requiresBypass` sources (sanitized,
  /// null/empty when no bypass session UA is stored). Always null for
  /// non-bypass sources.
  final String? bypassUserAgent;

  /// Strictly sanitized `baseUrl` host. The native Web Page fallback only
  /// ever applies a configured `Cookie` when the target host matches this
  /// (or its registrable domain) — never to arbitrary embed origins.
  /// Null when `baseUrl` is absent or its host fails strict validation.
  final String? webBaseHost;

  /// Configured source base ORIGIN (`scheme://host[:port]`) derived from
  /// `baseUrl`. The native Web Page fallback compares scheme+effective
  /// port against this origin — never against a chapter `Referer`, so a
  /// referer on a non-default port can never widen the authority of the
  /// configured source. Null when `baseUrl` is absent/malformed/non-http(s).
  final String? webBaseOrigin;

  /// Item #242 Fix A UA precedence for the WebView fallbacks. Pure.
  ///
  /// - Non-bypass: [headers] unchanged (config UA behavior preserved).
  /// - Bypass + stored bypass UA: bypass UA wins; every config UA entry
  ///   (any casing) is replaced by a single `User-Agent: <bypass>`.
  /// - Bypass + no stored bypass UA: every config UA entry is stripped
  ///   so the stock Android WebView UA applies.
  /// A bypass UA containing CR/LF/control chars is treated as absent.
  static Map<String, String> applyBypassUserAgentPrecedence(
    Map<String, String> headers, {
    required bool requiresBypass,
    String? bypassUserAgent,
  }) {
    if (!requiresBypass) return headers;
    final bypass = _sanitizeBypassUserAgent(bypassUserAgent);
    final out = <String, String>{
      for (final entry in headers.entries)
        if (entry.key.trim().toLowerCase() != 'user-agent')
          entry.key: entry.value,
    };
    if (bypass != null) out['User-Agent'] = bypass;
    return out;
  }

  static String? _sanitizeBypassUserAgent(String? raw) {
    final v = raw?.trim() ?? '';
    if (v.isEmpty) return null;
    for (final unit in v.codeUnits) {
      if (unit == 0x0D || unit == 0x0A || unit < 0x20 || unit == 0x7F) {
        return null;
      }
    }
    return v;
  }

  static WebPlayerConfig fromRawConfig(
    Map<String, dynamic>? rawConfig, {
    String? bypassUserAgent,
  }) {
    // `network.*` is read independently of the video block: a source with
    // no `reader.video` section can still declare rotated CDN hosts and
    // request headers that Web Page mode must honor.
    final network = rawConfig?['network'];
    final networkMap = network is Map ? network : null;
    final networkHosts = _hostList(networkMap?['allowedHosts']);
    final rawHeaders = _headerMap(networkMap?['headers']);
    final cfMap = networkMap?['cloudflare'];
    final requiresBypass =
        networkMap?['requiresBypass'] == true ||
        (cfMap is Map && cfMap['bypassEnabled'] == true);
    final resolvedBypassUa = requiresBypass
        ? _sanitizeBypassUserAgent(bypassUserAgent)
        : null;
    final headers = applyBypassUserAgentPrecedence(
      rawHeaders,
      requiresBypass: requiresBypass,
      bypassUserAgent: resolvedBypassUa,
    );

    final scraper = rawConfig?['scraper'];
    final selectors = scraper is Map ? scraper['selectors'] : null;
    final reader = selectors is Map ? selectors['reader'] : null;
    final videoRaw = reader is Map ? reader['video'] : null;
    final video = videoRaw is Map ? videoRaw : null;

    final rawSelector = video?['webSourceStripSelector'];
    final stripSelector = rawSelector is String && rawSelector.trim().isNotEmpty
        ? rawSelector.trim()
        : null;

    // The WebView fallback allow-list merges every video-host signal: the
    // sniff gate (`allowedHosts`), the confirmed embed family (`embedHosts`,
    // e.g. `player.abyssplayer.com`), `network.allowedHosts`, and the
    // source's own first-party host from `baseUrl` — so chapter-page
    // navigations are never ad-blocked.
    final mergedHosts = _hostList([
      ..._stringList(video?['allowedHosts']),
      ..._stringList(video?['embedHosts']),
      ...networkHosts,
    ]);
    // `baseUrl` is a URL by definition, so its host is extracted first and
    // then held to the same strict bare-host validation as every other
    // allow-list entry — a malformed host never truncates into a partial
    // (and possibly attacker-chosen) suffix.
    final baseUri = Uri.tryParse(rawConfig?['baseUrl']?.toString() ?? '');
    final baseHost = _sanitizeHost(baseUri?.host ?? '') ?? '';
    final baseScheme = baseUri?.scheme.toLowerCase() ?? '';
    final baseOrigin =
        (baseScheme == 'http' || baseScheme == 'https') &&
            baseHost.isNotEmpty &&
            (baseUri?.userInfo.isEmpty ?? true)
        ? '$baseScheme://$baseHost'
              '${baseUri!.hasPort && !((baseScheme == 'https' && baseUri.port == 443) || (baseScheme == 'http' && baseUri.port == 80)) ? ':${baseUri.port}' : ''}'
        : null;
    if (baseHost.isNotEmpty && !mergedHosts.contains(baseHost)) {
      mergedHosts.add(baseHost);
    }

    return WebPlayerConfig(
      sourceStripSelector: stripSelector,
      sourceHostKeywords: _stringList(video?['webSourceHostKeywords']),
      extraAdHosts: _stringList(video?['extraAdHosts']),
      webAllowedHosts: mergedHosts,
      webHeaders: headers,
      webBaseHost: baseHost.isNotEmpty ? baseHost : null,
      webBaseOrigin: baseOrigin,
      requiresBypass: requiresBypass,
      bypassUserAgent: resolvedBypassUa,
    );
  }

  /// Lowercased bare-host allow-list. Only strictly valid bare hosts
  /// survive (see [_sanitizeHost]); anything else is dropped whole.
  static List<String> _hostList(Object? raw) {
    final out = <String>[];
    for (final item in _stringList(raw)) {
      final host = _sanitizeHost(item);
      if (host != null && !out.contains(host)) out.add(host);
    }
    return out;
  }

  /// Strict bare-host validation: returns the lowercased host, or null for
  /// anything that is not a plain hostname — schemes (`://`), userinfo
  /// (`@`), wildcards (`*`), backslashes, whitespace, path/query/fragment
  /// or port delimiters, and invalid labels (empty, leading/trailing dot
  /// or hyphen, underscores, >63 chars) are all rejected whole, never
  /// truncated into a partial host.
  static String? _sanitizeHost(String raw) {
    final value = raw.trim().toLowerCase();
    if (value.isEmpty || value.length > 253) return null;
    if (value.contains('://') || RegExp(r'[@*\\/\s:?#\[\]_]').hasMatch(value)) {
      return null;
    }
    for (final label in value.split('.')) {
      if (label.isEmpty || label.length > 63) return null;
      if (!RegExp(r'^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$').hasMatch(label)) {
        return null;
      }
    }
    return value;
  }

  /// Trimmed string headers; blank keys/values and any CR/LF (header
  /// injection) are dropped.
  static Map<String, String> _headerMap(Object? raw) {
    if (raw is! Map) return const <String, String>{};
    final out = <String, String>{};
    for (final entry in raw.entries) {
      final key = entry.key;
      final value = entry.value;
      if (key is! String || value is! String) continue;
      final k = key.trim();
      final v = value.trim();
      if (k.isEmpty || v.isEmpty) continue;
      if (k.contains(RegExp(r'[\r\n:]')) || v.contains(RegExp(r'[\r\n]'))) {
        continue;
      }
      out[k] = v;
    }
    return out;
  }

  static List<String> _stringList(Object? raw) {
    if (raw is! List) return const <String>[];
    final out = <String>[];
    for (final item in raw) {
      if (item is String) {
        final v = item.trim();
        if (v.isNotEmpty) out.add(v);
      }
    }
    return out;
  }
}
