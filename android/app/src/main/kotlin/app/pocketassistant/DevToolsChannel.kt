package app.pocketassistant

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/// Opens Android's Developer options in the adjacent window so the app's pair
/// screen stays visible while the pairing dialog is open. Android offers no
/// public API to pair on the app's behalf; split-screen is the permission-free
/// way to stop the dialog from closing when the user switches back.
class DevToolsChannel(private val activity: Activity) {
    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "openDeveloperOptions" -> {
                    try {
                        val intent = Intent(Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_LAUNCH_ADJACENT)
                        activity.startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("settings_failed", e.message, null)
                    }
                }
                // Android 17 blocks inbound accept on local-network addresses
                // (100.64.0.0/10 included) until this runtime permission is
                // held. Manifest.permission.ACCESS_LOCAL_NETWORK is present in
                // the API 37 android.jar; there is no older-SDK fallback here.
                "localNetworkGranted" -> result.success(hasLocalNetwork())
                "requestLocalNetwork" -> {
                    try {
                        if (hasLocalNetwork()) {
                            result.success(true)
                        } else {
                            // The dialog answers asynchronously; Dart re-checks
                            // with localNetworkGranted rather than waiting.
                            activity.requestPermissions(
                                arrayOf(Manifest.permission.ACCESS_LOCAL_NETWORK),
                                REQUEST_LOCAL_NETWORK,
                            )
                            result.success(true)
                        }
                    } catch (e: Exception) {
                        result.success(false)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    /// Granted when the permission is not declared on this build (the OS
    /// then cannot gate it) so the relay never hard-fails on an old manifest.
    private fun hasLocalNetwork(): Boolean = try {
        val declared = activity.packageManager
            .getPackageInfo(activity.packageName, PackageManager.GET_PERMISSIONS)
            .requestedPermissions
            ?.contains(Manifest.permission.ACCESS_LOCAL_NETWORK) == true
        !declared || activity.checkSelfPermission(Manifest.permission.ACCESS_LOCAL_NETWORK) ==
            PackageManager.PERMISSION_GRANTED
    } catch (e: Exception) {
        true
    }

    companion object {
        const val CHANNEL = "pocketassistant/devtools"
        private const val REQUEST_LOCAL_NETWORK = 3
    }
}
