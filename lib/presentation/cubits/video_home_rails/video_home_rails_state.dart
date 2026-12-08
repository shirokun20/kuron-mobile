import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:kuron_core/kuron_core.dart' show Content;

import '../../../domain/entities/video_rail_section.dart';
import '../base/base_cubit.dart';

part 'video_home_rails_state.freezed.dart';

/// Load phase of a single video rail.
enum VideoRailStatus { loading, loaded, empty, error }

/// One rail with its isolated load state.
@freezed
abstract class VideoRailEntry with _$VideoRailEntry implements BaseCubitState {
  const VideoRailEntry._();

  const factory VideoRailEntry({
    required VideoRailSpec spec,
    @Default(VideoRailStatus.loading) VideoRailStatus status,
    @Default(<Content>[]) List<Content> contents,
    @Default(1) int currentPage,
    @Default(false) bool hasNextPage,
    String? errorMessage,
  }) = _VideoRailEntry;

  @override
  List<Object?> get props => [
    spec,
    status,
    contents,
    currentPage,
    hasNextPage,
    errorMessage,
  ];

  @override
  bool? get stringify => true;
}

/// State for [VideoHomeRailsCubit]: the captured source plus one isolated
/// entry per rail (deduped, capped). [requestGeneration] fences stale
/// completions after rapid source switches.
@freezed
abstract class VideoHomeRailsState
    with _$VideoHomeRailsState
    implements BaseCubitState {
  const VideoHomeRailsState._();

  const factory VideoHomeRailsState({
    String? sourceId,
    @Default(0) int requestGeneration,
    @Default(<String, VideoRailEntry>{}) Map<String, VideoRailEntry> rails,
    @Default(false) bool isLoading,
    String? errorMessage,
  }) = _VideoHomeRailsState;

  @override
  List<Object?> get props => [
    sourceId,
    requestGeneration,
    rails,
    isLoading,
    errorMessage,
  ];

  @override
  bool? get stringify => true;

  /// Rail sections ready to render (loaded or empty, never loading/error).
  List<VideoRailSection> get sections => rails.values
      .where(
        (entry) =>
            entry.status == VideoRailStatus.loaded ||
            entry.status == VideoRailStatus.empty,
      )
      .map(
        (entry) => VideoRailSection(
          spec: entry.spec,
          contents: entry.contents,
          currentPage: entry.currentPage,
          hasNextPage: entry.hasNextPage,
          errorMessage: entry.errorMessage,
        ),
      )
      .toList(growable: false);
}
