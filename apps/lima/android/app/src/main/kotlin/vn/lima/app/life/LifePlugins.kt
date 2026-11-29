package vn.lima.app.life

import android.app.Activity
import android.app.AppOpsManager
import android.app.usage.UsageEvents
import android.app.usage.UsageStatsManager
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PersistableBundle
import android.os.Process
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import android.speech.RecognizerIntent
import android.util.Base64
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import vn.lima.app.widgets.WidgetsBridge
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Registers the phase-2 channels (D-033). No channel logs payloads; nothing here touches the network. */
object LifePlugins {
    fun register(activity: FragmentActivity, engine: FlutterEngine) {
        val m = engine.dartExecutor.binaryMessenger
        MethodChannel(m, "lima/speech").setMethodCallHandler(SpeechBridge(activity))
        MethodChannel(m, "lima/clip").setMethodCallHandler(ClipBridge(activity.applicationContext))
        MethodChannel(m, "lima/biokey").setMethodCallHandler(BioKeyBridge(activity))
        MethodChannel(m, "lima/usage").setMethodCallHandler(UsageBridge(activity))
        MethodChannel(m, "lima/health").setMethodCallHandler(HealthBridge(activity))
        MethodChannel(m, "lima/widgets").setMethodCallHandler(WidgetsBridge(activity))
    }
}

/** Activity results routed from MainActivity.onActivityResult. */
object ActivityResults {
    private val waiting = HashMap<Int, (Int, Intent?) -> Unit>()
    fun expect(code: Int, cb: (Int, Intent?) -> Unit) {
        waiting[code] = cb
    }
    fun dispatch(code: Int, resultCode: Int, data: Intent?) {
        waiting.remove(code)?.invoke(resultCode, data)
    }
}

/**
 * Voice input through the system recognizer (RecognizerIntent): LiMa itself never records audio, so it needs no
 * microphone permission. Returns the best transcript or null.
 */
class SpeechBridge(private val activity: Activity) : MethodChannel.MethodCallHandler {
    companion object {
        const val REQ = 7601
    }

    override fun onMethodCall(call: io.flutter.plugin.common.MethodCall, result: MethodChannel.Result) {
        if (call.method != "listen") return result.notImplemented()
        val i = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
            .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            .putExtra(RecognizerIntent.EXTRA_LANGUAGE, "vi-VN")
            .putExtra(RecognizerIntent.EXTRA_PROMPT, call.argument<String>("prompt") ?: "Nói với LiMa")
            .putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
        if (i.resolveActivity(activity.packageManager) == null) return result.success(null)
        ActivityResults.expect(REQ) { code, data ->
            val text = if (code == Activity.RESULT_OK) data?.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)?.firstOrNull() else null
            result.success(text)
        }
        @Suppress("DEPRECATION")
        activity.startActivityForResult(i, REQ)
    }
}

/**
 * Vault clipboard: the copy is flagged sensitive (hidden from the clipboard preview / keyboard suggestions on Android
 * 13+) and cleared after [clearAfterMs] unless something else was copied meanwhile.
 */
class ClipBridge(private val ctx: Context) : MethodChannel.MethodCallHandler {
    companion object {
        const val LABEL = "LiMa két"
        private val main = Handler(Looper.getMainLooper())
    }

    override fun onMethodCall(call: io.flutter.plugin.common.MethodCall, result: MethodChannel.Result) {
        val cm = ctx.getSystemService(ClipboardManager::class.java) ?: return result.success(false)
        when (call.method) {
            "copySensitive" -> {
                val clip = ClipData.newPlainText(LABEL, call.argument<String>("text") ?: "")
                clip.description.extras = PersistableBundle().apply {
                    if (Build.VERSION.SDK_INT >= 33) putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true)
                    else putBoolean("android.content.extra.IS_SENSITIVE", true)
                }
                cm.setPrimaryClip(clip)
                val after = (call.argument<Int>("clearAfterMs") ?: 30_000).toLong().coerceIn(5_000, 120_000)
                main.postDelayed({ clearIfOurs(cm) }, after)
                result.success(true)
            }
            "clear" -> result.success(clearIfOurs(cm))
            else -> result.notImplemented()
        }
    }

    private fun clearIfOurs(cm: ClipboardManager): Boolean {
        return try {
            if (cm.primaryClipDescription?.label?.toString() != LABEL) return false
            if (Build.VERSION.SDK_INT >= 28) cm.clearPrimaryClip() else cm.setPrimaryClip(ClipData.newPlainText("", ""))
            true
        } catch (_: Exception) {
            false
        }
    }
}

/**
 * Biometric unlock for the vault / journal. A per-feature AES-256-GCM key lives in the Android Keystore, usable only
 * after a strong biometric for that one operation, and invalidated when biometrics change (new fingerprint/face).
 * The Dart side stores only the Keystore-wrapped blob; the master key never leaves memory unwrapped.
 */
class BioKeyBridge(private val activity: FragmentActivity) : MethodChannel.MethodCallHandler {
    private fun alias(name: String) = "lima_bio_" + name.filter { it.isLetterOrDigit() }.take(24)

    override fun onMethodCall(call: io.flutter.plugin.common.MethodCall, result: MethodChannel.Result) {
        val name = call.argument<String>("name") ?: ""
        try {
            when (call.method) {
                "available" -> result.success(
                    BiometricManager.from(activity).canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG) == BiometricManager.BIOMETRIC_SUCCESS
                )
                "enroll" -> {
                    val secret = Base64.decode(call.argument<String>("secret") ?: "", Base64.NO_WRAP)
                    val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                    cipher.init(Cipher.ENCRYPT_MODE, newKey(alias(name)))
                    prompt(cipher, call.argument<String>("title") ?: "Bật mở khóa sinh trắc", negativeFor(name), result) { c ->
                        val ct = c.doFinal(secret)
                        java.util.Arrays.fill(secret, 0)
                        Base64.encodeToString(c.iv + ct, Base64.NO_WRAP)
                    }
                }
                "unlock" -> {
                    val blob = Base64.decode(call.argument<String>("blob") ?: "", Base64.NO_WRAP)
                    if (blob.size < 28) return result.error("BAD_BLOB", null, null)
                    val key = existingKey(alias(name)) ?: return result.error("NO_KEY", null, null)
                    val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                    try {
                        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, blob.copyOfRange(0, 12)))
                    } catch (e: KeyPermanentlyInvalidatedException) {
                        delete(alias(name))
                        return result.error("INVALIDATED", null, null)
                    }
                    prompt(cipher, call.argument<String>("title") ?: "Mở khóa", negativeFor(name), result) { c ->
                        Base64.encodeToString(c.doFinal(blob.copyOfRange(12, blob.size)), Base64.NO_WRAP)
                    }
                }
                "remove" -> {
                    delete(alias(name))
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (e: KeyPermanentlyInvalidatedException) {
            delete(alias(name))
            result.error("INVALIDATED", null, null)
        } catch (e: Exception) {
            result.error("BIO_FAILED", e.javaClass.simpleName, null) // class name only, never data
        }
    }

    private fun keyStore() = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
    private fun existingKey(a: String): SecretKey? = keyStore().getKey(a, null) as SecretKey?
    private fun delete(a: String) {
        try {
            keyStore().deleteEntry(a)
        } catch (_: Exception) {
        }
    }

    private fun newKey(a: String): SecretKey {
        delete(a)
        val b = KeyGenParameterSpec.Builder(a, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setUserAuthenticationRequired(true)
            .setInvalidatedByBiometricEnrollment(true)
        if (Build.VERSION.SDK_INT >= 30) b.setUserAuthenticationParameters(0, KeyProperties.AUTH_BIOMETRIC_STRONG)
        val g = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        g.init(b.build())
        return g.generateKey()
    }

    /** The app lock falls back to the PIN; the vault / journal fall back to their own password. */
    private fun negativeFor(name: String) = if (name == "applock") "Dùng mã PIN" else "Dùng mật khẩu"

    private fun prompt(cipher: Cipher, title: String, negative: String, result: MethodChannel.Result, use: (Cipher) -> String) {
        var done = false
        val cb = object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(r: BiometricPrompt.AuthenticationResult) {
                if (done) return
                done = true
                try {
                    result.success(use(r.cryptoObject?.cipher ?: return result.error("BIO_FAILED", null, null)))
                } catch (e: Exception) {
                    result.error("BIO_FAILED", e.javaClass.simpleName, null)
                }
            }
            override fun onAuthenticationError(code: Int, msg: CharSequence) {
                if (done) return
                done = true
                result.error("CANCELLED", null, null)
            }
        }
        val info = BiometricPrompt.PromptInfo.Builder().setTitle(title).setNegativeButtonText(negative)
            .setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG).build()
        BiometricPrompt(activity, ContextCompat.getMainExecutor(activity), cb).authenticate(info, BiometricPrompt.CryptoObject(cipher))
    }
}

/**
 * Phone usage (UsageStatsManager). Reads foreground intervals and unlocks for a time window and returns them to Dart,
 * which aggregates per day and category ON THE DEVICE. Nothing is stored here; only aggregates leave the phone.
 */
class UsageBridge(private val activity: Activity) : MethodChannel.MethodCallHandler {
    override fun onMethodCall(call: io.flutter.plugin.common.MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "hasAccess" -> result.success(hasAccess(activity))
            "openSettings" -> {
                activity.startActivity(Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS))
                result.success(null)
            }
            "read" -> {
                if (!hasAccess(activity)) return result.error("NO_ACCESS", null, null)
                val from = (call.argument<Number>("from") ?: 0).toLong()
                val to = (call.argument<Number>("to") ?: 0).toLong()
                if (to <= from || to - from > 8L * 86_400_000) return result.error("BAD_RANGE", null, null)
                Thread {
                    val out = try {
                        read(activity, from, to)
                    } catch (_: Exception) {
                        null
                    }
                    activity.runOnUiThread { if (out == null) result.error("READ_FAILED", null, null) else result.success(out) }
                }.start()
            }
            else -> result.notImplemented()
        }
    }

    companion object {
        fun hasAccess(ctx: Context): Boolean {
            val ops = ctx.getSystemService(AppOpsManager::class.java) ?: return false
            @Suppress("DEPRECATION")
            val mode = if (Build.VERSION.SDK_INT >= 29) ops.unsafeCheckOpNoThrow(AppOpsManager.OPSTR_GET_USAGE_STATS, Process.myUid(), ctx.packageName)
            else ops.checkOpNoThrow(AppOpsManager.OPSTR_GET_USAGE_STATS, Process.myUid(), ctx.packageName)
            return mode == AppOpsManager.MODE_ALLOWED
        }

        /** {"sessions": [{"pkg", "start", "end"}], "unlocks": [ms]} for [from, to). */
        fun read(ctx: Context, from: Long, to: Long): Map<String, Any> {
            val usm = ctx.getSystemService(UsageStatsManager::class.java)
            val events = usm.queryEvents(from, to)
            val open = HashMap<String, Long>()
            val sessions = ArrayList<Map<String, Any>>()
            val unlocks = ArrayList<Long>()
            val e = UsageEvents.Event()
            while (events.hasNextEvent()) {
                events.getNextEvent(e)
                when (e.eventType) {
                    UsageEvents.Event.ACTIVITY_RESUMED -> open[e.packageName] = e.timeStamp
                    UsageEvents.Event.ACTIVITY_PAUSED, UsageEvents.Event.ACTIVITY_STOPPED -> {
                        val s = open.remove(e.packageName)
                        if (s != null && e.timeStamp > s) sessions.add(mapOf("pkg" to e.packageName, "start" to s, "end" to e.timeStamp))
                    }
                    UsageEvents.Event.SCREEN_NON_INTERACTIVE -> {
                        for ((pkg, s) in open) if (e.timeStamp > s) sessions.add(mapOf("pkg" to pkg, "start" to s, "end" to e.timeStamp))
                        open.clear()
                    }
                    UsageEvents.Event.KEYGUARD_HIDDEN -> unlocks.add(e.timeStamp)
                }
            }
            val end = minOf(to, System.currentTimeMillis())
            for ((pkg, s) in open) if (end > s) sessions.add(mapOf("pkg" to pkg, "start" to s, "end" to end))
            return mapOf("sessions" to sessions.filter { it["pkg"] != ctx.packageName }, "unlocks" to unlocks)
        }
    }
}
