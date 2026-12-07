package app.pocketassistant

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
}
