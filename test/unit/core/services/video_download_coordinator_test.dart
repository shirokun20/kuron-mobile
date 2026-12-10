import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_native/kuron_native_platform_interface.dart';
import 'package:nhasixapp/core/services/notification_service.dart';
import 'package:nhasixapp/core/services/video_download_coordinator.dart';
import 'package:nhasixapp/domain/entities/download_status.dart';
import 'package:nhasixapp/domain/repositories/user_data_repository.dart';

class _FakeKuronNativePlatform extends KuronNativePlatform {
  String? capturedOutputDir;
  final Map<String, Map<String, dynamic>> statuses = {};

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
  }) async {
    capturedOutputDir = outputDir;
    return 'vid_1';
  }

  @override
  Future<Map<String, dynamic>?> getDownloadStatus(String downloadId) async {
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

class _FakeNotificationService extends Fake implements NotificationService {
  String? startedContentId;
  String? completedContentId;
  String? completedPath;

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
  Future<void> showDownloadCompleted({
    required String contentId,
    required String title,
    String? downloadPath,
    String? sourceId,
  }) async {
    completedContentId = contentId;
    completedPath = downloadPath;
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
    expect(payload, 'video_open|content://media/external/downloads/99|Episode 1   HD');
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
}
