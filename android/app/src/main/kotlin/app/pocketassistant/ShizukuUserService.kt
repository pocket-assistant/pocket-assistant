package app.pocketassistant

import android.app.Service
import android.content.Intent
import android.os.IBinder
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.util.concurrent.TimeUnit
import org.json.JSONObject

/// Runs device commands in a process Shizuku starts with the shell UID.
///
/// This is the supported Shizuku executor: the manager binds this service in a
/// separate process, so `sh` and anything it starts inherit the shell user.
class ShizukuUserService : Service() {
    override fun onBind(intent: Intent?): IBinder = binder

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int = START_NOT_STICKY

    private val binder = object : IRemoteService.Stub() {
        override fun exec(command: String, timeoutMs: Int): String = try {
            run(command, timeoutMs.coerceIn(1000, MAX_TIMEOUT_MS))
        } catch (e: Throwable) {
            // Never throw across the binder: the caller turns err into a 503.
            reply(-1, "", e.message ?: e.javaClass.simpleName, false)
        }
    }

    private fun run(command: String, timeoutMs: Int): String {
        var process: Process? = null
        return try {
            val started = Runtime.getRuntime().exec(arrayOf("sh", "-c", command))
            process = started
            runCatching { started.outputStream.close() }
            val out = ByteArrayOutputStream()
            val err = ByteArrayOutputStream()
            val outPump = pump(started.inputStream, out)
            val errPump = pump(started.errorStream, err)
            val finished = started.waitFor(timeoutMs.toLong(), TimeUnit.MILLISECONDS)
            if (!finished) {
                started.destroy()
                started.waitFor(1, TimeUnit.SECONDS)
            }
            outPump.join(1000)
            errPump.join(1000)
            reply(
                if (finished) started.exitValue() else -1,
                out.toString("UTF-8"),
                if (finished) err.toString("UTF-8") else "timed out after ${timeoutMs}ms",
                !finished,
            )
        } catch (e: Throwable) {
            reply(-1, "", e.message ?: e.javaClass.simpleName, false)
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

    private fun reply(exit: Int, out: String, err: String, timedOut: Boolean): String =
        JSONObject()
            .put("exit", exit)
            .put("out", out)
            .put("err", err)
            .put("timedOut", timedOut)
            .toString()

    companion object {
        private const val MAX_TIMEOUT_MS = 30000
        // Both streams travel in one JSON string over a 1 MB binder transaction;
        // 256 KB each leaves room for escaping and the envelope.
        private const val MAX_OUTPUT_BYTES = 256 * 1024
    }
}