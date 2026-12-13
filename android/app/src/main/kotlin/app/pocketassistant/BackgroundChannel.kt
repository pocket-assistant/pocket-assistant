package app.pocketassistant

import android.content.Context
import android.content.Intent
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/// Dart tells the platform when a turn starts and settles; the service is only
/// up while there is work to protect.
class BackgroundChannel(private val context: Context) {
    fun register(engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> {
                        try {
                            context.startForegroundService(
                                Intent(context, AgentService::class.java),
                            )
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("start_failed", e.message, null)
                        }
                    }
                    "stop" -> {
                        context.stopService(Intent(context, AgentService::class.java))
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

    companion object {
        const val CHANNEL = "pocketassistant/background"
    }
}
