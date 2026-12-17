import 'package:equatable/equatable.dart';

/// Delivery format for a playable chapter video source.
enum VideoStreamKind {
  hls,
  dash,
  progressive,
  page,
  external;

  static VideoStreamKind fromWire(Object? raw) {
    final normalized = raw?.toString().trim().toLowerCase() ?? '';
    for (final value in VideoStreamKind.values) {
      if (value.name == normalized) return value;
    }
    return VideoStreamKind.page;
  }
}

/// Subtitle/caption track paired with a [VideoStreamSource].
class VideoSubtitleTrack extends Equatable {
  const VideoSubtitleTrack({
    required this.url,
    this.mimeType,
    this.language,
    this.label,
    this.headers = const {},
  });

  final String url;
  final String? mimeType;
  final String? language;
  final String? label;
  final Map<String, String> headers;

  Map<String, dynamic> toMap() => <String, dynamic>{
    'url': url,
    if (mimeType != null) 'mimeType': mimeType,
    if (language != null) 'language': language,
    if (label != null) 'label': label,
    if (headers.isNotEmpty) 'headers': Map<String, String>.from(headers),
  };

  static VideoSubtitleTrack? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final url = raw['url']?.toString().trim() ?? '';
    if (url.isEmpty) return null;
    return VideoSubtitleTrack(
      url: url,
      mimeType: _nonEmptyString(raw['mimeType']) ?? inferSubtitleMimeType(url),
      language: _nonEmptyString(raw['language']),
      label: _nonEmptyString(raw['label']),
      headers: _stringMap(raw['headers']),
    );
  }

  static String? inferSubtitleMimeType(String url) {
    final path = Uri.tryParse(url)?.path.toLowerCase() ?? url.toLowerCase();
    if (path.endsWith('.vtt')) return 'text/vtt';
    if (path.endsWith('.srt')) return 'application/x-subrip';
    if (path.endsWith('.ass') || path.endsWith('.ssa')) return 'text/x-ssa';
    return null;
  }

  @override
  List<Object?> get props => [url, mimeType, language, label, headers];
}

/// Structured playable stream option for a video chapter.
class VideoStreamSource extends Equatable {
  const VideoStreamSource({
    required this.id,
    required this.label,
    required this.url,
    required this.kind,
    this.mimeType,
    this.serverId,
    this.serverLabel,
    this.qualityHeight,
    this.referer,
    this.headers = const {},
    this.subtitles = const [],
    this.expiresAt,
    this.cdnFallbackHosts = const [],
  });

  final String id;
  final String label;
  final String url;
  final VideoStreamKind kind;
  final String? mimeType;
  final String? serverId;
  final String? serverLabel;
  final int? qualityHeight;
  final String? referer;
  final Map<String, String> headers;
  final List<VideoSubtitleTrack> subtitles;
  final DateTime? expiresAt;

  /// Iwara multi-CDN fallback nodes for this stream (`api.images.cdnFallbackHosts`).
  /// Empty means the platform default (`mikoto`/`hime`) applies.
  final List<String> cdnFallbackHosts;

  bool get isNativePlayable =>
      kind == VideoStreamKind.hls ||
      kind == VideoStreamKind.dash ||
      kind == VideoStreamKind.progressive;

  VideoStreamSource copyWith({
    String? id,
    String? label,
    String? url,
    VideoStreamKind? kind,
    String? mimeType,
    String? serverId,
    String? serverLabel,
    int? qualityHeight,
    String? referer,
    Map<String, String>? headers,
    List<VideoSubtitleTrack>? subtitles,
    DateTime? expiresAt,
    List<String>? cdnFallbackHosts,
  }) {
    return VideoStreamSource(
      id: id ?? this.id,
      label: label ?? this.label,
      url: url ?? this.url,
      kind: kind ?? this.kind,
      mimeType: mimeType ?? this.mimeType,
      serverId: serverId ?? this.serverId,
      serverLabel: serverLabel ?? this.serverLabel,
      qualityHeight: qualityHeight ?? this.qualityHeight,
      referer: referer ?? this.referer,
      headers: headers ?? this.headers,
      subtitles: subtitles ?? this.subtitles,
      expiresAt: expiresAt ?? this.expiresAt,
      cdnFallbackHosts: cdnFallbackHosts ?? this.cdnFallbackHosts,
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
    'id': id,
    'label': label,
    'url': url,
    'kind': kind.name,
    if (mimeType != null) 'mimeType': mimeType,
    if (serverId != null) 'serverId': serverId,
    if (serverLabel != null) 'serverLabel': serverLabel,
    if (qualityHeight != null) 'qualityHeight': qualityHeight,
    if (referer != null) 'referer': referer,
    if (headers.isNotEmpty) 'headers': Map<String, String>.from(headers),
    if (subtitles.isNotEmpty)
      'subtitles': subtitles.map((e) => e.toMap()).toList(growable: false),
    if (expiresAt != null) 'expiresAt': expiresAt!.toUtc().toIso8601String(),
    if (cdnFallbackHosts.isNotEmpty)
      'cdnFallbackHosts': List<String>.unmodifiable(cdnFallbackHosts),
  };

  static VideoStreamSource? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final url = raw['url']?.toString().trim() ?? '';
    if (url.isEmpty) return null;
    final id = _nonEmptyString(raw['id']) ?? url;
    final label = _nonEmptyString(raw['label']) ?? 'Server';
    final kind = raw.containsKey('kind')
        ? VideoStreamKind.fromWire(raw['kind'])
        : inferKindFromUrl(url);
    final rawSubs = raw['subtitles'];
    final subtitles = <VideoSubtitleTrack>[];
    if (rawSubs is List) {
      for (final item in rawSubs) {
        final track = VideoSubtitleTrack.fromMap(item);
        if (track != null) subtitles.add(track);
      }
    }
    return VideoStreamSource(
      id: id,
      label: label,
      url: url,
      kind: kind,
      mimeType: _nonEmptyString(raw['mimeType']),
      serverId: _nonEmptyString(raw['serverId']),
      serverLabel: _nonEmptyString(raw['serverLabel']),
      qualityHeight: _readInt(raw['qualityHeight']),
      referer: _nonEmptyString(raw['referer']),
      headers: _stringMap(raw['headers']),
      subtitles: List.unmodifiable(subtitles),
      expiresAt: _readDateTime(raw['expiresAt']),
      cdnFallbackHosts: _stringList(raw['cdnFallbackHosts']),
    );
  }

  static VideoStreamKind inferKindFromUrl(String url) {
    final trimmed = url.trim().toLowerCase();
    if (trimmed.startsWith('magnet:')) return VideoStreamKind.external;
    var path = Uri.tryParse(trimmed)?.path ?? trimmed;
    while (path.endsWith('/') && path.length > 1) {
      path = path.substring(0, path.length - 1);
    }
    if (path.endsWith('.m3u8')) return VideoStreamKind.hls;
    if (path.endsWith('.mpd')) return VideoStreamKind.dash;
    for (final ext in const ['.mp4', '.webm', '.mov', '.m4v', '.mkv']) {
      if (path.endsWith(ext)) return VideoStreamKind.progressive;
    }
    return VideoStreamKind.page;
  }

  @override
  List<Object?> get props => [
    id,
    label,
    url,
    kind,
    mimeType,
    serverId,
    serverLabel,
    qualityHeight,
    referer,
    headers,
    subtitles,
    expiresAt,
    cdnFallbackHosts,
  ];
}

String? _nonEmptyString(Object? value) {
  if (value == null) return null;
  final s = value.toString().trim();
  return s.isEmpty ? null : s;
}

int? _readInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim());
  return null;
}

DateTime? _readDateTime(Object? value) {
  if (value is DateTime) return value;
  if (value is String && value.trim().isNotEmpty) {
    return DateTime.tryParse(value.trim());
  }
  return null;
}

List<String> _stringList(Object? value) {
  if (value is! List) return const [];
  final result = <String>[];
  for (final item in value) {
    final s = item?.toString().trim() ?? '';
    if (s.isNotEmpty && !result.contains(s)) result.add(s);
  }
  return List.unmodifiable(result);
}

Map<String, String> _stringMap(Object? value) {
  if (value is! Map) return const {};
  final result = <String, String>{};
  for (final entry in value.entries) {
    final k = entry.key?.toString().trim() ?? '';
    final v = entry.value?.toString() ?? '';
    if (k.isNotEmpty && v.isNotEmpty) {
      result[k] = v;
    }
  }
  return Map.unmodifiable(result);
}
