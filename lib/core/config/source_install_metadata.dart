import 'package:freezed_annotation/freezed_annotation.dart';

part 'source_install_metadata.freezed.dart';
part 'source_install_metadata.g.dart';

/// Persisted sidecar provenance for an installed external source config.
///
/// Stored as a map keyed by [sourceId] in `<AppDocDir>/configs/install_metadata.json`.
/// Already-installed sources without a sidecar entry synthesize a graceful
/// `'legacy'` record with `manifestUrl == null`.
@freezed
abstract class SourceInstallMetadata with _$SourceInstallMetadata {
  const factory SourceInstallMetadata({
    required String sourceId,
    required String installedVersion,
    String? manifestUrl,
    String? configUrl,
    String? checksumSha256,
    @Default('link') String originType,
    @Default(<String>[]) List<String> languages,
    String? contentType,
    String? contentMode,
    String? safetyRating,
    String? updatedAt,
  }) = _SourceInstallMetadata;

  factory SourceInstallMetadata.fromJson(Map<String, dynamic> json) =>
      _$SourceInstallMetadataFromJson(json);
}
