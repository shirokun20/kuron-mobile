import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/utils/offline_content_manager.dart';
import 'package:nhasixapp/domain/repositories/user_data_repository.dart';

class _MockUserDataRepository extends Mock implements UserDataRepository {}

OfflineContentManager _manager() =>
    OfflineContentManager(userDataRepository: _MockUserDataRepository());

void main() {
  group('OfflineContentManager.isVideoDownloadPath', () {
    test('detects video files, content URIs, and query suffixes', () {
      expect(OfflineContentManager.isVideoDownloadPath('/dl/a.mp4'), isTrue);
      expect(
        OfflineContentManager.isVideoDownloadPath('/dl/a.mkv?tok=1'),
        isTrue,
      );
      expect(
        OfflineContentManager.isVideoDownloadPath('content://media/1'),
        isTrue,
      );
      expect(OfflineContentManager.isVideoDownloadPath('/dl/images'), isFalse);
      expect(OfflineContentManager.isVideoDownloadPath(null), isFalse);
      expect(OfflineContentManager.isVideoDownloadPath(''), isFalse);
    });
  });

  group('getOfflineVideoThumbnailPath', () {
    late Directory tmp;
    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('offline_video_thumb');
    });
    tearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });

    test('finds sibling stem thumbnail next to a flat video file', () async {
      final video = File('${tmp.path}/clip.mp4');
      await video.writeAsBytes([0]);
      final thumb = File('${tmp.path}/clip.jpg');
      await thumb.writeAsBytes([1]);

      final manager = _manager();
      final found = await manager.getOfflineVideoThumbnailPath(
        'video_1',
        downloadPath: video.path,
      );
      expect(found, thumb.path);
    });

    test('finds cover in structured entity dir (video/ subfolder)', () async {
      final videoDir = Directory('${tmp.path}/video')..createSync();
      await File('${videoDir.path}/ep1.webm').writeAsBytes([0]);
      final cover = File('${tmp.path}/cover.png');
      await cover.writeAsBytes([1]);

      final manager = _manager();
      final found = await manager.getOfflineVideoThumbnailPath(
        'ep1',
        downloadPath: tmp.path,
      );
      expect(found, cover.path);
    });

    test(
      'rejects cover escaping the entity root via symlinked images/',
      () async {
        final entity = Directory('${tmp.path}/entity')..createSync();
        final videoDir = Directory('${entity.path}/video')..createSync();
        await File('${videoDir.path}/ep1.mp4').writeAsBytes([0]);
        final outside = Directory('${tmp.path}/outside')..createSync();
        await File('${outside.path}/cover.jpg').writeAsBytes([1]);
        await Link('${entity.path}/images').create(outside.path);

        final manager = _manager();
        final found = await manager.getOfflineVideoThumbnailPath(
          'ep1',
          downloadPath: entity.path,
        );
        expect(found, isNull);
      },
    );

    test('symlinked entity root still resolves its own cover', () async {
      final real = Directory('${tmp.path}/real')..createSync();
      final videoDir = Directory('${real.path}/video')..createSync();
      await File('${videoDir.path}/ep1.mp4').writeAsBytes([0]);
      final cover = File('${real.path}/cover.jpg');
      await cover.writeAsBytes([1]);
      final link = Link('${tmp.path}/link');
      await link.create(real.path);

      final manager = _manager();
      final found = await manager.getOfflineVideoThumbnailPath(
        'ep1',
        downloadPath: link.path,
      );
      expect(found, isNotNull);
      expect(await File(found!).readAsBytes(), [1]);
    });

    test('returns null when no thumbnail candidate exists', () async {
      final video = File('${tmp.path}/bare.mp4');
      await video.writeAsBytes([0]);

      final manager = _manager();
      final found = await manager.getOfflineVideoThumbnailPath(
        'video_2',
        downloadPath: video.path,
      );
      expect(found, isNull);
    });
  });
}
