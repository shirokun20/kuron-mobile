// Pure mapping of REST creator-archive attachments (Kemono/Coomer style)
// into reader media: video streams vs. plain images.
//
// A post carries a `file` object (`{name, path}`, or `{}` when empty) plus
// an `attachments` array of the same shape. Video entries (mp4/webm/mov,
// HLS/DASH manifests, …) become [VideoStreamSource]s; image entries stay
// plain image URLs. Everything else (archives, psd, …) is dropped.
//
// No network, no config: callers resolve `path` against the media base first
// and pass absolute URLs in.
library;

import 'package:kuron_core/kuron_core.dart';

/// Single named media entry of a post: the `file` object or one attachment.
class RestAttachmentEntry {
  const RestAttachmentEntry({required this.name, required this.url});

  /// Original file name (`Untitled-1.png`, `593089088.mp4`, …).
  final String name;

  /// Absolute URL resolved against the media base.
  final String url;
}

/// Reader media split: playable streams plus plain image URLs.
class RestAttachmentMedia {
  const RestAttachmentMedia({required this.images, required this.videos});

  final List<String> images;
  final List<VideoStreamSource> videos;
}

const List<String> _imageExtensions = <String>[
  '.jpg',
  '.jpeg',
  '.png',
  '.gif',
  '.webp',
  '.avif',
  '.bmp',
  '.svg',
];

/// True when [url] points at a natively playable stream (progressive file,
// HLS/DASH manifest). Query strings and fragments are ignored.
bool isRestAttachmentVideo(String url) {
  final kind = VideoStreamSource.inferKindFromUrl(url);
  return kind == VideoStreamKind.hls ||
      kind == VideoStreamKind.dash ||
      kind == VideoStreamKind.progressive;
}

/// True when [url] has a known image extension.
bool isRestAttachmentImage(String url) {
  final path = (Uri.tryParse(url.trim().toLowerCase())?.path ?? url.trim());
  final clean = path.split('?').first.split('#').first;
  return _imageExtensions.any(clean.endsWith);
}

/// Splits [entries] into video sources and image URLs.
///
/// - Duplicate URLs collapse to their first occurrence (the `file` object
///   often repeats the first attachment).
/// - Blank URLs and non-media files (archives, …) are dropped.
/// - [referer] is stamped on every video source for hotlink-protected CDNs.
RestAttachmentMedia splitRestAttachmentMedia(
  List<RestAttachmentEntry> entries, {
  String? referer,
}) {
  final images = <String>[];
  final videos = <VideoStreamSource>[];
  final seen = <String>{};
  var videoIndex = 0;
  for (final entry in entries) {
    final url = entry.url.trim();
    if (url.isEmpty || !seen.add(url)) continue;
    if (isRestAttachmentVideo(url)) {
      videoIndex += 1;
      final name = entry.name.trim();
      videos.add(
        VideoStreamSource(
          id: url,
          label: name.isNotEmpty ? name : 'Video $videoIndex',
          url: url,
          kind: VideoStreamSource.inferKindFromUrl(url),
          referer: referer,
        ),
      );
    } else if (isRestAttachmentImage(url)) {
      images.add(url);
    }
  }
  return RestAttachmentMedia(
    images: List.unmodifiable(images),
    videos: List.unmodifiable(videos),
  );
}

/// Parses a quality-keyed video URL map (e.g. `{"intro": "...", "240": "...", "480": "..."}`)
/// into sorted [VideoStreamSource]s (highest numeric resolution first).
List<VideoStreamSource> parseRestVideoMap(
  Map<String, dynamic> videoMap, {
  String mediaBase = '',
  List<String> excludeKeys = const <String>[],
  String? referer,
  Map<String, String>? headers,
}) {
  final excluded = excludeKeys
      .map((k) => k.trim().toLowerCase())
      .where((k) => k.isNotEmpty)
      .toSet();
  final baseUri = Uri.tryParse(mediaBase.trim());

  final entries = <({int sortRes, VideoStreamSource source})>[];
  for (final entry in videoMap.entries) {
    final key = entry.key.trim();
    if (key.isEmpty || excluded.contains(key.toLowerCase())) continue;
    final rawUrl = entry.value?.toString().trim() ?? '';
    if (rawUrl.isEmpty) continue;

    final resolvedUrl = (baseUri != null && !rawUrl.contains('://'))
        ? baseUri.resolve(rawUrl).toString()
        : rawUrl;
    if (!isRestAttachmentVideo(resolvedUrl)) continue;

    final numericRes = int.tryParse(key.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;
    final label = RegExp(r'^\d+$').hasMatch(key) ? '${key}p' : key;
    entries.add((
      sortRes: numericRes,
      source: VideoStreamSource(
        id: resolvedUrl,
        label: label,
        url: resolvedUrl,
        kind: VideoStreamSource.inferKindFromUrl(resolvedUrl),
        referer: referer,
        headers: headers ?? const {},
      ),
    ));
  }

  entries.sort((a, b) => b.sortRes.compareTo(a.sortRes));
  return List.unmodifiable(entries.map((e) => e.source));
}
