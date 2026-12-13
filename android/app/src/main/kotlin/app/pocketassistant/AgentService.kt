package app.pocketassistant

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.IBinder

/// Keeps the process (and the cached Flutter engine running Pi) alive while a
/// turn is in flight, including after the task is removed.
class AgentService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(
            NotificationChannel(
                CHANNEL_ID,
                "Agent work",
                NotificationManager.IMPORTANCE_LOW,
            ),
        )
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val notification: Notification =
            Notification.Builder(this, CHANNEL_ID)
                .setContentTitle("Pocket Assistant is reachable")
                .setContentText("Remote device access stays on until you switch sharing off.")
                .setSmallIcon(R.drawable.ic_stat_agent)
                .setOngoing(true)
                .build()
        startForeground(
            NOTIFICATION_ID,
            notification,
            ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE,
        )
        // The relay and the tool server live in this process; ask the system to
        // bring it back after a kill instead of waiting for the next launch.
        return START_STICKY
    }

    companion object {
        private const val CHANNEL_ID = "agent-work"
        private const val NOTIFICATION_ID = 1
    }
}
