import 'package:flutter_test/flutter_test.dart';
import 'package:nhasixapp/domain/services/hls_master_playlist_parser.dart';

const media = '''
#EXTM3U
#EXT-X-TARGETDURATION:10
#EXTINF:9.5,
one.ts
#EXTINF:3.25,
two.ts
#EXT-X-ENDLIST
''';

void main() {
  const parser = HlsMasterPlaylistParser();
  final redirected = Uri.parse('https://cdn.example.com/new/master.m3u8');

  test('detects HLS from the URL path despite query and case', () {
    expect(isHlsStream('https://cdn.example.com/VIDEO.M3U8?token=1'), isTrue);
    expect(isHlsStream('https://cdn.example.com/watch?file=x.m3u8'), isFalse);
  });

  test('resolves variants and default audio against the final URL', () {
    final variants = parser.parse('''
#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=1280x720,CODECS="avc1.64001F,mp4a.40.2",AUDIO="group"
video/720.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=400000,RESOLUTION=854x480,CODECS="av01.0.08M.08"
/480.m3u8
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="group",DEFAULT=NO,URI="alt.m3u8"
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="group",DEFAULT=YES,URI="../audio.m3u8"
''', redirected);
    expect(variants.map((v) => v.codec), [
      HlsCodecFamily.h264,
      HlsCodecFamily.av1,
    ]);
    expect(variants.first.height, 720);
    expect(variants.first.uri, redirected.resolve('video/720.m3u8'));
    expect(variants.first.audioUri, redirected.resolve('../audio.m3u8'));
    expect(variants.last.uri, redirected.resolve('/480.m3u8'));
    expect(variants.first.estimatedBytes(parser.mediaDuration(media)), 1275000);
  });

  test('retains a direct media playlist as one rendition', () {
    final variant = parser.parse(media, redirected).single;
    expect(variant.uri, redirected);
    expect(variant.codec, HlsCodecFamily.unknown);
    expect(variant.estimatedBytes(parser.mediaDuration(media)), isNull);
  });

  test('rejects encryption on either playlist and rejects live media', () {
    for (final tag in [
      '#EXT-X-KEY:METHOD=SAMPLE-AES,URI="skd://key"',
      '#EXT-X-SESSION-KEY:METHOD=AES-128,URI="key"',
    ]) {
      expect(
        () => parser.parse(
          media.replaceFirst('#EXTINF', '$tag\n#EXTINF'),
          redirected,
        ),
        throwsA(
          isA<HlsPlaylistException>().having(
            (e) => e.encrypted,
            'encrypted',
            true,
          ),
        ),
      );
    }
    expect(
      () => parser.mediaDuration(media.replaceFirst('#EXT-X-ENDLIST', '')),
      throwsA(isA<HlsPlaylistException>()),
    );
  });
}
