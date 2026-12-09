import 'package:kuron_core/kuron_core.dart';

bool isHlsStream(String url) =>
    VideoStreamSource.inferKindFromUrl(url) == VideoStreamKind.hls;

bool isHlsVideoSource(VideoStreamSource source) =>
    source.kind == VideoStreamKind.hls || isHlsStream(source.url);

enum HlsCodecFamily { h264, av1, unknown }

typedef HlsVariant = ({
  Uri uri,
  Uri? audioUri,
  HlsCodecFamily codec,
  int? height,
  int? bandwidth,
});

extension HlsVariantSize on HlsVariant {
  int? estimatedBytes(double durationSeconds) {
    final bitrate = bandwidth;
    if (bitrate == null || durationSeconds <= 0) return null;
    final bytes = (bitrate / 8) * durationSeconds;
    return bytes.isFinite && bytes < 0x7FFFFFFFFFFFFFFF ? bytes.ceil() : null;
  }
}

class HlsPlaylistException implements Exception {
  const HlsPlaylistException({this.encrypted = false});

  final bool encrypted;
}

/// Pass the final response URI so relative entries follow playlist redirects.
class HlsMasterPlaylistParser {
  const HlsMasterPlaylistParser();

  List<HlsVariant> parse(String playlist, Uri uri) {
    final lines = _validate(playlist);
    final audioGroups = <String, Map<String, String>>{};
    for (final line in lines.where(
      (line) => line.startsWith('#EXT-X-MEDIA:'),
    )) {
      final attrs = _attributes(line);
      final group = attrs['GROUP-ID'];
      if (attrs['TYPE'] == 'AUDIO' && group != null) {
        if (attrs['DEFAULT'] == 'YES' || !audioGroups.containsKey(group)) {
          audioGroups[group] = attrs;
        }
      }
    }

    final variants = <HlsVariant>[];
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (!line.startsWith('#EXT-X-STREAM-INF:')) continue;
      if (++i >= lines.length || lines[i].startsWith('#')) {
        throw const HlsPlaylistException();
      }
      final attrs = _attributes(line);
      final codecs = attrs['CODECS']?.toLowerCase().split(',') ?? const [];
      final height = int.tryParse(attrs['RESOLUTION']?.split('x').last ?? '');
      final audio = audioGroups[attrs['AUDIO']]?['URI'];
      if (attrs.containsKey('AUDIO') &&
          !audioGroups.containsKey(attrs['AUDIO'])) {
        throw const HlsPlaylistException();
      }
      final av1 = codecs.any((codec) => codec.trim().startsWith('av01'));
      final h264 = codecs.any(
        (codec) => RegExp(r'^avc[13](?:\.|$)').hasMatch(codec.trim()),
      );
      // Master playlists may also advertise audio-only renditions.
      if (height == null &&
          !av1 &&
          !h264 &&
          codecs.isNotEmpty &&
          codecs.every((codec) => codec.trim().startsWith('mp4a'))) {
        continue;
      }
      variants.add((
        uri: _resolve(uri, lines[i]),
        audioUri: audio == null ? null : _resolve(uri, audio),
        codec: av1
            ? HlsCodecFamily.av1
            : h264
            ? HlsCodecFamily.h264
            : HlsCodecFamily.unknown,
        height: height,
        bandwidth:
            _positiveInt(attrs['AVERAGE-BANDWIDTH']) ??
            _positiveInt(attrs['BANDWIDTH']),
      ));
    }
    if (variants.isNotEmpty) return variants.toSet().toList();

    _mediaDuration(lines);
    return [
      (
        uri: uri,
        audioUri: null,
        codec: HlsCodecFamily.unknown,
        height: null,
        bandwidth: null,
      ),
    ];
  }

  double mediaDuration(String playlist) => _mediaDuration(_validate(playlist));

  double _mediaDuration(List<String> lines) {
    if (!lines.contains('#EXT-X-ENDLIST')) throw const HlsPlaylistException();
    var duration = 0.0;
    double? segmentDuration;
    for (final line in lines.skip(1)) {
      if (line.startsWith('#EXTINF:')) {
        final seconds = double.tryParse(line.substring(8).split(',').first);
        if (segmentDuration != null ||
            seconds == null ||
            !seconds.isFinite ||
            seconds < 0) {
          throw const HlsPlaylistException();
        }
        segmentDuration = seconds;
      } else if (!line.startsWith('#')) {
        if (segmentDuration == null) throw const HlsPlaylistException();
        duration += segmentDuration;
        segmentDuration = null;
      }
    }
    if (segmentDuration != null || !duration.isFinite || duration <= 0) {
      throw const HlsPlaylistException();
    }
    return duration;
  }

  List<String> _validate(String playlist) {
    final lines = playlist
        .replaceFirst('\uFEFF', '')
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
    if (lines.firstOrNull != '#EXTM3U') throw const HlsPlaylistException();
    for (final line in lines) {
      final tag = line.split(':').first;
      if (tag == '#EXT-X-SESSION-KEY' ||
          (tag == '#EXT-X-KEY' && _attributes(line)['METHOD'] != 'NONE')) {
        throw const HlsPlaylistException(encrypted: true);
      }
      if (const {
        '#EXT-X-I-FRAMES-ONLY',
        '#EXT-X-SKIP',
        '#EXT-X-PART',
        '#EXT-X-DEFINE',
        '#EXT-X-CONTENT-STEERING',
      }.contains(tag)) {
        throw const HlsPlaylistException();
      }
    }
    return lines;
  }

  Map<String, String> _attributes(String line) => {
    for (final match in _attributePattern.allMatches(
      line.substring(line.indexOf(':') + 1),
    ))
      match[1]!: match[2] ?? match[3]!,
  };

  static final _attributePattern = RegExp(
    r'(?:^|,)\s*([A-Z0-9-]+)=(?:"([^"]*)"|([^,]*))',
  );

  int? _positiveInt(String? value) {
    final parsed = int.tryParse(value ?? '');
    return parsed != null && parsed > 0 ? parsed : null;
  }

  Uri _resolve(Uri base, String href) {
    final relative = Uri.tryParse(href);
    if (href.isEmpty || relative == null || href.contains(r'{$')) {
      throw const HlsPlaylistException();
    }
    final uri = base.resolveUri(relative);
    if (!(uri.isScheme('https') || uri.isScheme('http')) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      throw const HlsPlaylistException();
    }
    return uri;
  }
}
