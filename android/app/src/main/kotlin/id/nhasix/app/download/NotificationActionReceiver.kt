package id.nhasix.app.download

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import androidx.work.WorkManager
import id.nhasix.app.MainActivity
import java.util.UUID

/**
 * Receives Kuron download notification button taps and forwards them
 * to Flutter via the "id.nhasix.app/kuron_notification" MethodChannel.
 */
class NotificationActionReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        val contentId = intent.getStringExtra(KuronNotificationBuilder.EXTRA_CONTENT_ID)
        val notificationId = intent.getIntExtra(
            KuronNotificationBuilder.EXTRA_NOTIFICATION_ID,
            0,
        )
        Log.d(TAG, "Notification action: $action contentId=$contentId id=$notificationId")

        when (action) {
            KuronNotificationBuilder.ACTION_PAUSE,
            KuronNotificationBuilder.ACTION_RESUME,
            KuronNotificationBuilder.ACTION_CANCEL,
            KuronNotificationBuilder.ACTION_PRIORITY,
            KuronNotificationBuilder.ACTION_VIEW_QUEUE,
            KuronNotificationBuilder.ACTION_CANCEL_PDF,
            -> MainActivity.sendNotificationAction(action, contentId, notificationId)
            KuronNotificationBuilder.ACTION_PAUSE_ALL,
            KuronNotificationBuilder.ACTION_CANCEL_ALL,
            -> handleBulkAction(context, action, contentId, notificationId)
            KuronNotificationBuilder.ACTION_RESUME_ALL,
            -> handleBulkAction(
                context,
                action,
                contentId,
                notificationId,
                stopWorkers = false,
            )
            KuronNotificationBuilder.ACTION_DISMISS -> {
                KuronNotificationBuilder.cancelNotification(context, notificationId)
            }
            KuronNotificationBuilder.ACTION_OPEN -> {
                KuronNotificationBuilder.cancelNotification(context, notificationId)
                val launchIntent = Intent(context, MainActivity::class.java).apply {
                    setAction(Intent.ACTION_MAIN)
                    addCategory(Intent.CATEGORY_LAUNCHER)
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                    if (contentId != null) putExtra("contentId", contentId)
                }
                // MainActivity.onCreate / onNewIntent -> handleNotificationIntent
                // already dispatches ACTION_OPEN once; calling sendNotificationAction
                // here too caused 2x ReaderScreen pushes.
                context.startActivity(launchIntent)
            }
            else -> Log.w(TAG, "Unknown notification action: $action")
        }
    }

    companion object {
        private const val TAG = "KuronNotifAction"

        /**
         * Tag every native download worker carries (see
         * `NativeDownloadManager.queueDownload` in the kuron_native plugin:
         * `.addTag("native_download")`). Cancelling by tag stops the whole
         * queue without a Flutter engine, so the app never has to open for a
         * bulk tap to take effect. Pause and cancel are identical at
         * WorkManager level — resume re-queues and skips existing files —
         * the paused-vs-cancelled distinction is replayed into the Dart
         * database from the durable intent below.
         */
        const val NATIVE_DOWNLOAD_TAG = "native_download"

        /**
         * Cold-process-safe bulk handling: stop workers now (except resume,
         * which needs Dart to re-queue), persist a tokenized intent for
         * Dart to replay exactly once, then try the live fast path. Dart
         * deduplicates by token when both arrive. Runs inside onReceive:
         * keep it short, never launch the app.
         */
        fun handleBulkAction(
            context: Context,
            action: String,
            contentId: String?,
            notificationId: Int,
            stopWorkers: Boolean = true,
        ) {
            if (stopWorkers) {
                try {
                    WorkManager.getInstance(context).cancelAllWorkByTag(NATIVE_DOWNLOAD_TAG)
                } catch (e: Exception) {
                    // WorkManager may be unreachable this early; the durable
                    // intent still lets Dart reconcile on next start.
                    Log.w(TAG, "Bulk action $action: native queue cancel failed", e)
                }
            }
            val token = UUID.randomUUID().toString()
            try {
                PendingBulkActionStore.enqueue(
                    context,
                    PendingBulkAction(
                        token = token,
                        action = action,
                        contentId = contentId,
                        notificationId = notificationId,
                        timestamp = System.currentTimeMillis(),
                    ),
                )
            } catch (e: Exception) {
                Log.e(TAG, "Bulk action $action: failed to persist intent", e)
            }
            MainActivity.sendNotificationAction(action, contentId, notificationId, token)
        }
    }
}
