import 'dart:async';

import 'package:flutter/services.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/services/hls_download_service.dart';
import '../../core/services/video_download_coordinator.dart';
import '../../core/utils/snackbar_utils.dart';
import '../../domain/services/hls_master_playlist_parser.dart';
import '../../l10n/app_localizations.dart';
import 'hls_quality_selector_sheet.dart';

Future<void> showHlsVideoSave(
  BuildContext context, {
  required HlsDownloadService service,
  required VideoStreamSource source,
  required String fileName,
  VideoDownloadMetadata? metadata,
  ValueChanged<double?>? onProgress,
  required ValueChanged<VoidCallback> onCancelAvailable,
}) async {
  final l10n = AppLocalizations.of(context)!;
  try {
    final options = await service.prepare(source);
    if (!context.mounted) return;
    final quality = options.needsQualitySelection
        ? await showModalBottomSheet<HlsQuality>(
            context: context,
            isScrollControlled: true,
            showDragHandle: true,
            builder: (context) => HlsQualitySelectorSheet(
              qualities: options.qualities,
              cellular: options.cellular,
            ),
          )
        : options.qualities.single;
    if (!context.mounted || quality == null) return;

    String id;
    try {
      id = await service.start(
        source,
        quality,
        fileName: fileName,
        allowLargeCellular: options.needsQualitySelection && options.cellular,
      );
    } on HlsDownloadRefused catch (error) {
      if (error.code != 'HLS_CELLULAR_CONFIRMATION') rethrow;
      if (!context.mounted || !await _confirmCellular(context, quality)) return;
      if (!context.mounted) return;
      id = await service.start(
        source,
        quality,
        fileName: fileName,
        allowLargeCellular: true,
      );
    }
    // Route-independent tracking: register with the coordinator immediately —
    // before any `mounted` guard — so an immediate route pop during the
    // `await service.start(...)` above still persists completion. `watch(id)`
    // is subscribed after (broadcast, non-replaying) for UI updates only.
    final coordinator = service.coordinator;
    final rawTitle = metadata?.title?.trim() ?? '';
    final displayTitle =
        (rawTitle.isNotEmpty && rawTitle.toLowerCase() != 'unknown')
        ? rawTitle
        : fileName;
    coordinator?.trackHls(
      downloadId: id,
      fileName: fileName,
      displayTitle: displayTitle,
      metadata: metadata,
    );
    if (!context.mounted) return;
    // `service.cancel` only needs the id, so the cancel action stays valid
    // even if the route pops before the user taps it.
    onCancelAvailable(() => unawaited(_cancel(service, id, context, l10n)));
    CoreSnackbar.show(context, l10n.downloading);

    if (coordinator != null) {
      await for (final update in coordinator.watch(id)) {
        if (!context.mounted) return;
        onProgress?.call(update.progress);
        switch (update.status) {
          case 'successful':
            CoreSnackbar.show(context, l10n.downloadComplete);
          case 'cancelled':
            CoreSnackbar.show(context, l10n.downloadCancelled);
          case 'failed':
            CoreSnackbar.showError(context, _message(l10n, update.errorCode));
        }
      }
      return;
    }

    // Coordinator-less fallback: observe only while the route is alive
    // (UI side-effects below still check `mounted`); the stream itself is
    // bounded by the tick budget and stall timeout in [HlsDownloadService].
    await for (final update in service.updates(id, () => context.mounted)) {
      if (!context.mounted) return;
      onProgress?.call(update.progress);
      switch (update.status) {
        case 'successful':
          CoreSnackbar.show(context, l10n.downloadComplete);
        case 'cancelled':
          CoreSnackbar.show(context, l10n.downloadCancelled);
        case 'failed':
          CoreSnackbar.showError(context, _message(l10n, update.errorCode));
      }
    }
  } catch (error) {
    if (!context.mounted) return;
    final code = switch (error) {
      HlsPlaylistException(:final encrypted) =>
        encrypted ? 'HLS_ENCRYPTED' : 'HLS_UNSUPPORTED',
      HlsDownloadRefused(:final code) => code,
      PlatformException(:final code) => code,
      _ => null,
    };
    CoreSnackbar.showError(context, _message(l10n, code));
  }
}

Future<bool> _confirmCellular(BuildContext context, HlsQuality quality) async {
  final l10n = AppLocalizations.of(context)!;
  return await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(l10n.readerVideoSave),
          content: HlsLargeFileWarning(bytes: quality.estimatedBytes!),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(l10n.download),
            ),
          ],
        ),
      ) ??
      false;
}

Future<void> _cancel(
  HlsDownloadService service,
  String id,
  BuildContext context,
  AppLocalizations l10n,
) async {
  try {
    await service.cancel(id);
  } catch (_) {
    if (context.mounted) {
      CoreSnackbar.showError(context, l10n.hlsDownloadFailed);
    }
  }
}

String _message(AppLocalizations l10n, String? code) => switch (code) {
  'HLS_ENCRYPTED' => l10n.hlsEncrypted,
  'HLS_UNSUPPORTED' => l10n.hlsUnsupported,
  'HLS_SPACE' => l10n.hlsInsufficientSpace,
  'HLS_METERED' => l10n.hlsUnmeteredRequired,
  'HLS_OUTPUT' => l10n.hlsOutputUnavailable,
  _ => l10n.hlsDownloadFailed,
};
