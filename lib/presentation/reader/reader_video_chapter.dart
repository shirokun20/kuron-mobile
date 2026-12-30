import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:kuron_core/kuron_core.dart' show ChapterData, VideoStreamSource;
import 'package:kuron_generic/kuron_generic.dart' show IwaraRelay;
import 'package:kuron_native/kuron_native.dart';
import 'package:logger/logger.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/config/source_video_profile_resolver.dart';
import '../../core/constants/design_tokens.dart';
import '../../core/constants/text_style_const.dart';
import '../../core/services/hls_download_service.dart';
import '../../core/services/video_download_coordinator.dart';
import '../../core/services/notification_service.dart';
import '../../core/utils/native_theme_helper.dart';
import '../../core/utils/snackbar_utils.dart';
import '../../domain/services/hls_master_playlist_parser.dart';
import 'hls_video_save.dart';
import 'state/reader_cubit.dart';
import '../cubits/settings/settings_cubit.dart';
import '../../l10n/app_localizations.dart';

/// Issue #68: a chapter whose pages serve `<video>`/HLS instead of `<img>`.
///
/// Decision seam, kept free of Flutter so the branch is unit-testable: the
/// reader swaps the image pager for [ReaderVideoChapter] when and only when
/// the chapter carries stream URLs **and no pages at all**.
///
/// The empty-images half is load-bearing. When a source does not declare
/// `reader.video`, [videoUrls] is still harvested by a regex over the whole
/// chapter HTML, so any embed on the page — an ad, a "watch the adaptation"
/// teaser, a single animated page — tags the chapter as a video chapter.
/// Swapping the pager on that signal threw away every real page, so a
/// 60-page chapter with one stray `<video>` became a play card. A config that
/// declares `reader.video` scopes the harvest instead, but the guard stays
/// either way: real pages always win.
///
/// A chapter with pages **and** a stream keeps its pager and gets
/// [ReaderVideoStrip] below them.
bool isVideoChapter(ChapterData? chapterData) =>
    chapterData != null && chapterData.images.isEmpty && chapterData.hasVideo;

/// Item index the play card occupies in a reader list, or `-1` when the
/// chapter has no stream.
///
/// [videoIndex] is how many pages precede the stream on the site. Null means the
/// parser could not attribute a position, and the card falls back to after the
/// last page — where it used to always be.
///
/// All three reader modes index the same list, so the arithmetic lives here
/// instead of being written out three times: the card is an *item*, not a page,
/// and forgetting the shift below it is what makes a page counter drift.
int readerVideoSlot({
  required int pageCount,
  required bool hasVideoStrip,
  int? videoIndex,
}) => hasVideoStrip ? (videoIndex ?? pageCount) : -1;

/// Map a list item index to the page it shows, skipping the card.
int readerPageIndexFor(int itemIndex, int videoAt) =>
    videoAt >= 0 && itemIndex > videoAt ? itemIndex - 1 : itemIndex;

/// Item index the end-of-chapter navigation occupies.
///
/// Always after the last page, never right after the card: with the card at
/// slot 0 a `videoAt + 1` nav would occupy page 1's own slot.
int readerNavSlot({required int pageCount, required bool hasVideoStrip}) =>
    pageCount + (hasVideoStrip ? 1 : 0);

/// Active BYO Iwara relay template for this context, or null when the relay
/// is disabled, unconfigured, or no [SettingsCubit] is provided (isolated or
/// widget-test contexts stream direct URLs).
String? iwaraRelayTemplateOf(BuildContext context) {
  try {
    return context.read<SettingsCubit>().activeIwaraRelayTemplate;
  } catch (_) {
    return null;
  }
}

/// Active video orientation mode for this context (`auto` when the settings
/// cubit is unavailable, e.g. isolated/widget-test contexts).
String videoOrientationModeOf(BuildContext context) {
  try {
    final state = context.read<SettingsCubit>().state;
    if (state is SettingsLoaded) {
      return state.preferences.videoOrientationMode;
    }
  } catch (_) {
    // Fall through to the native default below.
  }
  return 'auto';
}

/// Play a chapter stream in the app's own player screen.
///
/// ponytail: playback opens the plugin's `VideoPlayerActivity` via
/// `KuronNative.openVideoPlayer` — not a Custom Tab, which cannot send the
/// `Referer` a hotlink-protected host demands, and not an in-app
/// `WebViewWidget`, which would keep a live platform view and a media stack
/// inside the reader for as long as the chapter is open. The user taps,
/// decides to watch, and the reader stays untouched underneath.
/// Open a multi-source chapter playlist in `VideoPlayerActivity` (Media3) with
/// in-player server/quality switching and optional [fallbackPageUrl].
Future<void> openChapterPlaylist(
  BuildContext context, {
  required List<VideoStreamSource> sources,
  int selectedIndex = 0,
  String? fallbackPageUrl,
  String? rescueFallbackPageUrl,
  // Chapter `Referer` for the Web Page fallback hop; when null the native
  // player derives it from the selected source (legacy behavior).
  String? fallbackReferer,
  String? title,
  WebPlayerConfig webPlayer = const WebPlayerConfig(),
  String? iwaraRelayTemplate,
  // Owning source ID (`iwara`/`iwaraai`): scopes the native range transport
  // to Iwara even for non-iwara-host URLs. Null falls back to URL sniffing.
  String? sourceId,
  // Video orientation (`auto`/`portrait`/`landscape`). Null = caller did not
  // resolve a preference; falls back to `auto` (system auto-rotate).
  String? orientationMode,
}) async {
  if (sources.isEmpty && (fallbackPageUrl?.trim().isEmpty ?? true)) return;
  // Opt-in BYO Iwara relay (Item 120): wrap EVERY resolution entry
  // (`360`/`540`/`Source`) for both `iwara` and `iwaraai` AFTER kind and
  // `expiresAt` were inferred upstream. Only the URL is rewritten — ids,
  // kind, headers (per-source `X-Site`), referer and expiry stay untouched,
  // so resolution selection and auth survive the wrap.
  final relay = IwaraRelay.normalizeTemplate(iwaraRelayTemplate);
  final effectiveSources = relay == null
      ? sources
      : [
          for (final s in sources)
            s.copyWith(url: IwaraRelay.wrap(s.url, relay)),
        ];
  final selected = effectiveSources.isNotEmpty
      ? effectiveSources[selectedIndex.clamp(0, effectiveSources.length - 1)]
      : null;
  if (selected != null && isMagnetStream(selected.url)) {
    await openMagnetLink(context, selected.url);
    return;
  }

  final logger = Logger();
  final l10n = AppLocalizations.of(context);
  final hasReferer =
      selected?.referer != null ||
      effectiveSources.any((s) => s.referer != null);

  try {
    await KuronNative.instance.openVideoPlaylist(
      sources: [for (final s in effectiveSources) s.toMap()],
      themeColors: NativeThemeHelper.videoPlayerThemeColors,
      orientationMode: orientationMode ?? videoOrientationModeOf(context),
      selectedSourceId: selected?.id,
      fallbackPageUrl: fallbackPageUrl,
      rescueFallbackPageUrl: rescueFallbackPageUrl,
      title: title,
      sourcesLabel: l10n?.readerVideoSources ?? 'Sources',
      openInBrowserLabel: !hasReferer ? l10n?.openInBrowser : null,
      copyLinkLabel: l10n?.copyLink,
      webSourceStripSelector: webPlayer.sourceStripSelector,
      webSourceHostKeywords: webPlayer.sourceHostKeywords,
      extraAdHosts: webPlayer.extraAdHosts,
      webAllowedHosts: webPlayer.webAllowedHosts,
      fallbackReferer: fallbackReferer,
      webHeaders: webPlayer.webHeaders,
      webBaseHost: webPlayer.webBaseHost,
      webBaseOrigin: webPlayer.webBaseOrigin,
      webRequiresBypass: webPlayer.requiresBypass,
      webBypassUserAgent: webPlayer.bypassUserAgent,
      sourceId: sourceId,
    );
  } catch (e) {
    logger.w('video playlist native player failed, falling back: $e');
    final target = fallbackPageUrl ?? selected?.url;
    if (target != null) {
      final uri = Uri.tryParse(target);
      if (uri != null && await canLaunchUrl(uri)) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      }
    }
  }
}

Future<void> openChapterStream(
  BuildContext context,
  String url, {
  String? title,
  String? referer,
  List<String> subtitles = const [],
  String? orientationMode,
}) async {
  // A magnet link is not playable in-app — hand it to the torrent client
  // instead of the native video player.
  if (isMagnetStream(url)) {
    await openMagnetLink(context, url);
    return;
  }
  final logger = Logger();
  final l10n = AppLocalizations.of(context);
  try {
    await KuronNative.instance.openVideoPlayer(
      url: url,
      referer: referer,
      themeColors: NativeThemeHelper.videoPlayerThemeColors,
      orientationMode: orientationMode ?? videoOrientationModeOf(context),
      title: title,
      // A browser cannot send Referer either, so offering the action for a
      // protected host would reproduce the error this player exists to avoid.
      openInBrowserLabel: referer == null ? l10n?.openInBrowser : null,
      copyLinkLabel: l10n?.copyLink,
      subtitles: subtitles,
    );
  } catch (e) {
    // No native player on this platform — hand the URL to the system browser
    // instead of dead-ending.
    logger.w('video chapter native player failed, falling back: $e');
    final uri = Uri.tryParse(url);
    if (uri != null && await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }
}

/// Whether [url] is a `magnet:?xt=urn:btih:…` link (e.g. sukebei.nyaa.si)
/// for external-torrent handoff instead of in-app playback.
bool isMagnetStream(String url) =>
    url.trim().toLowerCase().startsWith('magnet:');

/// Hand a magnet link to the system's torrent client.
///
/// Shows an error when no app handles `magnet:` (or the launch fails)
/// instead of dead-ending on the tap.
Future<void> openMagnetLink(BuildContext context, String url) async {
  final uri = Uri.tryParse(url.trim());
  if (uri == null) {
    if (context.mounted) {
      CoreSnackbar.showError(context, 'Invalid magnet link');
    }
    return;
  }
  try {
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched && context.mounted) {
      CoreSnackbar.showError(context, 'No torrent app installed');
    }
  } catch (_) {
    if (context.mounted) {
      CoreSnackbar.showError(context, 'No torrent app installed');
    }
  }
}

/// Copy a magnet link to the clipboard with a confirmation.
Future<void> copyMagnetLink(BuildContext context, String url) async {
  await Clipboard.setData(ClipboardData(text: url));
  if (context.mounted) {
    CoreSnackbar.show(context, 'Magnet link copied');
  }
}

/// Whether [url] points to a single progressive video file.
///
/// Iwara signed streams (`https://<cdn>.iwara.tv/view?filename=<id>_Source.mp4`)
/// carry no video extension in the path — the `filename` query param names
/// the file instead, so it counts too.
bool isDirectFileStream(String url) {
  bool hasVideoExtension(String value) {
    var path = value.toLowerCase();
    while (path.endsWith('/') && path.length > 1) {
      path = path.substring(0, path.length - 1);
    }
    return const [
      '.mp4',
      '.webm',
      '.mov',
      '.m4v',
      '.mkv',
    ].any((extension) => path.endsWith(extension));
  }

  final uri = Uri.tryParse(url);
  if (uri == null) return false;
  if (hasVideoExtension(uri.path)) return true;
  // Extensionless `/view` URLs name the file via `?filename=...`.
  if (uri.path.contains('/view')) {
    final filename = uri.queryParameters['filename'] ?? '';
    if (filename.trim().isNotEmpty && hasVideoExtension(filename)) {
      return true;
    }
  }
  return false;
}

bool canSaveVideoSource(VideoStreamSource source) =>
    isHlsVideoSource(source) || isDirectFileStream(source.url);

Future<void> saveVideoSource(
  BuildContext context,
  VideoStreamSource source, {
  required HlsDownloadService hlsDownloads,
  required ValueChanged<VoidCallback> onCancelAvailable,
  String? title,
  String? fallbackReferer,
  VideoDownloadMetadata? metadata,
  NotificationService? notificationService,
  ValueChanged<double?>? onProgress,
  ValueChanged<String?>? onProgressText,
}) {
  final referer = source.referer ?? fallbackReferer;
  if (isHlsVideoSource(source)) {
    return showHlsVideoSave(
      context,
      service: hlsDownloads,
      source: source.copyWith(referer: referer),
      fileName: videoFileName(title: title, url: 'video.mp4'),
      metadata: metadata,
      onProgress: onProgress,
      onCancelAvailable: onCancelAvailable,
    );
  }
  return saveChapterVideo(
    context,
    source.url,
    title: title,
    referer: referer,
    metadata: metadata,
    coordinator: hlsDownloads.coordinator,
    notificationService: notificationService,
    onProgress: onProgress,
    onProgressText: onProgressText,
  );
}

/// Save a chapter's video (structured `nhasix/<source>/<id>/video/` under the
/// custom root, else `Download/Kuron/<fileName>` via MediaStore) with headers,
/// lifecycle-independent progress polling, DB history, and app notifications.
Future<void> saveChapterVideo(
  BuildContext context,
  String url, {
  String? title,
  String? referer,
  VideoDownloadMetadata? metadata,
  VideoDownloadCoordinator? coordinator,
  NotificationService? notificationService,
  KuronNative? native,
  ValueChanged<double?>? onProgress,
  ValueChanged<String?>? onProgressText,
  bool Function()? isMounted,
}) async {
  final l10n = AppLocalizations.of(context);
  final fileName = videoFileName(title: title, url: url);
  final relativePath = 'Download/Kuron/$fileName';
  final rawTitle = title?.trim() ?? '';
  final displayTitle =
      (rawTitle.isNotEmpty && rawTitle.toLowerCase() != 'unknown')
      ? rawTitle
      : fileName;
  final nativeClient = native ?? KuronNative.instance;
  final mountedCheck = isMounted ?? () => context.mounted;
  final log = Logger();
  final activeCoordinator =
      coordinator ??
      VideoDownloadCoordinator(
        native: nativeClient,
        notificationService: notificationService,
      );

  try {
    log.i('saveChapterVideo start: file=$fileName referer=$referer');
    final downloadId = await activeCoordinator.startProgressive(
      url: url,
      fileName: fileName,
      displayTitle: displayTitle,
      mimeType: mimeTypeForFileName(fileName),
      referer: referer,
      metadata:
          metadata ?? VideoDownloadMetadata(title: displayTitle, url: url),
      fallbackNotificationService: notificationService,
    );
    log.i('saveChapterVideo enqueued: downloadId=$downloadId');
    if (context.mounted) {
      CoreSnackbar.show(context, 'Saving to $relativePath');
    }
    if (downloadId == null || downloadId.isEmpty) {
      return;
    }

    await for (final update in activeCoordinator.watch(downloadId)) {
      if (!mountedCheck()) return;
      onProgress?.call(update.progress);
      if (update.progress != null) {
        onProgressText?.call('Saving ${(update.progress! * 100).round()}%');
      } else if (update.bytesDownloaded > 0) {
        final mb = (update.bytesDownloaded / (1024 * 1024)).toStringAsFixed(1);
        onProgressText?.call('Saving $mb MB');
      }

      if (update.status == 'successful') {
        if (context.mounted) {
          CoreSnackbar.show(context, 'Saved to $relativePath');
        }
        return;
      }

      if (update.status == 'failed') {
        final reason = update.reason;
        final baseError = l10n?.downloadFailed ?? 'Download failed';
        final errorMsg = (reason >= 400 && reason < 600)
            ? '$baseError (HTTP $reason)'
            : reason > 0
            ? '$baseError ($reason)'
            : baseError;
        if (context.mounted) {
          CoreSnackbar.showError(context, errorMsg);
        }
        return;
      }
    }
  } catch (e) {
    Logger().w('video chapter download failed: $e');
    if (context.mounted) {
      CoreSnackbar.showError(
        context,
        l10n?.downloadFailed ?? 'Download failed',
      );
    }
  }
}

/// Filename for a saved video: the chapter title when it has one, the URL's own
/// last segment otherwise — never a host's generic `video.mp4`.
String videoFileName({String? title, required String url}) {
  final rawHeading = (title?.trim() ?? '').replaceAll(
    RegExp(r'[\\/:*?"<>|\r\n]'),
    '',
  );
  final heading = rawHeading.toLowerCase() == 'unknown' ? '' : rawHeading;
  final base = heading.isEmpty ? 'video' : heading;
  // Extensionless `/view?filename=<id>_Source.mp4` URLs: derive the extension
  // from `filename`, never from the `.view` path (which would save `.view` files).
  final uri = Uri.tryParse(url);
  final filenameParam = uri?.queryParameters['filename']?.trim() ?? '';
  final extSource = filenameParam.isNotEmpty
      ? filenameParam
      : (uri?.path ?? url);
  // `split('.').last` on an extensionless name returns the name itself —
  // fall back to `mp4` instead of saving `.view` files.
  var extension = 'mp4';
  final dot = extSource.lastIndexOf('.');
  if (dot >= 0) {
    final candidate = extSource
        .substring(dot + 1)
        .toLowerCase()
        .split(RegExp(r'[^a-z0-9]'))
        .first;
    if (candidate.isNotEmpty) extension = candidate;
  }
  // Filesystem-safe on every Android volume: 255 bytes, and these titles are
  // mostly CJK where a character is three bytes. Preserve a trailing
  // ` - <episode>` suffix when truncating so episode numbers stay intact.
  const maxBaseLength = 60;
  String clipped;
  if (base.length <= maxBaseLength) {
    clipped = base;
  } else {
    final sep = base.lastIndexOf(' - ');
    if (sep > 0) {
      final suffix = base.substring(sep);
      if (suffix.length < maxBaseLength - 3) {
        clipped = '${base.substring(0, maxBaseLength - suffix.length)}$suffix';
      } else {
        clipped = base.substring(0, maxBaseLength);
      }
    } else {
      clipped = base.substring(0, maxBaseLength);
    }
  }
  return '$clipped.$extension';
}

String mimeTypeForFileName(String fileName) {
  final extension = fileName.split('.').last.toLowerCase();
  return switch (extension) {
    'webm' => 'video/webm',
    'mov' => 'video/quicktime',
    'mkv' => 'video/x-matroska',
    _ => 'video/mp4',
  };
}

/// Play surface for a video/HLS chapter with no pages at all.
///
/// Playback goes through [openChapterStream], never an in-app web view.
class ReaderVideoChapter extends StatefulWidget {
  const ReaderVideoChapter({
    super.key,
    required this.chapterData,
    required this.cubit,
    this.onPlaySelected,
  });

  final ChapterData chapterData;
  final ReaderCubit cubit;
  final Future<void> Function(int selectedIndex)? onPlaySelected;

  @override
  State<ReaderVideoChapter> createState() => _ReaderVideoChapterState();
}

class _ReaderVideoChapterState extends State<ReaderVideoChapter> {
  int _selected = 0;
  bool _saving = false;
  VoidCallback? _cancelSave;
  double? _saveProgress;
  String? _saveProgressText;

  @override
  void didUpdateWidget(covariant ReaderVideoChapter oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.chapterData != widget.chapterData) {
      _selected = 0;
    }
  }

  Future<void> _handleSave(VideoStreamSource stream) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _saveProgress = null;
      _saveProgressText = null;
    });
    try {
      await saveVideoSource(
        context,
        stream,
        hlsDownloads: widget.cubit.hlsDownloads,
        onCancelAvailable: (cancel) {
          if (mounted) setState(() => _cancelSave = cancel);
        },
        title: widget.cubit.state.content?.title,
        fallbackReferer: widget.chapterData.videoReferer,
        metadata: VideoDownloadMetadata(
          sourceId: widget.cubit.state.content?.sourceId,
          contentId: widget.cubit.state.content?.id,
          episodeId: widget.cubit.state.currentChapter?.id,
          title: widget.cubit.state.content?.title,
          coverUrl: widget.cubit.state.content?.coverUrl,
        ),
        notificationService: widget.cubit.notificationService,
        onProgress: (p) {
          if (mounted) {
            setState(() => _saveProgress = p);
          }
        },
        onProgressText: (text) {
          if (mounted) {
            setState(() => _saveProgressText = text);
          }
        },
      );
    } finally {
      if (mounted) {
        setState(() {
          _saving = false;
          _cancelSave = null;
          _saveProgress = null;
          _saveProgressText = null;
        });
      }
    }
  }

  int get _selectedIndex {
    final count = widget.chapterData.effectiveVideoSources.length;
    if (count == 0) return 0;
    return _selected.clamp(0, count - 1);
  }

  @override
  Widget build(BuildContext context) {
    final sources = widget.chapterData.effectiveVideoSources;
    if (sources.isEmpty) return const SizedBox.shrink();
    final selected = _selectedIndex;
    final current = sources[selected];
    final stream = current.url;
    final magnet = isMagnetStream(stream);
    return Column(
      children: [
        Expanded(
          child: Center(
            child: VideoPosterCard(
              title: widget.cubit.state.content?.title,
              streamCount: sources.length,
              streamUrls: [for (final s in sources) s.url],
              streamLabels: [for (final s in sources) s.label],
              selectedIndex: selected,
              onSelectStream: (index) => setState(() => _selected = index),
              isMagnet: magnet,
              onPlay: () {
                final onPlaySelected = widget.onPlaySelected;
                if (onPlaySelected != null) {
                  return onPlaySelected(selected);
                }
                return openChapterPlaylist(
                  context,
                  sources: sources,
                  selectedIndex: selected,
                  fallbackPageUrl: widget.chapterData.fallbackPageUrl,
                  rescueFallbackPageUrl:
                      widget.chapterData.rescueFallbackPageUrl,
                  fallbackReferer: widget.chapterData.videoReferer,
                  title: widget.cubit.state.content?.title,
                  webPlayer: widget.cubit.webPlayerConfigFor(
                    widget.cubit.state.content?.sourceId,
                  ),
                  iwaraRelayTemplate: iwaraRelayTemplateOf(context),
                  sourceId: widget.cubit.state.content?.sourceId,
                );
              },
              onSave: !magnet && canSaveVideoSource(current)
                  ? () => _handleSave(current)
                  : null,
              isSaving: _saving,
              onCancelSave: _cancelSave,
              saveProgress: _saveProgress,
              saveProgressText: _saveProgressText,
              onCopyMagnet: magnet
                  ? () => copyMagnetLink(context, stream)
                  : null,
            ),
          ),
        ),
        _ChapterNavBar(cubit: widget.cubit),
      ],
    );
  }
}

/// Label for one stream in the multi-stream server selector.
///
/// Numbered `Server 1…N` — stable no matter which hosts serve the streams —
/// with the stream URL kept as the chip tooltip, since hosts and file names
/// (`master.m3u8` on every CDN) rarely tell servers apart.
String videoServerLabel(int index) => 'Server ${index + 1}';

/// Key for the compact server picker trigger on [ReaderVideoStrip].
///
/// Public so a widget test can open the sheet without relying on a localized
/// label or on chip text that is intentionally no longer on screen.
@visibleForTesting
const sourcePickerButtonKey = ValueKey<String>('reader_video_source_picker');

/// Open the server picker for a multi-stream chapter.
///
/// Issue #89: the strip no longer carries an always-expanded row of server
/// chips. The list lives behind one compact button so the play row stays
/// minimal, and selection is applied only on an explicit tap.
@visibleForTesting
Future<int?> showVideoSourceSheet({
  required BuildContext context,
  required List<VideoStreamSource> sources,
  required int selectedIndex,
}) => showModalBottomSheet<int>(
  context: context,
  builder: (context) =>
      VideoSourceSheet(sources: sources, selectedIndex: selectedIndex),
);

/// Server list shown by [showVideoSourceSheet].
@visibleForTesting
class VideoSourceSheet extends StatelessWidget {
  const VideoSourceSheet({
    super.key,
    required this.sources,
    required this.selectedIndex,
  });

  final List<VideoStreamSource> sources;
  final int selectedIndex;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;
    final label = l10n?.readerVideoSources ?? 'Sources';

    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              DesignTokens.spaceLg,
              DesignTokens.spaceMd,
              DesignTokens.spaceLg,
              DesignTokens.spaceSm,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    style: TextStyleConst.contentTitle.copyWith(
                      color: cs.onSurface,
                    ),
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded),
                  tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                ),
              ],
            ),
          ),
          ListView.builder(
            shrinkWrap: true,
            itemCount: sources.length,
            itemBuilder: (context, index) {
              final source = sources[index];
              final selected = index == selectedIndex;
              return ListTile(
                title: Text(
                  source.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(videoServerLabel(index)),
                selected: selected,
                leading: Icon(
                  selected
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                  color: selected ? cs.primary : cs.onSurfaceVariant,
                ),
                onTap: () => Navigator.of(context).pop<int>(index),
              );
            },
          ),
          const SizedBox(height: DesignTokens.spaceSm),
        ],
      ),
    );
  }
}

/// Play card for a chapter that has pages **and** a stream.
///
/// Sits in the content flow right after the last image — the site's own
/// order — so it wears the app's stock card (flat, hairline side) and reads as
/// one more item in the page flow rather than chrome pinned to a screen edge.
/// One row, one focal accent, no gradient: the play tile already says what
/// happens on tap, and the chevron says it opens something.
///
/// With more than one stream the card grows one compact Sources button; the
/// `Server 1…N` list lives in a bottom sheet and picks which stream the play
/// and save actions use, defaulting to the first stream (issue #89).
class ReaderVideoStrip extends StatefulWidget {
  const ReaderVideoStrip({
    super.key,
    required this.chapterData,
    this.title,
    this.metadata,
    this.notificationService,
    this.hlsDownloads = const HlsDownloadService(),
    this.webPlayer = const WebPlayerConfig(),
  });

  final ChapterData chapterData;

  /// Chapter title, shown in the player header and used as the saved filename.
  final String? title;
  final VideoDownloadMetadata? metadata;
  final NotificationService? notificationService;
  final HlsDownloadService hlsDownloads;
  final WebPlayerConfig webPlayer;

  @override
  State<ReaderVideoStrip> createState() => _ReaderVideoStripState();
}

class _ReaderVideoStripState extends State<ReaderVideoStrip> {
  int _selected = 0;
  bool _saving = false;
  VoidCallback? _cancelSave;
  double? _saveProgress;

  @override
  void didUpdateWidget(covariant ReaderVideoStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.chapterData != widget.chapterData) {
      _selected = 0;
    }
  }

  Future<void> _handleSave(VideoStreamSource stream) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _saveProgress = null;
    });
    try {
      await saveVideoSource(
        context,
        stream,
        hlsDownloads: widget.hlsDownloads,
        onCancelAvailable: (cancel) {
          if (mounted) setState(() => _cancelSave = cancel);
        },
        title: widget.title,
        fallbackReferer: widget.chapterData.videoReferer,
        metadata: widget.metadata,
        notificationService: widget.notificationService,
        onProgress: (p) {
          if (mounted) {
            setState(() => _saveProgress = p);
          }
        },
      );
    } finally {
      if (mounted) {
        setState(() {
          _saving = false;
          _cancelSave = null;
          _saveProgress = null;
        });
      }
    }
  }

  int get _selectedIndex {
    final count = widget.chapterData.effectiveVideoSources.length;
    if (count == 0) return 0;
    return _selected.clamp(0, count - 1);
  }

  Future<void> _showSourceSheet() async {
    final picked = await showVideoSourceSheet(
      context: context,
      sources: widget.chapterData.effectiveVideoSources,
      selectedIndex: _selectedIndex,
    );
    if (picked != null && mounted) {
      setState(() => _selected = picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final sources = widget.chapterData.effectiveVideoSources;
    if (sources.isEmpty) return const SizedBox.shrink();
    final selected = _selectedIndex;
    final current = sources[selected];
    final stream = current.url;
    final streamCount = sources.length;
    final multi = streamCount > 1;
    final magnet = isMagnetStream(stream);
    final sourcesLabel = l10n?.readerVideoSources ?? 'Sources';

    // Issue #89: one row only. Server selection moved behind a compact button
    // so the strip below the reader never grows an always-on chip wall.
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: DesignTokens.spaceLg,
          vertical: DesignTokens.spaceXs,
        ),
        child: Row(
          children: [
            Expanded(
              child: InkWell(
                onTap: () => openChapterPlaylist(
                  context,
                  sources: sources,
                  selectedIndex: selected,
                  fallbackPageUrl: widget.chapterData.fallbackPageUrl,
                  rescueFallbackPageUrl:
                      widget.chapterData.rescueFallbackPageUrl,
                  fallbackReferer: widget.chapterData.videoReferer,
                  title: widget.title,
                  webPlayer: widget.webPlayer,
                  iwaraRelayTemplate: iwaraRelayTemplateOf(context),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: DesignTokens.spaceSm,
                  ),
                  child: Row(
                    children: [
                      const _PlayTile(),
                      const SizedBox(width: DesignTokens.spaceMd),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              magnet
                                  ? 'Open in torrent app'
                                  : l10n?.readerVideoPlay ?? 'Play video',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyleConst.contentTitle.copyWith(
                                color: cs.onSurface,
                              ),
                            ),
                            if (multi) ...[
                              const SizedBox(height: DesignTokens.spaceXs),
                              Text(
                                l10n?.readerVideoStreamCount(streamCount) ??
                                    '$streamCount streams available',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyleConst.bodySmall.copyWith(
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (magnet)
              IconButton(
                onPressed: () => copyMagnetLink(context, stream),
                icon: const Icon(Icons.copy_rounded, size: 20),
                color: cs.onSurfaceVariant,
                tooltip: 'Copy magnet',
              )
            else if (canSaveVideoSource(current))
              IconButton(
                onPressed: _saving ? _cancelSave : () => _handleSave(current),
                icon: _saving
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          value: _saveProgress,
                          strokeWidth: 2,
                        ),
                      )
                    : const Icon(Icons.download_rounded, size: 20),
                color: cs.onSurfaceVariant,
                tooltip: _cancelSave != null
                    ? l10n?.cancelDownload
                    : _saving && _saveProgress != null
                    ? 'Saving ${(_saveProgress! * 100).round()}%'
                    : (l10n?.readerVideoSave ?? 'Save video'),
              ),
            if (multi)
              ActionChip(
                key: sourcePickerButtonKey,
                avatar: Icon(
                  Icons.source_rounded,
                  size: 18,
                  color: cs.onSurfaceVariant,
                ),
                label: Text(sourcesLabel),
                tooltip: sourcesLabel,
                visualDensity: VisualDensity.compact,
                onPressed: _showSourceSheet,
              ),
            const SizedBox(width: DesignTokens.spaceXs),
            Icon(Icons.chevron_right, size: 20, color: cs.onSurfaceVariant),
          ],
        ),
      ),
    );
  }
}

/// The surface's single accent: a flat container tile playing the role the
/// gradient blob was reaching for, at the 40dp the rest of the app's controls
/// use.
class _PlayTile extends StatelessWidget {
  const _PlayTile();

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      width: 40,
      height: 40,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: cs.primaryContainer,
        borderRadius: BorderRadius.circular(DesignTokens.radiusMd),
      ),
      child: Icon(
        Icons.play_arrow_rounded,
        size: 22,
        color: cs.onPrimaryContainer,
      ),
    );
  }
}

/// Pre-play surface: a tap target that reads as "this chapter is a video",
/// not "the reader failed to load".
///
/// Public so the card can be widget-tested in isolation.
@visibleForTesting
class VideoPosterCard extends StatelessWidget {
  const VideoPosterCard({
    super.key,
    required this.streamCount,
    required this.onPlay,
    this.title,
    this.onSave,
    this.onCancelSave,
    this.streamUrls = const [],
    this.streamLabels = const [],
    this.selectedIndex = 0,
    this.onSelectStream,
    this.isMagnet = false,
    this.onCopyMagnet,
    this.isSaving = false,
    this.saveProgress,
    this.saveProgressText,
  });

  final int streamCount;
  final Future<void> Function() onPlay;

  /// Chapter title, shown so a chapter with no page indicator and no bottom bar
  /// still identifies itself.
  final String? title;

  /// Save action for progressive files and HLS VOD streams.
  final Future<void> Function()? onSave;
  final VoidCallback? onCancelSave;

  final List<String> streamUrls;
  final List<String> streamLabels;
  final int selectedIndex;
  final ValueChanged<int>? onSelectStream;

  /// Magnet handoff mode: the stream is a `magnet:` link, so the primary
  /// action opens the torrent client instead of the video player and the
  /// secondary action copies the link instead of saving a file.
  final bool isMagnet;

  /// Copy action, shown only in magnet mode. Null otherwise.
  final Future<void> Function()? onCopyMagnet;

  /// Active download state for the Save button.
  final bool isSaving;
  final double? saveProgress;
  final String? saveProgressText;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final heading = title?.trim() ?? '';

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(DesignTokens.spaceXl),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (heading.isNotEmpty) ...[
                Text(
                  heading,
                  textAlign: TextAlign.center,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyleConst.headingSmall.copyWith(
                    color: cs.onSurface,
                  ),
                ),
                const SizedBox(height: DesignTokens.spaceXl),
              ],
              FilledButton.icon(
                onPressed: onPlay,
                icon: Icon(
                  isMagnet
                      ? Icons.open_in_new_rounded
                      : Icons.play_arrow_rounded,
                ),
                label: Text(
                  isMagnet
                      ? 'Open in torrent app'
                      : l10n?.readerVideoPlay ?? 'Play video',
                ),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: DesignTokens.spaceXl,
                    vertical: DesignTokens.spaceLg,
                  ),
                ),
              ),
              if (isMagnet && onCopyMagnet != null) ...[
                const SizedBox(height: DesignTokens.spaceSm),
                TextButton.icon(
                  onPressed: onCopyMagnet,
                  icon: const Icon(Icons.copy_rounded, size: 20),
                  label: const Text('Copy magnet'),
                  style: TextButton.styleFrom(
                    foregroundColor: cs.onSurfaceVariant,
                  ),
                ),
              ] else if (onSave != null) ...[
                const SizedBox(height: DesignTokens.spaceSm),
                TextButton.icon(
                  onPressed: isSaving ? onCancelSave : onSave,
                  icon: isSaving
                      ? SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            value: saveProgress,
                            strokeWidth: 2,
                          ),
                        )
                      : const Icon(Icons.download_rounded, size: 20),
                  label: Text(
                    onCancelSave != null
                        ? (l10n?.cancelDownload ?? 'Cancel download')
                        : isSaving
                        ? (saveProgressText ??
                              (saveProgress != null
                                  ? 'Saving ${(saveProgress! * 100).round()}%'
                                  : 'Saving…'))
                        : (l10n?.readerVideoSave ?? 'Save video'),
                  ),
                  style: TextButton.styleFrom(
                    foregroundColor: cs.onSurfaceVariant,
                  ),
                ),
              ],
              if (streamCount > 1) ...[
                const SizedBox(height: DesignTokens.spaceMd),
                Text(
                  l10n?.readerVideoStreamCount(streamCount) ??
                      '$streamCount streams available',
                  textAlign: TextAlign.center,
                  style: TextStyleConst.bodySmall.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
                if (streamUrls.length > 1 && onSelectStream != null) ...[
                  const SizedBox(height: DesignTokens.spaceMd),
                  Wrap(
                    spacing: DesignTokens.spaceSm,
                    runSpacing: DesignTokens.spaceXs,
                    alignment: WrapAlignment.center,
                    children: [
                      for (var i = 0; i < streamUrls.length; i++)
                        ChoiceChip(
                          label: Text(
                            i < streamLabels.length
                                ? streamLabels[i]
                                : videoServerLabel(i),
                          ),
                          tooltip: i < streamLabels.length
                              ? streamLabels[i]
                              : videoServerLabel(i),
                          selected: i == selectedIndex,
                          onSelected: (_) => onSelectStream!(i),
                          visualDensity: VisualDensity.compact,
                        ),
                    ],
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Prev/next chapter row for a video chapter — the pager is absent, so the
/// normal chapter navigation has to live somewhere.
class _ChapterNavBar extends StatelessWidget {
  const _ChapterNavBar({required this.cubit});

  final ReaderCubit cubit;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final hasPrev = cubit.hasPreviousChapter;
    final hasNext = cubit.hasNextChapter;

    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: DesignTokens.spaceLg,
        vertical: DesignTokens.spaceMd,
      ),
      child: Row(
        children: [
          Expanded(
            child: OutlinedButton.icon(
              onPressed: hasPrev ? cubit.loadPreviousChapter : null,
              icon: const Icon(Icons.skip_previous),
              label: Text(
                l10n?.prevChapter ?? 'Previous',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  vertical: DesignTokens.spaceLg,
                ),
              ),
            ),
          ),
          const SizedBox(width: DesignTokens.spaceMd),
          Expanded(
            child: FilledButton.icon(
              onPressed: hasNext ? cubit.loadNextChapter : null,
              iconAlignment: IconAlignment.end,
              icon: const Icon(Icons.skip_next),
              label: Text(
                l10n?.nextChapter ?? 'Next',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  vertical: DesignTokens.spaceLg,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
