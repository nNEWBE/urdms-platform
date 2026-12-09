package com.urdms.urdms_controller

import android.Manifest
import android.app.admin.DevicePolicyManager
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import com.urdms.agent.AgentService
import com.urdms.agent.ControlService
import com.urdms.agent.EnterpriseAdminReceiver
import com.urdms.agent.FileManagerHelper
import com.urdms.agent.ManagedPolicyManager
import com.urdms.agent.Prefs
import com.urdms.agent.TelemetrySyncJobService
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject
import kotlin.concurrent.thread

/** The console UI (Flutter), plus the bridge to the embedded device agent (com.urdms.agent) for Device mode. */
class MainActivity : FlutterActivity() {
    private val main = Handler(Looper.getMainLooper())
    private var methods: MethodChannel? = null
    private var events: EventChannel.EventSink? = null
    /** urdms://pair?server=..&code=.. from a console QR code, until Dart asks for it. */
    private var pendingLink: String? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        pendingLink = pairLink(intent)

        methods = MethodChannel(messenger, "urdms/agent").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "status" -> result.success(status())
                    "takeLink" -> { result.success(pendingLink); pendingLink = null }
                    "pair" -> pair(call.argument<String>("server") ?: "", call.argument<String>("code") ?: "", result)
                    "start" -> {
                        if (Prefs.token(this@MainActivity) == null) result.error("not_paired", "Pair this device first", null)
                        else { Prefs.setEnabled(this@MainActivity, true); startAgent(); result.success(status()) }
                    }
                    "stop" -> {
                        Prefs.setEnabled(this@MainActivity, false)
                        stopService(Intent(this@MainActivity, AgentService::class.java))
                        result.success(status())
                    }
                    "unpair" -> {
                        TelemetrySyncJobService.cancel(this@MainActivity)
                        stopService(Intent(this@MainActivity, AgentService::class.java))
                        Prefs.clear(this@MainActivity)
                        result.success(status())
                    }
                    "setKeepAccess" -> { Prefs.setKeepAccess(this@MainActivity, call.argument<Boolean>("on") == true); result.success(status()) }
                    "revokeAccess" -> {
                        if (AgentService.state != "stopped") {
                            startService(Intent(this@MainActivity, AgentService::class.java).setAction(AgentService.ACTION_REVOKE_CAPTURE))
                        }
                        result.success(status())
                    }
                    "openAccessibility" -> { startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)); result.success(null) }
                    // Optional managed-device features; each one is switched on by the person holding the phone.
                    "activateAdmin" -> {
                        startActivity(Intent(DevicePolicyManager.ACTION_ADD_DEVICE_ADMIN)
                            .putExtra(DevicePolicyManager.EXTRA_DEVICE_ADMIN, EnterpriseAdminReceiver.componentName(this@MainActivity))
                            .putExtra(DevicePolicyManager.EXTRA_ADD_EXPLANATION, getString(com.urdms.urdms_controller.R.string.admin_description)))
                        result.success(null)
                    }
                    "openUsageAccess" -> { startActivity(Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS)); result.success(null) }
                    "requestBatteryUnrestricted" -> {
                        startActivity(Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:$packageName")))
                        result.success(null)
                    }
                    "openStorageAccess" -> {
                        if (Build.VERSION.SDK_INT >= 30) {
                            runCatching {
                                startActivity(Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION, Uri.parse("package:$packageName")))
                            }.onFailure {
                                startActivity(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION))
                            }
                        } else {
                            requestPermissions(arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE, Manifest.permission.WRITE_EXTERNAL_STORAGE), 2)
                        }
                        result.success(null)
                    }
                    "requestCameraPermission" -> {
                        requestPermissions(arrayOf(Manifest.permission.CAMERA), 3)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }

        EventChannel(messenger, "urdms/agent/status").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, sink: EventChannel.EventSink) {
                events = sink
                AgentService.onChange = { events?.success(status()) }
                sink.success(status())
            }
            override fun onCancel(arguments: Any?) {
                events = null
                AgentService.onChange = null
            }
        })
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        pairLink(intent)?.let { methods?.invokeMethod("link", it) }
    }

    // Accessibility is switched in system settings, so refresh when the user comes back.
    override fun onResume() {
        super.onResume()
        events?.success(status())
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        events?.success(status())
    }

    private fun pairLink(i: Intent?): String? = i?.data?.takeIf { it.scheme == "urdms" && it.host == "pair" }?.toString()

    private fun status(): Map<String, Any?> = mapOf(
        "paired" to (Prefs.token(this) != null),
        "server" to Prefs.server(this),
        "deviceId" to Prefs.deviceId(this),
        "lab" to Prefs.lab(this),
        "keepAccess" to Prefs.keepAccess(this),
        "state" to AgentService.state,
        "sharingWith" to AgentService.sharingWith,
        "accessApproved" to AgentService.accessApproved,
        "touchControl" to (ControlService.instance != null),
        "managementMode" to EnterpriseAdminReceiver.managementMode(this),
        "usageAccess" to ManagedPolicyManager.hasUsageAccess(this),
        "batteryUnrestricted" to (getSystemService(PowerManager::class.java)?.isIgnoringBatteryOptimizations(packageName) == true),
        "storageAccess" to FileManagerHelper.hasStorageAccess(this),
        "cameraPermission" to (checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED),
    )

    private fun startAgent() {
        if (Build.VERSION.SDK_INT >= 33) requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1)
        startForegroundService(Intent(this, AgentService::class.java))
    }

    private fun pair(server: String, code: String, result: MethodChannel.Result) {
        val url = server.trim().trimEnd('/')
        if (!code.matches(Regex("\\d{6}"))) return result.error("bad_code", "The code must be 6 digits", null)
        if (!url.startsWith("http://") && !url.startsWith("https://")) return result.error("bad_server", "The server must start with http:// or https://", null)
        thread {
            try {
                val body = JSONObject().put("code", code).put("hostname", "${Build.MANUFACTURER} ${Build.MODEL}").put("platform", "android")
                val res = OkHttpClient().newCall(Request.Builder().url("$url/api/agents/pair")
                    .post(body.toString().toRequestBody("application/json".toMediaType())).build()).execute()
                val j = runCatching { JSONObject(res.body?.string() ?: "{}") }.getOrDefault(JSONObject())
                main.post {
                    if (res.isSuccessful) {
                        // Re-pairing: the running agent must reconnect with the new token.
                        stopService(Intent(this, AgentService::class.java))
                        Prefs.clear(this)
                        Prefs.save(this, url, j.getString("token"), j.getLong("deviceId"))
                        startAgent()
                        result.success(status())
                    } else result.error("pair_failed", "Pairing failed: " + j.optString("message", "HTTP ${res.code}"), null)
                }
            } catch (e: Exception) {
                main.post { result.error("pair_failed", "Cannot reach $url (${e.message})", null) }
            }
        }
    }
}
