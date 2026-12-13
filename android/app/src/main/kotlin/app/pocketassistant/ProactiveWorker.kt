package app.pocketassistant

import android.content.Context
import android.os.Handler
import android.os.Looper
import androidx.work.Worker
import androidx.work.WorkerParameters
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/// Asks the Dart isolate for one proactive turn. The engine lives in [App], so
/// this works with no Activity; when the app is open the same call lands in the
/// running isolate. The Dart side decides whether the day is worth a run.
class ProactiveWorker(context: Context, params: WorkerParameters) :
    Worker(context, params) {

    override fun doWork(): Result {
        // A killed process takes the relay with it; sharing is still on, so put
        // the service back before the turn.
        val prefs = applicationContext.getSharedPreferences("pocket", Context.MODE_PRIVATE)
        if (prefs.getBoolean("remote_service", false)) {
            runCatching {
                applicationContext.startForegroundService(
                    android.content.Intent(applicationContext, AgentService::class.java),
                )
            }
        }
        val engine = FlutterEngineCache.getInstance().get(App.ENGINE_ID)
            ?: return Result.success()
        val done = CountDownLatch(1)
        var ran = false
        Handler(Looper.getMainLooper()).post {
            MethodChannel(engine.dartExecutor.binaryMessenger, BackgroundChannel.CHANNEL)
                .invokeMethod("runProactive", null, object : MethodChannel.Result {
                    override fun success(result: Any?) {
                        ran = result == true
                        done.countDown()
                    }

                    override fun error(code: String, message: String?, details: Any?) {
                        done.countDown()
                    }

                    override fun notImplemented() {
                        done.countDown()
                    }
                })
        }
        // A turn is capped at two minutes in Dart; leave room for the boot.
        done.await(5, TimeUnit.MINUTES)
        return if (ran) Result.success() else Result.retry()
    }
}