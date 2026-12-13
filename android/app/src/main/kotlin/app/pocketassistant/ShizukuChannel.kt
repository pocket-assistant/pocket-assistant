package app.pocketassistant

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.util.concurrent.TimeUnit
import rikka.shizuku.Shizuku

/// Runs device tools as the shell user through a running Shizuku instance.
///
/// Nothing here needs root: Shizuku forwards the shell UID that the user already
/// granted. Every call is guarded so a stopped or uninstalled Shizuku answers
/// with an error map instead of crashing or blocking the main thread.
class ShizukuChannel(private val context: Context) {
    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "status" -> result.success(status())
                "request" -> request(result)
                "open" -> openManager(result)
                "exec" -> exec(call.argument<String>("command") ?: "", call.argument<Int>("timeoutMs"), result)
                else -> result.notImplemented()
            }
        }
    }

    /// Running, installed and granted are separate so the Developer screen can
    /// say "stopped" instead of "permission needed" when the manager is closed.
    private fun status(): Map<String, Any> {
        val running = try {
            Shizuku.pingBinder()
        } catch (e: Throwable) {
            false
        }
        val version = if (running) try {
            Shizuku.getVersion()
        } catch (e: Throwable) {
            0
        } else {
            0
        }
        val preV11 = if (running) try {
            Shizuku.isPreV11()
        } catch (e: Throwable) {
            false
        } else {
            false
        }
        val granted = if (!running) {
            false
        } else if (preV11) {
            // Before v11 the manager had no per-app permission.
            true
        } else {
            try {
                Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED
            } catch (e: Throwable) {
                false
            }
        }
        return mapOf(
            "available" to true,
            "running" to running,
            "installed" to (running || isInstalled()),
            "granted" to granted,
            "preV11" to preV11,
            "version" to version,
        )
    }

    /// Shizuku cannot be started by another app; the best the app can do is put
  /// the user in front of its Start button.
  private fun openManager(result: MethodChannel.Result) {
    val intent = if (isInstalled()) {
      context.packageManager.getLaunchIntentForPackage(SHIZUKU_PACKAGE)
    } else {
      Intent(Intent.ACTION_VIEW, Uri.parse("market://details?id=$SHIZUKU_PACKAGE"))
    }
    if (intent == null) {
      result.success(false)
      return
    }
    try {
      context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
      result.success(true)
    } catch (e: Throwable) {
      result.success(false)
    }
  }

  private fun request(result: MethodChannel.Result) {
        if (!running()) {
            result.success(unavailable("Shizuku is not running"))
            return
        }
        // The manager shows its own dialog; the call must come from the main thread.
        Handler(Looper.getMainLooper()).post {
            try {
                Shizuku.requestPermission(0)
                result.success(mapOf("available" to true, "requested" to true))
            } catch (e: Throwable) {
                result.success(unavailable(e.message ?: e.javaClass.simpleName))
            }
        }
    }

    private fun exec(command: String, timeoutMs: Int?, result: MethodChannel.Result) {
        if (command.isBlank()) {
            result.success(unavailable("empty command"))
            return
        }
        if (!running()) {
            result.success(unavailable("Shizuku is not running"))
            return
        }
        // A process blocks on its streams; keep it off the platform thread.
        Thread {
            val reply = run(command, (timeoutMs ?: DEFAULT_TIMEOUT_MS).coerceIn(1000, MAX_TIMEOUT_MS))
            Handler(Looper.getMainLooper()).post { result.success(reply) }
        }.start()
    }

    private fun run(command: String, timeoutMs: Int): Map<String, Any> {
        var process: Process? = null
        return try {
            process = newProcess(command)
            val out = ByteArrayOutputStream()
            val err = ByteArrayOutputStream()
            val outPump = pump(process.inputStream, out)
            val errPump = pump(process.errorStream, err)
            val finished = process.waitFor(timeoutMs.toLong(), TimeUnit.MILLISECONDS)
            if (!finished) {
                process.destroy()
                process.waitFor(1, TimeUnit.SECONDS)
            }
            outPump.join(1000)
            errPump.join(1000)
            mapOf(
                "available" to true,
                "exit" to if (finished) process.exitValue() else -1,
                "out" to out.toString("UTF-8"),
                "err" to if (finished) err.toString("UTF-8") else "timed out after ${timeoutMs}ms",
                "timedOut" to !finished,
            )
        } catch (e: Throwable) {
            unavailable(e.cause?.message ?: e.message ?: e.javaClass.simpleName)
        } finally {
            runCatching { process?.destroy() }
        }
    }

    private fun pump(stream: InputStream, sink: ByteArrayOutputStream): Thread {
        val thread = Thread {
            try {
                val buffer = ByteArray(8192)
                while (sink.size() < MAX_OUTPUT_BYTES) {
                    val read = stream.read(buffer)
                    if (read <= 0) break
                    sink.write(buffer, 0, minOf(read, MAX_OUTPUT_BYTES - sink.size()))
                }
            } catch (e: Exception) {
                // A destroyed process closes its streams; the exit code says so.
            } finally {
                runCatching { stream.close() }
            }
        }
        thread.isDaemon = true
        thread.start()
        return thread
    }

    /// Shizuku 13.1.5 made newProcess private; the server behind the binder still
    /// implements it, and minification is off, so the pinned name is stable.
    /// shortcut: reflection instead of a user service, swap when Shizuku ships a
    /// public one-shot executor again.
    private fun newProcess(command: String): Process {
        val method = Shizuku::class.java.getDeclaredMethod(
            "newProcess",
            arrayOf<String>().javaClass,
            arrayOf<String>().javaClass,
            String::class.java,
        )
        method.isAccessible = true
        return method.invoke(null, arrayOf("sh", "-c", command), null, null) as Process
    }

    private fun running(): Boolean = try {
        Shizuku.pingBinder()
    } catch (e: Throwable) {
        false
    }

    private fun isInstalled(): Boolean = try {
        context.packageManager.getPackageInfo(SHIZUKU_PACKAGE, 0)
        true
    } catch (e: Exception) {
        false
    }

    private fun unavailable(message: String): Map<String, Any> =
        mapOf("available" to false, "error" to message)

    companion object {
        const val CHANNEL = "pocketassistant/shizuku"
        private const val SHIZUKU_PACKAGE = "moe.shizuku.privileged.api"
        private const val DEFAULT_TIMEOUT_MS = 30000
        private const val MAX_TIMEOUT_MS = 30000
        // MethodChannel replies cross a binder; both streams must fit well
        // under its 1 MB transaction limit.
        private const val MAX_OUTPUT_BYTES = 384 * 1024
    }
}
