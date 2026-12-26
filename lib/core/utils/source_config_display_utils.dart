import '../config/remote_config_service.dart';
import '../../domain/value_objects/source_video_layout.dart';
import '../../domain/value_objects/watch_role.dart';
import 'source_language_utils.dart';

class SourceConfigDisplayInfo {
  const SourceConfigDisplayInfo({
    required this.sourceId,
    this.version,
    this.description,
    this.watchRole,
    this.exposure,
    this.videoLayout,
    this.contentType,
    this.contentMode,
    this.languages = const <String>[],
    this.isEnabled = true,
    this.requiresBypass = false,
  });

  final String sourceId;
  final String? version;
  final String? description;

  /// Watch catalog domain from the installed config (`ui.watchRole`).
  final WatchRole? watchRole;

  /// Age-rating boundary from the installed config (`ui.exposure`).
  final WatchExposure? exposure;

  /// Presentation layout from the installed config (`ui.videoLayout`).
  final SourceVideoLayout? videoLayout;

  /// Manifest `meta.contentType` (e.g. `"manga"`, `"anime"`, `"all"`).
  final String? contentType;

  /// Manifest `meta.contentMode` (`"read"`, `"stream"`, `"hybrid"`).
  final String? contentMode;

  /// Normalized language codes from `meta.languages` / `meta.language`.
  final List<String> languages;

  /// Whether this source is enabled across the installed config and manifest.
  final bool isEnabled;

  /// Whether this source requires Cloudflare / WebView bypass.
  final bool requiresBypass;

  String get idWithVersion =>
      version == null || version!.isEmpty ? sourceId : '$sourceId • v$version';
}

SourceConfigDisplayInfo resolveSourceConfigDisplayInfo({
  required RemoteConfigService remoteConfigService,
  required String sourceId,
}) {
  final typedConfig = remoteConfigService.getConfig(sourceId);
  final rawConfig = remoteConfigService.getRawConfig(sourceId);
  final meta = (rawConfig?['meta'] as Map?)?.cast<String, dynamic>();
  final ui = (rawConfig?['ui'] as Map?)?.cast<String, dynamic>();

  String? manifestContentType;
  String? manifestContentMode;
  WatchExposure? manifestExposure;
  List<String> manifestLanguages = const <String>[];
  var manifestEnabled = true;
  try {
    final normalizedId = sourceId.trim().toLowerCase();
    final sources = remoteConfigService.manifest?.installableSources;
    if (sources != null) {
      for (final entry in sources) {
        if (entry.id.trim().toLowerCase() == normalizedId) {
          manifestContentType = entry.meta?.contentType;
          manifestContentMode = entry.meta?.contentMode;
          manifestExposure = entry.meta?.exposure;
          manifestEnabled = entry.enabled;
          manifestLanguages = normalizeSourceLanguages(
            entry.meta?.languages,
            fallbackLanguage: entry.meta?.language,
          );
          break;
        }
      }
    }
  } catch (_) {
    manifestContentType = null;
  }

  final rawLanguages = meta?['languages'];
  final metaLanguages = normalizeSourceLanguages(
    rawLanguages is List ? rawLanguages.whereType<String>() : null,
    fallbackLanguage: meta?['language'] as String?,
  );
  final isEnabled =
      (typedConfig?.enabled ?? true) &&
      rawConfig?['enabled'] != false &&
      manifestEnabled;
  // Mirror sourceRequiresBypass (network.requiresBypass or legacy
  // network.cloudflare.bypassEnabled) without importing the installer service.
  final network = rawConfig?['network'];
  final cloudflare = network is Map ? network['cloudflare'] : null;
  final requiresBypass =
      network is Map &&
      (network['requiresBypass'] == true ||
          (cloudflare is Map && cloudflare['bypassEnabled'] == true));

  return SourceConfigDisplayInfo(
    sourceId: sourceId,
    version:
        _normalizeDisplayValue(typedConfig?.version) ??
        _normalizeDisplayValue(rawConfig?['version'] as String?),
    description:
        _normalizeDisplayValue(meta?['description'] as String?) ??
        _normalizeDisplayValue(ui?['description'] as String?),
    watchRole: typedConfig?.ui?.watchRole,
    exposure:
        typedConfig?.ui?.exposure ??
        WatchExposure.tryParse(meta?['exposure']) ??
        manifestExposure,
    videoLayout: typedConfig?.ui?.videoLayout,
    contentType:
        manifestContentType ??
        _normalizeDisplayValue(meta?['contentType'] as String?),
    contentMode:
        _normalizeDisplayValue(meta?['contentMode'] as String?) ??
        manifestContentMode,
    languages: metaLanguages.isNotEmpty ? metaLanguages : manifestLanguages,
    isEnabled: isEnabled,
    requiresBypass: requiresBypass,
  );
}

String? _normalizeDisplayValue(String? value) {
  final trimmed = value?.trim();
  if (trimmed == null || trimmed.isEmpty) {
    return null;
  }
  return trimmed;
}
