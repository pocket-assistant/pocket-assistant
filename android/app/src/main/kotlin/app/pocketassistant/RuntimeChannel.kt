package app.pocketassistant

import android.content.Context
import android.net.ConnectivityManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

/// The runtime lives in two places Android treats differently, and both matter:
///
/// - **nativeLibraryDir** is the only directory an app may execute from. Its
///   files must ship as `jniLibs/*.so`, which is why proot and its loaders are
///   named `libproot.so` and friends even though they are programs.
/// - **assets** may be arbitrarily large and are copied out on first run, but a
///   copy is inert until it is chmod-ed inside writable storage.
///
/// This channel exposes both, because Dart cannot reach either on its own.
class RuntimeChannel(private val activity: FlutterActivity) {

    companion object {
        const val CHANNEL = "pocketassistant/runtime"
    }

    fun register(engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "nativeLibraryDir" -> result.success(activity.applicationInfo.nativeLibraryDir)
                "dnsServers" -> {
                    try {
                        result.success(dnsServers())
                    } catch (e: Exception) {
                        result.error("dns_failed", e.message, null)
                    }
                }
                "copyAsset" -> {
                    val assetPath = call.argument<String>("asset")
                    val destination = call.argument<String>("destination")
                    if (assetPath == null || destination == null) {
                        result.error("bad_args", "asset and destination are required", null)
                    } else {
                        try {
                            val target = File(destination)
                            target.parentFile?.mkdirs()
                            activity.assets.open(assetPath).use { input ->
                                target.outputStream().use { output -> input.copyTo(output) }
                            }
                            result.success(target.length())
                        } catch (e: Exception) {
                            result.error("copy_failed", e.message, null)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    /// The active network's resolvers. PRoot does not proxy DNS, so the guest
    /// libc reads whatever is written into rootfs/etc/resolv.conf; the correct
    /// values are the ones Android is already using, which only the platform
    /// can report. Link-local IPv6 addresses keep their %iface scope suffix.
    private fun dnsServers(): List<String> {
        val manager = activity.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            ?: return emptyList()
        val network = manager.activeNetwork ?: return emptyList()
        val properties = manager.getLinkProperties(network) ?: return emptyList()
        return properties.dnsServers
            .mapNotNull { it.hostAddress }
            .filter { it.isNotBlank() }
    }
}
