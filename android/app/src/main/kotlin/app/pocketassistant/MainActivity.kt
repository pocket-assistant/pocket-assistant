package app.pocketassistant

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.provider.CalendarContract
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.MethodChannel
import java.time.Instant

class MainActivity : FlutterActivity() {
    override fun provideFlutterEngine(context: Context): FlutterEngine? =
        FlutterEngineCache.getInstance().get(App.ENGINE_ID)

    override fun shouldDestroyEngineWithHost(): Boolean = false

    /// The engine is created in [App], so this channel lives with the activity:
    /// only an activity can show a runtime permission prompt.
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        DevToolsChannel(this).register(flutterEngine.dartExecutor.binaryMessenger)
        PairingChannel(this).register(flutterEngine.dartExecutor.binaryMessenger)
        ApprovalChannel(this).register(flutterEngine.dartExecutor.binaryMessenger)
        // The pairing notification starts this activity with the extra; it is
        // read here so a cold start still reaches the screen.
        if (intent?.getBooleanExtra(EXTRA_PAIR, false) == true) {
            intent?.removeExtra(EXTRA_PAIR)
            PairingChannel.requestPairing()
        }
        intent?.getStringExtra(EXTRA_APPROVAL)?.let { id ->
            intent?.removeExtra(EXTRA_APPROVAL)
            ApprovalChannel.requestApproval(id)
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "pocketassistant/permissions")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "requestNotifications" -> {
                        if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
                            PackageManager.PERMISSION_GRANTED
                        ) {
                            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1)
                        }
                        result.success(true)
                    }
                    "calendarStatus" -> result.success(hasCalendar())
                    "requestCalendar" -> {
                        if (!hasCalendar()) {
                            requestPermissions(arrayOf(Manifest.permission.READ_CALENDAR), 2)
                        }
                        result.success(true)
                    }
                    "readCalendar" -> {
                        val hours = call.argument<Int>("hours") ?: 24
                        result.success(readCalendar(hours))
                    }
                    else -> result.notImplemented()
                }
            }
    }

    /// singleTop: a notification tap while the app is open lands here.
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (intent.getBooleanExtra(EXTRA_PAIR, false)) {
            intent.removeExtra(EXTRA_PAIR)
            PairingChannel.requestPairing()
        }
        intent.getStringExtra(EXTRA_APPROVAL)?.let { id ->
            intent.removeExtra(EXTRA_APPROVAL)
            ApprovalChannel.requestApproval(id)
        }
    }

    companion object {
        /// Set by [PairingService]'s notification.
        const val EXTRA_PAIR = "pair"

        /// Set by [ApprovalChannel]'s notification.
        const val EXTRA_APPROVAL = "approval"
    }

    private fun hasCalendar(): Boolean =
        checkSelfPermission(Manifest.permission.READ_CALENDAR) == PackageManager.PERMISSION_GRANTED

    /// Read-only, next [hours] hours, capped at 20 items. The proactive loop
    /// never needs more, and a smaller payload keeps the prompt honest.
    private fun readCalendar(hours: Int): Map<String, Any> {
        if (!hasCalendar()) {
            return mapOf("granted" to false, "events" to emptyList<Map<String, Any>>())
        }
        val begin = System.currentTimeMillis()
        val end = begin + hours.coerceIn(1, 48) * 60L * 60L * 1000L
        val uri = CalendarContract.Instances.CONTENT_URI.buildUpon()
            .appendPath(begin.toString())
            .appendPath(end.toString())
            .build()
        val projection = arrayOf(
            CalendarContract.Instances._ID,
            CalendarContract.Instances.TITLE,
            CalendarContract.Instances.BEGIN,
            CalendarContract.Instances.END,
            CalendarContract.Instances.EVENT_LOCATION,
            CalendarContract.Instances.ALL_DAY,
        )
        val events = mutableListOf<Map<String, Any>>()
        try {
            contentResolver.query(
                uri,
                projection,
                null,
                null,
                CalendarContract.Instances.BEGIN + " ASC",
            )?.use { cursor ->
                while (cursor.moveToNext() && events.size < 20) {
                    val id = cursor.getLong(0)
                    events.add(
                        mapOf(
                            "id" to id.toString(),
                            "title" to (cursor.getString(1) ?: ""),
                            "startMs" to cursor.getLong(2),
                            "endMs" to cursor.getLong(3),
                            "start" to Instant.ofEpochMilli(cursor.getLong(2)).toString(),
                            "end" to Instant.ofEpochMilli(cursor.getLong(3)).toString(),
                            "location" to (cursor.getString(4) ?: ""),
                            "allDay" to (cursor.getInt(5) == 1),
                        )
                    )
                }
            }
        } catch (_: SecurityException) {
            return mapOf("granted" to false, "events" to emptyList<Map<String, Any>>())
        }
        return mapOf("granted" to true, "events" to events)
    }
}