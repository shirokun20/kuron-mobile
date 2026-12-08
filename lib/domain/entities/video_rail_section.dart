import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:kuron_core/kuron_core.dart' show Content;

part 'video_rail_section.freezed.dart';

/// A single curated video rail: stable identity plus the exact immutable
/// request route (a `urlPatterns` key or an `adapter:<capability>` token)
/// with its declared params.
///
/// No synthetic guesses: rails come only from the installed source config's
/// `ui.homeRails`. The same [patternKey] + [params] must resolve the Preview,
/// Retry, Refresh, and See All requests for this rail.
@freezed
abstract class VideoRailSpec with _$VideoRailSpec {
  const VideoRailSpec._();

  const factory VideoRailSpec({
    required String id,
    required String title,
    required String patternKey,
    @Default(<String, List<String>>{}) Map<String, List<String>> params,
    @Default(true) bool paginated,
  }) = _VideoRailSpec;

  /// Whether this rail addresses an adapter capability (`adapter:<name>`)
  /// instead of a `urlPatterns` route.
  bool get isAdapterRail =>
      patternKey.trim().toLowerCase().startsWith('adapter:');
}

/// One loaded video rail section: its [spec] plus the fetched page.
@freezed
abstract class VideoRailSection with _$VideoRailSection {
  const VideoRailSection._();

  const factory VideoRailSection({
    required VideoRailSpec spec,
    @Default(<Content>[]) List<Content> contents,
    @Default(1) int currentPage,
    @Default(false) bool hasNextPage,
    String? errorMessage,
  }) = _VideoRailSection;

  bool get isEmpty => contents.isEmpty;

  bool get isNotEmpty => contents.isNotEmpty;
}
