package app.pocketassistant

import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest

/// The parts of updating only Android can do: read the installed version, check
/// the APK before the system sees it, and open the installer.
class UpdateChannel(private val context: Context) {

    companion object {
        const val CHANNEL = "pocketassistant/update"
    }

    fun register(engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "version" -> result.success(version())
                "install" -> {
                    val path = call.argument<String>("path")
                    val sha256 = call.argument<String>("sha256")
                    val versionCode = call.argument<Number>("versionCode")?.toInt()
                    if (path == null || sha256 == null || versionCode == null) {
                        result.error("bad_args", "path, sha256 and versionCode are required", null)
                    } else {
                        try {
                            result.success(install(File(path), sha256, versionCode))
                        } catch (e: Exception) {
                            result.error("update_failed", e.message, null)
                        }
                    }
                }
                "openInstallSettings" -> {
                    try {
                        openInstallSettings()
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("settings_failed", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun version(): Map<String, Any> {
        val info = context.packageManager.getPackageInfo(context.packageName, 0)
        return mapOf(
            "versionCode" to info.longVersionCode,
            "versionName" to (info.versionName ?: ""),
        )
    }

    /// Android checks the signature itself on install. Doing it first turns
    /// INSTALL_FAILED_UPDATE_INCOMPATIBLE into a message a person can act on,
    /// and keeps a swapped file from ever reaching the installer.
    private fun install(file: File, expectedSha: String, expectedVersionCode: Int): String {
        if (!context.packageManager.canRequestPackageInstalls()) return "permission"
        if (!file.isFile) throw IllegalArgumentException("The downloaded file is gone")
        if (sha256(file) != expectedSha.lowercase()) {
            throw SecurityException("The downloaded file does not match the release checksum")
        }
        val archive = context.packageManager.getPackageArchiveInfo(
            file.absolutePath,
            PackageManager.GET_SIGNING_CERTIFICATES,
        ) ?: throw IllegalArgumentException("The downloaded file is not an APK")
        if (archive.packageName != context.packageName) {
            throw SecurityException("The APK is for a different app")
        }
        if (archive.longVersionCode != expectedVersionCode.toLong()) {
            throw SecurityException("The APK version does not match the release")
        }
        val installed = context.packageManager.getPackageInfo(
            context.packageName,
            PackageManager.GET_SIGNING_CERTIFICATES,
        )
        val installedSigners = signers(installed)
        if (installedSigners.isEmpty() || signers(archive) != installedSigners) {
            throw SecurityException("The APK is signed with a different key; uninstall this build first")
        }
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.updates", file)
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        context.startActivity(intent)
        return "started"
    }

    private fun signers(info: PackageInfo): Set<String> =
        info.signingInfo?.apkContentsSigners
            ?.map { sha256(it.toByteArray()) }
            ?.toSet()
            ?: emptySet()

    private fun sha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val read = input.read(buffer)
                if (read <= 0) break
                digest.update(buffer, 0, read)
            }
        }
        return digest.digest().toHex()
    }

    private fun sha256(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).toHex()

    private fun ByteArray.toHex(): String =
        joinToString("") { "%02x".format(it.toInt() and 0xff) }

    private fun openInstallSettings() {
        val intent = Intent(
            Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
            Uri.parse("package:${context.packageName}"),
        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        context.startActivity(intent)
    }
}
