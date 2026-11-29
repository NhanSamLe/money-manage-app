package vn.lima.app.autofill

import java.util.Locale

/** An app linked to a vault item: package name + SHA-256 of its signing certificate (lowercase hex, no colons). */
data class LinkedApp(val pkg: String, val certSha256: String)

/** One decrypted vault login (memory only, while the vault session is open). */
data class Credential(
    val id: String,
    val title: String,
    val username: String,
    val password: String,
    val apps: List<LinkedApp>,
    val domains: List<String>,
    val updated: String,
)

/** What is asking for credentials. */
sealed class Target {
    abstract val key: String
    abstract val label: String

    /** A native app, identified by package AND its current signing-certificate digests (incl. rotation history). */
    data class App(val pkg: String, val certs: Set<String>, val appLabel: String) : Target() {
        override val key get() = "app:$pkg"
        override val label get() = appLabel.ifBlank { pkg }
    }

    /** A web page in a trusted browser, identified by the registrable domain of ViewNode.webDomain. */
    data class Web(val domain: String, val host: String, val browser: String) : Target() {
        override val key get() = "web:$domain"
        override val label get() = domain
    }
}

/** Facts about the requesting package (read from PackageManager by [Targets]). */
data class PackageFacts(val pkg: String, val certs: Set<String>, val isSystem: Boolean, val installer: String?)

/**
 * Which packages may vouch for ViewNode.webDomain. Any app can put any string in webDomain, so a domain is only
 * believed when it comes from a known browser that is really that browser:
 * - pinned: the signing-certificate SHA-256 must be one Google lists for that browser in its privileged-browser list
 *   (https://www.gstatic.com/gpm-passkeys-privileged-apps/apps.json, fetched 2026-11-29);
 * - not in that list (Cốc Cốc, Mi Browser, OEM "com.android.browser"): only a system app or one installed by an app
 *   store (a side-loaded copy under the same name is refused).
 * Everything else is treated as an app: its own package + certificate, never a web domain.
 */
object BrowserPolicy {
    private const val CHROME = "f0fd6c5b410f25cb25c3b53346c8972fae30f8ee7411df910480ad6b2d60db83"
    private const val SAMSUNG = "34df0e7a9f1cf1892e45c056b4973cd81ccf148a4050d11aea4ac5a65f900a42"
    private const val FIREFOX = "a78b62a5165b4494b2fead9e76a280d22d937fee6251aece599446b2ea319b04"
    private const val FENIX = "5004779088e7f988d5bc5cc5f8798febf4f8cd084a1b2a46efd4c8ee4aeaf211"
    private const val EDGE = "01e1999710a82c2749b4d50c445dc85d670b6136089d0a766a73827c82a1eac9"
    private const val BRAVE = "9c2db70513515fdbfbbc585b3edf3d7123d4dc67c94ffd306361c1d79bbf18ac"
    private const val OPERA = "5d6afbf87f652af04647ada0df634cf22370900b164b09d50bd23aa2cb5285b8"
    private const val OPERA_MINI = "57acbc525f1b2ebd19196cd6f014397cc910fd18841e0ae850febc3e1e593ff2"
    private const val AOSP_BROWSER = "c9009d01ebf9f5d0302bc71b2fe9aa9a47a432bba17308a3111b75d7b2149025"

    val PINNED: Map<String, Set<String>> = mapOf(
        "com.android.chrome" to setOf(CHROME),
        "com.chrome.beta" to setOf("da633d34b69e63ae2103b49d53ce052fc5f7f3c53aab94fdc2a208bdfd14249c", "3d7a1223019aa39d9ea0e3436ab7c0896bfb4fb679f4de5fe7c23f326c8f994a"),
        "com.chrome.dev" to setOf("9044ee5fee4bbc5e21dd44665431c4eb1f1f71a32716a0bc927bcbb39233cabf", "3d7a1223019aa39d9ea0e3436ab7c0896bfb4fb679f4de5fe7c23f326c8f994a"),
        "com.chrome.canary" to setOf("2019dfa1fb23efbf70c5bcd1443c5beab04f3f2ff4366e9ac1e3457639a24cfc"),
        "com.sec.android.app.sbrowser" to setOf(SAMSUNG),
        "com.sec.android.app.sbrowser.beta" to setOf(SAMSUNG),
        "org.mozilla.firefox" to setOf(FIREFOX),
        "org.mozilla.firefox_beta" to setOf(FIREFOX),
        "org.mozilla.fenix" to setOf(FENIX),
        "com.microsoft.emmx" to setOf(EDGE),
        "com.microsoft.emmx.beta" to setOf(EDGE),
        "com.microsoft.emmx.dev" to setOf(EDGE),
        "com.microsoft.emmx.canary" to setOf(EDGE),
        "com.brave.browser" to setOf(BRAVE),
        "com.brave.browser_beta" to setOf(BRAVE),
        "com.brave.browser_nightly" to setOf(BRAVE),
        "com.opera.browser" to setOf(OPERA),
        "com.opera.browser.beta" to setOf(OPERA),
        "com.opera.mini.native" to setOf(OPERA_MINI),
        "com.opera.mini.native.beta" to setOf(OPERA_MINI),
        "com.android.browser" to setOf(AOSP_BROWSER),
    )

    /** Allow-listed browsers without a published certificate: trusted only as a system app or store install. */
    val UNPINNED: Set<String> = setOf("com.coccoc.trinhduyet", "com.coccoc.trinhduyet_beta", "com.mi.globalbrowser", "com.mi.globalbrowser.mini", "com.android.browser")

    val STORES: Set<String> = setOf("com.android.vending", "com.sec.android.app.samsungapps", "com.xiaomi.market", "com.xiaomi.mipicks", "com.huawei.appmarket")

    val ALL: Set<String> get() = PINNED.keys + UNPINNED

    fun isTrustedBrowser(f: PackageFacts): Boolean {
        PINNED[f.pkg]?.let { pins -> if (f.certs.any { it in pins }) return true }
        if (f.pkg in UNPINNED) return f.isSystem || f.installer in STORES
        return false
    }
}

object TargetMatcher {
    const val MAX_DATASETS = 5

    /** Browser with a trusted webDomain → Web; otherwise the requesting app itself. Null when nothing usable. */
    fun resolve(f: PackageFacts, webDomain: String?, appLabel: String): Target? {
        if (!webDomain.isNullOrBlank() && BrowserPolicy.isTrustedBrowser(f)) {
            val host = DomainRules.normalizeHost(webDomain) ?: return null
            val reg = DomainRules.registrable(host) ?: return null
            return Target.Web(reg, host, f.pkg)
        }
        // A browser page whose domain we cannot trust must never be offered the browser's "app" credentials either.
        if (!webDomain.isNullOrBlank() && f.pkg in BrowserPolicy.ALL) return null
        if (f.certs.isEmpty()) return null
        return Target.App(f.pkg, f.certs.map { it.lowercase(Locale.ROOT) }.toSet(), appLabel)
    }

    /** Exact package + matching certificate, or the same registrable domain. Nothing else, ever. */
    fun matches(c: Credential, t: Target): Boolean = when (t) {
        is Target.App -> c.apps.any { it.pkg == t.pkg && it.certSha256.lowercase(Locale.ROOT) in t.certs }
        is Target.Web -> c.domains.any { DomainRules.registrable(it) == t.domain }
    }

    /** Linked to this package name but signed by a different key: "app giả mạo", refuse to fill. */
    fun spoofed(c: Credential, t: Target): Boolean =
        t is Target.App && c.apps.any { it.pkg == t.pkg } && !matches(c, t)

    /** At most [MAX_DATASETS] matching logins, most recently updated first. */
    fun select(items: List<Credential>, t: Target): List<Credential> =
        items.filter { matches(it, t) }.sortedByDescending { it.updated }.take(MAX_DATASETS)

    /** The item a save for (target, username) would update: same target and same username (case-insensitive). */
    fun existingFor(items: List<Credential>, t: Target, username: String): Credential? {
        val u = username.trim().lowercase(Locale.ROOT)
        return items.filter { matches(it, t) }.firstOrNull { it.username.trim().lowercase(Locale.ROOT) == u }
    }

    fun normalizeCert(hex: String): String = hex.replace(":", "").trim().lowercase(Locale.ROOT)
}
