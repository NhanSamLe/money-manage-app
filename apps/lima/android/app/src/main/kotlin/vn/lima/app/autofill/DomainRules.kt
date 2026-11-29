package vn.lima.app.autofill

import java.net.IDN
import java.util.Locale

/**
 * Web-site identity for autofill (vault-autofill.md, "Matching rules").
 *
 * Two hosts are the same site only when their registrable domain (eTLD+1) is identical, after IDN → punycode
 * (so a Cyrillic "gооgle.com" becomes "xn--ggle-55da.com" and never equals "google.com"). The public-suffix list is a
 * small bundled subset: multi-label country suffixes common for LiMa's owner (".com.vn", ".co.uk", …) and shared
 * hosting suffixes where every customer gets a subdomain ("github.io", "web.app", …). Anything else uses the default
 * PSL rule (the last label is the suffix). Unknown cases fail closed: a host that is itself a public suffix, a single
 * label ("localhost") or an invalid name has no registrable domain and matches nothing.
 *
 * The same list and rules live in Dart (lib/features/vault/vault_autofill.dart); test/fixtures/autofill_domains.json
 * is checked by both test suites so they never drift apart.
 */
object DomainRules {
    val SUFFIXES: Set<String> = setOf(
        // Viet Nam
        "com.vn", "net.vn", "org.vn", "edu.vn", "gov.vn", "int.vn", "ac.vn", "biz.vn", "info.vn", "name.vn", "pro.vn",
        "health.vn", "io.vn", "id.vn",
        // UK, Australia, New Zealand, South Africa
        "co.uk", "org.uk", "me.uk", "ac.uk", "gov.uk", "ltd.uk", "plc.uk", "net.uk",
        "com.au", "net.au", "org.au", "edu.au", "gov.au", "id.au", "asn.au",
        "co.nz", "net.nz", "org.nz", "govt.nz", "ac.nz", "co.za", "org.za", "gov.za", "ac.za",
        // Asia
        "co.jp", "ne.jp", "or.jp", "ac.jp", "go.jp", "co.kr", "or.kr", "ne.kr", "go.kr", "ac.kr",
        "com.cn", "net.cn", "org.cn", "gov.cn", "edu.cn", "com.hk", "net.hk", "org.hk", "edu.hk", "gov.hk",
        "com.tw", "net.tw", "org.tw", "edu.tw", "gov.tw", "com.sg", "net.sg", "org.sg", "edu.sg", "gov.sg",
        "com.my", "net.my", "org.my", "edu.my", "gov.my", "co.th", "in.th", "or.th", "ac.th", "go.th",
        "co.id", "or.id", "ac.id", "go.id", "web.id", "my.id", "com.ph", "net.ph", "org.ph", "edu.ph", "gov.ph",
        "co.in", "net.in", "org.in", "firm.in", "gen.in", "ind.in", "ac.in", "edu.in", "gov.in",
        "com.kh", "edu.kh", "gov.kh", "com.la", "edu.la", "gov.la", "com.mm", "com.bd", "com.pk", "com.np", "com.lk",
        // Americas, Europe, Middle East, Africa
        "com.br", "net.br", "org.br", "gov.br", "com.ar", "com.mx", "com.co", "com.pe", "com.ve", "com.uy",
        "com.tr", "gov.tr", "com.ua", "com.pl", "com.ru", "com.sa", "com.eg", "com.ng", "co.ke", "co.il", "com.qa", "co.ae",
        // shared hosting: every customer gets a subdomain, so "a.github.io" and "b.github.io" are different sites
        "github.io", "gitlab.io", "blogspot.com", "herokuapp.com", "appspot.com", "firebaseapp.com", "web.app",
        "pages.dev", "workers.dev", "vercel.app", "netlify.app", "azurewebsites.net", "cloudfront.net",
        "s3.amazonaws.com", "onrender.com", "fly.dev", "glitch.me", "ngrok.io", "ngrok-free.app", "surge.sh",
        "wixsite.com", "weebly.com", "myshopify.com", "carrd.co", "repl.co", "replit.app", "translate.goog",
    )

    private val ipv4 = Regex("^\\d{1,3}(\\.\\d{1,3}){3}$")
    private val label = Regex("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$")

    /** "https://User@Accounts.Google.com:443/x" → "accounts.google.com"; IDN → punycode; null when not a host name. */
    fun normalizeHost(raw: String?): String? {
        var s = raw?.trim()?.lowercase(Locale.ROOT) ?: return null
        if (s.isEmpty()) return null
        val scheme = s.indexOf("://")
        if (scheme >= 0) s = s.substring(scheme + 3)
        s = s.substringBefore('/').substringBefore('?').substringBefore('#').substringAfterLast('@')
        if (s.startsWith("[")) return null // IPv6 literal: never autofilled by domain
        s = s.substringBefore(':').trimEnd('.')
        if (s.isEmpty() || s.length > 253) return null
        val ascii = try {
            IDN.toASCII(s, IDN.ALLOW_UNASSIGNED).lowercase(Locale.ROOT)
        } catch (_: IllegalArgumentException) {
            return null
        }
        if (ascii.isEmpty() || ascii.length > 253) return null
        if (ipv4.matches(ascii)) return ascii
        if (ascii.split('.').any { !label.matches(it) }) return null
        return ascii
    }

    /** eTLD+1 ("accounts.google.com" → "google.com", "shop.abc.com.vn" → "abc.com.vn"); an IPv4 stays itself. */
    fun registrable(raw: String?): String? {
        val h = normalizeHost(raw) ?: return null
        if (ipv4.matches(h)) return h
        val labels = h.split('.')
        if (labels.size < 2) return null
        for (i in labels.indices) {
            val candidate = labels.subList(i, labels.size).joinToString(".")
            if (candidate in SUFFIXES) return if (i == 0) null else labels.subList(i - 1, labels.size).joinToString(".")
        }
        return labels.takeLast(2).joinToString(".")
    }

    /** Same registrable domain, both valid. No fuzzy matching, no prefix/suffix tricks. */
    fun sameSite(a: String?, b: String?): Boolean {
        val ra = registrable(a) ?: return false
        return ra == registrable(b)
    }
}
