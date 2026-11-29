package vn.lima.app.autofill

import android.app.Activity
import android.content.ComponentName
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.net.Uri
import android.os.Build
import android.provider.DocumentsContract
import android.provider.Settings
import android.util.Base64
import android.view.autofill.AutofillManager
import androidx.fragment.app.FragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import vn.lima.app.life.ActivityResults
import java.io.ByteArrayOutputStream

/**
 * "lima/autofill": the Flutter vault page ↔ the native autofill side. Only ciphertext, the wrapped envelope and the
 * Keystore-wrapped biometric blob cross it, plus the data key when the owner unlocks the vault in the app (kept in
 * [VaultSession] memory for the auto-lock window). Payloads are never logged.
 */
class AutofillChannel(private val activity: FragmentActivity) : MethodChannel.MethodCallHandler {
    companion object {
        private const val REQ_CSV = 7611

        fun register(activity: FragmentActivity, engine: FlutterEngine) {
            MethodChannel(engine.dartExecutor.binaryMessenger, "lima/autofill").setMethodCallHandler(AutofillChannel(activity))
        }
    }

    private val ctx get() = activity.applicationContext

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "status" -> result.success(status())
                "openSettings" -> {
                    val i = Intent(Settings.ACTION_REQUEST_SET_AUTOFILL_SERVICE).setData(Uri.parse("package:" + ctx.packageName))
                    try {
                        activity.startActivity(i)
                    } catch (_: Exception) {
                        activity.startActivity(Intent(Settings.ACTION_SETTINGS))
                    }
                    result.success(null)
                }
                "sync" -> {
                    val env = call.argument<String>("envelope")?.let { JSONObject(it) }
                    VaultStore.sync(ctx, env, JSONArray(call.argument<String>("rows") ?: "[]"))
                    VaultSession.reload(ctx)
                    result.success(null)
                }
                "pending" -> result.success(VaultStore.pending(ctx).map { mapOf("id" to it.id, "version" to it.version, "ciphertext" to it.ciphertext) })
                "ack" -> {
                    VaultStore.ack(ctx, call.argument<String>("id") ?: "", call.argument<Int>("version") ?: 1, call.argument<String>("ciphertext") ?: "")
                    result.success(null)
                }
                "queue" -> {
                    VaultStore.upsertPending(ctx, call.argument<String>("id") ?: "", 0, call.argument<String>("ciphertext") ?: "")
                    VaultSession.reload(ctx)
                    result.success(null)
                }
                "unlocked" -> {
                    val key = Base64.decode(call.argument<String>("key") ?: "", Base64.NO_WRAP)
                    val env = VaultStore.envelope(ctx)
                    if (key.size == 32 && env != null) {
                        try {
                            VaultSession.open(ctx, VaultCipher.check(key, env.optString("verifier")))
                        } catch (_: VaultLocked) {
                        }
                    }
                    key.fill(0)
                    result.success(VaultSession.isOpen())
                }
                "lock" -> {
                    VaultSession.lock()
                    result.success(null)
                }
                "setBioBlob" -> {
                    VaultStore.setBioBlob(ctx, call.argument<String>("blob"))
                    result.success(null)
                }
                "setLockMinutes" -> {
                    VaultStore.setLockMinutes(ctx, call.argument<Int>("minutes") ?: VaultStore.DEFAULT_LOCK_MINUTES)
                    result.success(null)
                }
                "clearNever" -> {
                    VaultStore.clearNever(ctx)
                    result.success(null)
                }
                "forget" -> {
                    VaultSession.lock()
                    VaultStore.clear(ctx)
                    result.success(null)
                }
                "appInfo" -> result.success(appInfo(call.argument<List<String>>("packages") ?: emptyList()))
                "pickCsv" -> pickCsv(result)
                "deleteDocument" -> result.success(deleteDocument(call.argument<String>("uri")))
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            result.error("AUTOFILL_FAILED", e.javaClass.simpleName, null) // class name only, never data
        }
    }

    private fun status(): Map<String, Any?> {
        val am = if (Build.VERSION.SDK_INT >= 26) ctx.getSystemService(AutofillManager::class.java) else null
        val supported = am?.isAutofillSupported == true
        val enabled = try {
            am?.hasEnabledAutofillServices() == true
        } catch (_: Exception) {
            false
        }
        return mapOf(
            "supported" to supported,
            "enabled" to enabled,
            "lockMinutes" to VaultStore.lockMinutes(ctx),
            "never" to VaultStore.never(ctx).size,
            "pending" to VaultStore.pending(ctx).size,
            "open" to VaultSession.isOpen(),
            "service" to ComponentName(ctx, LimaAutofillService::class.java).flattenToShortString(),
        )
    }

    private fun appInfo(pkgs: List<String>): Map<String, Map<String, String>> {
        val pm = ctx.packageManager
        val out = HashMap<String, Map<String, String>>()
        for (p in pkgs.take(50)) {
            try {
                @Suppress("DEPRECATION")
                val ai = pm.getApplicationInfo(p, 0)
                val d = pm.getApplicationIcon(ai)
                val size = 96
                val bmp = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
                d.setBounds(0, 0, size, size)
                d.draw(Canvas(bmp))
                val bos = ByteArrayOutputStream()
                bmp.compress(Bitmap.CompressFormat.PNG, 100, bos)
                out[p] = mapOf("name" to pm.getApplicationLabel(ai).toString(), "icon" to Base64.encodeToString(bos.toByteArray(), Base64.NO_WRAP))
            } catch (_: Exception) {
                // not installed / not visible: the page shows the package name
            }
        }
        return out
    }

    /** System file picker (no storage permission). Returns {uri, text}; the text stays in memory only. */
    private fun pickCsv(result: MethodChannel.Result) {
        val i = Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*")
            .putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("text/csv", "text/comma-separated-values", "text/plain", "application/csv", "application/vnd.ms-excel"))
        ActivityResults.expect(REQ_CSV) { code, data ->
            val uri = data?.data
            if (code != Activity.RESULT_OK || uri == null) return@expect result.success(null)
            Thread {
                val text = try {
                    ctx.contentResolver.openInputStream(uri)?.use { s ->
                        val bytes = s.readBytes()
                        if (bytes.size > 5_000_000) null else String(bytes, Charsets.UTF_8)
                    }
                } catch (_: Exception) {
                    null
                }
                activity.runOnUiThread { result.success(if (text == null) null else mapOf("uri" to uri.toString(), "text" to text)) }
            }.start()
        }
        @Suppress("DEPRECATION")
        activity.startActivityForResult(i, REQ_CSV)
    }

    private fun deleteDocument(uri: String?): Boolean = try {
        DocumentsContract.deleteDocument(ctx.contentResolver, Uri.parse(uri ?: return false))
    } catch (_: Exception) {
        false
    }
}
