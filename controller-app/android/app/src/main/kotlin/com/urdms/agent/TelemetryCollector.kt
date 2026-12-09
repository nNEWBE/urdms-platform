package com.urdms.agent

import android.app.ActivityManager
import android.app.KeyguardManager
import android.app.admin.DevicePolicyManager
import android.app.usage.UsageEvents
import android.app.usage.UsageStatsManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.BatteryManager
import android.os.Build
import android.os.Environment
import android.os.PowerManager
import android.os.StatFs
import android.os.SystemClock
import org.json.JSONObject
import kotlin.math.roundToInt

/**
 * Collects compliant operational telemetry and device compliance posture strictly via
 * official Android framework APIs (never initializes MediaProjection or screen capture).
 */
object TelemetryCollector {
    const val TELEMETRY_MODE = "OFFICIAL_ADMIN_NO_CAPTURE"

    fun collectHeartbeat(c: Context, policy: ManagedPolicyManager.MonitoringPolicy = ManagedPolicyManager.current(c)): JSONObject {
        val out = JSONObject()
            .put("type", "heartbeat")
            .put("uptime", SystemClock.elapsedRealtime() / 1000)
            .put("telemetryMode", TELEMETRY_MODE)

        // Official DevicePolicyManager & OS compliance posture
        val dpm = EnterpriseAdminReceiver.dpm(c)
        val admin = EnterpriseAdminReceiver.componentName(c)
        val mode = EnterpriseAdminReceiver.managementMode(c)
        val isOwner = dpm.isDeviceOwnerApp(c.packageName)
        val usageGranted = ManagedPolicyManager.hasUsageAccess(c)
        val km = c.getSystemService(KeyguardManager::class.java)
        val encStatus = runCatching { dpm.storageEncryptionStatus }.getOrDefault(DevicePolicyManager.ENCRYPTION_STATUS_UNSUPPORTED)
        val encrypted = encStatus == DevicePolicyManager.ENCRYPTION_STATUS_ACTIVE ||
            encStatus == DevicePolicyManager.ENCRYPTION_STATUS_ACTIVE_DEFAULT_KEY ||
            encStatus == DevicePolicyManager.ENCRYPTION_STATUS_ACTIVE_PER_USER

        out.put("managementMode", mode)
            .put("securityPatch", Build.VERSION.SECURITY_PATCH)
            .put("deviceEncrypted", encrypted)
            .put("screenLockEnforced", km?.isDeviceSecure ?: false)
            .put("usageAccessGranted", usageGranted)
            .put("accessibilityEnabled", ControlService.instance != null)
            .put("securityLoggingActive", isOwner && runCatching { dpm.isSecurityLoggingEnabled(admin) }.getOrDefault(false))
            .put("networkLoggingActive", isOwner && runCatching { dpm.isNetworkLoggingEnabled(admin) }.getOrDefault(false))

        if (!policy.telemetryEnabled) {
            return out.put("foregroundTitle", "Telemetry paused by policy")
        }

        // Memory
        val am = c.getSystemService(ActivityManager::class.java)
        val mi = ActivityManager.MemoryInfo().also { am.getMemoryInfo(it) }
        out.put("ramUsed", mi.totalMem - mi.availMem).put("ramTotal", mi.totalMem)

        // Internal storage
        runCatching {
            val stat = StatFs(Environment.getDataDirectory().path)
            val total = stat.totalBytes
            val free = stat.availableBytes
            out.put("storageUsed", (total - free).coerceAtLeast(0L)).put("storageTotal", total)
        }

        // Battery & charging state
        val battIntent = c.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val bm = c.getSystemService(BatteryManager::class.java)
        val level = bm.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY).let {
            if (it in 0..100) it else battIntent?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
        }
        val plugged = battIntent?.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) ?: 0
        val status = battIntent?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
        val charging = plugged != 0 || status == BatteryManager.BATTERY_STATUS_CHARGING || status == BatteryManager.BATTERY_STATUS_FULL
        val source = when (plugged) {
            BatteryManager.BATTERY_PLUGGED_AC -> "AC"
            BatteryManager.BATTERY_PLUGGED_USB -> "USB"
            BatteryManager.BATTERY_PLUGGED_WIRELESS -> "WIRELESS"
            else -> "BATTERY"
        }
        val tempTenths = battIntent?.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, Int.MIN_VALUE) ?: Int.MIN_VALUE
        if (level >= 0) out.put("batteryLevel", level)
        out.put("charging", charging).put("chargeSource", source)
        if (tempTenths != Int.MIN_VALUE && tempTenths > -500 && tempTenths < 1500) {
            out.put("batteryTempC", ((tempTenths / 10.0) * 10).roundToInt() / 10.0)
        }

        // Power & thermal
        val pm = c.getSystemService(PowerManager::class.java)
        out.put("screenInteractive", pm.isInteractive).put("powerSaveMode", pm.isPowerSaveMode)
        if (Build.VERSION.SDK_INT >= 29) {
            val thermal = when (pm.currentThermalStatus) {
                PowerManager.THERMAL_STATUS_NONE -> "NONE"
                PowerManager.THERMAL_STATUS_LIGHT -> "LIGHT"
                PowerManager.THERMAL_STATUS_MODERATE -> "MODERATE"
                PowerManager.THERMAL_STATUS_SEVERE -> "SEVERE"
                PowerManager.THERMAL_STATUS_CRITICAL -> "CRITICAL"
                PowerManager.THERMAL_STATUS_EMERGENCY -> "EMERGENCY"
                PowerManager.THERMAL_STATUS_SHUTDOWN -> "SHUTDOWN"
                else -> "UNKNOWN"
            }
            out.put("thermalStatus", thermal)
        }

        // Network connectivity metadata (no payload inspection)
        val cm = c.getSystemService(ConnectivityManager::class.java)
        val caps = cm?.activeNetwork?.let { cm.getNetworkCapabilities(it) }
        val vpn = caps?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true
        val netType = when {
            caps == null -> "OFFLINE"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "WIFI"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "CELLULAR"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ETHERNET"
            vpn -> "VPN"
            else -> "OTHER"
        }
        out.put("networkType", netType)
            .put("networkMetered", caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED) == false)
            .put("vpnActive", vpn)

        // Foreground app via official UsageStatsManager (never screen capture)
        val fg = if (usageGranted && policy.activityLoggingEnabled && policy.privacyMode != "MINIMAL") {
            latestForegroundApp(c, policy.privacyMode)
        } else null
        if (fg != null) {
            out.put("foregroundApp", fg.first)
            out.put("foregroundTitle", "${fg.second} · Battery ${if (level >= 0) "$level%" else "-"}")
        } else {
            out.put("foregroundTitle", "Battery ${if (level >= 0) "$level%" else "-"} · $netType")
        }

        return out
    }

    private fun latestForegroundApp(c: Context, privacyMode: String): Pair<String, String>? {
        val usm = c.getSystemService(UsageStatsManager::class.java) ?: return null
        val now = System.currentTimeMillis()
        val events = runCatching { usm.queryEvents(now - 5 * 60_000L, now) }.getOrNull() ?: return null
        val ev = UsageEvents.Event()
        var latestPkg: String? = null
        var latestTs = 0L
        while (events.hasNextEvent()) {
            events.getNextEvent(ev)
            val isResume = if (Build.VERSION.SDK_INT >= 29) {
                ev.eventType == UsageEvents.Event.ACTIVITY_RESUMED
            } else {
                @Suppress("DEPRECATION")
                ev.eventType == UsageEvents.Event.MOVE_TO_FOREGROUND
            }
            if (isResume && ev.timeStamp >= latestTs && !ev.packageName.isNullOrBlank()) {
                latestTs = ev.timeStamp
                latestPkg = ev.packageName
            }
        }
        val pkg = latestPkg ?: return null
        val rawLabel = runCatching {
            val ai = c.packageManager.getApplicationInfo(pkg, 0)
            c.packageManager.getApplicationLabel(ai).toString()
        }.getOrNull()
        val (sanPkg, sanLabel) = ManagedPolicyManager.sanitizePackage(pkg, rawLabel, privacyMode)
        return if (sanPkg != null && sanLabel != null) sanPkg to sanLabel else null
    }
}

