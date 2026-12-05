package id.nhasix.app.download

import android.content.Context
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject

/**
 * Durable FIFO of bulk notification intents (Pause All / Cancel All).
 *
 * Why this exists: [NotificationActionReceiver] fires while the Android
 * process — and therefore the Flutter MethodChannel — may be absent.
 * [MainActivity.sendNotificationAction] can then keep only a single volatile
 * action, so consecutive taps collapse and cold taps are dropped. Every bulk
 * intent is instead appended here under a UUID token; Dart drains the queue
 * after [id.nhasix.app.presentation.blocs.download.DownloadBloc]
 * initialization ([MainActivity.drainPendingBulkActions]) and acknowledges
 * each token once applied ([MainActivity.ackBulkAction]).
 *
 * Delivery is at-least-once; exactly-once *effect* comes from two properties:
 * - Dart replays intents in FIFO order against current DB state, so a
 *   redelivered intent finds no eligible rows and becomes a no-op, and
 * - Dart keeps an in-memory set of processed tokens to drop duplicates
 *   arriving via both the fast MethodChannel path and the drain.
 */
data class PendingBulkAction(
    val token: String,
    val action: String,
    val contentId: String?,
    val notificationId: Int,
    val timestamp: Long,
) {
    fun toJson(): JSONObject = JSONObject()
        .put(KEY_TOKEN, token)
        .put(KEY_ACTION, action)
        .put(KEY_CONTENT_ID, contentId)
        .put(KEY_NOTIFICATION_ID, notificationId)
        .put(KEY_TIMESTAMP, timestamp)

    companion object {
        const val KEY_TOKEN = "token"
        const val KEY_ACTION = "action"
        const val KEY_CONTENT_ID = "contentId"
        const val KEY_NOTIFICATION_ID = "notificationId"
        const val KEY_TIMESTAMP = "timestamp"

        fun fromJson(obj: JSONObject): PendingBulkAction? {
            val token = obj.optString(KEY_TOKEN, "")
            val action = obj.optString(KEY_ACTION, "")
            if (token.isEmpty() || action.isEmpty()) return null
            val contentId = obj.optString(KEY_CONTENT_ID, null)
            return PendingBulkAction(
                token = token,
                action = action,
                contentId = contentId,
                notificationId = obj.optInt(KEY_NOTIFICATION_ID, 0),
                timestamp = obj.optLong(KEY_TIMESTAMP, 0L),
            )
        }
    }
}

object PendingBulkActionStore {
    private const val TAG = "KuronBulkStore"
    private const val PREFS_NAME = "kuron_pending_bulk_actions"
    private const val KEY_QUEUE = "queue_v1"

    /** Bounds the prefs payload; oldest entries are dropped first. */
    const val MAX_QUEUE_SIZE = 32

    private fun prefs(context: Context) =
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    @Synchronized
    fun enqueue(context: Context, action: PendingBulkAction) {
        val current = readLocked(context).toMutableList()
        // Same token twice (process restart racing a retry) is one intent.
        if (current.none { it.token == action.token }) {
            current.add(action)
        }
        while (current.size > MAX_QUEUE_SIZE) {
            current.removeAt(0)
        }
        writeLocked(context, current)
    }

    /** Oldest-first snapshot; the queue itself is untouched. */
    @Synchronized
    fun snapshot(context: Context): List<PendingBulkAction> =
        readLocked(context).sortedBy { it.timestamp }

    /** Returns true when an entry was actually removed. */
    @Synchronized
    fun remove(context: Context, token: String): Boolean {
        val current = readLocked(context)
        val kept = current.filterNot { it.token == token }
        if (kept.size == current.size) return false
        writeLocked(context, kept)
        return true
    }

    @Synchronized
    fun clear(context: Context) {
        writeLocked(context, emptyList())
    }

    private fun readLocked(context: Context): List<PendingBulkAction> {
        val raw = prefs(context).getString(KEY_QUEUE, null) ?: return emptyList()
        return try {
            val parsed = JSONArray(raw)
            buildList {
                for (i in 0 until parsed.length()) {
                    val obj = parsed.optJSONObject(i) ?: continue
                    PendingBulkAction.fromJson(obj)?.let(::add)
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "Dropping unreadable bulk-action queue", e)
            emptyList()
        }
    }

    private fun writeLocked(context: Context, actions: List<PendingBulkAction>) {
        val encoded = JSONArray()
        for (action in actions) {
            encoded.put(action.toJson())
        }
        prefs(context).edit().putString(KEY_QUEUE, encoded.toString()).apply()
    }
}
