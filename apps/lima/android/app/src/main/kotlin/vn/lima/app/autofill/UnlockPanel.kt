package vn.lima.app.autofill

import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Handler
import android.os.Looper
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.text.InputType
import android.util.Base64
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import vn.lima.app.R
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** LiMa look for the native autofill screens: bottom card, 4-px grid (8/12/16/24 dp), LiMa palette (day/night). */
object AfUi {
    fun dp(a: FragmentActivity, v: Int) = (v * a.resources.displayMetrics.density).toInt()
    fun color(a: FragmentActivity, id: Int) = ContextCompat.getColor(a, id)

    /** FLAG_SECURE + dimmed backdrop + a bottom card; returns the card to fill. */
    fun sheet(a: FragmentActivity, onOutside: () -> Unit): LinearLayout {
        a.window.setFlags(WindowManager.LayoutParams.FLAG_SECURE, WindowManager.LayoutParams.FLAG_SECURE)
        val root = FrameLayout(a).apply {
            setBackgroundColor(Color.argb(0x66, 0, 0, 0))
            setOnClickListener { onOutside() }
        }
        val card = LinearLayout(a).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(a, 24), dp(a, 24), dp(a, 24), dp(a, 24))
            background = GradientDrawable().apply {
                setColor(color(a, R.color.lima_w_bg))
                cornerRadii = floatArrayOf(dp(a, 24).toFloat(), dp(a, 24).toFloat(), dp(a, 24).toFloat(), dp(a, 24).toFloat(), 0f, 0f, 0f, 0f)
            }
            isClickable = true
        }
        val scroll = ScrollView(a).apply { addView(card) }
        root.addView(scroll, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.BOTTOM))
        a.setContentView(root)
        return card
    }

    fun text(a: FragmentActivity, s: String, size: Float, bold: Boolean = false, muted: Boolean = false): TextView = TextView(a).apply {
        text = s
        textSize = size
        setTextColor(color(a, if (muted) R.color.lima_w_muted else R.color.lima_w_ink))
        if (bold) setTypeface(typeface, Typeface.BOLD)
    }

    fun space(a: FragmentActivity, h: Int) = View(a).apply { layoutParams = LinearLayout.LayoutParams(1, dp(a, h)) }

    fun button(a: FragmentActivity, s: String, primary: Boolean, onClick: () -> Unit): Button = Button(a).apply {
        text = s
        isAllCaps = false
        textSize = 15f
        setTypeface(typeface, Typeface.BOLD)
        stateListAnimator = null
        setTextColor(if (primary) Color.WHITE else color(a, R.color.lima_w_ink))
        background = GradientDrawable().apply {
            cornerRadius = dp(a, 16).toFloat()
            if (primary) setColor(color(a, R.color.lima_w_primary)) else {
                setColor(Color.TRANSPARENT)
                setStroke(dp(a, 1), color(a, R.color.lima_w_border))
            }
        }
        layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(a, 48))
        setOnClickListener { onClick() }
    }
}

/**
 * Unlock block shared by the fill and save screens: biometric (Keystore key lima_bio_vault + BiometricPrompt
 * CryptoObject unwraps the cached wrapped data key) or the master password (Argon2id, bounded parameters). Either way
 * the key is checked against the verifier before [VaultSession.open]. Wrong password → inline Vietnamese error.
 */
class UnlockPanel(private val a: FragmentActivity, private val onOpen: () -> Unit) {
    private val main = Handler(Looper.getMainLooper())
    private lateinit var input: EditText
    private lateinit var error: TextView
    private lateinit var go: Button
    private var busy = false

    fun addTo(card: LinearLayout) {
        card.addView(AfUi.text(a, "Mật khẩu chính", 13f, bold = true))
        card.addView(AfUi.space(a, 8))
        input = EditText(a).apply {
            hint = "Nhập mật khẩu chính"
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
            importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
            imeOptions = EditorInfo.IME_ACTION_DONE or EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
            setTextColor(AfUi.color(a, R.color.lima_w_ink))
            setHintTextColor(AfUi.color(a, R.color.lima_w_muted))
            setPadding(AfUi.dp(a, 16), AfUi.dp(a, 12), AfUi.dp(a, 16), AfUi.dp(a, 12))
            background = GradientDrawable().apply {
                cornerRadius = AfUi.dp(a, 12).toFloat()
                setStroke(AfUi.dp(a, 1), AfUi.color(a, R.color.lima_w_border))
            }
            setOnEditorActionListener { _, id, _ -> if (id == EditorInfo.IME_ACTION_DONE) { submit(); true } else false }
        }
        card.addView(input, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        error = AfUi.text(a, "", 13f).apply {
            setTextColor(Color.parseColor("#D64545"))
            visibility = View.GONE
            setPadding(0, AfUi.dp(a, 4), 0, 0)
        }
        card.addView(error)
        card.addView(AfUi.space(a, 16))
        go = AfUi.button(a, "Mở két", true) { submit() }
        card.addView(go)
        if (bioReady()) {
            card.addView(AfUi.space(a, 8))
            card.addView(AfUi.button(a, "Dùng vân tay hoặc khuôn mặt", false) { biometric() })
        }
    }

    fun bioReady(): Boolean = VaultStore.bioBlob(a) != null &&
        BiometricManager.from(a).canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG) == BiometricManager.BIOMETRIC_SUCCESS

    private fun showError(s: String?) {
        error.text = s ?: ""
        error.visibility = if (s == null) View.GONE else View.VISIBLE
    }

    private fun submit() {
        if (busy) return
        val pw = input.text?.toString() ?: ""
        if (pw.isEmpty()) return showError("Bạn chưa nhập mật khẩu chính")
        val env = VaultStore.envelope(a) ?: return showError("Hãy mở LiMa một lần để tải két về máy")
        busy = true
        showError(null)
        go.text = "Đang mở…"
        go.isEnabled = false
        Thread {
            val res: String? = try {
                val kp = env.optJSONObject("kdf_params")
                val params = VaultCipher.boundedParams(kp?.optInt("m"), kp?.optInt("t"), kp?.optInt("p"))
                val key = VaultCipher.unlock(pw, env.optString("salt"), params, env.optString("wrapped_key"), env.optString("verifier"))
                VaultSession.open(a, key)
                key.fill(0)
                null
            } catch (e: VaultLocked) {
                if (e.tampered) "Dữ liệu két trên máy không hợp lệ" else "Mật khẩu chính không đúng"
            } catch (_: OutOfMemoryError) {
                "Máy không đủ bộ nhớ để mở két"
            } catch (_: Exception) {
                "Chưa mở được két"
            }
            main.post {
                busy = false
                go.isEnabled = true
                go.text = "Mở két"
                input.text?.clear()
                if (res == null) onOpen() else showError(res)
            }
        }.start()
    }

    fun biometric() {
        val blob = try {
            Base64.decode(VaultStore.bioBlob(a) ?: return, Base64.NO_WRAP)
        } catch (_: IllegalArgumentException) {
            return
        }
        if (blob.size < 28) return
        val cipher = try {
            val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            val key = ks.getKey("lima_bio_vault", null) as? SecretKey ?: return dropBio()
            Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, blob, 0, 12)) }
        } catch (_: KeyPermanentlyInvalidatedException) {
            return dropBio()
        } catch (_: Exception) {
            return
        }
        val cb = object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(r: BiometricPrompt.AuthenticationResult) {
                val c = r.cryptoObject?.cipher ?: return
                try {
                    val key = c.doFinal(blob, 12, blob.size - 12)
                    val env = VaultStore.envelope(a) ?: return showError("Hãy mở LiMa một lần để tải két về máy")
                    VaultSession.open(a, VaultCipher.check(key, env.optString("verifier")))
                    key.fill(0)
                    onOpen()
                } catch (_: Exception) {
                    dropBio()
                }
            }
        }
        val info = BiometricPrompt.PromptInfo.Builder().setTitle("Mở két LiMa").setNegativeButtonText("Dùng mật khẩu chính")
            .setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG).build()
        BiometricPrompt(a, ContextCompat.getMainExecutor(a), cb).authenticate(info, BiometricPrompt.CryptoObject(cipher))
    }

    /** Biometrics changed or the copy is stale: forget it, the owner types the master password. */
    private fun dropBio() {
        VaultStore.setBioBlob(a, null)
        showError("Sinh trắc trên máy đã thay đổi, hãy nhập mật khẩu chính")
    }
}
