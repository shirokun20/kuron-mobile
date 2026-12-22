import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:logger/logger.dart';
import 'package:nhasixapp/core/di/service_locator.dart';
import 'package:nhasixapp/core/services/notification_service.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';

// Distinct from the PDF queue id (777777) so a backup never clears a PDF card.
const int _backupNotificationId = 777770;

// Shared pick-free import/export flow used by every Settings importer
// (NClient backup, Kuron backup restore) so the UX stays one pattern and the
// error handling lives in exactly one place.
//
// Labels are keyed by category id: 'favorites', 'collections', 'history',
// 'positions', 'settings', 'malformed'. A key without a label falls back to the
// raw category id, which keeps a new category from silently disappearing.
typedef BackupCategoryLabels = Map<String, String>;

/// Per-category counters shared by both import use cases.
typedef BackupCategoryResult = ({int success, int skipped, int failed});
typedef BackupFlowSummary = Map<String, BackupCategoryResult>;

/// Progress callback shape used by the backup use cases:
/// `(category, done, total)`.
typedef BackupProgress = void Function(String category, int done, int total);

Map<String, String> backupCategoryLabels(AppLocalizations l10n) => {
  'favorites': l10n.favorites,
  'collections': l10n.collections,
  'memberships': l10n.nclientMemberships,
  'history': l10n.history,
  'positions': l10n.nclientPositions,
  'settings': l10n.settings,
  'malformed': l10n.nclientMalformedRows,
};

/// Shows a non-dismissable progress dialog while [run] works, then closes it.
///
/// Returns the result, or `null` when the run failed (error surfaced as a
/// snackbar). The dialog is always closed, including when the work finishes
/// before the first frame — a stuck `barrierDismissible: false` dialog is the
/// one failure mode users cannot escape.
Future<T?> runBackupProgressFlow<T>({
  required BuildContext context,
  required String title,
  required BackupCategoryLabels labels,
  required Future<T> Function(BackupProgress onProgress) run,
}) async {
  final l10n = AppLocalizations.of(context)!;
  final progress = ValueNotifier<(String, int, int)>(('favorites', 0, 1));
  final notif = getIt.isRegistered<NotificationService>()
      ? getIt<NotificationService>()
      : null;
  String loc(
    String key, {
    Map<String, dynamic>? args,
    required String fallback,
  }) => notif?.localize(key, args: args, fallback: fallback) ?? fallback;
  T? result;
  Object? failure;
  // Checked inside the dialog builder: a task that settled before the
  // builder first ran must pop/skip its dialog immediately.
  var taskSettled = false;
  // Set in finally BEFORE dispose (and before any showDialog throw can
  // propagate): progress callbacks from a still-running task must never
  // write into the disposed notifier.
  var notifierDisposed = false;

  unawaited(
    notif?.showTaskProgress(
      id: _backupNotificationId,
      title: title,
      speech: loc(
        'kuronNotifBackupStartSpeech',
        fallback: '🐾 Kuron: Memproses data backup...',
      ),
      meta: '0%',
      progress: 0,
      indeterminate: true,
    ),
  );

  Route<dynamic>? dialogRoute;
  NavigatorState? dialogNavigator;

  void closeProgressDialog() {
    final route = dialogRoute;
    final navigator = dialogNavigator;
    if (route == null || navigator == null) return;
    // Remove THIS dialog's route wherever it sits: pop it when current,
    // removeRoute when another modal covers it — never strand the
    // non-dismissable dialog, never pop the covering route instead.
    if (!route.isActive) return;
    if (route.isCurrent) {
      navigator.pop();
    } else {
      navigator.removeRoute(route);
    }
  }

  void settle(T? value, Object? error) {
    if (taskSettled) return;
    taskSettled = true;
    result = value;
    failure = error;
    if (error == null) {
      unawaited(
        notif?.showTaskCompleted(
          id: _backupNotificationId,
          title: title,
          speech: loc(
            'kuronNotifBackupDoneSpeech',
            fallback: '🐾 Kuron: Proses backup/restore selesai! ✨',
          ),
          meta: loc(
            'kuronNotifBackupMeta',
            args: {'title': title},
            fallback: '$title completed',
          ),
          autoCancelAfter: const Duration(seconds: 4),
        ),
      );
    } else {
      unawaited(
        notif?.showTaskError(
          id: _backupNotificationId,
          title: title,
          speech: loc(
            'kuronNotifBackupErrorSpeech',
            fallback: '⚠️ Kuron: Proses gagal',
          ),
          meta: '$error',
          autoCancelAfter: const Duration(seconds: 5),
        ),
      );
    }
    closeProgressDialog();
  }

  // Task-owned: the progress notifier lives until [run] settles, even if
  // its dialog route is gone first — the callback may still emit.
  // Future.sync funnels a synchronous throw from [run] into the same
  // onError/settle path instead of bypassing disposal and route removal.
  final runFuture = Future<T>.sync(
    () => run((cat, done, total) {
      if (taskSettled || notifierDisposed) return;
      progress.value = (cat, done, total);
      final label = labels[cat] ?? cat;
      final pct = total > 0 ? ((done / total) * 100).round().clamp(0, 100) : 0;
      unawaited(
        notif?.showTaskProgress(
          id: _backupNotificationId,
          title: title,
          speech: loc(
            'kuronNotifBackupCategorySpeech',
            args: {'label': label},
            fallback: '🐾 Kuron: Memproses $label...',
          ),
          meta: loc(
            'kuronNotifBackupProgressMeta',
            args: {'label': label, 'done': '$done', 'total': '$total'},
            fallback: '$label: $done/$total',
          ),
          progress: pct,
          indeterminate: total == 0,
        ),
      );
    }),
  ).then((v) => settle(v, null), onError: (Object e) => settle(null, e));

  // Route creation itself lives inside the try: if showDialog throws
  // synchronously (dead context), the finally still disposes.
  Future<void>? dialogFuture;
  try {
    dialogFuture = showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        dialogRoute = ModalRoute.of(ctx);
        dialogNavigator = Navigator.of(ctx, rootNavigator: true);
        if (taskSettled) closeProgressDialog();
        return ValueListenableBuilder<(String, int, int)>(
          valueListenable: progress,
          builder: (_, p, _) => AlertDialog(
            title: Text(title),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                LinearProgressIndicator(
                  value: p.$3 == 0 ? null : (p.$2 / p.$3).clamp(0.0, 1.0),
                ),
                const SizedBox(height: 12),
                Text('${labels[p.$1] ?? p.$1}: ${p.$2}/${p.$3}'),
              ],
            ),
          ),
        );
      },
    );
    // Dispose strictly after BOTH task settlement and dialog close, and
    // always attempt route removal in finally: a synchronous throw, an
    // error path, or an early dismissal must never bypass either.
    await dialogFuture;
    await runFuture;
  } finally {
    notifierDisposed = true;
    closeProgressDialog();
    progress.dispose();
  }
  if (!context.mounted) return null;
  final error = failure;
  if (error != null) {
    getIt<Logger>().e('Backup import failed', error: error);
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(l10n.importFailed('$error'))));
    return null;
  }
  return result;
}

/// Runs confirm → progress → summary for a destructive-ish import.
///
/// [counts] are shown in a preview dialog first; dismissing it means zero
/// writes. The returned summary is `null` when the user cancelled or the run
/// failed.
Future<BackupFlowSummary?> runBackupImportFlow({
  required BuildContext context,
  required Map<String, int> counts,
  required BackupCategoryLabels labels,
  required Future<BackupFlowSummary> Function(BackupProgress onProgress) run,
  String? progressTitle,
  String? previewTitle,
  String? resultTitle,
}) async {
  final l10n = AppLocalizations.of(context)!;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (_) => BackupPreviewDialog(
      counts: counts,
      labels: labels,
      title: previewTitle,
    ),
  );
  if (confirmed != true || !context.mounted) return null; // zero writes

  final summary = await runBackupProgressFlow<BackupFlowSummary>(
    context: context,
    title: progressTitle ?? l10n.nclientImport,
    labels: labels,
    run: run,
  );
  if (summary == null || !context.mounted) return null;

  await showDialog<void>(
    context: context,
    builder: (_) => BackupSummaryDialog(
      summary: summary,
      labels: labels,
      title: resultTitle,
    ),
  );
  return summary;
}

class BackupPreviewDialog extends StatelessWidget {
  const BackupPreviewDialog({
    super.key,
    required this.counts,
    required this.labels,
    this.title,
  });

  final Map<String, int> counts;
  final BackupCategoryLabels labels;
  final String? title;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return AlertDialog(
      title: Text(title ?? l10n.nclientPreview),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final e in counts.entries)
            Text('${labels[e.key] ?? e.key}: ${e.value}'),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(l10n.nclientImportAction),
        ),
      ],
    );
  }
}

class BackupSummaryDialog extends StatelessWidget {
  const BackupSummaryDialog({
    super.key,
    required this.summary,
    required this.labels,
    this.title,
  });

  final BackupFlowSummary summary;
  final BackupCategoryLabels labels;
  final String? title;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return AlertDialog(
      title: Text(title ?? l10n.nclientResult),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final e in summary.entries)
            Text(
              l10n.nclientSummaryRow(
                labels[e.key] ?? e.key,
                e.value.success,
                e.value.skipped,
                e.value.failed,
              ),
            ),
        ],
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.close),
        ),
      ],
    );
  }
}
