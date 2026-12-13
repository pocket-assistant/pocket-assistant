package app.pocketassistant

import android.content.Context
import android.content.Intent
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/// Dart tells the platform when a turn starts and settles; the service is only
/// up while there is work to protect.
class BackgroundChannel(private val context: Context) {
    fun register(engine: FlutterEngine) {
        // A fresh process still remembers that sharing was on.
        remote = prefs().getBoolean(REMOTE, false)
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> {
                        try {
                            turns++
                            start()
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("start_failed", e.message, null)
                        }
                    }
                    "stop" -> {
                        turns = (turns - 1).coerceAtLeast(0)
                        if (turns == 0 && !remote) {
                            context.stopService(Intent(context, AgentService::class.java))
                        }
                        result.success(true)
                    }
                    "remote" -> {
                        remote = call.argument<Boolean>("on") == true
                        prefs().edit().putBoolean(REMOTE, remote).apply()
                        if (remote || turns > 0) {
                            start()
                        } else {
                            context.stopService(Intent(context, AgentService::class.java))
                        }
                        result.success(true)
                    }
                    "scheduleProactive" -> {
                        val minutes = (call.argument<Number>("minutes") ?: 60).toLong()
                        ProactiveScheduler.setInterval(context, minutes)
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun prefs() = context.getSharedPreferences("pocket", Context.MODE_PRIVATE)

    private fun start() {
        context.startForegroundService(Intent(context, AgentService::class.java))
    }

    companion object {
        const val CHANNEL = "pocketassistant/background"
        private const val REMOTE = "remote_service"
        private var turns = 0
        private var remote = false
    }
}
