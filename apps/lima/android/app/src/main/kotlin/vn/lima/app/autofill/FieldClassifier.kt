package vn.lima.app.autofill

import java.text.Normalizer
import java.util.Locale

enum class FieldKind { USERNAME, MAYBE_USERNAME, PASSWORD, NONE }

/** What the parser knows about one editable view (pure data so the rules are unit-tested on the JVM). */
data class FieldInfo(
    val hints: List<String> = emptyList(),
    val inputType: Int = 0,
    val idEntry: String? = null,
    val hint: String? = null,
    val htmlTag: String? = null,
    val htmlAttrs: Map<String, String> = emptyMap(),
    val className: String? = null,
)

/**
 * Login-field detection. Order: explicit autofill hints / HTML autocomplete → HTML input type → Android inputType →
 * words in the view id, hint or HTML name. One-time codes, search boxes, captchas and PINs are never treated as
 * credentials, so LiMa never offers a password for them.
 */
object FieldClassifier {
    // android.text.InputType values (copied so this file stays plain JVM).
    private const val CLASS_MASK = 0x0000000f
    private const val VARIATION_MASK = 0x00000ff0
    private const val CLASS_TEXT = 0x00000001
    private const val CLASS_NUMBER = 0x00000002
    private const val CLASS_PHONE = 0x00000003
    private const val TEXT_PASSWORD = 0x00000080
    private const val TEXT_VISIBLE_PASSWORD = 0x00000090
    private const val TEXT_WEB_PASSWORD = 0x000000e0
    private const val TEXT_EMAIL = 0x00000020
    private const val TEXT_WEB_EMAIL = 0x000000d0
    private const val NUMBER_PASSWORD = 0x00000010

    private val passwordHints = setOf("password", "current-password", "new-password", "newpassword", "currentpassword")
    private val usernameHints = setOf("username", "emailaddress", "email", "newusername", "new-username", "login")
    private val phoneHints = setOf("phone", "phonenumber", "tel", "phonenational")

    private val excluded = listOf("otp", "one-time", "onetime", "captcha", "search", "verification", "verify", "2fa", "totp", "pin", "cvv", "cvc", "coupon", "promo", "ma xac", "ma otp", "tim kiem", "confirm", "xac nhan", "nhap lai", "repeat", "retype")
    private val passwordWords = listOf("password", "passwd", "passwort", "pwd", "pass", "mat khau", "matkhau", "mk")
    private val userWords = listOf("username", "user", "email", "e-mail", "login", "account", "userid", "user_id", "tai khoan", "taikhoan", "ten dang nhap", "tendangnhap", "dang nhap", "so dien thoai", "sdt", "phone", "mobile")

    fun classify(f: FieldInfo): FieldKind {
        val hints = f.hints.map { it.lowercase(Locale.ROOT).replace("_", "").replace(" ", "") }
        val ac = f.htmlAttrs["autocomplete"]?.lowercase(Locale.ROOT)?.split(' ')?.lastOrNull()
        if (ac == "one-time-code" || hints.any { it.contains("otp") || it == "smsotpcode" }) return FieldKind.NONE
        if (hints.any { it in passwordHints } || ac == "current-password" || ac == "new-password") return FieldKind.PASSWORD
        if (hints.any { it in usernameHints } || ac == "username" || ac == "email") return FieldKind.USERNAME

        val htmlType = f.htmlAttrs["type"]?.lowercase(Locale.ROOT)
        if (f.htmlTag != null) {
            if (!f.htmlTag.equals("input", ignoreCase = true)) return FieldKind.NONE
            when (htmlType) {
                "password" -> return if (isExcluded(f)) FieldKind.NONE else FieldKind.PASSWORD
                "email" -> return FieldKind.USERNAME
                "hidden", "submit", "button", "checkbox", "radio", "file", "image", "reset", "range", "color", "date", "number", "search", "url" -> return FieldKind.NONE
            }
        }

        val cls = f.inputType and CLASS_MASK
        val variation = f.inputType and VARIATION_MASK
        val words = text(f)
        if (cls == CLASS_TEXT && (variation == TEXT_PASSWORD || variation == TEXT_WEB_PASSWORD || variation == TEXT_VISIBLE_PASSWORD)) {
            return if (isExcluded(f)) FieldKind.NONE else FieldKind.PASSWORD
        }
        if (cls == CLASS_NUMBER && variation == NUMBER_PASSWORD) {
            // numeric "password" fields are usually PINs / OTPs: only when the view says it is the password
            return if (!isExcluded(f) && passwordWords.any { has(words, it) }) FieldKind.PASSWORD else FieldKind.NONE
        }
        if (isExcluded(f)) return FieldKind.NONE
        if (cls == CLASS_TEXT && (variation == TEXT_EMAIL || variation == TEXT_WEB_EMAIL)) return FieldKind.USERNAME
        if (hints.any { it in phoneHints } || cls == CLASS_PHONE) return FieldKind.MAYBE_USERNAME
        if (cls == CLASS_TEXT || cls == 0) {
            if (passwordWords.any { has(words, it) } && userWords.none { has(words, it) }) return FieldKind.PASSWORD
            if (userWords.any { has(words, it) }) return FieldKind.USERNAME
            return FieldKind.MAYBE_USERNAME.takeIf { isTextEditor(f) } ?: FieldKind.NONE
        }
        return FieldKind.NONE
    }

    private fun isTextEditor(f: FieldInfo): Boolean {
        if (f.htmlTag != null) return f.htmlAttrs["type"].let { it == null || it.equals("text", true) || it.equals("tel", true) }
        return f.className?.contains("EditText") == true || (f.inputType and CLASS_MASK) == CLASS_TEXT
    }

    private fun isExcluded(f: FieldInfo): Boolean {
        val w = text(f)
        return excluded.any { has(w, it) }
    }

    /** id / hint / HTML name, lowercase, Vietnamese accents removed, separators as spaces. */
    fun text(f: FieldInfo): String {
        val raw = listOfNotNull(f.idEntry, f.hint, f.htmlAttrs["name"], f.htmlAttrs["id"], f.htmlAttrs["placeholder"], f.htmlAttrs["aria-label"]).joinToString(" ")
        val camel = raw.replace(Regex("([a-z])([A-Z])"), "$1 $2")
        val noAccents = Normalizer.normalize(camel.replace('đ', 'd').replace('Đ', 'D'), Normalizer.Form.NFD).replace(Regex("\\p{M}+"), "")
        return " " + noAccents.lowercase(Locale.ROOT).replace(Regex("[^a-z0-9]+"), " ").trim() + " "
    }

    /** Whole-word (or whole-phrase) match on the [text] form. */
    private fun has(words: String, w: String): Boolean {
        val needle = " " + w.lowercase(Locale.ROOT).replace(Regex("[^a-z0-9]+"), " ").trim() + " "
        return words.contains(needle)
    }
}
