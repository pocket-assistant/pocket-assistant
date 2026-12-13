package app.pocketassistant

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.TimeUnit
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock
import org.json.JSONObject
import rikka.shizuku.Shizuku

/// Runs device tools as the shell user through a running Shizuku instance.
///
/// Commands execute in [ShizukuUserService], which Shizuku binds in a separate
/// process with the shell UID. Nothing needs root, and every failure is an
/// error map: a stopped manager, a missing grant or a dead user service never
/// crashes the app or blocks the platform thread.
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
        val running = running()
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
            "lastError" to (lastError ?: ""),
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
            result.success(unavailable("Shizuku did not answer"))
            return
        }
        if (!granted()) {
            result.success(unavailable("Shizuku permission is not granted"))
            return
        }
        val timeout = (timeoutMs ?: DEFAULT_TIMEOUT_MS).coerceIn(1000, MAX_TIMEOUT_MS)
        // Binding waits and the command blocks: keep both off the platform thread.
        Thread {
            val reply = runExec(command, timeout)
            Handler(Looper.getMainLooper()).post { result.success(reply) }
        }.start()
    }

    private fun runExec(command: String, timeoutMs: Int): Map<String, Any> {
        val remote = try {
            ensureService()
        } catch (e: Throwable) {
            return unavailable("user service: ${reason(e)}")
        } ?: return unavailable("user service: not connected")
        return try {
            val reply = JSONObject(remote.exec(command, timeoutMs))
            mapOf(
                "available" to true,
                "exit" to reply.optInt("exit", 1),
                "out" to reply.optString("out"),
                "err" to reply.optString("err"),
                "timedOut" to reply.optBoolean("timedOut", false),
            )
        } catch (e: Throwable) {
            // A dead binder must not poison the next call.
            resetService()
            unavailable("user service: ${reason(e)}")
        }
    }

    // --- user service binding -------------------------------------------------

    private val lock = ReentrantLock()
    private val changed = lock.newCondition()
    private var remote: IRemoteService? = null
    private var binding = false

    /// The last bind failure, shown on the Developer card so a device can be
    /// diagnosed without adb. Cleared by a successful connection.
    @Volatile
    private var lastError: String? = null

    private val death = IBinder.DeathRecipient {
        lastError = "service died"
        resetService()
    }

    private val connection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, service: IBinder?) {
            val next = service?.let { IRemoteService.Stub.asInterface(it) }
            lock.withLock {
                remote = next
                binding = false
                if (service != null && next != null) {
                    runCatching { service.linkToDeath(death, 0) }
                    lastError = null
                }
                changed.signalAll()
            }
        }

        override fun onServiceDisconnected(name: ComponentName?) {
            lastError = "service disconnected"
            resetService()
        }
    }

    /// The service version follows the app version, so an app update discards
    /// a service left by the previous build instead of reusing a stale one.
    private val serviceVersion: Int by lazy {
        runCatching {
            context.packageManager.getPackageInfo(context.packageName, 0).longVersionCode.toInt()
        }.getOrDefault(1)
    }

    private fun serviceArgs() = Shizuku.UserServiceArgs(
        ComponentName(context, ShizukuUserService::class.java),
    )
        // The demo binds non-daemon: the service follows the app process.
        .daemon(false)
        .processNameSuffix(PROCESS_SUFFIX)
        .debuggable(false)
        .version(serviceVersion)

    private fun resetService() {
        lock.withLock {
            remote = null
            binding = false
            changed.signalAll()
        }
    }

    /// One bind, then wait for its connection. Returns null on timeout; a bind
    /// that throws keeps its reason for the caller.
    private fun awaitService(): IRemoteService? = lock.withLock {
        remote?.let { return@withLock it }
        if (!binding) {
            binding = true
            try {
                // A record left by an earlier bind (or a killed app process)
                // makes the next bind wait forever. Drop it first; a missing
                // record is a no-op.
                runCatching { Shizuku.unbindUserService(serviceArgs(), connection, true) }
                Shizuku.bindUserService(serviceArgs(), connection)
            } catch (e: Throwable) {
                binding = false
                lastError = "bind failed: ${reason(e)}"
                throw e
            }
        }
        var left = BIND_TIMEOUT_MS * 1_000_000L
        while (remote == null) {
            if (left <= 0) {
                // A callback may still arrive; the next exec binds if not.
                binding = false
                lastError = "bind timed out after ${BIND_TIMEOUT_MS}ms"
                // Remove the half-started service; a plain rebind can hang on it.
                runCatching { Shizuku.unbindUserService(serviceArgs(), connection, true) }
                return@withLock null
            }
            left = try {
                changed.awaitNanos(left)
            } catch (e: InterruptedException) {
                Thread.currentThread().interrupt()
                return@withLock null
            }
        }
        remote
    }

    private fun ensureService(): IRemoteService? {
        awaitService()?.let { return it }
        // The binder died or the first bind timed out: one clean rebind.
        return awaitService()
    }

    // --- helpers --------------------------------------------------------------

    /// pingBinder can hang when the manager process is half-alive. Probe on a
    /// worker with a hard cap: a missing answer is a state, not a hang.
    private fun ping(timeoutMs: Long = 2000): Boolean {
        val answer = java.util.concurrent.CompletableFuture<Boolean>()
        Thread {
            answer.complete(runCatching { Shizuku.pingBinder() }.getOrDefault(false))
        }.start()
        return try {
            answer.get(timeoutMs, TimeUnit.MILLISECONDS)
        } catch (e: Throwable) {
            if (isInstalled()) lastError = "manager did not answer"
            false
        }
    }

    private fun running(): Boolean = ping()

    private fun granted(): Boolean = try {
        if (Shizuku.isPreV11()) {
            true
        } else {
            Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED
        }
    } catch (e: Throwable) {
        false
    }

    private fun isInstalled(): Boolean = try {
        context.packageManager.getPackageInfo(SHIZUKU_PACKAGE, 0)
        true
    } catch (e: Exception) {
        false
    }

    private fun reason(e: Throwable): String = e.message ?: e.javaClass.simpleName

    private fun unavailable(message: String): Map<String, Any> =
        mapOf("available" to false, "error" to message)

    companion object {
        const val CHANNEL = "pocketassistant/shizuku"
        private const val SHIZUKU_PACKAGE = "moe.shizuku.privileged.api"
        private const val PROCESS_SUFFIX = "shizuku"
        private const val SERVICE_VERSION = 1
        private const val BIND_TIMEOUT_MS = 12000
        private const val DEFAULT_TIMEOUT_MS = 30000
        private const val MAX_TIMEOUT_MS = 30000
    }
}
