package vn.lima.app.autofill

import java.security.SecureRandom
import java.util.Base64
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

class VaultLocked(val tampered: Boolean = false) : Exception()

/**
 * Native side of the vault envelope (same format as lib/features/journal/journal_crypto.dart + VaultCrypto):
 * - sealed = base64(nonce(12) || ciphertext || tag(16)), AES-256-GCM;
 * - wrapped_key = sealed(Argon2id(master, salt, m, t, p, 32 bytes), dataKey);
 * - verifier = sealed(dataKey, "lima-vault-v1").
 * Argon2 parameters come from the server, so they are bounded here (audit PR-L-03): a hostile server can not make
 * the phone allocate gigabytes. Nothing here logs, stores or returns plaintext except to the caller.
 */
object VaultCipher {
    const val VERIFIER = "lima-vault-v1"
    const val MAX_MEMORY_KIB = 262_144 // 256 MiB
    const val MAX_ITERATIONS = 10
    const val MAX_PARALLELISM = 4
    private val rng = SecureRandom()

    fun seal(key: ByteArray, plain: ByteArray): String {
        val nonce = ByteArray(12).also { rng.nextBytes(it) }
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
        return Base64.getEncoder().encodeToString(nonce + c.doFinal(plain))
    }

    fun open(key: ByteArray, sealed: String): ByteArray {
        val all = try {
            Base64.getDecoder().decode(sealed.trim())
        } catch (_: IllegalArgumentException) {
            throw VaultLocked()
        }
        if (all.size < 28) throw VaultLocked()
        return try {
            val c = Cipher.getInstance("AES/GCM/NoPadding")
            c.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, all, 0, 12))
            c.doFinal(all, 12, all.size - 12)
        } catch (_: AEADBadTagException) {
            throw VaultLocked()
        } catch (_: java.security.GeneralSecurityException) {
            throw VaultLocked()
        }
    }

    fun sealString(key: ByteArray, plain: String) = seal(key, plain.toByteArray(Charsets.UTF_8))
    fun openString(key: ByteArray, sealed: String) = String(open(key, sealed), Charsets.UTF_8)

    /** Throws [VaultLocked] unless [key] opens the envelope's verifier. */
    fun check(key: ByteArray, verifier: String): ByteArray {
        if (key.size != 32 || openString(key, verifier) != VERIFIER) throw VaultLocked()
        return key
    }

    data class Params(val m: Int, val t: Int, val p: Int)

    fun boundedParams(m: Int?, t: Int?, p: Int?): Params {
        val mm = m ?: 65536
        val tt = t ?: 3
        val pp = p ?: 1
        if (mm !in 8..MAX_MEMORY_KIB || tt !in 1..MAX_ITERATIONS || pp !in 1..MAX_PARALLELISM || mm < 8 * pp) throw VaultLocked(tampered = true)
        return Params(mm, tt, pp)
    }

    /** Master password → data key (checked against the verifier). Slow on purpose (Argon2id). */
    fun unlock(master: String, salt: String, params: Params, wrappedKey: String, verifier: String): ByteArray {
        val saltBytes = try {
            Base64.getDecoder().decode(salt)
        } catch (_: IllegalArgumentException) {
            throw VaultLocked(tampered = true)
        }
        val kek = Argon2id.hash(master.toByteArray(Charsets.UTF_8), saltBytes, params.t, params.m, params.p, 32)
        try {
            return check(open(kek, wrappedKey), verifier)
        } finally {
            kek.fill(0)
        }
    }
}

/** BLAKE2b (RFC 7693), one-shot, unkeyed; used only inside Argon2. */
object Blake2b {
    private val IV = longArrayOf(
        0x6a09e667f3bcc908L, -0x4498517a7b3558c5L, 0x3c6ef372fe94f82bL, -0x5ab00ac5a0e2c90fL,
        0x510e527fade682d1L, -0x64fa9773d4c193e1L, 0x1f83d9abfb41bd6bL, 0x5be0cd19137e2179L,
    )
    private val SIGMA = arrayOf(
        intArrayOf(0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15),
        intArrayOf(14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3),
        intArrayOf(11, 8, 12, 0, 5, 2, 15, 13, 10, 14, 3, 6, 7, 1, 9, 4),
        intArrayOf(7, 9, 3, 1, 13, 12, 11, 14, 2, 6, 5, 10, 4, 0, 15, 8),
        intArrayOf(9, 0, 5, 7, 2, 4, 10, 15, 14, 1, 11, 12, 6, 8, 3, 13),
        intArrayOf(2, 12, 6, 10, 0, 11, 8, 3, 4, 13, 7, 5, 15, 14, 1, 9),
        intArrayOf(12, 5, 1, 15, 14, 13, 4, 10, 0, 7, 6, 3, 9, 2, 8, 11),
        intArrayOf(13, 11, 7, 14, 12, 1, 3, 9, 5, 0, 15, 4, 8, 6, 2, 10),
        intArrayOf(6, 15, 14, 9, 11, 3, 0, 8, 12, 2, 13, 7, 1, 4, 10, 5),
        intArrayOf(10, 2, 8, 4, 7, 6, 1, 5, 15, 11, 9, 14, 3, 12, 13, 0),
    )

    fun hash(input: ByteArray, outLen: Int): ByteArray {
        require(outLen in 1..64)
        val h = IV.copyOf()
        h[0] = h[0] xor (0x01010000L or outLen.toLong())
        val blocks = if (input.isEmpty()) 1 else (input.size + 127) / 128
        val m = LongArray(16)
        val block = ByteArray(128)
        for (b in 0 until blocks) {
            val off = b * 128
            val n = minOf(128, input.size - off)
            block.fill(0)
            if (n > 0) System.arraycopy(input, off, block, 0, n)
            for (i in 0 until 16) m[i] = le64(block, i * 8)
            val last = b == blocks - 1
            compress(h, m, if (last) input.size.toLong() else (off + 128).toLong(), last)
        }
        val out = ByteArray(64)
        for (i in 0 until 8) for (j in 0 until 8) out[i * 8 + j] = (h[i] ushr (8 * j)).toByte()
        return out.copyOf(outLen)
    }

    private fun le64(b: ByteArray, o: Int): Long {
        var r = 0L
        for (j in 7 downTo 0) r = (r shl 8) or (b[o + j].toLong() and 0xff)
        return r
    }

    private fun compress(h: LongArray, m: LongArray, t: Long, last: Boolean) {
        val v = LongArray(16)
        System.arraycopy(h, 0, v, 0, 8)
        System.arraycopy(IV, 0, v, 8, 8)
        v[12] = v[12] xor t
        if (last) v[14] = v[14].inv()
        for (r in 0 until 12) {
            val s = SIGMA[r % 10]
            g(v, 0, 4, 8, 12, m[s[0]], m[s[1]]); g(v, 1, 5, 9, 13, m[s[2]], m[s[3]])
            g(v, 2, 6, 10, 14, m[s[4]], m[s[5]]); g(v, 3, 7, 11, 15, m[s[6]], m[s[7]])
            g(v, 0, 5, 10, 15, m[s[8]], m[s[9]]); g(v, 1, 6, 11, 12, m[s[10]], m[s[11]])
            g(v, 2, 7, 8, 13, m[s[12]], m[s[13]]); g(v, 3, 4, 9, 14, m[s[14]], m[s[15]])
        }
        for (i in 0 until 8) h[i] = h[i] xor v[i] xor v[i + 8]
    }

    private fun g(v: LongArray, a: Int, b: Int, c: Int, d: Int, x: Long, y: Long) {
        v[a] = v[a] + v[b] + x; v[d] = java.lang.Long.rotateRight(v[d] xor v[a], 32)
        v[c] = v[c] + v[d]; v[b] = java.lang.Long.rotateRight(v[b] xor v[c], 24)
        v[a] = v[a] + v[b] + y; v[d] = java.lang.Long.rotateRight(v[d] xor v[a], 16)
        v[c] = v[c] + v[d]; v[b] = java.lang.Long.rotateRight(v[b] xor v[c], 63)
    }
}

/** Argon2id v1.3 (RFC 9106), straightforward single-threaded implementation; verified against the RFC test vector. */
object Argon2id {
    private const val WORDS = 128 // 1 KiB block = 128 × 64-bit words

    fun hash(password: ByteArray, salt: ByteArray, t: Int, mKiB: Int, p: Int, tagLen: Int, secret: ByteArray = ByteArray(0), ad: ByteArray = ByteArray(0)): ByteArray {
        val h0 = Blake2b.hash(
            le32(p) + le32(tagLen) + le32(mKiB) + le32(t) + le32(0x13) + le32(2) +
                le32(password.size) + password + le32(salt.size) + salt + le32(secret.size) + secret + le32(ad.size) + ad,
            64,
        )
        val mPrime = 4 * p * (mKiB / (4 * p))
        val q = mPrime / p
        val seg = q / 4
        val mem = LongArray(mPrime * WORDS)
        for (l in 0 until p) {
            for (j in 0..1) {
                val b = hPrime(h0 + le32(j) + le32(l), 1024)
                for (w in 0 until WORDS) mem[(l * q + j) * WORDS + w] = le64(b, w * 8)
            }
        }
        val tmp = LongArray(WORDS)
        val addr = LongArray(WORDS)
        val input = LongArray(WORDS)
        val zero = LongArray(WORDS)
        val scratch = LongArray(WORDS)
        for (pass in 0 until t) {
            for (slice in 0 until 4) {
                for (lane in 0 until p) {
                    val independent = pass == 0 && slice < 2
                    if (independent) {
                        input.fill(0)
                        input[0] = pass.toLong(); input[1] = lane.toLong(); input[2] = slice.toLong()
                        input[3] = mPrime.toLong(); input[4] = t.toLong(); input[5] = 2L
                    }
                    val start = if (pass == 0 && slice == 0) 2 else 0
                    if (independent && start != 0) nextAddresses(input, addr, zero, tmp)
                    for (idx in start until seg) {
                        val col = slice * seg + idx
                        val cur = lane * q + col
                        val prev = if (col == 0) lane * q + q - 1 else cur - 1
                        val rand = if (independent) {
                            if (idx % WORDS == 0) nextAddresses(input, addr, zero, tmp)
                            addr[idx % WORDS]
                        } else mem[prev * WORDS]
                        val j1 = rand and 0xffffffffL
                        val j2 = rand ushr 32
                        val refLane = if (pass == 0 && slice == 0) lane else (j2 % p).toInt()
                        val same = refLane == lane
                        val area = if (pass == 0) {
                            if (same) slice * seg + idx - 1 else slice * seg + if (idx == 0) -1 else 0
                        } else {
                            if (same) q - seg + idx - 1 else q - seg + if (idx == 0) -1 else 0
                        }.toLong()
                        val x = (j1 * j1) ushr 32
                        val y = (area * x) ushr 32
                        val rel = area - 1 - y
                        val startPos = if (pass != 0 && slice != 3) (slice + 1) * seg else 0
                        val refCol = ((startPos + rel) % q).toInt()
                        fill(mem, prev, refLane * q + refCol, cur, pass != 0, tmp, scratch)
                    }
                }
            }
        }
        val fin = LongArray(WORDS)
        for (l in 0 until p) {
            val o = (l * q + q - 1) * WORDS
            for (w in 0 until WORDS) fin[w] = fin[w] xor mem[o + w]
        }
        mem.fill(0)
        val fb = ByteArray(1024)
        for (w in 0 until WORDS) for (k in 0 until 8) fb[w * 8 + k] = (fin[w] ushr (8 * k)).toByte()
        return hPrime(fb, tagLen)
    }

    private fun nextAddresses(input: LongArray, addr: LongArray, zero: LongArray, tmp: LongArray) {
        input[6]++
        val z = LongArray(WORDS)
        compressInto(zero, 0, input, 0, z, tmp)
        compressInto(zero, 0, z, 0, addr, tmp)
    }

    /** out = G(x, y) for standalone arrays. */
    private fun compressInto(x: LongArray, xo: Int, y: LongArray, yo: Int, out: LongArray, tmp: LongArray) {
        val r = LongArray(WORDS)
        for (i in 0 until WORDS) r[i] = x[xo + i] xor y[yo + i]
        System.arraycopy(r, 0, tmp, 0, WORDS)
        permute(tmp)
        for (i in 0 until WORDS) out[i] = tmp[i] xor r[i]
    }

    /** mem[cur] = G(mem[prev], mem[ref]) (XOR the old block when [xorOld], v1.3 passes > 0). */
    private fun fill(mem: LongArray, prev: Int, ref: Int, cur: Int, xorOld: Boolean, tmp: LongArray, r: LongArray) {
        val po = prev * WORDS
        val ro = ref * WORDS
        val co = cur * WORDS
        for (i in 0 until WORDS) r[i] = mem[po + i] xor mem[ro + i]
        System.arraycopy(r, 0, tmp, 0, WORDS)
        permute(tmp)
        if (xorOld) for (i in 0 until WORDS) mem[co + i] = mem[co + i] xor tmp[i] xor r[i]
        else for (i in 0 until WORDS) mem[co + i] = tmp[i] xor r[i]
    }

    private fun permute(v: LongArray) {
        for (i in 0 until 8) {
            val b = 16 * i
            round(v, b, b + 1, b + 2, b + 3, b + 4, b + 5, b + 6, b + 7, b + 8, b + 9, b + 10, b + 11, b + 12, b + 13, b + 14, b + 15)
        }
        for (i in 0 until 8) {
            val b = 2 * i
            round(v, b, b + 1, b + 16, b + 17, b + 32, b + 33, b + 48, b + 49, b + 64, b + 65, b + 80, b + 81, b + 96, b + 97, b + 112, b + 113)
        }
    }

    private fun round(v: LongArray, v0: Int, v1: Int, v2: Int, v3: Int, v4: Int, v5: Int, v6: Int, v7: Int, v8: Int, v9: Int, v10: Int, v11: Int, v12: Int, v13: Int, v14: Int, v15: Int) {
        gb(v, v0, v4, v8, v12); gb(v, v1, v5, v9, v13); gb(v, v2, v6, v10, v14); gb(v, v3, v7, v11, v15)
        gb(v, v0, v5, v10, v15); gb(v, v1, v6, v11, v12); gb(v, v2, v7, v8, v13); gb(v, v3, v4, v9, v14)
    }

    private fun fBlaMka(x: Long, y: Long): Long = x + y + 2 * ((x and 0xffffffffL) * (y and 0xffffffffL))

    private fun gb(v: LongArray, a: Int, b: Int, c: Int, d: Int) {
        v[a] = fBlaMka(v[a], v[b]); v[d] = java.lang.Long.rotateRight(v[d] xor v[a], 32)
        v[c] = fBlaMka(v[c], v[d]); v[b] = java.lang.Long.rotateRight(v[b] xor v[c], 24)
        v[a] = fBlaMka(v[a], v[b]); v[d] = java.lang.Long.rotateRight(v[d] xor v[a], 16)
        v[c] = fBlaMka(v[c], v[d]); v[b] = java.lang.Long.rotateRight(v[b] xor v[c], 63)
    }

    /** Variable-length hash H' (RFC 9106 §3.3). */
    private fun hPrime(x: ByteArray, len: Int): ByteArray {
        val pre = le32(len) + x
        if (len <= 64) return Blake2b.hash(pre, len)
        val out = ByteArray(len)
        val r = (len + 31) / 32 - 2
        var v = Blake2b.hash(pre, 64)
        System.arraycopy(v, 0, out, 0, 32)
        for (i in 1 until r) {
            v = Blake2b.hash(v, 64)
            System.arraycopy(v, 0, out, i * 32, 32)
        }
        val last = Blake2b.hash(v, len - 32 * r)
        System.arraycopy(last, 0, out, 32 * r, last.size)
        return out
    }

    private fun le32(n: Int) = byteArrayOf(n.toByte(), (n ushr 8).toByte(), (n ushr 16).toByte(), (n ushr 24).toByte())
    private fun le64(b: ByteArray, o: Int): Long {
        var r = 0L
        for (j in 7 downTo 0) r = (r shl 8) or (b[o + j].toLong() and 0xff)
        return r
    }
}
