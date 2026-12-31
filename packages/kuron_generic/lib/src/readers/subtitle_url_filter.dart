import 'package:kuron_core/kuron_core.dart';

/// Dart port of the Kotlin `SubtitleUrlFilter` (Item 154): WebVTT
/// sprite/thumbnail/storyboard sheets are preview art, not dialogue
/// subtitles. Sites attach a `*.vtt` sprite sheet (whose cues contain
/// `thumbnail.jpg#xywh=...`) to every stream; feeding those to Media3
/// makes it render the sheet metadata as caption text on screen.
///
/// Two lanes, mirroring the Kotlin split:
/// - [dropSprites] is the sniff-lane filter (sprite exclusion only):
///   extensionless tracks collected by the Kotlin sniffer survive.
/// - [isDialogueSubtitleUrl] additionally requires a dialogue subtitle
///   extension and is used only by Dart HTML extraction, where a bare
///   extensionless URL is not a trustworthy track.
class SubtitleUrlFilter {
  SubtitleUrlFilter._();

  /// Segment/filename tokens for non-dialogue preview tracks. Boundaries
  /// keep legitimate subtitle paths (`/subs/en.vtt`, `/captions/id.srt`)
  /// and anime titles containing "preview" untouched — only a
  /// `preview.vtt` filename, a sprite/thumbnail/storyboard/poster token,
  /// or an `#xywh=`/`?xywh=` sprite-sheet fragment is rejected.
  /// Verbatim port of `SubtitleUrlFilter.kt`.
  static final RegExp _nonDialogueToken = RegExp(
    r'(?:^|[/_.?&=-])(?:sprites?|thumbnails?|thumb|storyboards?|posters?)(?:[/_.?&=-]|$)'
    r'|(?:^|[/_.?&=-])preview\.vtt(?:\?|$)'
    r'|(?:[#?&])xywh=',
    caseSensitive: false,
  );

  static const Set<String> _dialogueExtensions = {
    '.vtt',
    '.srt',
    '.ass',
    '.ssa',
  };

  /// True when [url] points at a preview sheet rather than a dialogue track.
  static bool isThumbnailSpriteSubtitleUrl(String url) =>
      _nonDialogueToken.hasMatch(url);

  /// Sniff-lane filter: drops sprite/preview tracks, keeps everything else
  /// (including extensionless sniffed tracks), preserving order.
  static List<VideoSubtitleTrack> dropSprites(
    List<VideoSubtitleTrack> tracks,
  ) => [
    for (final track in tracks)
      if (!isThumbnailSpriteSubtitleUrl(track.url)) track,
  ];

  /// HTML-extraction lane gate: not a sprite sheet AND a dialogue subtitle
  /// extension (`.vtt`/`.srt`/`.ass`/`.ssa`, query/fragment stripped,
  /// case-insensitive).
  static bool isDialogueSubtitleUrl(String url) {
    if (isThumbnailSpriteSubtitleUrl(url)) return false;
    final path = (Uri.tryParse(url)?.path ?? url).toLowerCase();
    return _dialogueExtensions.any(path.endsWith);
  }
}
