package id.nhasix.app

import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.util.Log
import androidx.annotation.NonNull
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import id.nhasix.app.download.KuronNotificationBuilder
import id.nhasix.app.download.PendingBulkActionStore
import id.nhasix.app.widget.KuroStreakGlanceWidget
import id.nhasix.app.widget.StreakWidgetWorker

class MainActivity: FlutterFragmentActivity() {
    private val CHANNEL = "app_disguise"
    private val NAVIGATION_CHANNEL = "app.navigation"
    private val KURON_NOTIFICATION_CHANNEL = "id.nhasix.app/kuron_notification"

    companion object {
        @Volatile
        private var kuronNotificationChannel: MethodChannel? = null
        @Volatile
        private var pendingNotificationAction: Map<String, Any?>? = null

        @JvmStatic
        fun sendNotificationAction(
            action: String,
            contentId: String?,
            notificationId: Int,
            token: String? = null,
        ) {
            val channel = kuronNotificationChannel
            val args = mapOf(
                "action" to action,
                "contentId" to contentId,
                "notificationId" to notificationId,
                "token" to token,
            )
            if (channel == null) {
                if (token == null) {
                    Log.w("KuronNotif", "No Flutter channel yet; caching pending action=$action contentId=$contentId")
                    pendingNotificationAction = args
                } else {
                    Log.d("KuronNotif", "No Flutter channel yet; bulk action token=$token remains in PendingBulkActionStore")
                }
                return
            }
            try {
                channel.invokeMethod("onNotificationAction", args)
            } catch (e: Exception) {
                Log.e("KuronNotif", "Failed to forward notification action", e)
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // FIX: Plant Timber for logging
        Log.d("AppDisguise", "MainActivity onCreate called")
        Log.d("AppDisguise", "Intent action: ${intent?.action}")
        Log.d("AppDisguise", "Component: ${intent?.component}")
        configureRecentsPrivacy()
        
        // Check for notification tap intent
        handleNotificationIntent(intent)
        
        // Keep the launcher streak widget fresh (hourly worker + refresh on app close)
        StreakWidgetWorker.enqueuePeriodic(this)
    }

    override fun onResume() {
        super.onResume()
        configureRecentsPrivacy()
    }
    
    override fun onStop() {
        super.onStop()
        KuroStreakGlanceWidget.updateAllWidgets(applicationContext)
    }
    
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleNotificationIntent(intent)
    }
    
    private fun handleNotificationIntent(intent: Intent?) {
        val route = intent?.getStringExtra("route")
        val contentId = intent?.getStringExtra("contentId")
            ?: intent?.getStringExtra(KuronNotificationBuilder.EXTRA_CONTENT_ID)
        
        if (contentId != null) {
            Log.d("Navigation", "Notification tapped with contentId: $contentId")
            sendNotificationAction(KuronNotificationBuilder.ACTION_OPEN, contentId, 0)
        } else if (route == "downloads") {
            Log.d("Navigation", "Notification tapped - route: $route")
            sendNotificationAction(KuronNotificationBuilder.ACTION_VIEW_QUEUE, null, 0)
        } else if (route != null) {
            Log.d("Navigation", "Notification tapped - route: $route, contentId: $contentId")
        }
    }
    
    override fun configureFlutterEngine(@NonNull flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        Log.d("AppDisguise", "configureFlutterEngine called")

        // Setup App Disguise Channel
        try {
            val methodChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            Log.d("AppDisguise", "MethodChannel created successfully")

            methodChannel.setMethodCallHandler { call, result ->
                Log.d("AppDisguise", "Received method call: ${call.method}")
                try {
                    when (call.method) {
                        "setDisguiseMode" -> {
                            val mode = call.argument<String>("mode")
                            Log.d("AppDisguise", "Setting disguise mode to: $mode")

                            if (mode != null) {
                                // Only report success when the platform
                                // actually applied the switch; Dart must
                                // never persist a mode Android rejected.
                                if (setAppDisguise(mode)) {
                                    result.success("Mode set to: $mode")
                                    Log.d("AppDisguise", "setDisguiseMode completed for mode: $mode")
                                } else {
                                    result.error(
                                        "APPLY_FAILED",
                                        "Failed to apply disguise mode: $mode",
                                        null
                                    )
                                }
                            } else {
                                result.error("INVALID_MODE", "Mode cannot be null", null)
                            }
                        }
                        "getCurrentDisguiseMode" -> {
                            Log.d("AppDisguise", "getCurrentDisguiseMode called")
                            val currentMode = getCurrentDisguise()
                            Log.d("AppDisguise", "Returning current disguise mode: $currentMode")
                            result.success(currentMode)
                        }
                        else -> {
                            Log.w("AppDisguise", "Unknown method: ${call.method}")
                            result.notImplemented()
                        }
                    }
                } catch (e: Exception) {
                    Log.e("AppDisguise", "Error processing method call", e)
                    result.error("METHOD_ERROR", e.message, null)
                }
            }
            Log.d("AppDisguise", "MethodChannel handler setup completed successfully")
        } catch (e: Exception) {
            Log.e("AppDisguise", "Error setting up MethodChannel (AppDisguise)", e)
        }

        // Setup Kuron Download Notification Channel
        try {
            val kuronChannel =
                MethodChannel(flutterEngine.dartExecutor.binaryMessenger, KURON_NOTIFICATION_CHANNEL)
            kuronNotificationChannel = kuronChannel
            pendingNotificationAction?.let { pending ->
                Log.i("KuronNotif", "Flushing pending notification action: $pending")
                kuronChannel.invokeMethod("onNotificationAction", pending)
                pendingNotificationAction = null
            }
            kuronChannel.setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "updateSingleDownload", "showNotification", "updateProgress" -> {
                            val rawMap = (call.arguments as? Map<*, *>) ?: emptyMap<String, Any?>()
                            @Suppress("UNCHECKED_CAST")
                            val data = ((call.argument<Map<String, Any?>>("data")) ?: (rawMap as Map<String, Any?>))
                            val id = ((data["notificationId"] as? Number)?.toInt()
                                ?: call.argument<Int>("notificationId")
                                ?: call.argument<Long>("notificationId")?.toInt()
                                ?: 0)
                            val isBatch = call.argument<Boolean>("isBatch") ?: false
                            KuronNotificationBuilder.showOrUpdateNotification(
                                this, id, data, isBatch,
                            )
                            result.success(null)
                        }
                        "updateBatchDownload" -> {
                            val rawMap = (call.arguments as? Map<*, *>) ?: emptyMap<String, Any?>()
                            @Suppress("UNCHECKED_CAST")
                            val data = ((call.argument<Map<String, Any?>>("data")) ?: (rawMap as Map<String, Any?>))
                            val id = ((data["notificationId"] as? Number)?.toInt()
                                ?: call.argument<Int>("notificationId")
                                ?: call.argument<Long>("notificationId")?.toInt()
                                ?: 0)
                            KuronNotificationBuilder.showOrUpdateNotification(
                                this, id, data, true,
                            )
                            result.success(null)
                        }
                        "showCompleteNotification", "showDownloadCompleted" -> {
                            val rawMap = (call.arguments as? Map<*, *>) ?: emptyMap<String, Any?>()
                            @Suppress("UNCHECKED_CAST")
                            val data = ((call.argument<Map<String, Any?>>("data")) ?: (rawMap as Map<String, Any?>))
                            val id = ((data["notificationId"] as? Number)?.toInt()
                                ?: call.argument<Int>("notificationId")
                                ?: call.argument<Long>("notificationId")?.toInt()
                                ?: 0)
                            KuronNotificationBuilder.showCompleteNotification(
                                this, id, data,
                            )
                            result.success(null)
                        }
                        "updatePdfDownload", "showPdfNotification" -> {
                            val rawMap = (call.arguments as? Map<*, *>) ?: emptyMap<String, Any?>()
                            @Suppress("UNCHECKED_CAST")
                            val data = ((call.argument<Map<String, Any?>>("data")) ?: (rawMap as Map<String, Any?>))
                            val id = ((data["notificationId"] as? Number)?.toInt()
                                ?: call.argument<Int>("notificationId")
                                ?: call.argument<Long>("notificationId")?.toInt()
                                ?: 0)
                            KuronNotificationBuilder.showOrUpdatePdfNotification(
                                this, id, data,
                            )
                            result.success(null)
                        }
                        "showPdfCompleted" -> {
                            val rawMap = (call.arguments as? Map<*, *>) ?: emptyMap<String, Any?>()
                            @Suppress("UNCHECKED_CAST")
                            val data = ((call.argument<Map<String, Any?>>("data")) ?: (rawMap as Map<String, Any?>))
                            val id = ((data["notificationId"] as? Number)?.toInt()
                                ?: call.argument<Int>("notificationId")
                                ?: call.argument<Long>("notificationId")?.toInt()
                                ?: 0)
                            KuronNotificationBuilder.showPdfCompleteNotification(
                                this, id, data,
                            )
                            result.success(null)
                        }
                        "showPdfCancelled" -> {
                            val rawMap = (call.arguments as? Map<*, *>) ?: emptyMap<String, Any?>()
                            @Suppress("UNCHECKED_CAST")
                            val data = ((call.argument<Map<String, Any?>>("data")) ?: (rawMap as Map<String, Any?>))
                            val id = ((data["notificationId"] as? Number)?.toInt()
                                ?: call.argument<Int>("notificationId")
                                ?: call.argument<Long>("notificationId")?.toInt()
                                ?: 0)
                            KuronNotificationBuilder.showPdfCancelledNotification(
                                this, id, data,
                            )
                            result.success(null)
                        }
                        "showTaskProgress", "showTaskCompleted", "showTaskError" -> {
                            val rawMap = (call.arguments as? Map<*, *>) ?: emptyMap<String, Any?>()
                            @Suppress("UNCHECKED_CAST")
                            val data = ((call.argument<Map<String, Any?>>("data")) ?: (rawMap as Map<String, Any?>))
                            val id = ((data["notificationId"] as? Number)?.toInt()
                                ?: call.argument<Int>("notificationId")
                                ?: call.argument<Long>("notificationId")?.toInt()
                                ?: 0)
                            when (call.method) {
                                "showTaskProgress" -> KuronNotificationBuilder.showTaskProgress(this, id, data)
                                "showTaskCompleted" -> KuronNotificationBuilder.showTaskCompleted(this, id, data)
                                else -> KuronNotificationBuilder.showTaskError(this, id, data)
                            }
                            result.success(null)
                        }
                        "drainPendingBulkActions" -> {
                            // One-shot delivery for cold-process bulk taps:
                            // Dart pulls the FIFO after DownloadBloc init and
                            // acks each token once replayed. Entries stay
                            // queued until acked, so nothing is dropped.
                            val items = PendingBulkActionStore.snapshot(this)
                                .map { pending ->
                                    mapOf(
                                        "token" to pending.token,
                                        "action" to pending.action,
                                        "contentId" to pending.contentId,
                                        "notificationId" to pending.notificationId,
                                        "timestamp" to pending.timestamp,
                                    )
                                }
                            result.success(items)
                        }
                        "ackBulkAction" -> {
                            val token = call.argument<String>("token")
                            if (token != null) {
                                PendingBulkActionStore.remove(this, token)
                            }
                            result.success(null)
                        }
                        "cancel", "cancelNotification" -> {
                            val rawMap = (call.arguments as? Map<*, *>) ?: emptyMap<String, Any?>()
                            val id = ((rawMap["id"] as? Number)?.toInt()
                                ?: (rawMap["notificationId"] as? Number)?.toInt()
                                ?: call.argument<Int>("notificationId")
                                ?: call.argument<Long>("notificationId")?.toInt()
                                ?: 0)
                            KuronNotificationBuilder.cancelNotification(this, id)
                            result.success(null)
                        }
                        else -> result.notImplemented()
                    }
                } catch (e: Exception) {
                    Log.e("KuronNotif", "Error processing ${call.method}", e)
                    result.error("KURON_NOTIF_ERROR", e.message, null)
                }
            }
            Log.d("KuronNotif", "Kuron notification channel ready")
        } catch (e: Exception) {
            Log.e("KuronNotif", "Error setting up Kuron notification channel", e)
        }
    }
    
    override fun onDestroy() {
        super.onDestroy()
    }

    private fun configureRecentsPrivacy() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            setRecentsScreenshotEnabled(false)
            Log.d("MainActivity", "Recent-app screenshots disabled (API 33+ native fallback active)")
        } else {
            Log.d("MainActivity", "Recent-app screenshots use Flutter blur fallback on API < 33")
        }
    }

    private fun setAppDisguise(mode: String): Boolean {
        var ok = true
        // Snapshot every component we may touch BEFORE switching: a
        // partial failure must roll back, never leave the launcher
        // with no enabled entry point (disabled icons).
        val components = listOf(
            "MainActivity", "CalculatorActivity", "NotesActivity", "WeatherActivity"
        )
        val snapshot = mutableMapOf<String, Int>()
        try {
            for (name in components) {
                val cn = ComponentName(packageName, "id.nhasix.app.$name")
                snapshot[name] = packageManager.getComponentEnabledSetting(cn)
            }
        } catch (e: Exception) {
            Log.e("AppDisguise", "Error snapshotting component states", e)
            return false
        }
        fun rollback() {
            for (name in components) {
                val previous = snapshot[name] ?: continue
                try {
                    val cn = ComponentName(packageName, "id.nhasix.app.$name")
                    packageManager.setComponentEnabledSetting(
                        cn,
                        previous,
                        PackageManager.DONT_KILL_APP
                    )
                } catch (e: Exception) {
                    Log.e("AppDisguise", "Error rolling back $name", e)
                }
            }
        }
        try {
            Log.d("AppDisguise", "setAppDisguise called with mode: $mode")

            // ENABLE the target launcher entry FIRST, only then disable
            // the others: at every instant at least one entry point is
            // enabled, so even a later failure/rollback can never leave
            // the app without a launcher icon.
            val aliases = listOf("CalculatorActivity", "NotesActivity", "WeatherActivity")
            fun disableAlias(alias: String): Boolean {
                return try {
                    val componentName = ComponentName(packageName, "id.nhasix.app.$alias")
                    packageManager.setComponentEnabledSetting(
                        componentName,
                        PackageManager.COMPONENT_ENABLED_STATE_DISABLED,
                        PackageManager.DONT_KILL_APP
                    )
                    Log.d("AppDisguise", "Disabled alias: $alias")
                    true
                } catch (e: Exception) {
                    Log.e("AppDisguise", "Error disabling alias $alias", e)
                    false
                }
            }

            // If enabling the target fails, roll back and bail BEFORE
            // disabling anything else: working entries stay working.
            when (mode) {
                "calculator" -> {
                    if (!enableAlias("CalculatorActivity")) {
                        rollback()
                        return false
                    }
                    ok = disableMainActivity() && ok
                    for (alias in aliases) {
                        if (alias != "CalculatorActivity") {
                            ok = disableAlias(alias) && ok
                        }
                    }
                }
                "notes" -> {
                    if (!enableAlias("NotesActivity")) {
                        rollback()
                        return false
                    }
                    ok = disableMainActivity() && ok
                    for (alias in aliases) {
                        if (alias != "NotesActivity") {
                            ok = disableAlias(alias) && ok
                        }
                    }
                }
                "weather" -> {
                    if (!enableAlias("WeatherActivity")) {
                        rollback()
                        return false
                    }
                    ok = disableMainActivity() && ok
                    for (alias in aliases) {
                        if (alias != "WeatherActivity") {
                            ok = disableAlias(alias) && ok
                        }
                    }
                }
                else -> {
                    // Default mode - enable main activity FIRST, then
                    // disable every disguise alias.
                    if (!enableMainActivity()) {
                        rollback()
                        return false
                    }
                    Log.d("AppDisguise", "Default mode - main activity enabled")
                    for (alias in aliases) {
                        ok = disableAlias(alias) && ok
                    }
                }
            }
        } catch (e: Exception) {
            ok = false
            Log.e("AppDisguise", "Error in setAppDisguise", e)
        }
        if (!ok) {
            rollback()
        }
        return ok
    }

    private fun disableMainActivity(): Boolean {
        return try {
            val mainComponent = ComponentName(packageName, "id.nhasix.app.MainActivity")
            packageManager.setComponentEnabledSetting(
                mainComponent,
                PackageManager.COMPONENT_ENABLED_STATE_DISABLED,
                PackageManager.DONT_KILL_APP
            )
            Log.d("AppDisguise", "Disabled main activity")
            true
        } catch (e: Exception) {
            Log.e("AppDisguise", "Error disabling main activity", e)
            false
        }
    }

    private fun enableMainActivity(): Boolean {
        return try {
            val mainComponent = ComponentName(packageName, "id.nhasix.app.MainActivity")
            packageManager.setComponentEnabledSetting(
                mainComponent,
                PackageManager.COMPONENT_ENABLED_STATE_ENABLED,
                PackageManager.DONT_KILL_APP
            )
            Log.d("AppDisguise", "Enabled main activity")
            true
        } catch (e: Exception) {
            Log.e("AppDisguise", "Error enabling main activity", e)
            false
        }
    }

    private fun enableAlias(aliasName: String): Boolean {
        return try {
            val componentName = ComponentName(packageName, "id.nhasix.app.$aliasName")
            packageManager.setComponentEnabledSetting(
                componentName,
                PackageManager.COMPONENT_ENABLED_STATE_ENABLED,
                PackageManager.DONT_KILL_APP
            )
            Log.d("AppDisguise", "Enabled alias: $aliasName")
            true
        } catch (e: Exception) {
            Log.e("AppDisguise", "Error enabling alias $aliasName", e)
            false
        }
    }
    
    private fun getCurrentDisguise(): String {
        Log.d("AppDisguise", "getCurrentDisguise called")

        // Check aliases first
        val aliases = listOf("CalculatorActivity", "NotesActivity", "WeatherActivity")
        for (alias in aliases) {
            try {
                val componentName = ComponentName(packageName, "id.nhasix.app.$alias")
                val state = packageManager.getComponentEnabledSetting(componentName)
                if (state == PackageManager.COMPONENT_ENABLED_STATE_ENABLED) {
                    val mode = when (alias) {
                        "CalculatorActivity" -> "calculator"
                        "NotesActivity" -> "notes"
                        "WeatherActivity" -> "weather"
                        else -> "default"
                    }
                    Log.d("AppDisguise", "Current disguise mode: $mode")
                    return mode
                }
            } catch (e: Exception) {
                Log.e("AppDisguise", "Error checking alias $alias", e)
            }
        }

        // Default
        return "default"
    }
}
