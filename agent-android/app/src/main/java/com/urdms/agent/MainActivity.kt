package com.urdms.agent

import android.Manifest
import android.app.Activity
import android.app.admin.DevicePolicyManager
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.text.InputType
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject
import kotlin.concurrent.thread

/** Settings stored in private SharedPreferences. */
object Prefs {
    private fun p(c: Context) = c.getSharedPreferences("urdms", Context.MODE_PRIVATE)
    fun server(c: Context) = p(c).getString("server", null)
    fun token(c: Context) = p(c).getString("token", null)
    fun deviceId(c: Context) = p(c).getLong("deviceId", 0)
    fun save(c: Context, server: String, token: String, id: Long) =
        p(c).edit().putString("server", server).putString("token", token).putLong("deviceId", id).apply()
    fun clear(c: Context) = p(c).edit().clear().apply()
}

/**
 * Pairing screen + enterprise compliance & privacy status.
 * Transparently shows official admin framework posture and active telemetry policy.
 */
class MainActivity : Activity() {
    private lateinit var status: TextView

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= 33) requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1)

        val pad = (16 * resources.displayMetrics.density).toInt()
        val root = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(pad, pad, pad, pad) }
        status = TextView(this).apply { textSize = 15f }
        val server = EditText(this).apply { hint = "Server, e.g. http://192.168.1.10:8080"; inputType = InputType.TYPE_TEXT_VARIATION_URI; setText(Prefs.server(context) ?: "http://") }
        val code = EditText(this).apply { hint = "6-digit pairing code"; inputType = InputType.TYPE_CLASS_NUMBER }
        val pair = Button(this).apply { text = "Pair this device" }
        val start = Button(this).apply { text = "Start managed agent" }
        val adminBtn = Button(this).apply { text = "Activate Enterprise Device Admin" }
        val usageBtn = Button(this).apply { text = "Grant Usage Access (UsageStatsManager)" }
        val access = Button(this).apply { text = "Enable remote touch control (Accessibility)" }
        val unpair = Button(this).apply { text = "Unpair" }
        val info = TextView(this).apply {
            text = "\nEnterprise Monitoring & OS Privacy Compliance:\n" +
                "• Uses official Android frameworks (DevicePolicyManager, UsageStatsManager, JobScheduler).\n" +
                "• Collects operational health & structured activity logs WITHOUT screen capture or screen-sharing notifications.\n" +
                "• Screen viewing only occurs if you explicitly tap Allow on Android's per-session screen-capture prompt.\n" +
                "• Provision full Device Owner via: adb shell dpm set-device-owner com.urdms.agent/.EnterpriseAdminReceiver"
        }
        listOf(status, server, code, pair, start, adminBtn, usageBtn, access, unpair, info).forEach { root.addView(it) }
        setContentView(ScrollView(this).apply { addView(root) })

        pair.setOnClickListener {
            val url = server.text.toString().trim().trimEnd('/')
            val c = code.text.toString().trim()
            if (!c.matches(Regex("\\d{6}"))) { status.text = "Code must be 6 digits"; return@setOnClickListener }
            status.text = "Pairing..."
            thread {
                val msg = try {
                    val body = JSONObject().put("code", c).put("hostname", "${Build.MANUFACTURER} ${Build.MODEL}").put("platform", "android")
                    val res = OkHttpClient().newCall(Request.Builder().url("$url/api/agents/pair")
                        .post(body.toString().toRequestBody("application/json".toMediaType())).build()).execute()
                    val j = JSONObject(res.body?.string() ?: "{}")
                    if (res.isSuccessful) {
                        Prefs.save(this, url, j.getString("token"), j.getLong("deviceId"))
                        startAgent()
                        TelemetrySyncJobService.schedule(this)
                        "Paired as device ${j.getLong("deviceId")}. Managed agent started."
                    } else "Pairing failed: ${j.optString("message", "HTTP ${res.code}")}"
                } catch (e: Exception) { "Pairing failed: ${e.message}" }
                runOnUiThread { status.text = msg }
            }
        }
        start.setOnClickListener { if (Prefs.token(this) == null) status.text = "Pair first" else startAgent() }
        adminBtn.setOnClickListener {
            val i = Intent(DevicePolicyManager.ACTION_ADD_DEVICE_ADMIN).apply {
                putExtra(DevicePolicyManager.EXTRA_DEVICE_ADMIN, EnterpriseAdminReceiver.componentName(this@MainActivity))
                putExtra(DevicePolicyManager.EXTRA_ADD_EXPLANATION, getString(R.string.admin_description))
            }
            startActivity(i)
        }
        usageBtn.setOnClickListener { startActivity(Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS)) }
        access.setOnClickListener { startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)) }
        unpair.setOnClickListener {
            TelemetrySyncJobService.cancel(this)
            stopService(Intent(this, AgentService::class.java))
            Prefs.clear(this)
            refresh()
        }
    }

    override fun onResume() {
        super.onResume()
        refresh()
    }

    private fun refresh() {
        val mode = EnterpriseAdminReceiver.managementMode(this)
        val usage = ManagedPolicyManager.hasUsageAccess(this)
        val policy = ManagedPolicyManager.current(this)
        val paired = if (Prefs.token(this) == null) "Not paired"
        else "Paired: device ${Prefs.deviceId(this)} -> ${Prefs.server(this)}"
        status.text = "$paired\n" +
            "Management mode: $mode\n" +
            "UsageStats access: ${if (usage) "granted" else "not granted"}\n" +
            "Privacy mode: ${policy.privacyMode} (telemetry=${policy.telemetryEnabled}, activity=${policy.activityLoggingEnabled})\n" +
            "Background screen capture: DISABLED (no screen-share notifications)\n" +
            "Touch control (optional): ${if (ControlService.instance != null) "enabled" else "disabled"}"
    }

    private fun startAgent() {
        val i = Intent(this, AgentService::class.java)
        if (Build.VERSION.SDK_INT >= 26) startForegroundService(i) else startService(i)
    }
}
