import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:nhasixapp/core/routing/reader_route_extra.dart';

void main() {
  group('reader_route_extra ChapterData videoSources serialization', () {
    test('round-trips videoSources, videoSubtitles, and fallbackPageUrl', () {
      const chapter = ChapterData(
        images: [],
        videoUrls: ['https://audinifer.com/master.m3u8'],
        videoReferer: 'https://lk21layarkaca21.cam/',
        videoSubtitles: ['https://audinifer.com/sub.vtt'],
        fallbackPageUrl: 'https://lk21layarkaca21.cam/eps/sample/',
        videoSources: [
          VideoStreamSource(
            id: 'p6-720',
            label: 'Server 6 - Audinifer',
            url: 'https://audinifer.com/master.m3u8',
            kind: VideoStreamKind.hls,
            mimeType: 'application/x-mpegURL',
            serverId: 'p6',
            serverLabel: 'Server 6 - Audinifer',
            qualityHeight: 720,
            referer: 'https://audinifer.com/',
            subtitles: [
              VideoSubtitleTrack(
                url: 'https://audinifer.com/sub.vtt',
                mimeType: 'text/vtt',
                language: 'id',
                label: 'Indonesian',
              ),
            ],
          ),
        ],
      );

      final extra = buildReaderRouteExtra(chapterData: chapter);
      final restored = readReaderChapterData(extra['chapterData']);

      expect(restored, isNotNull);
      expect(restored!.videoSubtitles, ['https://audinifer.com/sub.vtt']);
      expect(restored.fallbackPageUrl, 'https://lk21layarkaca21.cam/eps/sample/');
      expect(restored.videoSources, hasLength(1));
      expect(restored.videoSources.single.id, 'p6-720');
      expect(restored.videoSources.single.subtitles.single.label, 'Indonesian');
    });

    test('reads legacy route map without videoSources or videoSubtitles', () {
      final restored = readReaderChapterData({
        'images': <String>[],
        'videoUrls': ['https://cdn.example/video.mp4'],
        'videoReferer': 'https://site.example/',
      });

      expect(restored, isNotNull);
      expect(restored!.videoUrls, ['https://cdn.example/video.mp4']);
      expect(restored.videoSources, isEmpty);
      expect(restored.effectiveVideoSources.single.kind, VideoStreamKind.progressive);
    });
  });
}
