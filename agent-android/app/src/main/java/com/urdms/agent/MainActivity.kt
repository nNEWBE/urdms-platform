package com.urdms.agent

import android.Manifest
import android.app.Activity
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
    /** The lab/room name the admin assigned when generating the pairing code (server's "welcome" message). */
    fun lab(c: Context) = p(c).getString("lab", null)
    fun saveLab(c: Context, lab: String?) = p(c).edit().putString("lab", lab).apply()
    /** Keep the approved screen capture between viewer sessions (so the user is asked once, not every time). */
    fun keepAccess(c: Context) = p(c).getBoolean("keepAccess", true)
    fun setKeepAccess(c: Context, v: Boolean) = p(c).edit().putBoolean("keepAccess", v).apply()
    fun clear(c: Context) = p(c).edit().clear().apply()
}

/** Pairing screen + status. Everything the agent does is visible here and in its notification. */
class MainActivity : Activity() {
    private lateinit var status: TextView

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= 33) requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1)

        val pad = (16 * resources.displayMetrics.density).toInt()
        val root = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(pad, pad, pad, pad) }
        status = TextView(this).apply { textSize = 16f }
        val code = EditText(this).apply { hint = "6-digit pairing code"; inputType = InputType.TYPE_CLASS_NUMBER }
        val server = EditText(this).apply { hint = "Server, e.g. http://100.x.y.z:8080 (Tailscale) or https://name.duckdns.org"; inputType = InputType.TYPE_TEXT_VARIATION_URI; setText(Prefs.server(context) ?: "http://") }
        // Deep link from the console QR code: urdms://pair?server=https://host&code=123456 (prefills only; the user taps Pair).
        intent?.data?.takeIf { it.scheme == "urdms" && it.host == "pair" }?.let { u ->
            u.getQueryParameter("server")?.let { server.setText(it) }
            u.getQueryParameter("code")?.let { code.setText(it) }
        }
        val pair = Button(this).apply { text = "Pair this device" }
        val start = Button(this).apply { text = "Start agent" }
        val access = Button(this).apply { text = "Enable remote touch control (Accessibility)" }
        val unpair = Button(this).apply { text = "Unpair" }
        val keep = android.widget.Switch(this).apply {
            text = "Remember screen-share approval while the agent runs"
            isChecked = Prefs.keepAccess(context)
            setOnCheckedChangeListener { _, on -> Prefs.setKeepAccess(context, on) }
        }
        val revoke = Button(this).apply { text = "Stop screen access now" }
        val info = TextView(this).apply {
            text = "\nThis is official IT equipment monitoring, not a personal app.\n\n" +
                "What this app does:\n• Keeps this device connected to your organization's URDMS server.\n" +
                "• A notification always reads \"Lab monitoring active\" while the agent is running, named to this device's assigned room.\n" +
                "• An administrator can view the screen only after you tap Allow on the screen-capture prompt. With \"Remember screen-share approval\" on, that approval lasts until you tap Stop or Android ends it; Android's own screen-capture indicator stays visible the whole time.\n" +
                "• Touch control works only if you enable the Accessibility service.\n" +
                "• A notification is always visible while the agent or a session is running — never hidden."
        }
        listOf(status, server, code, pair, start, access, keep, revoke, unpair, info).forEach { root.addView(it) }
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
                        "Paired as device ${j.getLong("deviceId")}. Agent started."
                    } else "Pairing failed: ${j.optString("message", "HTTP ${res.code}")}"
                } catch (e: Exception) { "Pairing failed: ${e.message}" }
                runOnUiThread { status.text = msg }
            }
        }
        start.setOnClickListener { if (Prefs.token(this) == null) status.text = "Pair first" else startAgent() }
        access.setOnClickListener { startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)) }
        revoke.setOnClickListener {
            if (Prefs.token(this) != null) startService(Intent(this, AgentService::class.java).setAction(AgentService.ACTION_REVOKE_CAPTURE))
            status.text = "Screen access stopped. A viewer needs your approval again."
        }
        unpair.setOnClickListener {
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
        status.text = if (Prefs.token(this) == null) "Not paired" else
            "Paired: device ${Prefs.deviceId(this)} → ${Prefs.server(this)}\n" +
                "Room: ${Prefs.lab(this)?.takeIf { it.isNotBlank() } ?: "(not set)"}\n" +
                "Touch control: ${if (ControlService.instance != null) "enabled" else "disabled"}"
    }

    private fun startAgent() {
        val i = Intent(this, AgentService::class.java)
        if (Build.VERSION.SDK_INT >= 26) startForegroundService(i) else startService(i)
    }
}
