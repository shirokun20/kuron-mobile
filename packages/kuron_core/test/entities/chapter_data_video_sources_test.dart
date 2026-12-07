import 'package:kuron_core/kuron_core.dart';
import 'package:test/test.dart';

void main() {
  group('VideoStreamSource & ChapterData.effectiveVideoSources', () {
    test('prefers structured videoSources over legacy videoUrls', () {
      const structured = VideoStreamSource(
        id: 'p6-720',
        label: 'Server 6 - Audinifer',
        url: 'https://audinifer.com/master.m3u8',
        kind: VideoStreamKind.hls,
        serverId: 'p6',
        serverLabel: 'Server 6 - Audinifer',
        qualityHeight: 720,
        referer: 'https://audinifer.com/',
        subtitles: [
          VideoSubtitleTrack(
            url: 'https://audinifer.com/sub/en',
            mimeType: 'text/vtt',
            language: 'en',
            label: 'English',
          ),
        ],
      );
      const chapter = ChapterData(
        images: [],
        videoUrls: ['https://legacy.example/video.mp4'],
        videoSources: [structured],
        fallbackPageUrl: 'https://lk21layarkaca21.cam/eps/sample/',
      );

      expect(chapter.effectiveVideoSources, [structured]);
      expect(chapter.hasVideo, isTrue);
      expect(chapter.fallbackPageUrl, 'https://lk21layarkaca21.cam/eps/sample/');
    });

    test('normalizes legacy videoUrls with chapter referer and subtitles', () {
      const chapter = ChapterData(
        images: [],
        videoUrls: [
          'https://cdn.example/stream.m3u8',
          'https://cdn.example/stream.mpd',
          'https://cdn.example/clip.mp4',
          'magnet:?xt=urn:btih:0123456789abcdef',
          'https://site.example/watch',
        ],
        videoReferer: 'https://site.example/',
        videoSubtitles: ['https://cdn.example/sub.vtt'],
      );

      final sources = chapter.effectiveVideoSources;
      expect(sources, hasLength(5));
      expect(sources[0].kind, VideoStreamKind.hls);
      expect(sources[0].referer, 'https://site.example/');
      expect(sources[0].subtitles.single.url, 'https://cdn.example/sub.vtt');
      expect(sources[0].subtitles.single.mimeType, 'text/vtt');
      expect(sources[1].kind, VideoStreamKind.dash);
      expect(sources[2].kind, VideoStreamKind.progressive);
      expect(sources[3].kind, VideoStreamKind.external);
      expect(sources[4].kind, VideoStreamKind.page);
    });

    test('inferKindFromUrl handles trailing slash after extension (KVS get_file)', () {
      expect(
        VideoStreamSource.inferKindFromUrl(
          'https://rule34video.com/get_file/58/abc/4765175_1080p.mp4/?v-acctoken=tok',
        ),
        VideoStreamKind.progressive,
      );
      expect(
        VideoStreamSource.inferKindFromUrl(
          'https://cdn.example/master.m3u8/?token=1',
        ),
        VideoStreamKind.hls,
      );
    });

    test('VideoStreamSource supports toMap/fromMap round-trip safely', () {
      const source = VideoStreamSource(
        id: 'hanime-720p',
        label: '720p',
        url: 'https://hanime.tv/hls/abc/opaque',
        kind: VideoStreamKind.hls,
        mimeType: 'application/x-mpegURL',
        qualityHeight: 720,
        headers: {'User-Agent': 'KuronTest/1.0'},
        subtitles: [
          VideoSubtitleTrack(
            url: 'https://cdn.example/sub.srt',
            mimeType: 'application/x-subrip',
          ),
        ],
      );

      final restored = VideoStreamSource.fromMap(source.toMap());
      expect(restored, source);
    });
  });
}
