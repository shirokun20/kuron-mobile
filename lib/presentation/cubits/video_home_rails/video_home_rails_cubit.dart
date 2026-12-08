// ignore_for_file: prefer_initializing_formals
import 'dart:ui' show VoidCallback;

import 'package:logger/logger.dart';

import '../../../core/config/source_video_profile_resolver.dart';
import '../../../domain/entities/video_rail_section.dart';
import '../../../domain/repositories/content_repository.dart';
import '../base/base_cubit.dart';
import 'video_home_rails_state.dart';

/// Loads the curated video rails for one captured source.
///
/// * Captures `sourceId` + [VideoHomeRailsState.requestGeneration] on every
///   [load]; completions from a superseded generation are discarded, so
///   rapid source switches never paint stale rails.
/// * Rails are deduped by spec id and capped at [maxConcurrentRails]
///   concurrent fetches per source, each through the source-addressed
///   `ContentRepository.browseRailForSource` (no ambient-source reads).
/// * Every rail keeps isolated loading/empty/error state; one failing rail
///   never fails the whole home.
class VideoHomeRailsCubit extends BaseCubit<VideoHomeRailsState> {
  VideoHomeRailsCubit({
    required ContentRepository contentRepository,
    required SourceVideoProfileResolver profileResolver,
    Logger? logger,
  }) : _contentRepository = contentRepository,
       _profileResolver = profileResolver,
       super(
         initialState: const VideoHomeRailsState(),
         logger: logger ?? Logger(),
       );

  /// Upper bound of concurrent rail fetches per source.
  static const int maxConcurrentRails = 4;

  final ContentRepository _contentRepository;
  final SourceVideoProfileResolver _profileResolver;

  int _generation = 0;
  final List<VoidCallback> _activeCancels = <VoidCallback>[];

  void _cancelActive() {
    if (_activeCancels.isEmpty) return;
    final pending = List<VoidCallback>.of(_activeCancels);
    _activeCancels.clear();
    for (final cancel in pending) {
      try {
        cancel();
      } catch (_) {}
    }
  }

  void _registerCancel(int generation, VoidCallback cancel) {
    if (generation != _generation || isClosed) {
      try {
        cancel();
      } catch (_) {}
      return;
    }
    _activeCancels.add(cancel);
  }

  /// Loads the rails for [sourceId] (no-op when the same source is already
  /// loaded unless [force] is set). Emits a loading shell first, then one
  /// update per rail completion.
  Future<void> load(String sourceId, {bool force = false}) async {
    final normalizedId = sourceId.trim();
    if (normalizedId.isEmpty) return;
    if (!force &&
        state.sourceId == normalizedId &&
        !state.isLoading &&
        state.rails.isNotEmpty &&
        state.errorMessage == null) {
      return;
    }

    _cancelActive();
    final generation = ++_generation;
    final specs = _dedupedSpecs(_profileResolver.homeRailsFor(normalizedId));

    if (specs.isEmpty) {
      emit(
        state.copyWith(
          sourceId: normalizedId,
          requestGeneration: generation,
          rails: const {},
          isLoading: false,
          errorMessage: null,
        ),
      );
      logInfo('No rails for $normalizedId');
      return;
    }

    final shell = <String, VideoRailEntry>{
      for (final spec in specs) spec.id: VideoRailEntry(spec: spec),
    };
    emit(
      state.copyWith(
        sourceId: normalizedId,
        requestGeneration: generation,
        rails: shell,
        isLoading: true,
        errorMessage: null,
      ),
    );

    await Future.wait([
      for (final spec in specs) _loadRail(generation, normalizedId, spec),
    ]);
    if (generation != _generation || isClosed) return;
    if (state.sourceId == normalizedId &&
        state.requestGeneration == generation) {
      emit(state.copyWith(isLoading: false));
    }
  }

  /// Retries a single failed rail without touching the others.
  Future<void> retryRail(String railId) async {
    final entry = state.rails[railId];
    final sourceId = state.sourceId;
    if (entry == null ||
        sourceId == null ||
        entry.status != VideoRailStatus.error) {
      return;
    }
    final generation = state.requestGeneration;
    emit(
      state.copyWith(
        rails: Map<String, VideoRailEntry>.of(state.rails)
          ..[railId] = entry.copyWith(
            status: VideoRailStatus.loading,
            errorMessage: null,
          ),
        isLoading: true,
      ),
    );
    await _loadRail(generation, sourceId, entry.spec);
    if (generation != _generation || isClosed) return;
    if (state.sourceId == sourceId &&
        state.requestGeneration == generation &&
        !state.rails.values.any((e) => e.status == VideoRailStatus.loading)) {
      emit(state.copyWith(isLoading: false));
    }
  }

  List<VideoRailSpec> _dedupedSpecs(List<VideoRailSpec> specs) {
    final seen = <String>{};
    final deduped = <VideoRailSpec>[];
    for (final spec in specs) {
      if (seen.add(spec.id)) deduped.add(spec);
      if (deduped.length >= maxConcurrentRails) break;
    }
    return deduped;
  }

  Future<void> _loadRail(
    int generation,
    String sourceId,
    VideoRailSpec spec,
  ) async {
    try {
      final result = await _contentRepository.browseRailForSource(
        sourceId: sourceId,
        patternKey: spec.patternKey,
        params: spec.params,
        page: 1,
        onCancel: (cancel) => _registerCancel(generation, cancel),
      );
      if (generation != _generation || isClosed) return;
      if (state.sourceId != sourceId || state.requestGeneration != generation) {
        return;
      }
      final entry = result.contents.isEmpty
          ? VideoRailEntry(
              spec: spec,
              status: VideoRailStatus.empty,
              currentPage: result.currentPage,
              hasNextPage: result.hasNext,
            )
          : VideoRailEntry(
              spec: spec,
              status: VideoRailStatus.loaded,
              contents: result.contents,
              currentPage: result.currentPage,
              hasNextPage: result.hasNext,
            );
      final rails = Map<String, VideoRailEntry>.of(state.rails)
        ..[spec.id] = entry;
      emit(
        state.copyWith(
          rails: rails,
          isLoading: rails.values.any(
            (e) => e.status == VideoRailStatus.loading,
          ),
        ),
      );
      logInfo('Rail ${spec.id} for $sourceId: ${result.contents.length} items');
    } catch (e, stackTrace) {
      if (generation != _generation || isClosed) return;
      if (state.sourceId != sourceId || state.requestGeneration != generation) {
        return;
      }
      handleError(e, stackTrace, 'load rail ${spec.id}');
      final rails = Map<String, VideoRailEntry>.of(state.rails)
        ..[spec.id] = VideoRailEntry(
          spec: spec,
          status: VideoRailStatus.error,
          errorMessage: e.toString(),
        );
      emit(
        state.copyWith(
          rails: rails,
          isLoading: rails.values.any(
            (e) => e.status == VideoRailStatus.loading,
          ),
        ),
      );
    }
  }

  @override
  Future<void> close() {
    // Cancel in-flight HTTP requests and invalidate their generation so
    // leaving the screen never leaves background Dio calls running.
    _generation++;
    _cancelActive();
    return super.close();
  }
}
