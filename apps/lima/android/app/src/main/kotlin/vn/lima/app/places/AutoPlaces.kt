package vn.lima.app.places

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.location.Address
import android.location.Geocoder
import android.location.Location
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import com.google.android.gms.location.Geofence
import com.google.android.gms.location.GeofencingEvent
import com.google.android.gms.location.GeofencingRequest
import com.google.android.gms.location.LocationRequest
import com.google.android.gms.location.LocationResult
import com.google.android.gms.location.LocationServices
import com.google.android.gms.location.Priority
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import vn.lima.app.integrations.Geofences
import vn.lima.app.integrations.SecureBox
import vn.lima.app.widgets.BgSync
import java.io.File
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
import java.util.concurrent.TimeUnit
import kotlin.math.asin
import kotlin.math.cos
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * Automatic place detection: the sampling half (the stay-point / clustering / labelling half is Dart,
 * lib/features/places). Battery strategy, never GPS kept on:
 *  - MOVING: Fused Location, BALANCED power (Wi-Fi / cell, GPS only if another app has it on), every 2 minutes,
 *    delivered in batches of up to 6 minutes.
 *  - STILL: once the last fixes stay within 100 m for 8 minutes, a 150 m geofence (EXIT) is placed on that spot and
 *    sampling drops to every 20 minutes, batched up to 1 hour. Leaving the geofence switches back to MOVING.
 *  - A WorkManager job every 6 hours prunes old samples, re-arms the requests and lets Dart process the visits.
 * Raw samples are encrypted (Keystore AES-GCM, SecureBox) in one file per local day under noBackupFilesDir and pruned
 * after 7 days. They never leave the phone; only finished visits do (Dart, rounded to ~100 m).
 *
 * PendingIntents: Play services must add the location result / geofence event to the intent, so these two are
 * FLAG_MUTABLE (required on Android 12+, same exception as Geofences.kt). Both are explicit intents to LiMa's own
 * non-exported receivers, so they cannot be redirected.
 */
object AutoPlaces {
    private const val CFG = "autoplaces_cfg"
    private const val STAY_ID = "lima_auto_stay"
    private const val WORK = "lima-places-periodic"
    const val MOVING = "MOVING"
    const val STILL = "STILL"

    private fun cfg(ctx: Context): JSONObject = SecureBox.obj(ctx, CFG)
    private fun save(ctx: Context, o: JSONObject) = SecureBox.put(ctx, CFG, o)

    fun enabled(ctx: Context): Boolean = cfg(ctx).optBoolean("enabled", false)
    fun mode(ctx: Context): String = cfg(ctx).optString("mode", MOVING)

    private fun flags(): Int = PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
    private fun samplePi(ctx: Context) = PendingIntent.getBroadcast(ctx, 7411, Intent(ctx, LocationSampleReceiver::class.java), flags())
    private fun stayPi(ctx: Context) = PendingIntent.getBroadcast(ctx, 7412, Intent(ctx, StayExitReceiver::class.java), flags())

    @Synchronized
    fun setEnabled(ctx: Context, on: Boolean) {
        val o = cfg(ctx).put("enabled", on)
        save(ctx, o)
        if (on) {
            start(ctx)
            schedule(ctx)
        } else {
            stop(ctx)
            WorkManager.getInstance(ctx).cancelUniqueWork(WORK)
        }
    }

    /** (Re-)arms sampling in the current mode. No-op when off or without location "always". */
    @Synchronized
    fun start(ctx: Context) {
        if (!enabled(ctx) || !Geofences.hasPermission(ctx)) return
        val c = cfg(ctx)
        if (c.optString("mode", MOVING) == STILL && c.has("stayLat")) {
            addStayFence(ctx, c.optDouble("stayLat"), c.optDouble("stayLon"))
            request(ctx, STILL)
        } else {
            request(ctx, MOVING)
        }
    }

    @Synchronized
    fun stop(ctx: Context) {
        try {
            LocationServices.getFusedLocationProviderClient(ctx).removeLocationUpdates(samplePi(ctx))
            LocationServices.getGeofencingClient(ctx).removeGeofences(stayPi(ctx))
        } catch (_: Exception) {
        }
        save(ctx, cfg(ctx).put("mode", MOVING).put("recent", JSONArray()).apply { remove("stayLat"); remove("stayLon") })
    }

    fun schedule(ctx: Context) {
        val req = PeriodicWorkRequestBuilder<PlacesWorker>(6, TimeUnit.HOURS)
            .setConstraints(Constraints.Builder().setRequiresBatteryNotLow(true).build())
            .build()
        WorkManager.getInstance(ctx).enqueueUniquePeriodicWork(WORK, ExistingPeriodicWorkPolicy.KEEP, req)
    }

    private fun request(ctx: Context, mode: String) {
        val req = if (mode == STILL) {
            LocationRequest.Builder(Priority.PRIORITY_BALANCED_POWER_ACCURACY, TimeUnit.MINUTES.toMillis(20))
                .setMinUpdateIntervalMillis(TimeUnit.MINUTES.toMillis(10))
                .setMaxUpdateDelayMillis(TimeUnit.MINUTES.toMillis(60))
                .build()
        } else {
            LocationRequest.Builder(Priority.PRIORITY_BALANCED_POWER_ACCURACY, TimeUnit.MINUTES.toMillis(2))
                .setMinUpdateIntervalMillis(TimeUnit.MINUTES.toMillis(1))
                .setMaxUpdateDelayMillis(TimeUnit.MINUTES.toMillis(6))
                .build()
        }
        try {
            LocationServices.getFusedLocationProviderClient(ctx).requestLocationUpdates(req, samplePi(ctx))
        } catch (_: SecurityException) {
            // permission revoked: nothing requested
        }
    }

    private fun addStayFence(ctx: Context, lat: Double, lon: Double) {
        val fence = Geofence.Builder()
            .setRequestId(STAY_ID)
            .setCircularRegion(lat, lon, 150f)
            .setExpirationDuration(Geofence.NEVER_EXPIRE)
            .setTransitionTypes(Geofence.GEOFENCE_TRANSITION_EXIT)
            .build()
        // INITIAL_TRIGGER_EXIT: fires right away if the phone is already outside (missed the exit while re-arming).
        val req = GeofencingRequest.Builder().setInitialTrigger(GeofencingRequest.INITIAL_TRIGGER_EXIT).addGeofence(fence).build()
        try {
            LocationServices.getGeofencingClient(ctx).addGeofences(req, stayPi(ctx))
        } catch (_: SecurityException) {
        }
    }

    @Synchronized
    private fun enterStill(ctx: Context, lat: Double, lon: Double) {
        save(ctx, cfg(ctx).put("mode", STILL).put("stayLat", lat).put("stayLon", lon))
        addStayFence(ctx, lat, lon)
        request(ctx, STILL)
    }

    /** The owner left the stay point: sample more, and let Dart post the finished visit. */
    @Synchronized
    fun enterMoving(ctx: Context) {
        try {
            LocationServices.getGeofencingClient(ctx).removeGeofences(stayPi(ctx))
        } catch (_: Exception) {
        }
        save(ctx, cfg(ctx).put("mode", MOVING).put("recent", JSONArray()).apply { remove("stayLat"); remove("stayLon") })
        request(ctx, MOVING)
        BgSync.enqueue(ctx)
    }

    @Synchronized
    fun onSamples(ctx: Context, locs: List<Location>) {
        if (!enabled(ctx) || locs.isEmpty()) return
        val pts = locs.map { doubleArrayOf(it.time.toDouble(), it.latitude, it.longitude, if (it.hasAccuracy()) it.accuracy.toDouble() else 100.0) }
        LocStore.append(ctx, pts)
        val c = cfg(ctx)
        if (c.optString("mode", MOVING) == STILL && c.has("stayLat")) {
            val lat = c.optDouble("stayLat")
            val lon = c.optDouble("stayLon")
            if (pts.any { it[3] <= 100 && StillRule.distanceM(lat, lon, it[1], it[2]) > 250 }) enterMoving(ctx)
            return
        }
        val recent = c.optJSONArray("recent") ?: JSONArray()
        for (p in pts) recent.put(JSONArray().put(p[0]).put(p[1]).put(p[2]).put(p[3]))
        val kept = JSONArray()
        for (i in maxOf(0, recent.length() - 15) until recent.length()) kept.put(recent.get(i))
        save(ctx, c.put("recent", kept))
        val list = (0 until kept.length()).mapNotNull { i -> kept.optJSONArray(i)?.let { a -> DoubleArray(4) { a.optDouble(it) } } }
        StillRule.stillCentroid(list)?.let { enterStill(ctx, it[0], it[1]) }
    }
}

/** Pure rules (JVM-tested): when the owner is still, and distances. */
object StillRule {
    /** Points are [t ms, lat, lon, accuracy m]. Centroid when the fixes of the last 20 minutes span >= 8 minutes and
     *  all lie within [radiusM] of their centroid (inaccurate fixes ignored); else null. Indoors, where only coarse
     *  (cell) fixes come, 3+ fixes within 300 m also count, so the phone never stays in 2-minute sampling. */
    fun stillCentroid(points: List<DoubleArray>, radiusM: Double = 100.0, minSpanMs: Long = 8 * 60_000L): DoubleArray? =
        centroid(points.filter { it[3] <= 250 }, radiusM, minSpanMs, 2)
            ?: centroid(points.filter { it[3] <= 1000 }, 300.0, minSpanMs, 3)

    private fun centroid(points: List<DoubleArray>, radiusM: Double, minSpanMs: Long, minN: Int): DoubleArray? {
        val good = points.sortedBy { it[0] }
        if (good.size < minN) return null
        val last = good.last()[0]
        val win = good.filter { it[0] >= last - 20 * 60_000L }
        if (win.size < minN || last - win.first()[0] < minSpanMs) return null
        val lat = win.sumOf { it[1] } / win.size
        val lon = win.sumOf { it[2] } / win.size
        return if (win.all { distanceM(lat, lon, it[1], it[2]) <= radiusM }) doubleArrayOf(lat, lon) else null
    }

    fun distanceM(lat1: Double, lon1: Double, lat2: Double, lon2: Double): Double {
        val r = 6371000.0
        val dLat = Math.toRadians(lat2 - lat1)
        val dLon = Math.toRadians(lon2 - lon1)
        val a = sin(dLat / 2) * sin(dLat / 2) + cos(Math.toRadians(lat1)) * cos(Math.toRadians(lat2)) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * asin(min(1.0, sqrt(a)))
    }
}

/**
 * Raw samples: one encrypted file per local day ("int_loc_yyyyMMdd.bin" in noBackupFilesDir, via SecureBox), each a
 * JSON array of [t, lat, lon, acc]. Pruned after 7 days (today counts as day 1).
 */
object LocStore {
    private const val PREFIX = "loc_"
    private val FMT: DateTimeFormatter = DateTimeFormatter.ofPattern("yyyyMMdd", Locale.ROOT)
    private const val MAX_PER_DAY = 3000

    private fun day(ms: Long): LocalDate = Instant.ofEpochMilli(ms).atZone(ZoneId.systemDefault()).toLocalDate()
    private fun name(d: LocalDate) = PREFIX + d.format(FMT)

    @Synchronized
    fun append(ctx: Context, pts: List<DoubleArray>) {
        for ((d, group) in pts.groupBy { day(it[0].toLong()) }) {
            val a = SecureBox.arr(ctx, name(d))
            for (p in group) a.put(JSONArray().put(p[0].toLong()).put(p[1]).put(p[2]).put(p[3].toInt()))
            val keep = JSONArray()
            for (i in maxOf(0, a.length() - MAX_PER_DAY) until a.length()) keep.put(a.get(i))
            SecureBox.put(ctx, name(d), keep)
        }
    }

    /** Samples with t >= [fromMs] (at most the last 7 days), oldest first. */
    fun read(ctx: Context, fromMs: Long, nowMs: Long = System.currentTimeMillis()): List<List<Number>> {
        val out = ArrayList<List<Number>>()
        var d = day(maxOf(fromMs, nowMs - TimeUnit.DAYS.toMillis(7)))
        val last = day(nowMs)
        while (!d.isAfter(last)) {
            val a = SecureBox.arr(ctx, name(d))
            for (i in 0 until a.length()) {
                val p = a.optJSONArray(i) ?: continue
                val t = p.optLong(0)
                if (t >= fromMs) out.add(listOf(t, p.optDouble(1), p.optDouble(2), p.optDouble(3)))
            }
            d = d.plusDays(1)
        }
        out.sortBy { it[0].toLong() }
        return out
    }

    private fun files(ctx: Context): List<File> = ctx.noBackupFilesDir.listFiles()?.filter { it.name.startsWith("int_$PREFIX") } ?: emptyList()

    /** True when the file for [fileDay] is older than [keepDays] days (today counts as day 1). */
    fun expired(fileDay: LocalDate, today: LocalDate, keepDays: Long = 7): Boolean = fileDay.isBefore(today.minusDays(keepDays - 1))

    fun prune(ctx: Context, nowMs: Long = System.currentTimeMillis()) {
        val today = day(nowMs)
        for (f in files(ctx)) {
            val d = runCatching { LocalDate.parse(f.name.removePrefix("int_$PREFIX").removeSuffix(".bin"), FMT) }.getOrNull()
            if (d == null || expired(d, today)) f.delete()
        }
    }

    fun wipe(ctx: Context) {
        for (f in files(ctx)) f.delete()
    }
}

/** Batched location fixes from the Fused Location Provider (our own PendingIntent). Not exported. */
class LocationSampleReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val r = LocationResult.extractResult(intent) ?: return
        val pending = goAsync()
        Thread {
            try {
                AutoPlaces.onSamples(context.applicationContext, r.locations)
            } catch (_: Exception) {
            } finally {
                pending.finish()
            }
        }.start()
    }
}

/** Exit of the current stay point's geofence. Not exported. */
class StayExitReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val ev = GeofencingEvent.fromIntent(intent) ?: return
        if (ev.hasError() || ev.geofenceTransition != Geofence.GEOFENCE_TRANSITION_EXIT) return
        val ctx = context.applicationContext
        val pending = goAsync()
        Thread {
            try {
                // The fix that triggered the exit is the first point outside: it closes the visit for Dart.
                ev.triggeringLocation?.let { LocStore.append(ctx, listOf(doubleArrayOf(it.time.toDouble(), it.latitude, it.longitude, if (it.hasAccuracy()) it.accuracy.toDouble() else 100.0))) }
                if (AutoPlaces.enabled(ctx)) AutoPlaces.enterMoving(ctx)
            } catch (_: Exception) {
            } finally {
                pending.finish()
            }
        }.start()
    }
}

/** Every 6 hours (battery not low): prune samples older than 7 days, re-arm sampling, let Dart process visits. */
class PlacesWorker(ctx: Context, params: WorkerParameters) : CoroutineWorker(ctx, params) {
    override suspend fun doWork(): Result {
        val ctx = applicationContext
        LocStore.prune(ctx)
        if (AutoPlaces.enabled(ctx)) {
            AutoPlaces.start(ctx)
            BgSync.enqueue(ctx)
        }
        return Result.success()
    }
}

/** "lima/places" (main and background engines). Payloads are never logged. */
class PlacesChannel(private val ctx: Context) : MethodChannel.MethodCallHandler {
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "configure" -> {
                    AutoPlaces.setEnabled(ctx, call.argument<Boolean>("enabled") == true)
                    result.success(null)
                }
                "status" -> result.success(mapOf("enabled" to AutoPlaces.enabled(ctx), "permission" to Geofences.hasPermission(ctx), "mode" to AutoPlaces.mode(ctx)))
                "samples" -> {
                    val from = (call.argument<Number>("from") ?: 0).toLong()
                    LocStore.prune(ctx)
                    result.success(LocStore.read(ctx, from))
                }
                "wipe" -> {
                    LocStore.wipe(ctx)
                    if (AutoPlaces.enabled(ctx)) {
                        AutoPlaces.stop(ctx)
                        AutoPlaces.start(ctx)
                    }
                    result.success(null)
                }
                "geocode" -> geocode(call.argument<Double>("lat") ?: 0.0, call.argument<Double>("lon") ?: 0.0, result)
                else -> result.notImplemented()
            }
        } catch (_: Exception) {
            result.error("PLACES_FAILED", "failed", null)
        }
    }

    /** Android's built-in Geocoder (free, no key): a short address line, or null. */
    private fun geocode(lat: Double, lon: Double, result: MethodChannel.Result) {
        val main = Handler(Looper.getMainLooper())
        fun done(a: Address?) = main.post { result.success(a?.let { short(it) }) }
        if (!Geocoder.isPresent()) return result.success(null)
        val g = Geocoder(ctx, Locale.forLanguageTag("vi-VN"))
        if (Build.VERSION.SDK_INT >= 33) {
            g.getFromLocation(lat, lon, 1, object : Geocoder.GeocodeListener {
                override fun onGeocode(addresses: MutableList<Address>) {
                    done(addresses.firstOrNull())
                }

                override fun onError(errorMessage: String?) {
                    done(null)
                }
            })
        } else {
            Thread {
                val a = try {
                    @Suppress("DEPRECATION")
                    g.getFromLocation(lat, lon, 1)?.firstOrNull()
                } catch (_: Exception) {
                    null
                }
                done(a)
            }.start()
        }
    }

    private fun short(a: Address): String? {
        val street = listOfNotNull(a.subThoroughfare, a.thoroughfare).joinToString(" ").trim()
        val parts = listOfNotNull(street.ifBlank { null }, a.subLocality ?: a.locality, a.subAdminArea).distinct()
        return parts.joinToString(", ").ifBlank { a.getAddressLine(0) }?.take(160)
    }
}
