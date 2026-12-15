package app.pocketassistant

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/// Approval notifications and the tap event back into Dart. The approval card
/// is the source of truth; the notification only brings the user back to it.
class ApprovalChannel(private val context: Context) {
    fun register(messenger: BinaryMessenger) {
        val channel = MethodChannel(messenger, CHANNEL)
        live = channel
        val manager = context.getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(
            NotificationChannel(
                CHANNEL_ID,
                "Approvals",
                NotificationManager.IMPORTANCE_HIGH,
            ),
        )
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "notify" -> {
                    val id = call.argument<String>("id")
                    if (id == null) {
                        result.error("bad_args", "missing id", null)
                        return@setMethodCallHandler
                    }
                    val title = call.argument<String>("title") ?: "Approval needed"
                    val body = call.argument<String>("body") ?: ""
                    val open = PendingIntent.getActivity(
                        context,
                        id.hashCode(),
                        Intent(context, MainActivity::class.java)
                            .addFlags(
                                Intent.FLAG_ACTIVITY_NEW_TASK or
                                    Intent.FLAG_ACTIVITY_SINGLE_TOP,
                            )
                            .putExtra(MainActivity.EXTRA_APPROVAL, id),
                        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                    )
                    val notification = Notification.Builder(context, CHANNEL_ID)
                        .setSmallIcon(R.drawable.ic_stat_agent)
                        .setContentTitle(title)
                        .setContentText(body)
                        .setStyle(Notification.BigTextStyle().bigText(body))
                        .setAutoCancel(true)
                        .setContentIntent(open)
                        .build()
                    manager.notify(id.hashCode(), notification)
                    result.success(true)
                }
                "cancel" -> {
                    call.argument<String>("id")?.let { id ->
                        manager.cancel(id.hashCode())
                    }
                    result.success(true)
                }
                // A notification tap that arrived before Dart registered.
                "takeApprovalRequest" -> {
                    result.success(pending.also { pending = null })
                }
                else -> result.notImplemented()
            }
        }
    }

    companion object {
        const val CHANNEL = "pocketassistant/approvals"
        private const val CHANNEL_ID = "approvals"

        private var live: MethodChannel? = null
        private var pending: String? = null

        /// Called from [MainActivity] when an approval notification is tapped:
        /// a live UI gets the tap, a cold start gets it on next pull.
        fun requestApproval(id: String) {
            pending = id
            live?.invokeMethod("approvalTap", id)
        }
    }
}
