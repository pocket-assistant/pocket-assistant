package app.pocketassistant

import android.content.Context
import android.content.Intent
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/// The Dart side of the pairing assistant: start/stop [PairingService], and
/// deliver the port it finds. Pairing itself stays in Dart, through adb.
class PairingChannel(private val context: Context) {
    fun register(messenger: BinaryMessenger) {
        val channel = MethodChannel(messenger, CHANNEL)
        live = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "startDiscovery" -> {
                    PairingService.onFound = { port ->
                        channel.invokeMethod("pairingService", mapOf("port" to port))
                    }
                    try {
                        context.startForegroundService(Intent(context, PairingService::class.java))
                        result.success(true)
                    } catch (e: Exception) {
                        PairingService.onFound = null
                        result.error("pairing_failed", e.message, null)
                    }
                }
                "stopDiscovery" -> {
                    PairingService.onFound = null
                    context.stopService(Intent(context, PairingService::class.java))
                    result.success(true)
                }
                // A notification tap that arrived before the screen opened.
                "takePairRequest" -> {
                    result.success(pending.also { pending = false })
                }
                else -> result.notImplemented()
            }
        }
    }

    companion object {
        const val CHANNEL = "pocketassistant/pairing"

        private var live: MethodChannel? = null
        private var pending = false

        /// Called from [MainActivity] when the pairing notification is tapped:
        /// a live screen gets the event, a cold start gets it on next open.
        fun requestPairing() {
            pending = true
            live?.invokeMethod("pairRequest", null)
        }
    }
}
