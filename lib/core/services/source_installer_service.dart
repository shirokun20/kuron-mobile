import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:cookie_jar/cookie_jar.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:kuron_special/kuron_special.dart';
import 'package:logger/logger.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/config/source_install_metadata.dart';
import 'package:nhasixapp/core/config/config_models.dart'
    show parseManifestSchemaVersion;
import 'package:nhasixapp/core/di/webview_session_registry.dart';
import 'package:nhasixapp/core/network/http_client_manager.dart';
import 'package:nhasixapp/core/utils/source_config_display_utils.dart';
import 'package:nhasixapp/core/utils/source_language_utils.dart';
import 'package:nhasixapp/core/utils/source_shelf_badges.dart';
import 'package:nhasixapp/core/utils/source_version_utils.dart';
import 'package:nhasixapp/domain/value_objects/source_video_layout.dart';
import 'package:nhasixapp/domain/value_objects/watch_role.dart';

enum ManifestSortMode { updatesFirst, nameAsc, versionDesc }

// Source-ID validation lives in [RemoteConfigService.isValidSourceId] (single
// shared allowlist) so the installer can never drift from the cache layer.
String _validateSourceId(String sourceId) {
  final trimmed = sourceId.trim();
  if (!RemoteConfigService.isValidSourceId(trimmed)) {
    throw FormatException('Invalid source ID: "$sourceId"');
  }
  return trimmed;
}

class SourcePackageManifest {
  const SourcePackageManifest({
    required this.schemaVersion,
    required this.sourceId,
    required this.version,
    required this.configPath,
    required this.checksumSha256,
    required this.displayName,
  });

  final int schemaVersion;
  final String sourceId;
  final String version;
  final String configPath;
  final String checksumSha256;
  final String? displayName;

  static SourcePackageManifest fromMap(
    Map<String, dynamic> map, {
    String invalidMessage = 'Invalid manifest format',
  }) {
    final schemaVersion = parseManifestSchemaVersion(map['schemaVersion']);

    String readAnyString(List<String> keys, {bool required = true}) {
      for (final key in keys) {
        final value = map[key] as String?;
        if (value != null && value.trim().isNotEmpty) {
          return value.trim();
        }
      }
      if (!required) return '';
      throw FormatException(invalidMessage);
    }

    String normalizeConfigPath(String rawPath) {
      if (rawPath.startsWith('http://') || rawPath.startsWith('https://')) {
        final uri = Uri.tryParse(rawPath);
        if (uri != null && uri.path.isNotEmpty) {
          rawPath = uri.path;
        }
      }

      var normalized = rawPath.replaceAll('\\', '/').trim();
      while (normalized.startsWith('/')) {
        normalized = normalized.substring(1);
      }
      if (normalized.startsWith('./')) {
        normalized = normalized.substring(2);
      }
      return normalized;
    }

    final sourceId = _validateSourceId(
      readAnyString(const ['sourceId', 'id', 'source']),
    );
    final version = readAnyString(const ['version']);
    final configPathRaw = readAnyString(const ['configPath', 'path', 'url']);
    final checksum = readAnyString(const [
      'checksumSha256',
      'checksum',
    ], required: false);

    return SourcePackageManifest(
      schemaVersion: schemaVersion,
      sourceId: sourceId,
      version: version,
      configPath: normalizeConfigPath(configPathRaw),
      checksumSha256: checksum,
      displayName: (map['displayName'] as String?)?.trim(),
    );
  }
}

class SourceInstallCandidate {
  const SourceInstallCandidate({
    required this.sourceId,
    required this.version,
    required this.displayName,
    required this.description,
    required this.rawJson,
    required this.isVerified,
    this.manifestUrl,
    this.configUrl,
    this.checksumSha256,
    this.expectedRawSha256,
    this.originType = 'link',
    this.languages = const <String>[],
    this.contentType,
    this.contentMode,
    this.safetyRating,
    this.updatedAt,
  });

  final String sourceId;
  final String version;
  final String? displayName;
  final String? description;
  final String rawJson;
  final bool isVerified;
  final String? manifestUrl;
  final String? configUrl;
  final String? checksumSha256;
  final String? expectedRawSha256;
  final String originType;
  final List<String> languages;
  final String? contentType;
  final String? contentMode;
  final String? safetyRating;
  final String? updatedAt;
}

class GlobalManifestEntry {
  const GlobalManifestEntry({
    required this.id,
    required this.version,
    required this.url,
    required this.checksumSha256,
    required this.displayName,
    required this.description,
    required this.iconUrl,
    this.bypassStatus,
    this.requiresBypass = false,
    this.videoLayout,
    this.watchRole,
    this.exposure,
    this.contentType,
    this.contentMode,
    this.language,
    this.languages = const <String>[],
    this.requiredPrimitives = const <String>[],
    this.schemaVersion,
    this.minAppVersion,
    this.updatedAt,
    this.enabled = true,
  });

  final String id;
  final String version;
  final String url;
  final String? checksumSha256;
  final String? displayName;
  final String? description;
  final String? iconUrl;

  /// Raw manifest `meta.bypassStatus` (`none`/`lazy`/`turnstile`/future).
  final String? bypassStatus;

  /// Manifest `meta.requiresBypass` — forwarded into the installed config's
  /// `network` block (when absent there) so per-source Dio/bypass scope
  /// (#86) honors the manifest contract.
  final bool requiresBypass;

  /// Presentation card layout mirrored from `meta.videoLayout`.
  final SourceVideoLayout? videoLayout;

  /// Watch catalog domain mirrored from `meta.watchRole`.
  final WatchRole? watchRole;

  /// Age-rating boundary mirrored from `meta.exposure`.
  final WatchExposure? exposure;

  /// Manifest `meta.contentType` (e.g. `"manga"`, `"anime"`, `"all"`).
  final String? contentType;

  /// Explicit catalog mode (`"read"`, `"stream"`, `"hybrid"`).
  final String? contentMode;

  /// Normalized primary language code (`meta.language`, e.g. `'ch'` -> `'zh'`).
  final String? language;

  /// Normalized list of language codes (`meta.languages`).
  final List<String> languages;

  /// Required runtime primitives (`meta.requiredPrimitives`).
  final List<String> requiredPrimitives;

  /// Manifest metadata schema version (`meta.schemaVersion`, e.g. `"2.0"`).
  final String? schemaVersion;

  /// Minimum compatible app version (`entry.minAppVersion`).
  final String? minAppVersion;

  /// ISO-8601 updated timestamp (`entry.updatedAt`).
  final String? updatedAt;

  /// Whether this source is enabled in the manifest (`entry.enabled` and
  /// `meta.enabled`). Defaults to `true` when omitted for backwards
  /// compatibility with older manifests.
  final bool enabled;

  /// Effective normalized language list (`languages`, falling back to `[language]`).
  List<String> get effectiveLanguages => languages.isNotEmpty
      ? languages
      : (language != null ? <String>[language!] : const <String>[]);

  /// Resolves [iconUrl] against [baseLink] (handling both manifest file URLs
  /// and `rawBaseUrl` directory URLs without trailing slash). Returns `null`
  /// when [iconUrl] is empty or relative without a valid [baseLink].
  String? resolvedIconUrl(String? baseLink) {
    final raw = iconUrl?.trim();
    if (raw == null || raw.isEmpty) return null;
    final iconUri = Uri.tryParse(raw);
    if (iconUri != null &&
        (iconUri.scheme == 'http' || iconUri.scheme == 'https')) {
      return raw;
    }
    final base = baseLink?.trim();
    if (base == null || base.isEmpty) return null;
    return _resolveManifestRelativeUrl(base, raw);
  }

  /// Normalized shield: `'lazy'`/`'turnstile'`, else null.
  String? get bypassShield {
    switch (bypassStatus?.trim().toLowerCase()) {
      case 'lazy':
      case 'turnstile':
        return bypassStatus!.trim().toLowerCase();
      default:
        return null;
    }
  }

  static GlobalManifestEntry fromMap(
    Map<String, dynamic> map, {
    String invalidMessage = 'Invalid manifest format',
  }) {
    String readRequired(String key) {
      final value = map[key] as String?;
      if (value == null || value.trim().isEmpty) {
        throw FormatException(invalidMessage);
      }
      return value.trim();
    }

    final meta = map['meta'];
    String? displayName;
    String? description;
    String? iconUrl;
    String? bypassStatus;
    var requiresBypass = false;
    SourceVideoLayout? videoLayout;
    WatchRole? watchRole;
    WatchExposure? exposure;
    String? contentType;
    String? contentMode;
    String? language;
    List<String> languages = const <String>[];
    List<String> requiredPrimitives = const <String>[];
    String? schemaVersion;
    if (meta is Map<String, dynamic>) {
      displayName = (meta['displayName'] as String?)?.trim();
      description = (meta['description'] as String?)?.trim();
      iconUrl = (meta['iconUrl'] as String?)?.trim();
      final rawBypass = (meta['bypassStatus'] as String?)?.trim();
      if (rawBypass != null && rawBypass.isNotEmpty) {
        bypassStatus = rawBypass;
      }
      requiresBypass = meta['requiresBypass'] == true;
      videoLayout = SourceVideoLayout.tryParse(meta['videoLayout']);
      watchRole = WatchRole.tryParse(meta['watchRole']);
      exposure = WatchExposure.tryParse(meta['exposure']);
      contentType = (meta['contentType'] as String?)?.trim();
      final rawMode = (meta['contentMode'] as String?)?.trim().toLowerCase();
      if (rawMode != null && rawMode.isNotEmpty) {
        contentMode = rawMode;
      }
      language = normalizeSourceLanguageCode(meta['language'] as String?);
      final rawLanguages = meta['languages'];
      languages = normalizeSourceLanguages(
        rawLanguages is List
            ? rawLanguages.whereType<Object>().map((e) => e.toString())
            : null,
        fallbackLanguage: language,
      );
      final rawPrims = meta['requiredPrimitives'];
      if (rawPrims is List) {
        requiredPrimitives = rawPrims
            .whereType<Object>()
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toList(growable: false);
      }
      final rawSchema = meta['schemaVersion'];
      if (rawSchema != null) {
        final s = rawSchema.toString().trim();
        if (s.isNotEmpty) schemaVersion = s;
      }
    }

    final minAppVersion = (map['minAppVersion'] as String?)?.trim();
    final updatedAt = (map['updatedAt'] as String?)?.trim();
    final metaMap = meta is Map<String, dynamic> ? meta : null;
    final enabled = map['enabled'] != false && metaMap?['enabled'] != false;

    return GlobalManifestEntry(
      id: _validateSourceId(readRequired('id')),
      version: readRequired('version'),
      url: readRequired('url'),
      checksumSha256: (map['checksum'] as String?)?.trim(),
      displayName: displayName,
      description: description,
      iconUrl: iconUrl,
      bypassStatus: bypassStatus,
      requiresBypass: requiresBypass,
      videoLayout: videoLayout,
      watchRole: watchRole,
      exposure: exposure,
      contentType: contentType,
      contentMode: contentMode,
      language: language,
      languages: languages,
      requiredPrimitives: requiredPrimitives,
      schemaVersion: schemaVersion,
      minAppVersion: (minAppVersion != null && minAppVersion.isNotEmpty)
          ? minAppVersion
          : null,
      updatedAt: (updatedAt != null && updatedAt.isNotEmpty) ? updatedAt : null,
      enabled: enabled,
    );
  }

  /// Serializes this manifest entry to a JSON-compatible map.
  Map<String, dynamic> toJson() {
    final meta = <String, dynamic>{
      if (displayName != null) 'displayName': displayName,
      if (description != null) 'description': description,
      if (iconUrl != null) 'iconUrl': iconUrl,
      if (bypassStatus != null) 'bypassStatus': bypassStatus,
      if (requiresBypass) 'requiresBypass': requiresBypass,
      if (videoLayout != null) 'videoLayout': videoLayout!.name,
      if (watchRole != null) 'watchRole': watchRole!.name,
      if (exposure != null) 'exposure': exposure!.name,
      if (contentType != null) 'contentType': contentType,
      if (contentMode != null) 'contentMode': contentMode,
      if (language != null) 'language': language,
      if (languages.isNotEmpty) 'languages': languages,
      if (requiredPrimitives.isNotEmpty)
        'requiredPrimitives': requiredPrimitives,
      if (schemaVersion != null) 'schemaVersion': schemaVersion,
    };

    return <String, dynamic>{
      'id': id,
      'version': version,
      'url': url,
      if (checksumSha256 != null) 'checksum': checksumSha256,
      if (minAppVersion != null) 'minAppVersion': minAppVersion,
      if (updatedAt != null) 'updatedAt': updatedAt,
      'enabled': enabled,
      if (meta.isNotEmpty) 'meta': meta,
    };
  }
}

/// Resolves [relativePath] against [baseLink], preserving the directory segment
/// when [baseLink] is a `rawBaseUrl` without trailing slash.
String _resolveManifestRelativeUrl(String baseLink, String relativePath) {
  final trimmedRel = relativePath.trim();
  final relUri = Uri.tryParse(trimmedRel);
  if (relUri != null && (relUri.scheme == 'http' || relUri.scheme == 'https')) {
    return trimmedRel;
  }
  var normalizedBase = baseLink.trim();
  final baseUri = Uri.tryParse(normalizedBase);
  if (baseUri != null &&
      !normalizedBase.endsWith('/') &&
      !normalizedBase.toLowerCase().endsWith('.json')) {
    normalizedBase = '$normalizedBase/';
  }
  final cleanRel = trimmedRel.startsWith('/')
      ? trimmedRel.substring(1)
      : trimmedRel;
  return Uri.parse(normalizedBase).resolve(cleanRel).toString();
}

class SourceInstallResult {
  const SourceInstallResult({
    required this.installed,
    required this.failed,
    required this.failedReasons,
  });

  final List<String> installed;
  final List<String> failed;
  final Map<String, String> failedReasons;

  bool get isAllSuccess => failed.isEmpty;
  bool get hasFailures => failed.isNotEmpty;
}

sealed class SourceInstallPlan {
  const SourceInstallPlan();
}

class SourceInstallDirectPlan extends SourceInstallPlan {
  const SourceInstallDirectPlan(this.candidates);
  final List<SourceInstallCandidate> candidates;
}

class SourceInstallSelectionPlan extends SourceInstallPlan {
  const SourceInstallSelectionPlan({
    required this.entries,
    this.baseLink,
    this.manifestUrl,
    this.rawBaseUrl,
    this.zipBytes,
  });
  final List<GlobalManifestEntry> entries;
  final String? baseLink;
  final String? manifestUrl;
  final String? rawBaseUrl;
  final List<int>? zipBytes;

  /// Base URL used to resolve relative config and icon paths.
  String? get effectiveBaseUrl =>
      (rawBaseUrl != null && rawBaseUrl!.trim().isNotEmpty)
      ? rawBaseUrl!.trim()
      : baseLink;
}

class SourceUpdateCandidate {
  const SourceUpdateCandidate({
    required this.entry,
    required this.installedVersion,
    required this.isCompatible,
    this.manifestUrl,
    this.baseLink,
    this.rawBaseUrl,
  });

  final GlobalManifestEntry entry;
  final String installedVersion;
  final bool isCompatible;
  final String? manifestUrl;
  final String? baseLink;
  final String? rawBaseUrl;

  String? get effectiveBaseUrl =>
      (rawBaseUrl != null && rawBaseUrl!.trim().isNotEmpty)
      ? rawBaseUrl!.trim()
      : baseLink;
}

class SourceOriginConflict {
  const SourceOriginConflict({
    required this.sourceId,
    required this.existingManifestUrl,
    required this.incomingManifestUrl,
  });

  final String sourceId;
  final String existingManifestUrl;
  final String incomingManifestUrl;
}

/// Bypass predicate shared by the dynamic registration call-sites
/// ([SourceInstallerService.registerSourceInRegistry] and the
/// [ContentSourceRegistry] setup in `service_locator.dart`).
///
/// Mirrors `NetworkRules` / `WebViewSessionConfig`: true when either the
/// canonical `network.requiresBypass` or the legacy
/// `network.cloudflare.bypassEnabled` flag is set.
bool sourceRequiresBypass(Map<String, dynamic> rawConfig) {
  final network = rawConfig['network'];
  if (network is! Map) return false;
  if (network['requiresBypass'] == true) return true;
  final cloudflare = network['cloudflare'];
  return cloudflare is Map && cloudflare['bypassEnabled'] == true;
}

/// Service owning download, verification (sha256), icon file caching,
/// configuration application, and dynamic ContentSource instantiation.
class SourceInstallerService {
  final Dio _dio;
  final RemoteConfigService _remoteConfig;
  final ContentSourceRegistry _registry;
  final SourceFactoryResolver _resolver;
  final GenericSourceFactory _genericFactory;
  final Logger _logger;
  final WebViewSessionRegistry? _sessionRegistry;
  final PersistCookieJar Function(String jarKey)? _cookieJarFactory;
  final String? appVersion;

  SourceInstallerService({
    required this._dio,
    required this._remoteConfig,
    required this._registry,
    required this._resolver,
    required this._genericFactory,
    required this._logger,
    this._sessionRegistry,
    this._cookieJarFactory,
    this.appVersion,
  });

  /// Checks whether [minAppVersion] is satisfied by the running app version.
  /// Returns `true` when [minAppVersion] or [appVersion] is absent/unparsable.
  bool isCompatibleWithApp(String? minAppVersion) {
    final minVer = minAppVersion?.trim();
    final appVer = appVersion?.trim();
    if (minVer == null || minVer.isEmpty) return true;
    if (appVer == null || appVer.isEmpty) return true;
    return compareSourceVersions(appVer, minVer) !=
        SourceVersionComparison.newer;
  }

  // Session-only candidate versions from the last opened manifest (link/ZIP).
  // Powers the Update badge/sort in the installed list. In-memory only by design.
  final Map<String, String> _lastSeenCandidateVersions = <String, String>{};

  int _candidateVersionRevision = 0;

  /// Monotonic counter bumped whenever remembered candidate versions
  /// change (including cancelled previews). Ranking memos key on this so
  /// candidate-only changes always trigger a re-rank.
  int get candidateVersionRevision => _candidateVersionRevision;

  void rememberCandidateVersions(
    Iterable<({String id, String version})> items,
  ) {
    var changed = false;
    for (final item in items) {
      final v = item.version.trim();
      if (v.isNotEmpty && v.toLowerCase() != 'unknown') {
        if (_lastSeenCandidateVersions[item.id] != v) {
          _lastSeenCandidateVersions[item.id] = v;
          changed = true;
        }
      }
    }
    if (changed) _candidateVersionRevision++;
  }

  void forgetCandidateVersion(String sourceId) {
    if (_lastSeenCandidateVersions.remove(sourceId) != null) {
      _candidateVersionRevision++;
    }
  }

  String? getCandidateVersion(String sourceId) =>
      _lastSeenCandidateVersions[sourceId];

  bool isCandidateVersionRemembered(String sourceId) =>
      _lastSeenCandidateVersions.containsKey(sourceId);

  String? getInstalledVersion(String sourceId) =>
      _remoteConfig.getInstalledVersion(sourceId);

  SourceConfigDisplayInfo resolveDisplayInfo(String sourceId) =>
      resolveSourceConfigDisplayInfo(
        remoteConfigService: _remoteConfig,
        sourceId: sourceId,
      );

  SourceVersionStatus getVersionStatus({
    required String sourceId,
    required String candidateVersion,
  }) {
    final installed = _remoteConfig.getInstalledVersion(sourceId);
    return resolveSourceVersionStatus(
      installedVersion: installed,
      candidateVersion: candidateVersion,
    );
  }

  List<({T source, SourceVersionStatus status})> sortSourcesUpdateFirst<T>(
    Iterable<T> sources,
    String Function(T source) idOf,
  ) {
    final ranked = sources.map((source) {
      final id = idOf(source);
      return (
        source: source,
        status: resolveSourceVersionStatus(
          installedVersion: _remoteConfig.getInstalledVersion(id),
          candidateVersion: _lastSeenCandidateVersions[id],
        ),
      );
    }).toList();
    final indexed = ranked.asMap().entries.toList();
    indexed.sort((a, b) {
      final rank = _statusRank(a.value.status)
          .compareTo(_statusRank(b.value.status));
      return rank != 0 ? rank : a.key.compareTo(b.key);
    });
    return [for (final entry in indexed) entry.value];
  }

  static int _statusRank(SourceVersionStatus status) =>
      status == SourceVersionStatus.updateAvailable ? 0 : 1;

  List<GlobalManifestEntry> sortEntriesUpdateFirst(
    List<GlobalManifestEntry> entries,
  ) => sortUpdateFirst(
    entries,
    installedVersionOf: (entry) => _remoteConfig.getInstalledVersion(entry.id),
    candidateVersionOf: (entry) => entry.version,
  );

  List<GlobalManifestEntry> applyManifestSort(
    List<GlobalManifestEntry> entries,
    ManifestSortMode mode,
  ) {
    final copy = List<GlobalManifestEntry>.from(entries);
    switch (mode) {
      case ManifestSortMode.updatesFirst:
        return sortEntriesUpdateFirst(copy);
      case ManifestSortMode.nameAsc:
        copy.sort((a, b) {
          final nameA = (a.displayName ?? a.id).toLowerCase();
          final nameB = (b.displayName ?? b.id).toLowerCase();
          return nameA.compareTo(nameB);
        });
        return copy;
      case ManifestSortMode.versionDesc:
        copy.sort((a, b) {
          switch (compareSourceVersions(b.version, a.version)) {
            case SourceVersionComparison.newer:
              return -1;
            case SourceVersionComparison.older:
              return 1;
            case SourceVersionComparison.same:
            case SourceVersionComparison.unknown:
              break;
          }
          return (a.displayName ?? a.id).toLowerCase().compareTo(
            (b.displayName ?? b.id).toLowerCase(),
          );
        });
        return copy;
    }
  }

  /// Downloads and inspects a remote manifest link.
  /// Returns a plan which is either direct candidates or a selection plan.
  Future<SourceInstallPlan> inspectLink(String link) async {
    final manifestResponse = await _dio.get<String>(
      link,
      options: Options(
        receiveTimeout: const Duration(seconds: 15),
        responseType: ResponseType.plain,
      ),
    );

    final manifestRaw = manifestResponse.data;
    if (manifestRaw == null || manifestRaw.trim().isEmpty) {
      throw const FormatException('Manifest is empty');
    }

    final manifestMap = _decodeJsonObject(
      rawJson: manifestRaw,
      invalidMessage: 'Invalid manifest format',
    );

    if (manifestMap.containsKey('source')) {
      final sourceId = _validateSourceId(
        _requiredString(
          manifestMap,
          'source',
          'Missing source field in config',
        ),
      );
      final version = (manifestMap['version'] as String?)?.trim() ?? 'unknown';
      final meta = (manifestMap['meta'] as Map?)?.cast<String, dynamic>();
      final candidates = [
        SourceInstallCandidate(
          sourceId: sourceId,
          version: version,
          displayName: (meta?['displayName'] as String?)?.trim(),
          description: (meta?['description'] as String?)?.trim(),
          rawJson: manifestRaw,
          isVerified: false,
          configUrl: link,
          originType: 'link',
          languages: normalizeSourceLanguages(
            (meta?['languages'] as List?)?.whereType<Object>().map(
              (e) => e.toString(),
            ),
            fallbackLanguage: meta?['language'] as String?,
          ),
          contentType: (meta?['contentType'] as String?)?.trim(),
          contentMode: (meta?['contentMode'] as String?)?.trim(),
          updatedAt: (manifestMap['lastUpdated'] as String?)?.trim(),
        ),
      ];
      return SourceInstallDirectPlan(candidates);
    }

    final installableSources = _parseGlobalManifestEntries(manifestMap)
        .toList();
    if (installableSources.isNotEmpty) {
      final rootManifestUrl = (manifestMap['manifestUrl'] as String?)?.trim();
      final rootRawBaseUrl = (manifestMap['rawBaseUrl'] as String?)?.trim();
      final effectiveManifestUrl =
          (rootManifestUrl != null && rootManifestUrl.isNotEmpty)
          ? rootManifestUrl
          : link;
      await _remoteConfig.addSavedManifestUrl(effectiveManifestUrl);
      if (link.trim() != effectiveManifestUrl) {
        await _remoteConfig.addSavedManifestUrl(link);
      }
      return SourceInstallSelectionPlan(
        entries: installableSources,
        baseLink: link,
        manifestUrl: effectiveManifestUrl,
        rawBaseUrl: (rootRawBaseUrl != null && rootRawBaseUrl.isNotEmpty)
            ? rootRawBaseUrl
            : null,
      );
    }

    final manifest = SourcePackageManifest.fromMap(manifestMap);
    final resolvedConfigUrl = Uri.parse(link)
        .resolve(manifest.configPath)
        .toString();
    final configResponse = await _dio.get<String>(
      resolvedConfigUrl,
      options: Options(
        receiveTimeout: const Duration(seconds: 15),
        responseType: ResponseType.plain,
      ),
    );

    final rawJson = configResponse.data;
    if (rawJson == null || rawJson.trim().isEmpty) {
      throw const FormatException('Source configuration is empty');
    }

    final configBytes = utf8.encode(rawJson);
    if (manifest.checksumSha256.isNotEmpty) {
      _validateChecksum(
        contentBytes: configBytes,
        expectedSha256: manifest.checksumSha256,
        checksumMismatchMessage: 'Checksum mismatch for source config',
      );
    }

    final configMap = _decodeJsonObject(
      rawJson: rawJson,
      invalidMessage: 'Invalid config JSON',
    );
    final sourceIdFromConfig = _requiredString(
      configMap,
      'source',
      'Config source ID does not match package manifest',
    );
    if (sourceIdFromConfig != manifest.sourceId) {
      throw const FormatException(
        'Config source ID does not match package manifest',
      );
    }

    final candidates = [
      SourceInstallCandidate(
        sourceId: manifest.sourceId,
        version: manifest.version,
        displayName: manifest.displayName,
        description: null,
        rawJson: rawJson,
        isVerified: manifest.checksumSha256.isNotEmpty,
        configUrl: resolvedConfigUrl,
        checksumSha256: manifest.checksumSha256.isNotEmpty
            ? manifest.checksumSha256
            : null,
        originType: 'link',
      ),
    ];
    return SourceInstallDirectPlan(candidates);
  }

  /// Inspects a ZIP archive by decoding it and finding manifest.json.
  Future<SourceInstallPlan> inspectZip(List<int> bytes) async {
    final archive = ZipDecoder().decodeBytes(bytes);

    final manifestFile = archive.files.where((file) {
      if (!file.isFile) return false;
      final segments = file.name.split('/');
      final name = segments.isEmpty ? file.name : segments.last;
      return name.toLowerCase() == 'manifest.json';
    }).firstOrNull;

    if (manifestFile == null) {
      throw const FormatException('manifest.json is required in the ZIP file');
    }

    final manifestBytes = manifestFile.content;
    final manifestRaw = utf8.decode(manifestBytes);
    final manifestMap = _decodeJsonObject(
      rawJson: manifestRaw,
      invalidMessage: 'Invalid manifest format',
    );

    final installableSources = _parseGlobalManifestEntries(manifestMap)
        .toList();
    if (installableSources.isNotEmpty) {
      final rootManifestUrl = (manifestMap['manifestUrl'] as String?)?.trim();
      final rootRawBaseUrl = (manifestMap['rawBaseUrl'] as String?)?.trim();
      return SourceInstallSelectionPlan(
        entries: installableSources,
        manifestUrl: (rootManifestUrl != null && rootManifestUrl.isNotEmpty)
            ? rootManifestUrl
            : null,
        rawBaseUrl: (rootRawBaseUrl != null && rootRawBaseUrl.isNotEmpty)
            ? rootRawBaseUrl
            : null,
        zipBytes: bytes,
      );
    }

    if (manifestMap.containsKey('source')) {
      final sourceId = _validateSourceId(
        _requiredString(
          manifestMap,
          'source',
          'Missing source field in config',
        ),
      );
      final version = (manifestMap['version'] as String?)?.trim() ?? 'unknown';
      final candidates = [
        SourceInstallCandidate(
          sourceId: sourceId,
          version: version,
          displayName: null,
          description: null,
          rawJson: manifestRaw,
          isVerified: false,
          originType: 'zip',
        ),
      ];
      return SourceInstallDirectPlan(candidates);
    }

    final manifest = SourcePackageManifest.fromMap(manifestMap);
    final configFile = _findConfigFileInArchive(
      archive: archive,
      targetPath: manifest.configPath,
    );

    if (configFile == null) {
      throw const FormatException('Config file not found in ZIP archive');
    }

    final configBytes = configFile.content;
    if (manifest.checksumSha256.isNotEmpty) {
      _validateChecksum(
        contentBytes: configBytes,
        expectedSha256: manifest.checksumSha256,
        checksumMismatchMessage: 'Checksum mismatch for source config',
      );
    }

    final rawJson = utf8.decode(configBytes);
    final configMap = _decodeJsonObject(
      rawJson: rawJson,
      invalidMessage: 'Invalid config JSON',
    );
    final sourceIdFromConfig = _requiredString(
      configMap,
      'source',
      'Config source ID does not match package manifest',
    );
    if (sourceIdFromConfig != manifest.sourceId) {
      throw const FormatException(
        'Config source ID does not match package manifest',
      );
    }

    final candidates = [
      SourceInstallCandidate(
        sourceId: manifest.sourceId,
        version: manifest.version,
        displayName: manifest.displayName,
        description: null,
        rawJson: rawJson,
        isVerified: manifest.checksumSha256.isNotEmpty,
        checksumSha256: manifest.checksumSha256.isNotEmpty
            ? manifest.checksumSha256
            : null,
        originType: 'zip',
      ),
    ];
    return SourceInstallDirectPlan(candidates);
  }

  /// Runs [task] over [items] with at most [maxConcurrency] in-flight futures,
  /// preserving output order.
  static Future<List<R>> runBounded<T, R>(
    List<T> items,
    int maxConcurrency,
    Future<R> Function(T item) task,
  ) async {
    if (items.isEmpty) return <R>[];
    final limit = maxConcurrency.clamp(1, 6);
    final results = List<R?>.filled(items.length, null);
    var nextIndex = 0;

    Future<void> worker() async {
      while (true) {
        final index = nextIndex++;
        if (index >= items.length) break;
        results[index] = await task(items[index]);
      }
    }

    final workerCount = items.length < limit ? items.length : limit;
    await Future.wait(List.generate(workerCount, (_) => worker()));
    return results.cast<R>();
  }

  /// Downloads candidate configurations and icons for selected global manifest
  /// entries using bounded concurrency (max 4-6 parallel downloads).
  Future<List<SourceInstallCandidate>> fetchSelectedLinkCandidates({
    required String baseLink,
    required List<GlobalManifestEntry> selectedEntries,
    String? manifestUrl,
    String? rawBaseUrl,
    int maxConcurrency = 5,
  }) async {
    final effectiveBase = (rawBaseUrl != null && rawBaseUrl.trim().isNotEmpty)
        ? rawBaseUrl.trim()
        : baseLink;
    return runBounded(
      selectedEntries,
      maxConcurrency,
      (entry) => _downloadCandidateFromEntry(
        baseLink: effectiveBase,
        manifestUrl: manifestUrl ?? baseLink,
        entry: entry,
      ),
    );
  }

  Future<SourceInstallCandidate> _downloadCandidateFromEntry({
    required String baseLink,
    required GlobalManifestEntry entry,
    String? manifestUrl,
  }) async {
    final resolvedConfigUrl = _resolveManifestRelativeUrl(baseLink, entry.url);
    final configResponse = await _dio.get<String>(
      resolvedConfigUrl,
      options: Options(
        receiveTimeout: const Duration(seconds: 15),
        responseType: ResponseType.plain,
      ),
    );

    final rawJson = configResponse.data;
    if (rawJson == null || rawJson.trim().isEmpty) {
      throw const FormatException('Source configuration is empty');
    }

    var isVerified = false;
    final checksum = entry.checksumSha256;
    if (checksum != null && checksum.isNotEmpty) {
      final configBytes = utf8.encode(rawJson);
      _validateChecksum(
        contentBytes: configBytes,
        expectedSha256: checksum,
        checksumMismatchMessage: 'Checksum mismatch for source config',
      );
      isVerified = true;
    }

    final configMap = _decodeJsonObject(
      rawJson: rawJson,
      invalidMessage: 'Invalid config JSON',
    );
    final sourceIdFromConfig = _requiredString(
      configMap,
      'source',
      'Config source ID does not match entry ID',
    );
    if (sourceIdFromConfig != entry.id) {
      throw const FormatException('Config source ID does not match entry ID');
    }

    _attachManifestMetadata(
      configMap,
      displayName: entry.displayName,
      description: entry.description,
      bypassStatus: entry.bypassStatus,
      requiresBypass: entry.requiresBypass,
      contentMode: entry.contentMode,
      languages: entry.effectiveLanguages,
      language: entry.language,
      exposure: entry.exposure,
      enabled: entry.enabled,
    );
    await _cacheIconForLinkCandidate(
      sourceId: entry.id,
      configMap: configMap,
      entryIconUrl: entry.iconUrl,
      baseLink: baseLink,
    );

    final safety = shelfSafetyFor(
      sourceId: entry.id,
      watchRole: entry.watchRole,
      exposure: entry.exposure,
      videoLayout: entry.videoLayout,
      contentType: entry.contentType,
    );

    return SourceInstallCandidate(
      sourceId: entry.id,
      version: entry.version,
      displayName: entry.displayName,
      description: entry.description,
      rawJson: jsonEncode(configMap),
      isVerified: isVerified,
      manifestUrl: manifestUrl,
      configUrl: resolvedConfigUrl,
      checksumSha256: checksum,
      originType: 'manifest',
      languages: entry.effectiveLanguages,
      contentType: entry.contentType,
      contentMode: entry.contentMode,
      safetyRating: safety.name,
      updatedAt: entry.updatedAt ?? DateTime.now().toUtc().toIso8601String(),
    );
  }

  /// Extracts candidate configurations and icons from ZIP archive for selected entries.
  Future<List<SourceInstallCandidate>> extractSelectedZipCandidates({
    required List<int> zipBytes,
    required List<GlobalManifestEntry> selectedEntries,
    String? manifestUrl,
  }) async {
    final archive = ZipDecoder().decodeBytes(zipBytes);
    final candidates = <SourceInstallCandidate>[];

    for (final selectedEntry in selectedEntries) {
      final configFile = _findConfigFileInArchive(
        archive: archive,
        targetPath: selectedEntry.url,
      );
      if (configFile == null) {
        continue;
      }

      final configBytes = configFile.content;
      final checksum = selectedEntry.checksumSha256;
      var isVerified = false;
      if (checksum != null && checksum.isNotEmpty) {
        _validateChecksum(
          contentBytes: configBytes,
          expectedSha256: checksum,
          checksumMismatchMessage: 'Checksum mismatch for source config',
        );
        isVerified = true;
      }

      final rawJson = utf8.decode(configBytes);
      final configMap = _decodeJsonObject(
        rawJson: rawJson,
        invalidMessage: 'Invalid config JSON',
      );
      final sourceIdFromConfig = _requiredString(
        configMap,
        'source',
        'Config source ID does not match entry ID',
      );
      if (sourceIdFromConfig != selectedEntry.id) {
        continue;
      }

      _attachManifestMetadata(
        configMap,
        displayName: selectedEntry.displayName,
        description: selectedEntry.description,
        bypassStatus: selectedEntry.bypassStatus,
        requiresBypass: selectedEntry.requiresBypass,
        contentMode: selectedEntry.contentMode,
        languages: selectedEntry.effectiveLanguages,
        language: selectedEntry.language,
        exposure: selectedEntry.exposure,
        enabled: selectedEntry.enabled,
      );
      await _cacheIconForZipCandidate(
        sourceId: selectedEntry.id,
        configMap: configMap,
        archive: archive,
        entryIconUrl: selectedEntry.iconUrl,
      );

      final safety = shelfSafetyFor(
        sourceId: selectedEntry.id,
        watchRole: selectedEntry.watchRole,
        exposure: selectedEntry.exposure,
        videoLayout: selectedEntry.videoLayout,
        contentType: selectedEntry.contentType,
      );

      candidates.add(
        SourceInstallCandidate(
          sourceId: selectedEntry.id,
          version: selectedEntry.version,
          displayName: selectedEntry.displayName,
          description: selectedEntry.description,
          rawJson: jsonEncode(configMap),
          isVerified: isVerified,
          manifestUrl: manifestUrl,
          configUrl: selectedEntry.url,
          checksumSha256: checksum,
          originType: 'zip',
          languages: selectedEntry.effectiveLanguages,
          contentType: selectedEntry.contentType,
          contentMode: selectedEntry.contentMode,
          safetyRating: safety.name,
          updatedAt:
              selectedEntry.updatedAt ??
              DateTime.now().toUtc().toIso8601String(),
        ),
      );
    }

    return candidates;
  }

  /// Convenience resolver to execute selected entries on a plan.
  Future<List<SourceInstallCandidate>> resolveSelection(
    SourceInstallSelectionPlan plan,
    List<GlobalManifestEntry> selectedEntries,
  ) async {
    if (plan.baseLink != null) {
      return fetchSelectedLinkCandidates(
        baseLink: plan.baseLink!,
        selectedEntries: selectedEntries,
        manifestUrl: plan.manifestUrl ?? plan.baseLink,
        rawBaseUrl: plan.rawBaseUrl,
      );
    } else if (plan.zipBytes != null) {
      return extractSelectedZipCandidates(
        zipBytes: plan.zipBytes!,
        selectedEntries: selectedEntries,
        manifestUrl: plan.manifestUrl,
      );
    }
    throw StateError(
      'Invalid SourceInstallSelectionPlan: neither link nor zipBytes provided',
    );
  }

  /// Detects when any target overwrites an already-installed source whose
  /// recorded [SourceInstallMetadata.manifestUrl] differs from the incoming
  /// origin URL.
  Future<List<SourceOriginConflict>> detectOriginConflicts(
    Iterable<({String sourceId, String? manifestUrl})> targets,
  ) async {
    final metadataMap = await _remoteConfig.loadInstallMetadataMap();
    final conflicts = <SourceOriginConflict>[];
    for (final target in targets) {
      final incoming = _normalizeOriginUrl(target.manifestUrl);
      if (incoming == null) continue;
      final existing = _normalizeOriginUrl(
        metadataMap[target.sourceId]?.manifestUrl,
      );
      if (existing != null && existing != incoming) {
        conflicts.add(
          SourceOriginConflict(
            sourceId: target.sourceId,
            existingManifestUrl: metadataMap[target.sourceId]!.manifestUrl!,
            incomingManifestUrl: target.manifestUrl!.trim(),
          ),
        );
      }
    }
    return conflicts;
  }

  static String? _normalizeOriginUrl(String? raw) {
    final trimmed = raw?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return trimmed;
    return uri
        .replace(scheme: uri.scheme.toLowerCase(), host: uri.host.toLowerCase())
        .toString();
  }

  Future<Map<String, SourceInstallMetadata>> loadInstallMetadataMap() =>
      _remoteConfig.loadInstallMetadataMap();

  Future<List<String>> getSavedManifestUrls() =>
      _remoteConfig.getSavedManifestUrls();

  /// Checks all saved manifest URLs (from `saved_manifest_urls` + sidecar
  /// metadata) with bounded concurrency and returns available updates for
  /// installed sources.
  Future<
    ({
      Map<String, SourceUpdateCandidate> updates,
      Set<String> disabledIds,
      List<String> errors,
      int checkedManifestCount,
    })
  >
  checkUpdatesFromSavedManifests({int maxConcurrency = 4}) async {
    final savedUrls = await _remoteConfig.getSavedManifestUrls();
    final metadataMap = await _remoteConfig.loadInstallMetadataMap();
    final urls = <String>{
      ...savedUrls,
      for (final meta in metadataMap.values)
        if (meta.manifestUrl != null && meta.manifestUrl!.trim().isNotEmpty)
          meta.manifestUrl!.trim(),
    }.toList(growable: false);

    if (urls.isEmpty) {
      return (
        updates: <String, SourceUpdateCandidate>{},
        disabledIds: const <String>{},
        errors: const <String>[],
        checkedManifestCount: 0,
      );
    }

    final errors = <String>[];
    final plans = await runBounded<String, SourceInstallPlan?>(
      urls,
      maxConcurrency,
      (url) async {
        try {
          return await inspectLink(url);
        } catch (e) {
          _logger.w('Failed checking manifest updates from $url', error: e);
          errors.add('$url: $e');
          return null;
        }
      },
    );

    final updates = <String, SourceUpdateCandidate>{};
    final disabledIds = <String>{};
    for (final plan in plans) {
      if (plan is! SourceInstallSelectionPlan) continue;
      rememberCandidateVersions(
        plan.entries.map((e) => (id: e.id, version: e.version)),
      );
      final planManifestUrl = plan.manifestUrl ?? plan.baseLink;
      for (final entry in plan.entries) {
        final installed = _remoteConfig.getInstalledVersion(entry.id);
        if (installed == null) continue;
        if (!entry.enabled) {
          disabledIds.add(entry.id);
          updates.remove(entry.id);
          continue;
        }
        final status = resolveSourceVersionStatus(
          installedVersion: installed,
          candidateVersion: entry.version,
        );
        if (status != SourceVersionStatus.updateAvailable) continue;
        if (disabledIds.contains(entry.id)) continue;

        final existing = updates[entry.id];
        final recordedOrigin = _normalizeOriginUrl(
          metadataMap[entry.id]?.manifestUrl,
        );
        final incomingOrigin = _normalizeOriginUrl(planManifestUrl);
        final matchesOrigin =
            recordedOrigin != null && recordedOrigin == incomingOrigin;
        final shouldReplace =
            existing == null ||
            matchesOrigin ||
            compareSourceVersions(existing.entry.version, entry.version) ==
                SourceVersionComparison.newer;
        if (shouldReplace) {
          updates[entry.id] = SourceUpdateCandidate(
            entry: entry,
            installedVersion: installed,
            isCompatible: isCompatibleWithApp(entry.minAppVersion),
            manifestUrl: planManifestUrl,
            baseLink: plan.baseLink,
            rawBaseUrl: plan.rawBaseUrl,
          );
        }
      }
    }

    return (
      updates: updates,
      disabledIds: disabledIds,
      errors: errors,
      checkedManifestCount: urls.length,
    );
  }

  /// Updates a batch of [candidates] using bounded concurrency for downloads,
  /// followed by rollback-protected local installation.
  Future<SourceInstallResult> updateBatch(
    List<SourceUpdateCandidate> candidates, {
    int maxConcurrency = 4,
    String sourceLabel = 'manifest-update',
  }) async {
    final installed = <String>[];
    final failed = <String>[];
    final failedReasons = <String, String>{};

    final downloaded =
        await runBounded<
          SourceUpdateCandidate,
          ({String sourceId, SourceInstallCandidate? candidate, String? error})
        >(candidates, maxConcurrency, (item) async {
          final base = item.effectiveBaseUrl ?? item.manifestUrl;
          if (base == null || base.isEmpty) {
            return (
              sourceId: item.entry.id,
              candidate: null,
              error: 'Missing manifest base URL',
            );
          }
          try {
            final cand = await _downloadCandidateFromEntry(
              baseLink: base,
              manifestUrl: item.manifestUrl ?? base,
              entry: item.entry,
            );
            return (sourceId: item.entry.id, candidate: cand, error: null);
          } catch (e) {
            return (
              sourceId: item.entry.id,
              candidate: null,
              error: e.toString(),
            );
          }
        });

    final ready = <SourceInstallCandidate>[];
    for (final res in downloaded) {
      if (res.candidate != null) {
        ready.add(res.candidate!);
      } else {
        failed.add(res.sourceId);
        failedReasons[res.sourceId] = res.error ?? 'Download failed';
      }
    }

    if (ready.isNotEmpty) {
      final installRes = await installCandidates(
        ready,
        sourceLabel: sourceLabel,
      );
      installed.addAll(installRes.installed);
      failed.addAll(installRes.failed);
      failedReasons.addAll(installRes.failedReasons);
    }

    return SourceInstallResult(
      installed: installed,
      failed: failed,
      failedReasons: failedReasons,
    );
  }

  /// Applies candidate configs after pre-write validation (JSON + `source ==
  /// expectedId` + optional SHA-256), snapshots previous state for rollback if
  /// `registerSourceInRegistry` fails, and persists [SourceInstallMetadata].
  Future<SourceInstallResult> installCandidates(
    List<SourceInstallCandidate> candidates, {
    required String sourceLabel,
  }) async {
    final installed = <String>[];
    final failed = <String>[];
    final failedReasons = <String, String>{};

    for (final candidate in candidates) {
      final sourceId = candidate.sourceId;
      Map<String, dynamic>? previousRaw;
      var wasMarkedInstalled = false;
      SourceInstallMetadata? previousMetadata;
      var wroteConfig = false;

      try {
        _validateSourceId(sourceId);
        if (candidate.expectedRawSha256 != null &&
            candidate.expectedRawSha256!.isNotEmpty) {
          _validateChecksum(
            contentBytes: utf8.encode(candidate.rawJson),
            expectedSha256: candidate.expectedRawSha256!,
            checksumMismatchMessage: 'Checksum mismatch for source config',
          );
        }
        final decoded = _decodeJsonObject(
          rawJson: candidate.rawJson,
          invalidMessage: 'Invalid config JSON',
        );
        final declaredSource = _requiredString(
          decoded,
          'source',
          'Config is missing required "source" field',
        );
        if (declaredSource != sourceId) {
          throw FormatException(
            'Source mismatch: expected "$sourceId" but got "$declaredSource"',
          );
        }

        final existingRaw = _remoteConfig.getRawConfig(sourceId);
        if (existingRaw != null) {
          previousRaw =
              jsonDecode(jsonEncode(existingRaw)) as Map<String, dynamic>;
        }
        wasMarkedInstalled = (await _remoteConfig.getInstalledSourceIds())
            .contains(sourceId);
        previousMetadata = _remoteConfig.getInstallMetadataSync(sourceId);

        await _remoteConfig.applySourceConfigFromJson(
          sourceId: sourceId,
          rawJson: candidate.rawJson,
          sourceLabel: sourceLabel,
        );
        wroteConfig = true;
        await _remoteConfig.markSourceInstalled(sourceId);
        await registerSourceInRegistry(sourceId);

        final installedVersion =
            _remoteConfig.getInstalledVersion(sourceId) ?? candidate.version;
        final metaMap = (decoded['meta'] as Map?)?.cast<String, dynamic>();
        final uiMap = (decoded['ui'] as Map?)?.cast<String, dynamic>();
        final languages = candidate.languages.isNotEmpty
            ? candidate.languages
            : normalizeSourceLanguages(
                (metaMap?['languages'] as List?)?.whereType<Object>().map(
                  (e) => e.toString(),
                ),
                fallbackLanguage: metaMap?['language'] as String?,
              );
        final safetyRating =
            candidate.safetyRating ??
            shelfSafetyFor(
              sourceId: sourceId,
              watchRole: WatchRole.tryParse(uiMap?['watchRole']),
              exposure:
                  WatchExposure.tryParse(uiMap?['exposure']) ??
                  WatchExposure.tryParse(metaMap?['exposure']),
              videoLayout: SourceVideoLayout.tryParse(uiMap?['videoLayout']),
              contentType:
                  candidate.contentType ??
                  (metaMap?['contentType'] as String?)?.trim(),
            ).name;

        await _remoteConfig.saveInstallMetadata(
          SourceInstallMetadata(
            sourceId: sourceId,
            installedVersion: installedVersion,
            manifestUrl: candidate.manifestUrl,
            configUrl: candidate.configUrl,
            checksumSha256: candidate.checksumSha256,
            originType: candidate.originType,
            languages: languages,
            contentType:
                candidate.contentType ??
                (metaMap?['contentType'] as String?)?.trim(),
            contentMode:
                candidate.contentMode ??
                (metaMap?['contentMode'] as String?)?.trim(),
            safetyRating: safetyRating,
            updatedAt:
                candidate.updatedAt ?? DateTime.now().toUtc().toIso8601String(),
          ),
        );
        forgetCandidateVersion(sourceId);
        installed.add(sourceId);
      } catch (e, stackTrace) {
        _logger.e(
          'Failed installing source from $sourceLabel $sourceId: $e',
          stackTrace: stackTrace,
        );
        if (wroteConfig) {
          await _rollbackInstall(
            sourceId: sourceId,
            previousRaw: previousRaw,
            wasMarkedInstalled: wasMarkedInstalled,
            previousMetadata: previousMetadata,
          );
        }
        failed.add(sourceId);
        failedReasons[sourceId] = e.toString();
      }
    }

    return SourceInstallResult(
      installed: installed,
      failed: failed,
      failedReasons: failedReasons,
    );
  }

  Future<void> _rollbackInstall({
    required String sourceId,
    required Map<String, dynamic>? previousRaw,
    required bool wasMarkedInstalled,
    required SourceInstallMetadata? previousMetadata,
  }) async {
    try {
      if (previousRaw != null) {
        await _remoteConfig.applySourceConfigFromJson(
          sourceId: sourceId,
          rawJson: jsonEncode(previousRaw),
          sourceLabel: 'rollback',
        );
        if (wasMarkedInstalled) {
          await _remoteConfig.markSourceInstalled(sourceId);
        } else {
          await _remoteConfig.markSourceUninstalled(sourceId);
        }
        await _remoteConfig.restoreInstallMetadata(sourceId, previousMetadata);
        try {
          await registerSourceInRegistry(sourceId);
        } catch (e) {
          _logger.w('Rollback re-registration failed for $sourceId', error: e);
        }
      } else {
        await _remoteConfig.uninstallSourceConfig(sourceId);
        if (_registry.hasSource(sourceId)) {
          _registry.unregister(sourceId);
        }
        _sessionRegistry?.invalidate(sourceId);
      }
    } catch (e, stackTrace) {
      _logger.e(
        'Rollback failed for $sourceId',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  /// Instantiates source via resolver / GenericSourceFactory and registers it in ContentSourceRegistry.
  Future<void> registerSourceInRegistry(String sourceId) async {
    _validateSourceId(sourceId);
    final raw = _remoteConfig.getRawConfig(sourceId);

    if (raw == null) {
      throw StateError('$sourceId config missing after apply');
    }

    final wasActive = _registry.currentSourceId == sourceId;
    if (_registry.hasSource(sourceId)) {
      _registry.unregister(sourceId);
      _genericFactory.disposeScopedClient(sourceId);
      HttpClientManager.disposeScopedClient(sourceId);
    }
    _sessionRegistry?.invalidate(sourceId);

    ContentSource instance;
    try {
      instance = _createRoutedSource(sourceId, raw);
    } catch (e, stackTrace) {
      _logger.w(
        'Specialized source factory failed for $sourceId, falling back to GenericSourceFactory',
        error: e,
        stackTrace: stackTrace,
      );
      instance = _genericFactory.create(raw);
    }

    _registry.register(instance);
    if (wasActive) {
      _registry.switchSource(sourceId);
    }
  }

  /// Resolves [raw] via [_resolver], routing bypass-declaring sources that
  /// have no explicit factory to a [GenericBypassSourceFactory] backed by
  /// the isolated [WebViewSessionRegistry] session. Sources with an explicit
  /// factory, non-bypass sources, or a missing session registry keep the
  /// plain resolver path (unchanged behavior).
  ContentSource _createRoutedSource(String sourceId, Map<String, dynamic> raw) {
    final factory = _resolver.resolve(raw);
    if (factory is! GenericSourceFactory ||
        !sourceRequiresBypass(raw) ||
        _sessionRegistry == null) {
      return _resolver.createSource(raw);
    }
    final adapter = _sessionRegistry.get(sourceId);
    final sessionAdapter = adapter ?? _inlineBypassAdapter(sourceId, raw);
    return GenericBypassSourceFactory(
      sourceId: sourceId,
      dio: _dio,
      sessionAdapter: sessionAdapter,
      logger: _logger,
      videoStreamSniffer: _genericFactory.videoStreamSniffer,
      webViewDomPageExtractor: _genericFactory.webViewDomPageExtractor,
    ).create(raw);
  }

  /// Defensive inline session when the registry has no adapter for a
  /// bypass-declaring source (e.g. raw config visible here but not yet in
  /// the registry's config service). Never throws for setup paths.
  WebViewSessionAdapter _inlineBypassAdapter(
    String sourceId,
    Map<String, dynamic> raw,
  ) {
    final copy = jsonDecode(jsonEncode(raw)) as Map<String, dynamic>;
    return WebViewSessionAdapter(
      dio: _dio,
      cookieJar: _cookieJarFactory?.call(sourceId) ?? PersistCookieJar(),
      config: WebViewSessionConfig.fromJson(copy),
      baseUrl: copy['baseUrl']?.toString() ?? 'https://$sourceId',
      logger: _logger,
    );
  }

  /// Uninstalls source configuration, removes from registry, and forgets candidate version.
  Future<({bool wasActive, String? nextActiveSourceId})> uninstallSource(
    String sourceId,
  ) async {
    forgetCandidateVersion(sourceId);
    final wasActive = _registry.currentSourceId == sourceId;
    await _remoteConfig.uninstallSourceConfig(sourceId);
    if (_registry.hasSource(sourceId)) {
      _registry.unregister(sourceId);
    }
    _genericFactory.disposeScopedClient(sourceId);
    HttpClientManager.disposeScopedClient(sourceId);
    _sessionRegistry?.invalidate(sourceId);
    return (
      wasActive: wasActive,
      nextActiveSourceId: _registry.currentSourceId,
    );
  }

  Iterable<GlobalManifestEntry> _parseGlobalManifestEntries(
    Map<String, dynamic> map,
  ) sync* {
    final rawList = map['installableSources'];
    if (rawList is! List<dynamic>) return;

    for (final item in rawList) {
      if (item is! Map<String, dynamic>) {
        continue;
      }
      try {
        yield GlobalManifestEntry.fromMap(item);
      } catch (e) {
        _logger.w('Settings manifest parse failed', error: e);
        continue;
      }
    }
  }

  void _attachManifestMetadata(
    Map<String, dynamic> configMap, {
    String? displayName,
    String? description,
    String? bypassStatus,
    bool requiresBypass = false,
    String? contentMode,
    List<String> languages = const <String>[],
    String? language,
    WatchExposure? exposure,
    bool enabled = true,
  }) {
    if (!enabled) {
      configMap['enabled'] = false;
    }
    final meta =
        (configMap['meta'] as Map?)?.cast<String, dynamic>() ??
        <String, dynamic>{};

    if (displayName != null && displayName.trim().isNotEmpty) {
      meta['displayName'] = displayName.trim();
    }
    if (description != null && description.trim().isNotEmpty) {
      meta['description'] = description.trim();
    }
    if (contentMode != null && contentMode.trim().isNotEmpty) {
      meta['contentMode'] = contentMode.trim().toLowerCase();
    }
    if (languages.isNotEmpty) {
      meta['languages'] = languages;
    }
    if (language != null && language.trim().isNotEmpty) {
      meta['language'] = language.trim();
    }
    if (exposure != null) {
      meta['exposure'] = exposure.name;
    }

    // Forward the manifest bypass contract into the installed config so the
    // per-source Dio/bypass scope (#86) honors it even when the downloaded
    // config predates the flag. Never downgrades an explicit config value.
    if (requiresBypass) {
      final network =
          (configMap['network'] as Map?)?.cast<String, dynamic>() ??
          <String, dynamic>{};
      // Manifest contract wins: an explicit `false` in a stale config is
      // upgraded, an explicit `true` is untouched.
      network['requiresBypass'] = true;
      configMap['network'] = network;
      final shield = (bypassStatus ?? '').trim().toLowerCase();
      if (shield == 'lazy' || shield == 'turnstile') {
        meta['bypassStatus'] = shield;
      }
    }

    if (meta.isNotEmpty) {
      configMap['meta'] = meta;
    }
  }

  Future<void> _cacheIconForZipCandidate({
    required String sourceId,
    required Map<String, dynamic> configMap,
    required Archive archive,
    String? entryIconUrl,
  }) async {
    final configIconPath = _readConfigIconPath(configMap);
    final candidatePath =
        (entryIconUrl != null && entryIconUrl.trim().isNotEmpty)
        ? entryIconUrl.trim()
        : configIconPath;
    if (candidatePath == null || candidatePath.isEmpty) {
      return;
    }

    final iconFile = _findConfigFileInArchive(
      archive: archive,
      targetPath: candidatePath,
    );
    if (iconFile == null) {
      return;
    }

    final iconBytes = iconFile.content;
    final localPath = await _persistSourceIconBytes(
      sourceId: sourceId,
      iconBytes: iconBytes,
      originalPath: candidatePath,
    );
    if (localPath != null) {
      _setConfigIconPath(configMap, localPath);
    }
  }

  Future<void> _cacheIconForLinkCandidate({
    required String sourceId,
    required Map<String, dynamic> configMap,
    required String baseLink,
    String? entryIconUrl,
  }) async {
    final configIconPath = _readConfigIconPath(configMap);
    final candidatePath =
        (entryIconUrl != null && entryIconUrl.trim().isNotEmpty)
        ? entryIconUrl.trim()
        : configIconPath;
    if (candidatePath == null || candidatePath.isEmpty) {
      return;
    }

    final iconUri = Uri.tryParse(candidatePath);
    final isAbsoluteHttp =
        iconUri != null &&
        (iconUri.scheme == 'http' || iconUri.scheme == 'https');
    final resolvedUrl = isAbsoluteHttp
        ? candidatePath
        : _resolveManifestRelativeUrl(baseLink, candidatePath);

    try {
      final response = await _dio.get<List<int>>(
        resolvedUrl,
        options: Options(
          responseType: ResponseType.bytes,
          receiveTimeout: const Duration(seconds: 15),
        ),
      );
      final bytes = response.data;
      if (bytes == null || bytes.isEmpty) {
        return;
      }

      final localPath = await _persistSourceIconBytes(
        sourceId: sourceId,
        iconBytes: bytes,
        originalPath: candidatePath,
      );
      if (localPath != null) {
        _setConfigIconPath(configMap, localPath);
      }
    } catch (e, stackTrace) {
      _logger.w(
        'Failed to cache icon for $sourceId from $resolvedUrl',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  String? _readConfigIconPath(Map<String, dynamic> configMap) {
    final rawTopLevel = configMap['iconPath'] as String?;
    if (rawTopLevel != null && rawTopLevel.trim().isNotEmpty) {
      return rawTopLevel.trim();
    }

    final uiMap = (configMap['ui'] as Map?)?.cast<String, dynamic>();
    final rawUi = uiMap?['iconPath'] as String?;
    if (rawUi != null && rawUi.trim().isNotEmpty) {
      return rawUi.trim();
    }
    return null;
  }

  void _setConfigIconPath(Map<String, dynamic> configMap, String localPath) {
    configMap['iconPath'] = localPath;

    final uiMap =
        (configMap['ui'] as Map?)?.cast<String, dynamic>() ??
        <String, dynamic>{};
    uiMap['iconPath'] = localPath;
    configMap['ui'] = uiMap;
  }

  Future<String?> _persistSourceIconBytes({
    required String sourceId,
    required List<int> iconBytes,
    required String originalPath,
  }) async {
    try {
      final validSourceId = _validateSourceId(sourceId);
      final appDir = await getApplicationDocumentsDirectory();
      final iconDir = Directory(p.join(appDir.path, 'source_icons'));
      if (!await iconDir.exists()) {
        await iconDir.create(recursive: true);
      }

      final extension = _resolveImageExtension(originalPath);
      final safeStem = p.basename(validSourceId);
      if (safeStem.isEmpty || safeStem == '.' || safeStem == '..') {
        throw FormatException('Invalid source ID: "$sourceId"');
      }

      final baseDir = p.normalize(iconDir.path);
      final filePath = p.normalize(p.join(baseDir, '$safeStem$extension'));
      if (!p.isWithin(baseDir, filePath)) {
        _logger.w('Blocked source icon write outside iconDir for $sourceId');
        return null;
      }

      final iconFile = File(filePath);
      await iconFile.writeAsBytes(iconBytes, flush: true);
      return filePath;
    } catch (e, stackTrace) {
      _logger.w(
        'Failed to persist local icon for $sourceId',
        error: e,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  String _resolveImageExtension(String pathOrUrl) {
    final uri = Uri.tryParse(pathOrUrl);
    final rawPath = (uri?.path.isNotEmpty == true) ? uri!.path : pathOrUrl;
    final ext = p.extension(rawPath).toLowerCase();
    switch (ext) {
      case '.png':
      case '.jpg':
      case '.jpeg':
      case '.webp':
      case '.gif':
      case '.svg':
        return ext;
      default:
        return '.png';
    }
  }

  ArchiveFile? _findConfigFileInArchive({
    required Archive archive,
    required String targetPath,
  }) {
    final target = targetPath.replaceAll('\\', '/').toLowerCase();
    return archive.files.where((file) {
      if (!file.isFile) return false;
      final normalized = file.name.replaceAll('\\', '/').toLowerCase();
      return normalized == target || normalized.endsWith('/$target');
    }).firstOrNull;
  }

  Map<String, dynamic> _decodeJsonObject({
    required String rawJson,
    required String invalidMessage,
  }) {
    final decoded = jsonDecode(rawJson);
    if (decoded is! Map<String, dynamic>) {
      throw FormatException(invalidMessage);
    }
    return decoded;
  }

  String _requiredString(
    Map<String, dynamic> map,
    String key,
    String errorMessage,
  ) {
    final value = map[key] as String?;
    if (value == null || value.trim().isEmpty) {
      throw FormatException(errorMessage);
    }
    return value.trim();
  }

  void _validateChecksum({
    required List<int> contentBytes,
    required String expectedSha256,
    required String checksumMismatchMessage,
  }) {
    final actual = sha256.convert(contentBytes).toString().toLowerCase();
    if (actual != expectedSha256.toLowerCase()) {
      throw FormatException(checksumMismatchMessage);
    }
  }
}
