package com.urdms.agent

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.PowerManager
import android.util.Log
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/**
 * Official Doze-compatible background JobService that syncs operational telemetry
 * and activity log batches via REST without requiring any screen-sharing notification.
 */
class TelemetrySyncJobService : JobService() {
    companion object {
        private const val TAG = "URDMS-Job"
        private const val JOB_ID = 4201
        private val http = OkHttpClient.Builder()
            .connectTimeout(10, TimeUnit.SECONDS)
            .readTimeout(15, TimeUnit.SECONDS)
            .build()

        fun schedule(context: Context) {
            val js = context.getSystemService(JobScheduler::class.java) ?: return
            val info = JobInfo.Builder(JOB_ID, ComponentName(context, TelemetrySyncJobService::class.java))
                .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                .setPeriodic(15 * 60_000L)
                .setPersisted(true)
                .build()
            js.schedule(info)
        }

        fun cancel(context: Context) {
            context.getSystemService(JobScheduler::class.java)?.cancel(JOB_ID)
        }
    }

    @Volatile
    private var cancelled = false

    override fun onStartJob(params: JobParameters?): Boolean {
        val server = Prefs.server(this)
        val token = Prefs.token(this)
        if (server.isNullOrBlank() || token.isNullOrBlank()) return false

        cancelled = false
        // Watchdog: keep persistent WebSocket service alive when unrestricted or Device Owner.
        if (Prefs.enabled(this) && AgentService.state == "stopped") {
            val pm = getSystemService(PowerManager::class.java)
            val dpm = EnterpriseAdminReceiver.dpm(this)
            if (pm.isIgnoringBatteryOptimizations(packageName) || dpm.isDeviceOwnerApp(packageName)) {
                runCatching {
                    val svc = Intent(this, AgentService::class.java)
                    if (Build.VERSION.SDK_INT >= 26) startForegroundService(svc) else startService(svc)
                }
            }
        }
        thread(name = "urdms-job-sync") {
            var reschedule = false
            try {
                val policy = ManagedPolicyManager.current(this)
                ActivityLogCollector.collectUsageEvents(this, policy)
                val heartbeat = TelemetryCollector.collectHeartbeat(this, policy)
                val batch = ActivityLogBuffer.peekBatch(this, 60)

                val body = JSONObject().put("heartbeat", heartbeat)
                if (batch.isNotEmpty()) {
                    body.put("events", JSONArray(batch))
                }

                val req = Request.Builder()
                    .url("$server/api/agents/telemetry")
                    .header("X-Device-Token", token)
                    .post(body.toString().toRequestBody("application/json".toMediaType()))
                    .build()

                http.newCall(req).execute().use { res ->
                    if (res.isSuccessful) {
                        if (batch.isNotEmpty()) ActivityLogBuffer.dropFirst(this, batch.size)
                        val respJson = runCatching { JSONObject(res.body?.string() ?: "{}") }.getOrNull()
                        respJson?.optJSONObject("policy")?.let { ManagedPolicyManager.saveFromServer(this, it) }
                    } else {
                        reschedule = res.code >= 500
                    }
                }
            } catch (e: Exception) {
                Log.d(TAG, "Background telemetry sync deferred: ${e.message}")
                reschedule = true
            } finally {
                if (!cancelled) jobFinished(params, reschedule)
            }
        }
        return true
    }

    override fun onStopJob(params: JobParameters?): Boolean {
        cancelled = true
        return true
    }
}

