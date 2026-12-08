import '../config/remote_config_service.dart';
import '../../domain/value_objects/source_video_layout.dart';
import '../../domain/value_objects/watch_role.dart';

class SourceConfigDisplayInfo {
  const SourceConfigDisplayInfo({
    required this.sourceId,
    this.version,
    this.description,
    this.watchRole,
    this.exposure,
    this.videoLayout,
    this.contentType,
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
  try {
    final normalizedId = sourceId.trim().toLowerCase();
    final sources = remoteConfigService.manifest?.installableSources;
    if (sources != null) {
      for (final entry in sources) {
        if (entry.id.trim().toLowerCase() == normalizedId) {
          manifestContentType = entry.meta?.contentType;
          break;
        }
      }
    }
  } catch (_) {
    manifestContentType = null;
  }

  return SourceConfigDisplayInfo(
    sourceId: sourceId,
    version:
        _normalizeDisplayValue(typedConfig?.version) ??
        _normalizeDisplayValue(rawConfig?['version'] as String?),
    description:
        _normalizeDisplayValue(meta?['description'] as String?) ??
        _normalizeDisplayValue(ui?['description'] as String?),
    watchRole: typedConfig?.ui?.watchRole,
    exposure: typedConfig?.ui?.exposure,
    videoLayout: typedConfig?.ui?.videoLayout,
    contentType:
        manifestContentType ??
        _normalizeDisplayValue(meta?['contentType'] as String?),
  );
}

String? _normalizeDisplayValue(String? value) {
  final trimmed = value?.trim();
  if (trimmed == null || trimmed.isEmpty) {
    return null;
  }
  return trimmed;
}
