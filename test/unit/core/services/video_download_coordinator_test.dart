import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_native/kuron_native.dart';
import 'package:kuron_native/kuron_native_platform_interface.dart';
import 'package:nhasixapp/core/services/notification_service.dart';
import 'package:nhasixapp/core/services/video_download_coordinator.dart';
import 'package:nhasixapp/domain/entities/download_status.dart';
import 'package:nhasixapp/domain/repositories/user_data_repository.dart';

class _FakeKuronNative extends KuronNative {
  String? capturedOrientationMode;

  @override
  Future<void> openVideoPlaylist({
    required List<Map<String, dynamic>> sources,
    String? selectedSourceId,
    String? fallbackPageUrl,
    String? rescueFallbackPageUrl,
    String? title,
    String? sourcesLabel,
    String? openInBrowserLabel,
    String? copyLinkLabel,
    String? webSourceStripSelector,
    List<String> webSourceHostKeywords = const [],
    List<String> extraAdHosts = const [],
    List<String> webAllowedHosts = const [],
    String? fallbackReferer,
    Map<String, String> webHeaders = const {},
    String? webBaseHost,
    String? webBaseOrigin,
    bool webRequiresBypass = false,
    String? webBypassUserAgent,
    String? sourceId,
    String? orientationMode,
    Map<String, int>? themeColors,
  }) async {
    capturedOrientationMode = orientationMode;
  }
}

class _FakeKuronNativePlatform extends KuronNativePlatform {
  String? capturedOutputDir;
  String? capturedSourceId;
  String? capturedContentId;
  final Map<String, Map<String, dynamic>> statuses = {};
  bool throwOnStatus = false;

  @override
  Future<String?> startDownload({
    required String url,
    required String fileName,
    String? destinationDir,
    String? savePath,
    String? outputDir,
    String? title,
    String? description,
    String? mimeType,
    String? cookie,
    String? userAgent,
    String? referer,
    String? sourceId,
    String? contentId,
  }) async {
    capturedOutputDir = outputDir;
    capturedSourceId = sourceId;
    capturedContentId = contentId;
    return 'vid_1';
  }

  Duration statusDelay = Duration.zero;
  bool delayEveryCall = false;
  int hangNextStatusCalls = 0;
  int statusCallCount = 0;
  int? succeedOnCall;

  @override
  Future<Map<String, dynamic>?> getDownloadStatus(String downloadId) async {
    if (throwOnStatus) throw Exception('status channel boom');
    statusCallCount++;
    if (hangNextStatusCalls > 0) {
      hangNextStatusCalls--;
      await Future<void>.delayed(statusDelay);
    } else if (delayEveryCall && statusDelay > Duration.zero) {
      await Future<void>.delayed(statusDelay);
    }
    if (succeedOnCall != null && statusCallCount >= succeedOnCall!) {
      return {
        'status': 'successful',
        'bytesDownloaded': 4242,
        'totalBytes': 4242,
        'localUri': 'content://media/external/downloads/4242',
      };
    }
    return statuses[downloadId];
  }

  @override
  Future<bool> deleteContentUri(String uri) async => true;
}

class _FakeUserDataRepo extends Fake implements UserDataRepository {
  final List<DownloadStatus> saved = [];

  @override
  Future<void> saveDownloadStatus(DownloadStatus status) async {
    saved.add(status);
  }
}

class _ProgressCall {
  _ProgressCall(
    this.contentId,
    this.progress,
    this.mbDownloaded,
    this.activityText,
  );

  final String contentId;
  final int progress;
  final double? mbDownloaded;
  final String? activityText;
}

class _FakeNotificationService extends Fake implements NotificationService {
  String? startedContentId;
  String? completedContentId;
  String? completedPath;
  bool? completedIsVideo;
  final List<String> orderedEvents = [];
  final List<_ProgressCall> progressCalls = [];
  final List<String> cancelledContentIds = [];

  @override
  Future<void> showDownloadStarted({
    required String contentId,
    required String title,
    int totalPages = 0,
    String? sourceId,
  }) async {
    startedContentId = contentId;
  }

  @override
  Future<void> updateDownloadProgress({
    required String contentId,
    required int progress,
    required String title,
    bool isPaused = false,
    int? pagesPacked,
    int? totalPages,
    double? mbDownloaded,
    double? totalMb,
    int? etaSeconds,
    String? speedText,
    String? activityText,
  }) async {
    progressCalls.add(
      _ProgressCall(contentId, progress, mbDownloaded, activityText),
    );
  }

  @override
  Future<void> cancelDownloadNotification(String contentId) async {
    cancelledContentIds.add(contentId);
    orderedEvents.add('cancel:$contentId');
  }

  @override
  Future<void> showDownloadCompleted({
    required String contentId,
    required String title,
    required String downloadPath,
    String? sourceId,
    bool isVideo = false,
    String? speechText,
    String? metaText,
    String? actionLabel,
  }) async {
    completedContentId = contentId;
    completedPath = downloadPath;
    completedIsVideo = isVideo;
    orderedEvents.add('completed:$contentId');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _FakeKuronNativePlatform fakePlatform;
  late KuronNativePlatform previousPlatform;

  setUp(() {
    previousPlatform = KuronNativePlatform.instance;
    fakePlatform = _FakeKuronNativePlatform();
    KuronNativePlatform.instance = fakePlatform;
  });

  tearDown(() {
    KuronNativePlatform.instance = previousPlatform;
  });

  test('buildVideoOpenPayload and parseVideoOpenPayload roundtrip', () {
    final payload = VideoDownloadCoordinator.buildVideoOpenPayload(
      'content://media/external/downloads/99',
      'Episode 1 | HD',
    );
    expect(
      payload,
      'video_open|content://media/external/downloads/99|Episode 1   HD',
    );
    final parsed = VideoDownloadCoordinator.parseVideoOpenPayload(payload);
    expect(parsed, isNotNull);
    expect(parsed!.uri, 'content://media/external/downloads/99');
    expect(parsed.title, 'Episode 1   HD');
    expect(VideoDownloadCoordinator.parseVideoOpenPayload('12345'), isNull);
  });

  test('isVideoDownloadEntry detects video rows vs image galleries', () {
    expect(
      isVideoDownloadEntry(
        const DownloadStatus(
          contentId: 'video_src_1_99',
          state: DownloadState.completed,
        ),
      ),
      isTrue,
    );
    expect(
      isVideoDownloadEntry(
        const DownloadStatus(
          contentId: 'abc',
          state: DownloadState.completed,
          downloadPath: 'content://media/external/downloads/42',
        ),
      ),
      isTrue,
    );
    expect(
      isVideoDownloadEntry(
        const DownloadStatus(
          contentId: 'abc',
          state: DownloadState.completed,
          downloadPath: 'file:///storage/emulated/0/Download/Kuron/ep1.mp4',
        ),
      ),
      isTrue,
    );
    expect(
      isVideoDownloadEntry(
        const DownloadStatus(
          contentId: '177013',
          state: DownloadState.completed,
          downloadPath: '/storage/emulated/0/nhasix/nhentai/177013',
        ),
      ),
      isFalse,
    );
  });

  test('startProgressive forwards customRoot, saves DB row and posts video_open notification', () async {
    final repo = _FakeUserDataRepo();
    final notif = _FakeNotificationService();
    var refreshed = 0;

    fakePlatform.statuses['vid_1'] = {
      'status': 'successful',
      'bytesDownloaded': 1234567,
      'totalBytes': 1234567,
      'localUri': 'file:///custom/Kuron/ep1.mp4',
    };

    final coordinator = VideoDownloadCoordinator(
      userDataRepository: repo,
      notificationService: notif,
      getCustomRootPath: () async => '/custom/Kuron',
      onDownloadRecorded: () => refreshed++,
      pollInterval: const Duration(milliseconds: 1),
    );

    final id = await coordinator.startProgressive(
      url: 'https://cdn.example.com/ep1.mp4',
      fileName: 'ep1.mp4',
      displayTitle: 'Episode 1',
      mimeType: 'video/mp4',
      metadata: const VideoDownloadMetadata(
        sourceId: 'javtiful',
        contentId: '116975',
        title: 'Episode 1',
        coverUrl: 'https://cdn.example.com/cover.jpg',
      ),
    );

    expect(id, 'vid_1');
    expect(fakePlatform.capturedOutputDir, '/custom/Kuron');

    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(repo.saved, hasLength(1));
    final row = repo.saved.single;
    expect(row.contentId, startsWith('video_javtiful_116975_'));
    expect(row.sourceId, 'javtiful');
    expect(row.totalPages, 0);
    expect(row.downloadedPages, 0);
    expect(row.downloadPath, 'file:///custom/Kuron/ep1.mp4');
    expect(row.fileSize, 1234567);
    expect(refreshed, 1);
    expect(
      notif.completedContentId,
      'video_open|file:///custom/Kuron/ep1.mp4|Episode 1',
    );
  });

  test('trackHls saves DB row on completion without duplicate Flutter notification', () async {
    final repo = _FakeUserDataRepo();
    final notif = _FakeNotificationService();
    var refreshed = 0;

    fakePlatform.statuses['hls_1'] = {
      'status': 'successful',
      'bytesDownloaded': 987654,
      'totalBytes': 987654,
      'localUri': 'content://media/external/downloads/555',
    };

    final coordinator = VideoDownloadCoordinator(
      userDataRepository: repo,
      notificationService: notif,
      onDownloadRecorded: () => refreshed++,
      pollInterval: const Duration(milliseconds: 1),
    );

    coordinator.trackHls(
      downloadId: 'hls_1',
      fileName: 'clip.mp4',
      displayTitle: 'Clip 1',
      metadata: const VideoDownloadMetadata(
        sourceId: 'xduanju',
        contentId: 'd1',
        episodeId: 'ep1',
        title: 'Clip 1',
      ),
    );

    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(repo.saved, hasLength(1));
    final row = repo.saved.single;
    expect(row.contentId, startsWith('video_xduanju_ep1_'));
    expect(row.downloadPath, 'content://media/external/downloads/555');
    expect(row.fileSize, 987654);
    expect(refreshed, 1);
    expect(notif.completedContentId, isNull);
  });

  test(
    'unknown totalBytes posts MB progress, known totalBytes posts real %',
    () async {
      final repo = _FakeUserDataRepo();
      final notif = _FakeNotificationService();
      fakePlatform.statuses['vid_mb'] = {
        'status': 'running',
        'bytesDownloaded': 3 * 1024 * 1024,
        'totalBytes': -1,
      };

      final coordinator = VideoDownloadCoordinator(
        userDataRepository: repo,
        notificationService: notif,
        getCustomRootPath: () async => null,
        pollInterval: const Duration(milliseconds: 1),
      );
      coordinator.trackProgressive(
        downloadId: 'vid_mb',
        fileName: 'a.mp4',
        displayTitle: 'A',
      );

      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(notif.progressCalls, isNotEmpty);
      // No fake bare-0% updates: every 0-progress call carries honest MB text.
      for (final c in notif.progressCalls) {
        expect(c.contentId, 'video_vid_mb');
        if (c.progress == 0) {
          expect(c.mbDownloaded, isNotNull);
          expect(c.activityText, contains('MB'));
        }
      }

      // Total revealed mid-run: real % posts from then on.
      notif.progressCalls.clear();
      fakePlatform.statuses['vid_mb'] = {
        'status': 'running',
        'bytesDownloaded': 50,
        'totalBytes': 100,
      };
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(notif.progressCalls.any((c) => c.progress == 50), isTrue);

      // Finish cleanly so no poller leaks into other tests.
      fakePlatform.statuses['vid_mb'] = {
        'status': 'successful',
        'bytesDownloaded': 100,
        'totalBytes': 100,
        'localUri': 'file:///dl/a.mp4',
      };
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(notif.completedContentId, startsWith('video_open|'));
    },
  );

  test(
    'completion cancels video_<id> progress card before video_open card',
    () async {
      final repo = _FakeUserDataRepo();
      final notif = _FakeNotificationService();
      fakePlatform.statuses['vid_done'] = {
        'status': 'successful',
        'bytesDownloaded': 10,
        'totalBytes': 10,
        'localUri': 'file:///dl/b.mp4',
      };

      final coordinator = VideoDownloadCoordinator(
        userDataRepository: repo,
        notificationService: notif,
        getCustomRootPath: () async => null,
        pollInterval: const Duration(milliseconds: 1),
      );
      coordinator.trackProgressive(
        downloadId: 'vid_done',
        fileName: 'b.mp4',
        displayTitle: 'B',
      );

      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(notif.completedContentId, startsWith('video_open|'));
      expect(notif.completedIsVideo, isTrue);
      expect(notif.cancelledContentIds, contains('video_vid_done'));
      // Cancel lands before the completion card: no duplicate ONGOING card.
      expect(
        notif.orderedEvents.indexOf('cancel:video_vid_done'),
        lessThan(notif.orderedEvents.indexOf(notif.orderedEvents.last)),
      );
      expect(notif.orderedEvents.last, startsWith('completed:video_open|'));
    },
  );

  test('null status cleans up the progress notification', () async {
    final repo = _FakeUserDataRepo();
    final notif = _FakeNotificationService();

    final coordinator = VideoDownloadCoordinator(
      userDataRepository: repo,
      notificationService: notif,
      getCustomRootPath: () async => null,
      pollInterval: const Duration(milliseconds: 1),
    );
    coordinator.trackProgressive(
      downloadId: 'vid_gone',
      fileName: 'c.mp4',
      displayTitle: 'C',
    );

    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(notif.completedContentId, isNull);
    expect(notif.cancelledContentIds, contains('video_vid_gone'));
  });

  test('status exception cleans up the progress notification', () async {
    final repo = _FakeUserDataRepo();
    final notif = _FakeNotificationService();
    fakePlatform.throwOnStatus = true;

    final coordinator = VideoDownloadCoordinator(
      userDataRepository: repo,
      notificationService: notif,
      getCustomRootPath: () async => null,
      pollInterval: const Duration(milliseconds: 1),
    );
    coordinator.trackProgressive(
      downloadId: 'vid_boom',
      fileName: 'd.mp4',
      displayTitle: 'D',
    );

    await Future<void>.delayed(const Duration(milliseconds: 30));
    fakePlatform.throwOnStatus = false;
    expect(notif.completedContentId, isNull);
    expect(notif.cancelledContentIds, contains('video_vid_boom'));
  });

  test(
    'route pop before first poll still persists HLS completion exactly once',
    () async {
      // Simulates an immediate route pop during `await service.start(...)`:
      // `trackHls` was registered before the pop, but nobody ever subscribes
      // to `watch(id)`. The coordinator-owned poller must still persist.
      final repo = _FakeUserDataRepo();
      fakePlatform.statuses['hls_popped'] = {
        'status': 'running',
        'bytesDownloaded': 10,
        'totalBytes': 100,
        'localUri': null,
      };

      final coordinator = VideoDownloadCoordinator(
        userDataRepository: repo,
        getCustomRootPath: () async => null,
        pollInterval: const Duration(milliseconds: 1),
      );
      coordinator.trackHls(
        downloadId: 'hls_popped',
        fileName: 'popped.mp4',
        displayTitle: 'Popped',
      );

      fakePlatform.statuses['hls_popped'] = {
        'status': 'successful',
        'bytesDownloaded': 100,
        'totalBytes': 100,
        'localUri': 'file:///dl/popped.mp4',
      };
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(repo.saved, hasLength(1));
      expect(repo.saved.single.downloadPath, 'file:///dl/popped.mp4');
    },
  );

  test(
    'duplicate trackHls for the same id polls once and saves once',
    () async {
      final repo = _FakeUserDataRepo();
      fakePlatform.statuses['hls_dup'] = {
        'status': 'successful',
        'bytesDownloaded': 50,
        'totalBytes': 50,
        'localUri': 'file:///dl/dup.mp4',
      };

      final coordinator = VideoDownloadCoordinator(
        userDataRepository: repo,
        getCustomRootPath: () async => null,
        pollInterval: const Duration(milliseconds: 1),
      );
      coordinator.trackHls(
        downloadId: 'hls_dup',
        fileName: 'dup.mp4',
        displayTitle: 'Dup',
      );
      coordinator.trackHls(
        downloadId: 'hls_dup',
        fileName: 'dup.mp4',
        displayTitle: 'Dup',
      );

      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(repo.saved, hasLength(1));
    },
  );

  test(
    'watch subscribed after trackHls receives the terminal update',
    () async {
      // `trackHls` is registered first, `watch(id)` right after (broadcast,
      // non-replaying): the UI observes the terminal event and the row is
      // persisted exactly once.
      final repo = _FakeUserDataRepo();
      fakePlatform.statuses['hls_watch'] = {
        'status': 'running',
        'bytesDownloaded': 10,
        'totalBytes': 60,
        'localUri': null,
      };

      final coordinator = VideoDownloadCoordinator(
        userDataRepository: repo,
        getCustomRootPath: () async => null,
        pollInterval: const Duration(milliseconds: 1),
      );
      coordinator.trackHls(
        downloadId: 'hls_watch',
        fileName: 'watch.mp4',
        displayTitle: 'Watch',
      );

      final seen = <VideoDownloadUpdate>[];
      final sub = coordinator.watch('hls_watch').listen(seen.add);
      fakePlatform.statuses['hls_watch'] = {
        'status': 'successful',
        'bytesDownloaded': 60,
        'totalBytes': 60,
        'localUri': 'file:///dl/watch.mp4',
      };
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await sub.cancel();

      expect(seen.map((u) => u.status), contains('successful'));
      expect(repo.saved, hasLength(1));
      expect(repo.saved.single.downloadPath, 'file:///dl/watch.mp4');
    },
  );

  test(
    'activeLocalVideoOrientationMode falls back to auto without DI',
    () async {
      expect(await activeLocalVideoOrientationMode(), 'auto');
    },
  );

  test('openLocalVideoUri forwards non-auto orientationMode', () async {
    final native = _FakeKuronNative();
    final opened = await openLocalVideoUri(
      'content://media/external/downloads/99',
      title: 'Episode 1',
      native: native,
      orientationMode: 'landscape',
    );
    expect(opened, isTrue);
    expect(native.capturedOrientationMode, 'landscape');
  });

  test(
    'startProgressive forwards sourceId and contentId for foldering',
    () async {
      final repo = _FakeUserDataRepo();
      final notif = _FakeNotificationService();
      fakePlatform.statuses['vid_1'] = {
        'status': 'successful',
        'bytesDownloaded': 300 * 1024,
        'totalBytes': 300 * 1024,
        'localUri': 'content://media/external/downloads/777',
      };

      final coordinator = VideoDownloadCoordinator(
        userDataRepository: repo,
        notificationService: notif,
        getCustomRootPath: () async => '/custom/Root',
        pollInterval: const Duration(milliseconds: 1),
      );

      await coordinator.startProgressive(
        url: 'https://cdn.example.com/ep1.mp4',
        fileName: 'ep1.mp4',
        displayTitle: 'Episode 1',
        mimeType: 'video/mp4',
        metadata: const VideoDownloadMetadata(
          sourceId: 'javtiful',
          contentId: '116975',
          episodeId: 'ep1',
          title: 'Episode 1',
        ),
      );

      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(fakePlatform.capturedOutputDir, '/custom/Root');
      expect(fakePlatform.capturedSourceId, 'javtiful');
      expect(fakePlatform.capturedContentId, '116975');
      expect(repo.saved, hasLength(1));
    },
  );

  test('zero-byte completion records no DB row', () async {
    final repo = _FakeUserDataRepo();
    final notif = _FakeNotificationService();
    fakePlatform.statuses['vid_empty'] = {
      'status': 'successful',
      'bytesDownloaded': 0,
      'totalBytes': 0,
      'localUri': 'file:///custom/Root/ep0.mp4',
    };

    final coordinator = VideoDownloadCoordinator(
      userDataRepository: repo,
      notificationService: notif,
      getCustomRootPath: () async => '/custom/Root',
      pollInterval: const Duration(milliseconds: 1),
    );
    coordinator.trackProgressive(
      downloadId: 'vid_empty',
      fileName: 'ep0.mp4',
      displayTitle: 'Episode 0',
    );

    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(repo.saved, isEmpty);
  });

  test(
    'structured file:// completion writes metadata.json video sidecar',
    () async {
      final repo = _FakeUserDataRepo();
      final notif = _FakeNotificationService();
      final root = await Directory.systemTemp.createTemp('video-sidecar-');
      try {
        final videoDir = Directory('${root.path}/nhasix/javtiful/116975/video');
        await videoDir.create(recursive: true);
        final localUri = Uri.file('${videoDir.path}/ep1.mp4').toString();
        fakePlatform.statuses['vid_sidecar'] = {
          'status': 'successful',
          'bytesDownloaded': 300 * 1024,
          'totalBytes': 300 * 1024,
          'localUri': localUri,
        };

        final coordinator = VideoDownloadCoordinator(
          userDataRepository: repo,
          notificationService: notif,
          getCustomRootPath: () async => root.path,
          pollInterval: const Duration(milliseconds: 1),
        );
        coordinator.trackProgressive(
          downloadId: 'vid_sidecar',
          fileName: 'ep1.mp4',
          displayTitle: 'Episode 1',
          metadata: const VideoDownloadMetadata(
            sourceId: 'javtiful',
            contentId: '116975',
            title: 'Episode 1',
            coverUrl: 'https://cdn.example.com/cover.jpg',
            url: 'https://video.example.com/watch/116975',
          ),
        );

        await Future<void>.delayed(const Duration(milliseconds: 30));

        expect(repo.saved, hasLength(1));
        final sidecar = File(
          '${root.path}/nhasix/javtiful/116975/metadata.json',
        );
        expect(await sidecar.exists(), isTrue);
        final doc =
            jsonDecode(await sidecar.readAsString()) as Map<String, dynamic>;
        expect(doc['schemaVersion'], '2.1');
        expect(doc['source'], 'javtiful');
        expect(doc['content_id'], '116975');
        expect(doc['title'], 'Episode 1');
        expect(doc['url'], 'https://video.example.com/watch/116975');
        expect(doc['cover_url'], 'https://cdn.example.com/cover.jpg');
        expect(doc['files'], ['ep1.mp4']);
        expect(doc['media_kind'], 'video');
        expect(doc['local_uri'], localUri);
        expect(doc['file_name'], 'ep1.mp4');
        expect(doc['file_size'], 300 * 1024);
        expect(doc['download_date'], isNotEmpty);
      } finally {
        await root.delete(recursive: true);
      }
    },
  );

  test('flat file:// and content:// completions write no sidecar', () async {
    final repo = _FakeUserDataRepo();
    final notif = _FakeNotificationService();
    final root = await Directory.systemTemp.createTemp('video-nosidecar-');
    try {
      fakePlatform.statuses['vid_flat'] = {
        'status': 'successful',
        'bytesDownloaded': 300 * 1024,
        'totalBytes': 300 * 1024,
        'localUri': Uri.file('${root.path}/ep-flat.mp4').toString(),
      };
      fakePlatform.statuses['vid_media'] = {
        'status': 'successful',
        'bytesDownloaded': 300 * 1024,
        'totalBytes': 300 * 1024,
        'localUri': 'content://media/external/downloads/778',
      };

      final coordinator = VideoDownloadCoordinator(
        userDataRepository: repo,
        notificationService: notif,
        getCustomRootPath: () async => root.path,
        pollInterval: const Duration(milliseconds: 1),
      );
      coordinator.trackProgressive(
        downloadId: 'vid_flat',
        fileName: 'ep-flat.mp4',
        displayTitle: 'Flat',
      );
      coordinator.trackProgressive(
        downloadId: 'vid_media',
        fileName: 'ep-media.mp4',
        displayTitle: 'Media',
      );

      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(repo.saved, hasLength(2));
      expect(await File('${root.path}/metadata.json').exists(), isFalse);
    } finally {
      await root.delete(recursive: true);
    }
  });

  test('tick exhaustion cleans up the progress notification', () async {
    final repo = _FakeUserDataRepo();
    final notif = _FakeNotificationService();
    fakePlatform.statuses['vid_stuck'] = {
      'status': 'running',
      'bytesDownloaded': 0,
      'totalBytes': -1,
    };

    final coordinator = VideoDownloadCoordinator(
      userDataRepository: repo,
      notificationService: notif,
      getCustomRootPath: () async => null,
      pollInterval: const Duration(milliseconds: 1),
      maxPollTicks: 3,
    );
    coordinator.trackProgressive(
      downloadId: 'vid_stuck',
      fileName: 'e.mp4',
      displayTitle: 'E',
    );

    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(notif.completedContentId, isNull);
    expect(notif.cancelledContentIds, contains('video_vid_stuck'));
  });

  test('hung status call times out instead of polling forever', () async {
    final notif = _FakeNotificationService();
    fakePlatform.statusDelay = const Duration(milliseconds: 300);
    fakePlatform.delayEveryCall = true;
    fakePlatform.statuses['vid_hang'] = {
      'status': 'running',
      'bytesDownloaded': 10,
      'totalBytes': 100,
    };

    final coordinator = VideoDownloadCoordinator(
      userDataRepository: _FakeUserDataRepo(),
      notificationService: notif,
      getCustomRootPath: () async => null,
      pollInterval: const Duration(milliseconds: 1),
      statusTimeout: const Duration(milliseconds: 30),
    );
    final events = <VideoDownloadUpdate>[];
    final sub = coordinator.watch('vid_hang').listen(events.add);
    coordinator.trackProgressive(
      downloadId: 'vid_hang',
      fileName: 'e.mp4',
      displayTitle: 'E',
    );

    await Future<void>.delayed(const Duration(milliseconds: 180));
    await sub.cancel();

    expect(events.any((e) => e.status == 'failed'), isTrue);
    expect(notif.cancelledContentIds, contains('video_vid_hang'));
  });

  test(
    'HLS poll exhaustion surfaces HLS_TIMEOUT instead of dropping silently',
    () async {
      fakePlatform.statuses['hls_stuck'] = {
        'status': 'running',
        'bytesDownloaded': 10,
        'totalBytes': 100,
      };

      final coordinator = VideoDownloadCoordinator(
        userDataRepository: _FakeUserDataRepo(),
        getCustomRootPath: () async => null,
        pollInterval: const Duration(milliseconds: 1),
        maxPollTicks: 3,
      );
      final events = <VideoDownloadUpdate>[];
      final sub = coordinator.watch('hls_stuck').listen(events.add);
      coordinator.trackHls(
        downloadId: 'hls_stuck',
        fileName: 'c.mp4',
        displayTitle: 'C',
      );

      await Future<void>.delayed(const Duration(milliseconds: 150));
      await sub.cancel();

      expect(
        events.any((e) => e.errorCode == 'HLS_TIMEOUT'),
        isTrue,
        reason: 'exhausted HLS polling must emit an explicit terminal update',
      );
    },
  );

  test(
    'single transient status timeout does not abandon HLS download',
    () async {
      final repo = _FakeUserDataRepo();
      fakePlatform.statusDelay = const Duration(milliseconds: 200);
      fakePlatform.hangNextStatusCalls = 1;
      fakePlatform.statuses['hls_flaky'] = {
        'status': 'successful',
        'bytesDownloaded': 111,
        'totalBytes': 111,
        'localUri': 'content://media/external/downloads/111',
      };

      final coordinator = VideoDownloadCoordinator(
        userDataRepository: repo,
        getCustomRootPath: () async => null,
        pollInterval: const Duration(milliseconds: 1),
        statusTimeout: const Duration(milliseconds: 25),
      );
      final events = <VideoDownloadUpdate>[];
      final sub = coordinator.watch('hls_flaky').listen(events.add);
      coordinator.trackHls(
        downloadId: 'hls_flaky',
        fileName: 'c.mp4',
        displayTitle: 'C',
      );

      await Future<void>.delayed(const Duration(milliseconds: 200));
      await sub.cancel();

      expect(repo.saved, hasLength(1));
      expect(events.any((e) => e.errorCode != null), isFalse);
    },
  );

  test(
    'consecutive HLS status timeouts surface HLS_TIMEOUT, not HLS_FAILED',
    () async {
      fakePlatform.statusDelay = const Duration(milliseconds: 200);
      fakePlatform.delayEveryCall = true;
      fakePlatform.statuses['hls_hang'] = {
        'status': 'running',
        'bytesDownloaded': 10,
        'totalBytes': 100,
      };

      final coordinator = VideoDownloadCoordinator(
        userDataRepository: _FakeUserDataRepo(),
        getCustomRootPath: () async => null,
        pollInterval: const Duration(milliseconds: 1),
        statusTimeout: const Duration(milliseconds: 20),
      );
      final events = <VideoDownloadUpdate>[];
      final sub = coordinator.watch('hls_hang').listen(events.add);
      coordinator.trackHls(
        downloadId: 'hls_hang',
        fileName: 'c.mp4',
        displayTitle: 'C',
      );

      await Future<void>.delayed(const Duration(milliseconds: 250));
      await sub.cancel();

      expect(events.any((e) => e.errorCode == 'HLS_TIMEOUT'), isTrue);
      expect(events.any((e) => e.errorCode == 'HLS_FAILED'), isFalse);
    },
  );

  test(
    'final HLS status read runs even when the sleep crossed expiry',
    () async {
      final repo = _FakeUserDataRepo();
      fakePlatform.statuses['hls_late'] = {
        'status': 'running',
        'bytesDownloaded': 10,
        'totalBytes': 100,
      };
      // Calls: 1 immediate running, 2 after first sleep running, 3 = final
      // read after the backoff sleep that crosses the deadline -> successful.
      fakePlatform.succeedOnCall = 3;

      final coordinator = VideoDownloadCoordinator(
        userDataRepository: repo,
        getCustomRootPath: () async => null,
        pollInterval: const Duration(milliseconds: 10),
        maxPollTicks: 2,
      );
      final events = <VideoDownloadUpdate>[];
      final sub = coordinator.watch('hls_late').listen(events.add);
      coordinator.trackHls(
        downloadId: 'hls_late',
        fileName: 'c.mp4',
        displayTitle: 'C',
      );

      await Future<void>.delayed(const Duration(milliseconds: 200));
      await sub.cancel();

      expect(repo.saved, hasLength(1));
      expect(events.any((e) => e.errorCode == 'HLS_TIMEOUT'), isFalse);
    },
  );

  test('HLS timeout branch checks deadline before sleeping/retrying', () async {
    fakePlatform.statusDelay = const Duration(milliseconds: 200);
    fakePlatform.delayEveryCall = true;
    fakePlatform.statuses['hls_deadline'] = {
      'status': 'running',
      'bytesDownloaded': 10,
      'totalBytes': 100,
    };

    final coordinator = VideoDownloadCoordinator(
      userDataRepository: _FakeUserDataRepo(),
      getCustomRootPath: () async => null,
      pollInterval: const Duration(milliseconds: 10),
      maxPollTicks: 2,
      statusTimeout: const Duration(milliseconds: 30),
    );
    final events = <VideoDownloadUpdate>[];
    final sub = coordinator.watch('hls_deadline').listen(events.add);
    coordinator.trackHls(
      downloadId: 'hls_deadline',
      fileName: 'c.mp4',
      displayTitle: 'C',
    );

    await Future<void>.delayed(const Duration(milliseconds: 150));
    await sub.cancel();

    expect(events.any((e) => e.errorCode == 'HLS_TIMEOUT'), isTrue);
    // Deadline (20ms) already crossed when the first read timed out at
    // ~30ms: no extra sleep, no retry read.
    expect(
      fakePlatform.statusCallCount,
      1,
      reason: 'expiry in timeout branch must not sleep or re-read',
    );
  });

  test('HLS timeout retry sleep crossing deadline emits HLS_TIMEOUT without re-reading', () async {
    fakePlatform.statusDelay = const Duration(milliseconds: 200);
    fakePlatform.delayEveryCall = true;
    fakePlatform.statuses['hls_sleep_cross'] = {
      'status': 'running',
      'bytesDownloaded': 10,
      'totalBytes': 100,
    };

    final coordinator = VideoDownloadCoordinator(
      userDataRepository: _FakeUserDataRepo(),
      getCustomRootPath: () async => null,
      pollInterval: const Duration(milliseconds: 20),
      maxPollTicks: 2,
      statusTimeout: const Duration(milliseconds: 30),
    );
    final events = <VideoDownloadUpdate>[];
    final sub = coordinator.watch('hls_sleep_cross').listen(events.add);
    coordinator.trackHls(
      downloadId: 'hls_sleep_cross',
      fileName: 'c.mp4',
      displayTitle: 'C',
    );

    await Future<void>.delayed(const Duration(milliseconds: 180));
    await sub.cancel();

    expect(events.any((e) => e.errorCode == 'HLS_TIMEOUT'), isTrue);
    // Read timed out at ~30ms (deadline 40ms), retry sleep 20ms crossed
    // expiry: emit immediately, never start the retry read.
    expect(fakePlatform.statusCallCount, 1);
  });

  group('AdaptivePollBackoff', () {
    test('backs off 500ms -> 1s -> 2s -> 4s -> 5s cap while unchanged', () {
      final backoff = AdaptivePollBackoff();
      expect(
        backoff.advance(changed: false),
        const Duration(milliseconds: 500),
      );
      expect(backoff.advance(changed: false), const Duration(seconds: 1));
      expect(backoff.advance(changed: false), const Duration(seconds: 2));
      expect(backoff.advance(changed: false), const Duration(seconds: 4));
      expect(backoff.advance(changed: false), const Duration(seconds: 5));
      expect(backoff.advance(changed: false), const Duration(seconds: 5));
    });

    test(
      'progress change resets to base immediately (no lingering slow poll)',
      () {
        final backoff = AdaptivePollBackoff();
        expect(
          backoff.advance(changed: false),
          const Duration(milliseconds: 500),
        );
        expect(backoff.advance(changed: false), const Duration(seconds: 1));
        // Current internal delay is now 2s, but a changed poll must return
        // the base delay for the NEXT wait, not the stale slow one.
        expect(
          backoff.advance(changed: true),
          const Duration(milliseconds: 500),
        );
        expect(
          backoff.advance(changed: false),
          const Duration(milliseconds: 500),
        );
        expect(backoff.advance(changed: false), const Duration(seconds: 1));
      },
    );

    test('custom base/max are honored and clamped', () {
      final backoff = AdaptivePollBackoff(
        base: const Duration(milliseconds: 100),
        maxDelay: const Duration(milliseconds: 250),
      );
      expect(
        backoff.advance(changed: false),
        const Duration(milliseconds: 100),
      );
      expect(
        backoff.advance(changed: false),
        const Duration(milliseconds: 200),
      );
      expect(
        backoff.advance(changed: false),
        const Duration(milliseconds: 250),
      );
      expect(
        backoff.advance(changed: false),
        const Duration(milliseconds: 250),
      );
    });
  });
}
