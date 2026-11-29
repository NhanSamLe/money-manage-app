package vn.lima.app.autofill

import org.json.JSONArray
import org.json.JSONObject
import java.time.Instant
import java.util.Locale

/**
 * The plaintext JSON inside one vault item's ciphertext (same schema as VaultItem in lib/features/vault/vault.dart):
 * {"title", "username", "password", "url", "note", "updated",
 *  "apps": [{"package", "cert_sha256"}], "domains": ["google.com", …], …unknown keys kept as they are}.
 * Decoding never throws on odd input: wrong types become empty values; apps without a certificate are dropped
 * (an app link without a certificate could be filled into a fake app, so it is never used).
 */
object ItemCodec {
    private val pkgRe = Regex("^[A-Za-z][A-Za-z0-9_]*(\\.[A-Za-z0-9_]+)+$")
    private val certRe = Regex("^[0-9a-f]{64}$")

    fun decode(id: String, json: String): Credential? {
        val o = try {
            JSONObject(json)
        } catch (_: Exception) {
            return null
        }
        return fromObject(id, o)
    }

    fun fromObject(id: String, o: JSONObject): Credential {
        val apps = ArrayList<LinkedApp>()
        o.optJSONArray("apps")?.let { a ->
            for (i in 0 until a.length()) {
                val x = a.optJSONObject(i) ?: continue
                val pkg = x.optString("package", "")
                val cert = TargetMatcher.normalizeCert(x.optString("cert_sha256", ""))
                if (pkgRe.matches(pkg) && certRe.matches(cert)) apps.add(LinkedApp(pkg, cert))
            }
        }
        val domains = ArrayList<String>()
        o.optJSONArray("domains")?.let { a ->
            for (i in 0 until a.length()) {
                val d = DomainRules.normalizeHost(a.optString(i, "")) ?: continue
                if (DomainRules.registrable(d) == null) continue
                if (d !in domains) domains.add(d)
            }
        }
        return Credential(
            id = id,
            title = str(o, "title"),
            username = str(o, "username"),
            password = str(o, "password"),
            apps = apps,
            domains = domains,
            updated = str(o, "updated"),
        )
    }

    private fun str(o: JSONObject, k: String): String = if (o.has(k) && !o.isNull(k)) o.opt(k)?.toString() ?: "" else ""

    /** A brand-new login captured by autofill. */
    fun newItem(title: String, username: String, password: String, target: Target, cert: String?, now: Instant = Instant.now()): JSONObject {
        val o = JSONObject()
            .put("title", title)
            .put("username", username)
            .put("password", password)
            .put("url", if (target is Target.Web) "https://${target.host}" else "")
            .put("note", "")
            .put("updated", now.toString())
        link(o, target, cert)
        return o
    }

    /** Existing item (all other fields kept) with a new password and the target linked. */
    fun updatePassword(existing: JSONObject, password: String, target: Target, cert: String?, now: Instant = Instant.now()): JSONObject {
        val o = JSONObject(existing.toString())
        o.put("password", password).put("updated", now.toString())
        link(o, target, cert)
        return o
    }

    private fun link(o: JSONObject, target: Target, cert: String?) {
        when (target) {
            is Target.App -> {
                val c = cert?.let { TargetMatcher.normalizeCert(it) } ?: return
                val a = o.optJSONArray("apps") ?: JSONArray()
                for (i in 0 until a.length()) {
                    val x = a.optJSONObject(i) ?: continue
                    if (x.optString("package") == target.pkg && TargetMatcher.normalizeCert(x.optString("cert_sha256")) == c) return
                }
                a.put(JSONObject().put("package", target.pkg).put("cert_sha256", c))
                o.put("apps", a)
                if (!o.has("domains")) o.put("domains", JSONArray())
            }
            is Target.Web -> {
                val a = o.optJSONArray("domains") ?: JSONArray()
                for (i in 0 until a.length()) if (DomainRules.registrable(a.optString(i)) == target.domain) return
                a.put(target.domain.lowercase(Locale.ROOT))
                o.put("domains", a)
                if (!o.has("apps")) o.put("apps", JSONArray())
            }
        }
    }
}
