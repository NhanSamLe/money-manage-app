package vn.lima.app.integrations

import android.Manifest
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import com.google.android.gms.location.Geofence
import com.google.android.gms.location.GeofencingEvent
import com.google.android.gms.location.GeofencingRequest
import com.google.android.gms.location.LocationServices
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

/**
 * Geofence auto check-in. Places (id, lat, lon, radius) are saved encrypted so they can be re-registered after a reboot.
 * Transitions go to an encrypted queue; Flutter posts them (each with its own id, so retries are idempotent).
 *
 * Exception to "PendingIntents are immutable": Play services must fill in the triggering geofences, so this one is
 * FLAG_MUTABLE (required by the Geofencing API on Android 12+). It is an explicit intent to our own non-exported
 * receiver, so it cannot be redirected elsewhere.
 */
object Geofences {
    private const val STORE = "geofences"
    const val QUEUE = "geofence_queue"

    private fun pendingIntent(ctx: Context): PendingIntent {
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
        return PendingIntent.getBroadcast(ctx, 7401, Intent(ctx, GeofenceReceiver::class.java), flags)
    }

    fun hasPermission(ctx: Context): Boolean {
        val fine = ctx.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
        val bg = Build.VERSION.SDK_INT < 29 ||
            ctx.checkSelfPermission(Manifest.permission.ACCESS_BACKGROUND_LOCATION) == PackageManager.PERMISSION_GRANTED
        return fine && bg
    }

    fun set(ctx: Context, places: JSONArray) {
        SecureBox.put(ctx, STORE, places)
        register(ctx)
    }

    fun register(ctx: Context) {
        val places = SecureBox.arr(ctx, STORE)
        if (places.length() == 0 || !hasPermission(ctx)) return
        val fences = (0 until places.length()).mapNotNull { i ->
            val p = places.optJSONObject(i) ?: return@mapNotNull null
            Geofence.Builder()
                .setRequestId(p.optString("id"))
                .setCircularRegion(p.optDouble("lat"), p.optDouble("lon"), p.optDouble("radius", 150.0).toFloat().coerceIn(50f, 1000f))
                .setExpirationDuration(Geofence.NEVER_EXPIRE)
                .setTransitionTypes(Geofence.GEOFENCE_TRANSITION_ENTER or Geofence.GEOFENCE_TRANSITION_EXIT)
                .build()
        }.take(20)
        if (fences.isEmpty()) return
        val req = GeofencingRequest.Builder().setInitialTrigger(GeofencingRequest.INITIAL_TRIGGER_ENTER).addGeofences(fences).build()
        try {
            val client = LocationServices.getGeofencingClient(ctx)
            client.removeGeofences(pendingIntent(ctx)).addOnCompleteListener {
                try {
                    client.addGeofences(req, pendingIntent(ctx))
                } catch (_: SecurityException) {
                }
            }
        } catch (_: SecurityException) {
            // permission revoked: nothing registered
        }
    }

    fun clear(ctx: Context) {
        try {
            LocationServices.getGeofencingClient(ctx).removeGeofences(pendingIntent(ctx))
        } catch (_: Exception) {
        }
        SecureBox.write(ctx, STORE, null)
        SecureBox.write(ctx, QUEUE, null)
    }
}

/** Receives geofence transitions from Play services (through our own PendingIntent). Not exported. */
class GeofenceReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val ev = GeofencingEvent.fromIntent(intent) ?: return
        if (ev.hasError()) return
        val kind = when (ev.geofenceTransition) {
            Geofence.GEOFENCE_TRANSITION_ENTER -> "ENTER"
            Geofence.GEOFENCE_TRANSITION_EXIT -> "EXIT"
            else -> return
        }
        for (g in ev.triggeringGeofences ?: emptyList()) {
            SecureBox.append(
                context, Geofences.QUEUE,
                JSONObject().put("id", UUID.randomUUID().toString()).put("placeId", g.requestId).put("kind", kind)
                    .put("at", System.currentTimeMillis()),
                200
            )
        }
        vn.lima.app.widgets.BgSync.enqueue(context) // post arrivals in the background, without opening LiMa (D-033)
    }
}

/** Re-registers geofences and the reply-reminder alarm after a reboot / app update. Not exported (system broadcasts
 *  still reach a non-exported receiver). */
class IntegrationsBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_BOOT_COMPLETED && intent.action != Intent.ACTION_MY_PACKAGE_REPLACED) return
        Geofences.register(context)
        // Automatic place detection: location requests and the stay geofence do not survive a reboot.
        if (vn.lima.app.places.AutoPlaces.enabled(context)) {
            vn.lima.app.places.AutoPlaces.start(context)
            vn.lima.app.places.AutoPlaces.schedule(context)
        }
        if (IntConfig.load(context).replies) ChatTracker.schedule(context, System.currentTimeMillis() + 60_000L)
    }
}
