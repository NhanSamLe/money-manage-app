package vn.lima.app.life

import android.app.Activity
import android.content.Intent
import android.net.Uri
import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.PermissionController
import androidx.health.connect.client.permission.HealthPermission
import androidx.health.connect.client.records.ExerciseSessionRecord
import androidx.health.connect.client.records.HeartRateRecord
import androidx.health.connect.client.records.SleepSessionRecord
import androidx.health.connect.client.records.StepsRecord
import androidx.health.connect.client.request.AggregateRequest
import androidx.health.connect.client.request.ReadRecordsRequest
import androidx.health.connect.client.time.TimeRangeFilter
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import java.time.Instant

/**
 * Health Connect (read only): steps, sleep sessions, exercise sessions, optional heart rate. Each permission is optional;
 * reads skip what was not granted. Values go back to Dart, which maps them to day totals, actual time blocks and habit
 * auto-complete. Nothing is written to Health Connect.
 */
class HealthBridge(private val activity: Activity) : MethodChannel.MethodCallHandler {
    companion object {
        const val REQ = 7602
        private const val PROVIDER = "com.google.android.apps.healthdata"
        val ALL = mapOf(
            "steps" to HealthPermission.getReadPermission(StepsRecord::class),
            "sleep" to HealthPermission.getReadPermission(SleepSessionRecord::class),
            "exercise" to HealthPermission.getReadPermission(ExerciseSessionRecord::class),
            "heart" to HealthPermission.getReadPermission(HeartRateRecord::class),
        )
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)

    private fun status(): String = when (HealthConnectClient.getSdkStatus(activity, PROVIDER)) {
        HealthConnectClient.SDK_AVAILABLE -> "ok"
        HealthConnectClient.SDK_UNAVAILABLE_PROVIDER_UPDATE_REQUIRED -> "needs_update"
        else -> "unavailable"
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "status" -> result.success(status())
            "install" -> {
                try {
                    activity.startActivity(
                        Intent(Intent.ACTION_VIEW, Uri.parse("market://details?id=$PROVIDER&url=healthconnect%3A%2F%2Fonboarding"))
                            .setPackage("com.android.vending")
                    )
                } catch (_: Exception) {
                }
                result.success(null)
            }
            "granted" -> {
                if (status() != "ok") return result.success(emptyList<String>())
                scope.launch {
                    val g = try {
                        HealthConnectClient.getOrCreate(activity).permissionController.getGrantedPermissions()
                    } catch (_: Exception) {
                        emptySet()
                    }
                    result.success(ALL.filterValues { it in g }.keys.toList())
                }
            }
            "request" -> {
                if (status() != "ok") return result.success(emptyList<String>())
                val wanted = (call.argument<List<String>>("kinds") ?: emptyList()).mapNotNull { ALL[it] }.toSet()
                if (wanted.isEmpty()) return result.success(emptyList<String>())
                val intent = PermissionController.createRequestPermissionResultContract().createIntent(activity, wanted)
                ActivityResults.expect(REQ) { _, _ ->
                    scope.launch {
                        val g = try {
                            HealthConnectClient.getOrCreate(activity).permissionController.getGrantedPermissions()
                        } catch (_: Exception) {
                            emptySet()
                        }
                        result.success(ALL.filterValues { it in g }.keys.toList())
                    }
                }
                @Suppress("DEPRECATION")
                activity.startActivityForResult(intent, REQ)
            }
            "read" -> {
                if (status() != "ok") return result.error("UNAVAILABLE", null, null)
                val from = Instant.ofEpochMilli((call.argument<Number>("from") ?: 0).toLong())
                val to = Instant.ofEpochMilli((call.argument<Number>("to") ?: 0).toLong())
                if (!to.isAfter(from) || to.toEpochMilli() - from.toEpochMilli() > 3L * 86_400_000) return result.error("BAD_RANGE", null, null)
                scope.launch {
                    try {
                        result.success(read(from, to))
                    } catch (e: Exception) {
                        result.error("READ_FAILED", e.javaClass.simpleName, null)
                    }
                }
            }
            else -> result.notImplemented()
        }
    }

    private suspend fun read(from: Instant, to: Instant): Map<String, Any?> {
        val client = HealthConnectClient.getOrCreate(activity)
        val g = client.permissionController.getGrantedPermissions()
        val range = TimeRangeFilter.between(from, to)
        val out = HashMap<String, Any?>()
        if (ALL["steps"] in g) {
            val agg = client.aggregate(AggregateRequest(setOf(StepsRecord.COUNT_TOTAL), range))
            out["steps"] = agg[StepsRecord.COUNT_TOTAL] ?: 0L
        }
        if (ALL["sleep"] in g) {
            out["sleep"] = client.readRecords(ReadRecordsRequest(SleepSessionRecord::class, range)).records.map {
                mapOf("start" to it.startTime.toEpochMilli(), "end" to it.endTime.toEpochMilli())
            }
        }
        if (ALL["exercise"] in g) {
            out["exercise"] = client.readRecords(ReadRecordsRequest(ExerciseSessionRecord::class, range)).records.map {
                mapOf("start" to it.startTime.toEpochMilli(), "end" to it.endTime.toEpochMilli(), "type" to it.exerciseType)
            }
        }
        if (ALL["heart"] in g) {
            val agg = client.aggregate(AggregateRequest(setOf(HeartRateRecord.BPM_AVG), range))
            out["heart_avg"] = agg[HeartRateRecord.BPM_AVG]
        }
        return out
    }
}
