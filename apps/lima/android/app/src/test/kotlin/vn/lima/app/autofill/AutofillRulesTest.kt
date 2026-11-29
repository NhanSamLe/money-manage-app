package vn.lima.app.autofill

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File
import java.util.Base64

private fun fixture(name: String): String {
    // unit tests run with the module (android/app) as working directory
    val candidates = listOf(File("../../test/fixtures/$name"), File("apps/lima/test/fixtures/$name"), File("../test/fixtures/$name"))
    return candidates.first { it.exists() }.readText(Charsets.UTF_8)
}

private fun hex(b: ByteArray) = b.joinToString("") { "%02x".format(it) }

class DomainRulesTest {
    @Test
    fun registrableMatchesSharedFixture() {
        val a = JSONObject(fixture("autofill_domains.json")).getJSONArray("registrable")
        for (i in 0 until a.length()) {
            val row = a.getJSONArray(i)
            val expected = if (row.isNull(1)) null else row.getString(1)
            assertEquals("registrable(${row.getString(0)})", expected, DomainRules.registrable(row.getString(0)))
        }
    }

    @Test
    fun sameSiteMatchesSharedFixture() {
        val a = JSONObject(fixture("autofill_domains.json")).getJSONArray("sameSite")
        for (i in 0 until a.length()) {
            val row = a.getJSONArray(i)
            assertEquals("sameSite(${row.getString(0)}, ${row.getString(1)})", row.getBoolean(2), DomainRules.sameSite(row.getString(0), row.getString(1)))
        }
    }
}

class MatchingTest {
    private val cert = "a".repeat(64)
    private val other = "b".repeat(64)
    private fun cred(id: String, user: String, apps: List<LinkedApp> = emptyList(), domains: List<String> = emptyList(), updated: String = "2026-11-29T10:00:00Z") =
        Credential(id, id, user, "pw-$id", apps, domains, updated)

    @Test
    fun appNeedsExactPackageAndCertificate() {
        val c = cred("bank", "sam", apps = listOf(LinkedApp("vn.abc.bank", cert)))
        assertTrue(TargetMatcher.matches(c, Target.App("vn.abc.bank", setOf(cert), "ABC")))
        // same package, another signing key: a fake app
        val fake = Target.App("vn.abc.bank", setOf(other), "ABC")
        assertFalse(TargetMatcher.matches(c, fake))
        assertTrue(TargetMatcher.spoofed(c, fake))
        // lookalike package names never match
        for (p in listOf("vn.abc.bank2", "vn.abc.ban", "vn.abc.bank.evil", "vn.abc.Bank", "com.vn.abc.bank")) {
            assertFalse(p, TargetMatcher.matches(c, Target.App(p, setOf(cert), "x")))
        }
        // rotated key: the new signer set still contains the old certificate (lineage)
        assertTrue(TargetMatcher.matches(c, Target.App("vn.abc.bank", setOf(other, cert), "ABC")))
        // an app login is never offered on a web page, and the reverse
        assertFalse(TargetMatcher.matches(c, Target.Web("abc.com.vn", "abc.com.vn", "com.android.chrome")))
        val web = cred("web", "sam", domains = listOf("abc.com.vn"))
        assertFalse(TargetMatcher.matches(web, Target.App("vn.abc.bank", setOf(cert), "ABC")))
    }

    @Test
    fun webNeedsSameRegistrableDomain() {
        val c = cred("g", "sam@gmail.com", domains = listOf("accounts.google.com"))
        assertTrue(TargetMatcher.matches(c, Target.Web("google.com", "mail.google.com", "com.android.chrome")))
        assertFalse(TargetMatcher.matches(c, Target.Web("google.com.evil.io", "google.com.evil.io", "com.android.chrome")))
        assertFalse(TargetMatcher.matches(c, Target.Web("xn--ggle-55da.com", "xn--ggle-55da.com", "com.android.chrome")))
    }

    @Test
    fun selectReturnsAtMostFiveNewestAndNeverOtherTargets() {
        val items = (1..8).map { cred("a$it", "u$it", domains = listOf("shopee.vn"), updated = "2026-11-2${it}T00:00:00Z") } +
            cred("other", "x", domains = listOf("lazada.vn"))
        val got = TargetMatcher.select(items, Target.Web("shopee.vn", "shopee.vn", "com.android.chrome"))
        assertEquals(5, got.size)
        assertEquals("a8", got.first().id)
        assertTrue(got.none { it.id == "other" })
        assertEquals("a3", TargetMatcher.existingFor(items, Target.Web("shopee.vn", "shopee.vn", "b"), " U3 ")?.id)
        assertNull(TargetMatcher.existingFor(items, Target.Web("lazada.vn", "lazada.vn", "b"), "u3"))
    }

    @Test
    fun browserDomainTrustedOnlyFromVerifiedBrowsers() {
        val chromeCert = "f0fd6c5b410f25cb25c3b53346c8972fae30f8ee7411df910480ad6b2d60db83"
        val chrome = PackageFacts("com.android.chrome", setOf(chromeCert), isSystem = true, installer = "com.android.vending")
        val t = TargetMatcher.resolve(chrome, "accounts.google.com", "Chrome")
        assertEquals(Target.Web("google.com", "accounts.google.com", "com.android.chrome"), t)
        // side-loaded "Chrome" with another key: its webDomain is not believed, and no app login is offered either
        val fakeChrome = PackageFacts("com.android.chrome", setOf(cert), isSystem = false, installer = "com.google.android.packageinstaller")
        assertNull(TargetMatcher.resolve(fakeChrome, "accounts.google.com", "Chrome"))
        // any other app claiming a web domain is treated as itself
        val evil = PackageFacts("com.evil.app", setOf(other), isSystem = false, installer = "com.android.vending")
        assertEquals(Target.App("com.evil.app", setOf(other), "Evil"), TargetMatcher.resolve(evil, "accounts.google.com", "Evil"))
        // Cốc Cốc (no published certificate): only from a store or as a system app
        assertTrue(TargetMatcher.resolve(PackageFacts("com.coccoc.trinhduyet", setOf(other), false, "com.android.vending"), "tiki.vn", "Cốc Cốc") is Target.Web)
        assertNull(TargetMatcher.resolve(PackageFacts("com.coccoc.trinhduyet", setOf(other), false, null), "tiki.vn", "Cốc Cốc"))
        assertTrue(TargetMatcher.resolve(PackageFacts("com.mi.globalbrowser", setOf(other), true, null), "tiki.vn", "Mi") is Target.Web)
        // all browsers named in the brief are allow-listed
        for (p in listOf("com.android.chrome", "com.sec.android.app.sbrowser", "org.mozilla.firefox", "com.microsoft.emmx", "com.brave.browser", "com.opera.browser", "com.mi.globalbrowser", "com.coccoc.trinhduyet")) {
            assertTrue(p, p in BrowserPolicy.ALL)
        }
        // an app without a readable certificate is never a target
        assertNull(TargetMatcher.resolve(PackageFacts("com.x", emptySet(), false, null), null, "x"))
        // an invalid page host is never a target
        assertNull(TargetMatcher.resolve(chrome, "localhost", "Chrome"))
    }
}

class VaultCipherTest {
    @Test
    fun blake2bKnownAnswer() {
        assertEquals(
            "ba80a53f981c4d0d6a2797b69f12f6e94c212f14685ac4b74b12bb6fdbffa2d17d87c5392aab792dc252d5de4533cc9518d38aa8dbf1925ab92386edd4009923",
            hex(Blake2b.hash("abc".toByteArray(), 64)),
        )
    }

    @Test
    fun argon2idRfc9106Vector() {
        val tag = Argon2id.hash(ByteArray(32) { 1 }, ByteArray(16) { 2 }, t = 3, mKiB = 32, p = 4, tagLen = 32, secret = ByteArray(8) { 3 }, ad = ByteArray(12) { 4 })
        assertEquals("0d640df58d78766c08c037a34a8b53c9d01ef0452d75b65eb52520e96b01e659", hex(tag))
    }

    @Test
    fun unlocksTheDartVaultAndOpensItsItem() {
        val v = JSONObject(fixture("vault_autofill_vector.json"))
        val env = v.getJSONObject("envelope")
        val kp = env.getJSONObject("kdf_params")
        val params = VaultCipher.boundedParams(kp.getInt("m"), kp.getInt("t"), kp.getInt("p"))
        val key = VaultCipher.unlock(v.getString("master"), env.getString("salt"), params, env.getString("wrapped_key"), env.getString("verifier"))
        assertEquals(v.getString("data_key_b64"), Base64.getEncoder().encodeToString(key))
        val item = ItemCodec.decode("a", VaultCipher.openString(key, v.getString("item_ciphertext")))!!
        assertEquals(v.getString("item_password"), item.password)
        assertEquals(listOf(LinkedApp("vn.abc.bank", "f0fd6c5b410f25cb25c3b53346c8972fae30f8ee7411df910480ad6b2d60db83")), item.apps)
        assertEquals(listOf("abc.com.vn"), item.domains)
        try {
            VaultCipher.unlock("ngựa-vằn-tím-2026!", env.getString("salt"), params, env.getString("wrapped_key"), env.getString("verifier"))
            fail("wrong master password must fail")
        } catch (e: VaultLocked) {
            assertFalse(e.tampered)
        }
    }

    @Test
    fun sealOpenRoundTripAndTamperDetection() {
        val key = ByteArray(32) { it.toByte() }
        val a = VaultCipher.sealString(key, "{\"password\":\"Bí-mật-1\"}")
        val b = VaultCipher.sealString(key, "{\"password\":\"Bí-mật-1\"}")
        assertTrue(a != b) // fresh nonce every time
        assertEquals("{\"password\":\"Bí-mật-1\"}", VaultCipher.openString(key, a))
        val raw = Base64.getDecoder().decode(a)
        raw[raw.size - 1] = (raw[raw.size - 1].toInt() xor 1).toByte()
        expectLocked { VaultCipher.open(key, Base64.getEncoder().encodeToString(raw)) }
        expectLocked { VaultCipher.open(ByteArray(32), a) }
        expectLocked { VaultCipher.open(key, "not base64 !!") }
        expectLocked { VaultCipher.check(key, VaultCipher.sealString(key, "something-else")) }
        assertNotNull(VaultCipher.check(key, VaultCipher.sealString(key, VaultCipher.VERIFIER)))
    }

    @Test
    fun serverKdfParametersAreBounded() {
        VaultCipher.boundedParams(65536, 3, 1)
        for ((m, t, p) in listOf(Triple(1_048_576, 3, 1), Triple(65536, 50, 1), Triple(65536, 3, 16), Triple(0, 3, 1), Triple(65536, 0, 1))) {
            try {
                VaultCipher.boundedParams(m, t, p)
                fail("($m, $t, $p) must be refused")
            } catch (e: VaultLocked) {
                assertTrue(e.tampered)
            }
        }
    }

    private fun expectLocked(f: () -> Unit) {
        try {
            f()
            fail("expected VaultLocked")
        } catch (_: VaultLocked) {
        }
    }
}

class ItemCodecTest {
    private val cert = "c".repeat(64)

    @Test
    fun readsTheSchemaAndDropsUnsafeLinks() {
        val o = JSONObject()
            .put("title", "Zalo").put("username", "0901").put("password", "p").put("url", "").put("note", "n").put("updated", "2026-11-29T10:00:00Z")
            .put("apps", JSONArray().put(JSONObject().put("package", "com.zing.zalo").put("cert_sha256", cert.uppercase().chunked(2).joinToString(":")))
                .put(JSONObject().put("package", "com.no.cert")) // no certificate: never usable
                .put(JSONObject().put("package", "not a package").put("cert_sha256", cert)))
            .put("domains", JSONArray().put("Chat.Zalo.me").put("bad host!"))
        val c = ItemCodec.fromObject("z", o)
        assertEquals(listOf(LinkedApp("com.zing.zalo", cert)), c.apps)
        assertEquals(listOf("chat.zalo.me"), c.domains)
        assertEquals("0901", c.username)
        assertNull(ItemCodec.decode("x", "not json"))
        assertEquals("", ItemCodec.decode("y", "{}")!!.password)
    }

    @Test
    fun newAndUpdatedItemsLinkTheTargetAndKeepOtherFields() {
        val app = Target.App("vn.abc.bank", setOf(cert), "ABC Bank")
        val n = ItemCodec.newItem("ABC Bank", "sam", "p1", app, cert)
        assertEquals(setOf("title", "username", "password", "url", "note", "updated", "apps", "domains"), n.keys().asSequence().toSet())
        assertEquals("vn.abc.bank", n.getJSONArray("apps").getJSONObject(0).getString("package"))
        val existing = JSONObject(n.toString()).put("note", "PIN ở két sắt").put("future_field", 7)
        val web = Target.Web("abc.com.vn", "ebank.abc.com.vn", "com.android.chrome")
        val u = ItemCodec.updatePassword(existing, "p2", web, null)
        assertEquals("p2", u.getString("password"))
        assertEquals("PIN ở két sắt", u.getString("note"))
        assertEquals(7, u.getInt("future_field"))
        assertEquals("abc.com.vn", u.getJSONArray("domains").getString(0))
        assertEquals(1, u.getJSONArray("apps").length())
        // linking the same target twice does not duplicate it
        assertEquals(1, ItemCodec.updatePassword(u, "p3", web, null).getJSONArray("domains").length())
        assertEquals("https://ebank.abc.com.vn", ItemCodec.newItem("x", "u", "p", web, null).getString("url"))
    }
}

class FieldClassifierTest {
    private val text = 0x1
    private val textPassword = 0x1 or 0x80
    private val webPassword = 0x1 or 0xe0
    private val email = 0x1 or 0x20
    private val numberPassword = 0x2 or 0x10

    @Test
    fun findsLoginFields() {
        assertEquals(FieldKind.PASSWORD, FieldClassifier.classify(FieldInfo(inputType = textPassword)))
        assertEquals(FieldKind.PASSWORD, FieldClassifier.classify(FieldInfo(inputType = webPassword)))
        assertEquals(FieldKind.PASSWORD, FieldClassifier.classify(FieldInfo(hints = listOf("password"))))
        assertEquals(FieldKind.PASSWORD, FieldClassifier.classify(FieldInfo(htmlTag = "input", htmlAttrs = mapOf("type" to "password"))))
        assertEquals(FieldKind.PASSWORD, FieldClassifier.classify(FieldInfo(htmlTag = "input", htmlAttrs = mapOf("autocomplete" to "current-password"))))
        assertEquals(FieldKind.USERNAME, FieldClassifier.classify(FieldInfo(hints = listOf("emailAddress"))))
        assertEquals(FieldKind.USERNAME, FieldClassifier.classify(FieldInfo(inputType = email)))
        assertEquals(FieldKind.USERNAME, FieldClassifier.classify(FieldInfo(inputType = text, idEntry = "edtUsername")))
        assertEquals(FieldKind.USERNAME, FieldClassifier.classify(FieldInfo(inputType = text, hint = "Tên đăng nhập")))
        assertEquals(FieldKind.PASSWORD, FieldClassifier.classify(FieldInfo(inputType = text, hint = "Mật khẩu")))
        assertEquals(FieldKind.USERNAME, FieldClassifier.classify(FieldInfo(htmlTag = "input", htmlAttrs = mapOf("type" to "email"))))
        assertEquals(FieldKind.MAYBE_USERNAME, FieldClassifier.classify(FieldInfo(inputType = text, className = "android.widget.EditText")))
    }

    @Test
    fun neverTreatsCodesSearchOrPinsAsCredentials() {
        assertEquals(FieldKind.NONE, FieldClassifier.classify(FieldInfo(htmlTag = "input", htmlAttrs = mapOf("autocomplete" to "one-time-code"))))
        assertEquals(FieldKind.NONE, FieldClassifier.classify(FieldInfo(inputType = textPassword, idEntry = "otp_code")))
        assertEquals(FieldKind.NONE, FieldClassifier.classify(FieldInfo(inputType = text, idEntry = "search_src_text")))
        assertEquals(FieldKind.NONE, FieldClassifier.classify(FieldInfo(inputType = text, hint = "Nhập mã captcha")))
        assertEquals(FieldKind.NONE, FieldClassifier.classify(FieldInfo(inputType = numberPassword, hint = "PIN")))
        assertEquals(FieldKind.NONE, FieldClassifier.classify(FieldInfo(inputType = numberPassword)))
        assertEquals(FieldKind.NONE, FieldClassifier.classify(FieldInfo(htmlTag = "input", htmlAttrs = mapOf("type" to "hidden", "name" to "password"))))
        assertEquals(FieldKind.NONE, FieldClassifier.classify(FieldInfo(htmlTag = "textarea")))
        assertEquals(FieldKind.NONE, FieldClassifier.classify(FieldInfo(inputType = textPassword, hint = "Nhập lại mật khẩu")))
    }
}
