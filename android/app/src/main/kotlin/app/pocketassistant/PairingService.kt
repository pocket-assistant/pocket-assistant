package app.pocketassistant

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.IBinder

/// Finds the phone's own wireless-debugging pairing port and keeps a
/// notification that leads back to the code screen.
///
/// Android has no API to pair on the app's behalf; adb still does the pairing.
/// Discovering the port saves the user from copying it out of Developer
/// options, which closes as soon as the app is brought back.
class PairingService : Service() {
    private var nsd: NsdManager? = null
    private var discovering = false
    private var foundPort = 0

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        getSystemService(NotificationManager::class.java)
            .createNotificationChannel(
                NotificationChannel(
                    CHANNEL_ID,
                    "Wireless pairing",
                    NotificationManager.IMPORTANCE_LOW,
                ),
            )
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        startForeground(
            NOTIFICATION_ID,
            notification(found = foundPort > 0),
            ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE,
        )
        if (discovering) {
            // A new listener may have replaced the old one; replay what is known.
            if (foundPort > 0) onFound?.invoke(foundPort)
        } else {
            startDiscovery()
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        stopDiscovery()
        super.onDestroy()
    }

    private fun startDiscovery() {
        val manager = getSystemService(NsdManager::class.java) ?: return
        nsd = manager
        discovering = true
        try {
            // API 37's non-deprecated form: protocol type plus listener.
            manager.discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, discovery)
        } catch (e: Exception) {
            stopSelf()
        }
    }

    private fun stopDiscovery() {
        val manager = nsd ?: return
        nsd = null
        discovering = false
        try {
            manager.stopServiceDiscovery(discovery)
        } catch (_: Exception) {
            // Already stopped; the service is going away either way.
        }
    }

    private val discovery = object : NsdManager.DiscoveryListener {
        override fun onDiscoveryStarted(serviceType: String) {}
        override fun onDiscoveryStopped(serviceType: String) {}
        override fun onServiceLost(serviceInfo: NsdServiceInfo) {}
        override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}

        override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
            // Wireless debugging is off or NSD is unavailable: no port to find.
            stopSelf()
        }

        override fun onServiceFound(serviceInfo: NsdServiceInfo) {
            if (serviceInfo.serviceType != SERVICE_TYPE) return
            try {
                nsd?.resolveService(serviceInfo, resolver)
            } catch (_: Exception) {
                // Lost between browse and resolve; the next event retries.
            }
        }
    }

    private val resolver = object : NsdManager.ResolveListener {
        override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
            // The pairing dialog can close before the resolve lands.
        }

        override fun onServiceResolved(serviceInfo: NsdServiceInfo) {
            val port = serviceInfo.port
            if (port <= 0 || port == foundPort) return
            foundPort = port
            // The address is this phone's own loopback; only the port matters.
            onFound?.invoke(port)
            getSystemService(NotificationManager::class.java)
                .notify(NOTIFICATION_ID, notification(found = true))
        }
    }

    private fun notification(found: Boolean): Notification {
        val open = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                .putExtra(MainActivity.EXTRA_PAIR, true),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        return Notification.Builder(this, CHANNEL_ID)
            .setContentTitle("Wireless debugging is pairing")
            .setContentText(
                if (found) {
                    "Found the pairing service - tap to enter the 6-digit code"
                } else {
                    "Tap to enter the 6-digit code"
                },
            )
            .setSmallIcon(R.drawable.ic_stat_agent)
            .setContentIntent(open)
            .setOngoing(true)
            .build()
    }

    companion object {
        private const val CHANNEL_ID = "wireless-pairing"
        private const val NOTIFICATION_ID = 2
        private const val SERVICE_TYPE = "_adb-tls-pairing._tcp"

        /// The Developer screen sets this while it is listening; discovery
        /// reports the loopback port through it.
        var onFound: ((Int) -> Unit)? = null
    }
}
