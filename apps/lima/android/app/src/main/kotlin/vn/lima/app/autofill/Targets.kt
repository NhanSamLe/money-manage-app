package vn.lima.app.autofill

import android.content.Context
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.os.Build
import java.security.MessageDigest

/** PackageManager facts for matching: signing-certificate SHA-256 digests (with rotation history), system flag, installer. */
object Targets {
    fun facts(ctx: Context, pkg: String): PackageFacts? {
        val pm = ctx.packageManager
        return try {
            val certs = certDigests(pm, pkg)
            @Suppress("DEPRECATION")
            val ai = pm.getApplicationInfo(pkg, 0)
            val system = ai.flags and (ApplicationInfo.FLAG_SYSTEM or ApplicationInfo.FLAG_UPDATED_SYSTEM_APP) != 0
            val installer = try {
                if (Build.VERSION.SDK_INT >= 30) pm.getInstallSourceInfo(pkg).installingPackageName
                else @Suppress("DEPRECATION") pm.getInstallerPackageName(pkg)
            } catch (_: Exception) {
                null
            }
            PackageFacts(pkg, certs, system, installer)
        } catch (_: PackageManager.NameNotFoundException) {
            null
        } catch (_: Exception) {
            null
        }
    }

    /** Lowercase hex SHA-256 of every certificate that currently vouches for [pkg] (rotation lineage included). */
    fun certDigests(pm: PackageManager, pkg: String): Set<String> {
        val sigs = if (Build.VERSION.SDK_INT >= 28) {
            val info = pm.getPackageInfo(pkg, PackageManager.GET_SIGNING_CERTIFICATES).signingInfo ?: return emptySet()
            if (info.hasMultipleSigners()) info.apkContentsSigners else info.signingCertificateHistory
        } else {
            @Suppress("DEPRECATION")
            pm.getPackageInfo(pkg, PackageManager.GET_SIGNATURES).signatures
        } ?: return emptySet()
        return sigs.map { sha256(it.toByteArray()) }.toSet()
    }

    /** The digest stored with a new app link: the current signer (last of the rotation history). */
    fun currentCert(pm: PackageManager, pkg: String): String? {
        return try {
            val sigs = if (Build.VERSION.SDK_INT >= 28) {
                val info = pm.getPackageInfo(pkg, PackageManager.GET_SIGNING_CERTIFICATES).signingInfo ?: return null
                if (info.hasMultipleSigners()) info.apkContentsSigners else info.signingCertificateHistory
            } else {
                @Suppress("DEPRECATION")
                pm.getPackageInfo(pkg, PackageManager.GET_SIGNATURES).signatures
            }
            sigs?.lastOrNull()?.let { sha256(it.toByteArray()) }
        } catch (_: Exception) {
            null
        }
    }

    fun appLabel(ctx: Context, pkg: String): String = try {
        val pm = ctx.packageManager
        @Suppress("DEPRECATION")
        pm.getApplicationLabel(pm.getApplicationInfo(pkg, 0)).toString()
    } catch (_: Exception) {
        pkg
    }

    /** Resolves the request's target (browser + trusted domain → web, otherwise the app itself). */
    fun resolve(ctx: Context, form: ParsedForm): Target? {
        if (form.pkg.isEmpty() || form.pkg == ctx.packageName) return null
        val f = facts(ctx, form.pkg) ?: return null
        return TargetMatcher.resolve(f, form.webDomain, appLabel(ctx, form.pkg))
    }

    fun sha256(b: ByteArray): String = MessageDigest.getInstance("SHA-256").digest(b).joinToString("") { "%02x".format(it) }
}
