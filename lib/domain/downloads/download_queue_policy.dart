// Bulk queue targeting rules for download pause/resume/cancel.
//
// Pure Dart: no Flutter imports. Single source of truth for which
// [DownloadState] values each bulk intent may touch, shared by the live
// [DownloadBulkActionEvent] handler and the cold-start replay in
// `download_bloc_helpers.dart` so both stay identical.
import '../entities/download_status.dart';

/// Decides which rows a bulk queue intent is allowed to transition.
class DownloadQueuePolicy {
  const DownloadQueuePolicy();

  /// Pause targets rows that are actively downloading.
  bool canPause(DownloadState state) => state == DownloadState.downloading;

  /// Resume targets rows waiting in paused state.
  bool canResume(DownloadState state) => state == DownloadState.paused;

  /// Cancel targets everything still in the queue: downloading, queued,
  /// and paused rows.
  bool canCancel(DownloadState state) =>
      state == DownloadState.downloading ||
      state == DownloadState.queued ||
      state == DownloadState.paused;
}
