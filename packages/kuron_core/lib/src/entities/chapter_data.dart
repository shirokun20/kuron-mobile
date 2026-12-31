import 'package:equatable/equatable.dart';

import 'video_stream_source.dart';

// Data class to hold chapter images and navigation info
class ChapterData extends Equatable {
  const ChapterData({
    required this.images,
    this.videoUrls = const [],
    this.videoSources = const [],
    this.fallbackPageUrl,
    this.rescueFallbackPageUrl,
    this.textPageUrl,
    this.videoIndex,
    this.videoReferer,
    this.videoSubtitles = const [],
    this.prevChapterId,
    this.nextChapterId,
    this.prevChapterTitle,
    this.nextChapterTitle,
  });

  final List<String> images;

  /// Direct video/HLS streams (`.m3u8`, `.mp4`, `.webm`, `.mov`) referenced by
  /// the chapter page. Non-empty ⇒ this is a video chapter: the reader plays the
  /// stream instead of paging images (issue #68).
  final List<String> videoUrls;

  /// Structured stream options (server/quality/headers/subtitles). When non-empty,
  /// [effectiveVideoSources] prefers this over legacy [videoUrls].
  final List<VideoStreamSource> videoSources;

  /// Canonical episode/movie page URL used when native extraction fails or the
  /// user explicitly falls back to the webpage.
  final String? fallbackPageUrl;

  /// Item 328 RCA: recovery-only web page for the native player's
  /// terminal-error branch, derived automatically when playable video
  /// exists. Unlike [fallbackPageUrl] it never adds a user-visible
  /// Web Page entry or changes Copy Link / Open-in-Browser targets;
  /// it is only opened when every native source has failed.
  final String? rescueFallbackPageUrl;

  /// Canonical same-origin chapter URL for explicitly marked text-only
  /// chapters (e.g., prose novels on mixed comic/novel sources). Keeps
  /// [hasVideo] false so text chapters never enter the video player UI.
  final String? textPageUrl;

  /// Where the stream sits in the chapter's own order: how many pages come
  /// before it, counted with the chapter's own image selector.
  ///
  /// A gallery can carry a video between its photos (cosplaytele: "110 photos
  /// and 1 video", the embed above every photo) and a video-only chapter has
  /// no position at all — the reader shows the play surface instead of a
  /// pager. Null means "unknown": the reader then falls back to the end of the
  /// chapter, which is where the old behaviour put it.
  final int? videoIndex;

  /// Origin to present as `Referer` when opening [videoUrls].
  ///
  /// Hotlink-protected players reject the request outright without it —
  /// cossora.stream answers `{"error":true,"message":"Unknown Error xD"}` and
  /// validates the host, so this is the source page that framed the player.
  /// Null falls back to a plain Custom Tab, which cannot send the header.
  final String? videoReferer;
  final List<String> videoSubtitles;
  final String? prevChapterId;
  final String? nextChapterId;
  final String? prevChapterTitle;
  final String? nextChapterTitle;

  bool get hasVideo =>
      videoSources.isNotEmpty ||
      videoUrls.isNotEmpty ||
      (fallbackPageUrl?.trim().isNotEmpty ?? false);

  /// True only when the chapter carries no images and no playable video, and
  /// an explicit per-chapter rule verified a text-only chapter URL.
  bool get isTextChapter =>
      images.isEmpty && !hasVideo && (textPageUrl?.trim().isNotEmpty ?? false);

  int get videoCount => effectiveVideoSources.length;

  /// Unified stream list preferring [videoSources] and normalizing legacy
  /// [videoUrls] with chapter-wide [videoReferer] and [videoSubtitles].
  List<VideoStreamSource> get effectiveVideoSources {
    final seenLegacyUrls = <String>{};
    final legacySubs = [
      for (final sub in videoSubtitles)
        if (sub.trim().isNotEmpty && seenLegacyUrls.add(sub.trim()))
          VideoSubtitleTrack(
            url: sub.trim(),
            mimeType: VideoSubtitleTrack.inferSubtitleMimeType(sub.trim()),
          ),
    ];
    if (videoSources.isNotEmpty) {
      if (legacySubs.isEmpty) {
        return List.unmodifiable(videoSources);
      }
      return List.unmodifiable([
        for (final source in videoSources)
          () {
            final owned = {for (final s in source.subtitles) s.url};
            final missing = legacySubs
                .where((s) => !owned.contains(s.url))
                .toList();
            return missing.isEmpty
                ? source
                : source.copyWith(subtitles: [...source.subtitles, ...missing]);
          }(),
      ]);
    }
    if (videoUrls.isNotEmpty) {
      return List.unmodifiable([
        for (var i = 0; i < videoUrls.length; i++)
          if (videoUrls[i].trim().isNotEmpty)
            VideoStreamSource(
              id: 'legacy-$i',
              label: 'Server ${i + 1}',
              url: videoUrls[i].trim(),
              kind: VideoStreamSource.inferKindFromUrl(videoUrls[i].trim()),
              referer: videoReferer,
              subtitles: legacySubs,
            ),
      ]);
    }
    final fallback = fallbackPageUrl?.trim() ?? '';
    if (fallback.isNotEmpty) {
      return List.unmodifiable([
        VideoStreamSource(
          id: 'fallback-page',
          label: 'Web Page',
          url: fallback,
          kind: VideoStreamKind.page,
          referer: videoReferer ?? fallback,
          subtitles: legacySubs,
        ),
      ]);
    }
    return const [];
  }

  @override
  List<Object?> get props => [
    images,
    videoUrls,
    videoSources,
    fallbackPageUrl,
    rescueFallbackPageUrl,
    textPageUrl,
    videoIndex,
    videoReferer,
    videoSubtitles,
    prevChapterId,
    nextChapterId,
    prevChapterTitle,
    nextChapterTitle,
  ];
}
