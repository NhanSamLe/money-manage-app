package vn.lima.app

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File

/** Own subclass so the manifest entry never collides with a plugin's FileProvider declaration. */
class LimaUpdateFileProvider : FileProvider()

/**
 * In-app update (same flow as MoMa): hands a downloaded APK in cache/updates (see res/xml/lima_update_paths.xml) to
 * the system installer. Only files inside that folder are accepted, and an APK whose package name is not LiMa's is
 * refused before the installer opens. Android itself also refuses a different package name or signing key.
 */
object ApkInstaller {
    private const val CHANNEL = "lima/updater"

    fun attach(messenger: BinaryMessenger, context: Context) {
        val app = context.applicationContext
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "updateDir" -> result.success(updateDir(app).absolutePath)
                "canInstall" -> result.success(canInstall(app))
                "openInstallSettings" -> result.success(openInstallSettings(app))
                "install" -> {
                    val path = call.argument<String>("path")
                    result.success(if (path == null) "error" else install(app, File(path)))
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun updateDir(context: Context): File = File(context.cacheDir, "updates").apply { mkdirs() }

    private fun canInstall(context: Context): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.O || context.packageManager.canRequestPackageInstalls()

    private fun openInstallSettings(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        return try {
            val intent = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${context.packageName}"))
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(intent)
            true
        } catch (e: ActivityNotFoundException) {
            false
        }
    }

    @Suppress("DEPRECATION")
    private fun archivePackage(context: Context, apk: File): String? = try {
        context.packageManager.getPackageArchiveInfo(apk.absolutePath, 0)?.packageName
    } catch (e: Exception) {
        null
    }

    private fun install(context: Context, apk: File): String {
        val dir = updateDir(context).canonicalFile
        val file = try { apk.canonicalFile } catch (e: Exception) { return "error" }
        if (file.parentFile != dir || !file.isFile || !file.name.endsWith(".apk")) return "error"
        if (archivePackage(context, file) != context.packageName) {
            file.delete()
            return "wrong_package"
        }
        if (!canInstall(context)) return "needs_permission"
        return try {
            val uri = FileProvider.getUriForFile(context, "${context.packageName}.lima_update", file)
            val intent = Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, "application/vnd.android.package-archive")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(intent)
            "started"
        } catch (e: Exception) {
            "error"
        }
    }
}
