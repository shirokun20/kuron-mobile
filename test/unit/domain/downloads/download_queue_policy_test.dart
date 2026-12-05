import 'package:flutter_test/flutter_test.dart';
import 'package:nhasixapp/domain/downloads/download_queue_policy.dart';
import 'package:nhasixapp/domain/entities/download_status.dart';

void main() {
  const policy = DownloadQueuePolicy();

  group('DownloadQueuePolicy', () {
    test('canPause targets downloading only', () {
      for (final state in DownloadState.values) {
        expect(
          policy.canPause(state),
          state == DownloadState.downloading,
          reason: 'canPause($state)',
        );
      }
    });

    test('canResume targets paused only', () {
      for (final state in DownloadState.values) {
        expect(
          policy.canResume(state),
          state == DownloadState.paused,
          reason: 'canResume($state)',
        );
      }
    });

    test('canCancel targets downloading, queued, and paused', () {
      for (final state in DownloadState.values) {
        expect(
          policy.canCancel(state),
          state == DownloadState.downloading ||
              state == DownloadState.queued ||
              state == DownloadState.paused,
          reason: 'canCancel($state)',
        );
      }
    });
  });
}
