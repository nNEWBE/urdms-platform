package com.urdms.agent

import android.app.AppOpsManager
import android.app.admin.DevicePolicyManager
import android.content.Context
import android.content.RestrictionsManager
import android.os.Build
import android.os.Process
import android.util.Log
import org.json.JSONObject
import java.security.MessageDigest

/**
 * Resolves enterprise monitoring & privacy policy from Android Managed Configurations
 * (RestrictionsManager, authoritative when pushed by an EMM) and server-pushed policies.
 */
object ManagedPolicyManager {
    private const val TAG = "URDMS-Policy"
    private const val PREFS = "urdms_policy"

    data class MonitoringPolicy(
        val telemetryEnabled: Boolean = true,
        val activityLoggingEnabled: Boolean = true,
        val securityLogsEnabled: Boolean = true,
        val networkMetadataEnabled: Boolean = false,
        val privacyMode: String = "STANDARD", // STANDARD | HASH_PACKAGES | MINIMAL
        val heartbeatIntervalSec: Int = 10,
        val activityBatchIntervalSec: Int = 30,
    )

    private fun prefs(c: Context) = c.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun saveFromServer(c: Context, m: JSONObject) {
        val mode = m.optString("privacyMode", "STANDARD").uppercase().let {
            if (it in setOf("STANDARD", "HASH_PACKAGES", "MINIMAL")) it else "STANDARD"
        }
        prefs(c).edit()
            .putBoolean("telemetryEnabled", m.optBoolean("telemetryEnabled", true))
            .putBoolean("activityLoggingEnabled", m.optBoolean("activityLoggingEnabled", true))
            .putBoolean("securityLogsEnabled", m.optBoolean("securityLogsEnabled", true))
            .putBoolean("networkMetadataEnabled", m.optBoolean("networkMetadataEnabled", false))
            .putString("privacyMode", mode)
            .putInt("heartbeatIntervalSec", m.optInt("heartbeatIntervalSec", 10).coerceIn(5, 300))
            .putInt("activityBatchIntervalSec", m.optInt("activityBatchIntervalSec", 30).coerceIn(15, 600))
            .apply()
        applyDeviceOwnerPolicies(c)
    }

    /** Returns effective policy: EMM Managed Configurations override server defaults if present. */
    fun current(c: Context): MonitoringPolicy {
        val p = prefs(c)
        var policy = MonitoringPolicy(
            telemetryEnabled = p.getBoolean("telemetryEnabled", true),
            activityLoggingEnabled = p.getBoolean("activityLoggingEnabled", true),
            securityLogsEnabled = p.getBoolean("securityLogsEnabled", true),
            networkMetadataEnabled = p.getBoolean("networkMetadataEnabled", false),
            privacyMode = p.getString("privacyMode", "STANDARD") ?: "STANDARD",
            heartbeatIntervalSec = p.getInt("heartbeatIntervalSec", 10).coerceIn(5, 300),
            activityBatchIntervalSec = p.getInt("activityBatchIntervalSec", 30).coerceIn(15, 600),
        )

        val rm = c.getSystemService(RestrictionsManager::class.java)
        val bundle = runCatching { rm?.applicationRestrictions }.getOrNull()
        if (bundle != null && !bundle.isEmpty) {
            val mode = bundle.getString("privacy_mode", policy.privacyMode).uppercase().let {
                if (it in setOf("STANDARD", "HASH_PACKAGES", "MINIMAL")) it else policy.privacyMode
            }
            policy = policy.copy(
                telemetryEnabled = if (bundle.containsKey("telemetry_enabled")) bundle.getBoolean("telemetry_enabled") else policy.telemetryEnabled,
                activityLoggingEnabled = if (bundle.containsKey("activity_logging_enabled")) bundle.getBoolean("activity_logging_enabled") else policy.activityLoggingEnabled,
                securityLogsEnabled = if (bundle.containsKey("security_logs_enabled")) bundle.getBoolean("security_logs_enabled") else policy.securityLogsEnabled,
                networkMetadataEnabled = if (bundle.containsKey("network_metadata_enabled")) bundle.getBoolean("network_metadata_enabled") else policy.networkMetadataEnabled,
                privacyMode = mode,
                heartbeatIntervalSec = if (bundle.containsKey("heartbeat_interval_sec")) bundle.getInt("heartbeat_interval_sec").coerceIn(5, 300) else policy.heartbeatIntervalSec,
                activityBatchIntervalSec = if (bundle.containsKey("activity_batch_interval_sec")) bundle.getInt("activity_batch_interval_sec").coerceIn(15, 600) else policy.activityBatchIntervalSec,
            )
        }
        return policy
    }

    /**
     * Configures official Device Owner logging and non-intrusive telemetry permissions
     * strictly within Android Enterprise boundaries (never enables screen capture).
     */
    fun applyDeviceOwnerPolicies(c: Context) {
        val dpm = EnterpriseAdminReceiver.dpm(c)
        if (!dpm.isDeviceOwnerApp(c.packageName)) return
        val admin = EnterpriseAdminReceiver.componentName(c)
        val policy = current(c)

        runCatching {
            dpm.setPermissionPolicy(admin, DevicePolicyManager.PERMISSION_POLICY_AUTO_GRANT)
        }.onFailure { Log.d(TAG, "setPermissionPolicy skipped: ${it.message}") }

        runCatching {
            val sec = policy.activityLoggingEnabled && policy.securityLogsEnabled && policy.privacyMode != "MINIMAL"
            if (dpm.isSecurityLoggingEnabled(admin) != sec) {
                dpm.setSecurityLoggingEnabled(admin, sec)
            }
        }.onFailure { Log.w(TAG, "setSecurityLoggingEnabled failed: ${it.message}") }

        runCatching {
            val net = policy.activityLoggingEnabled && policy.networkMetadataEnabled && policy.privacyMode != "MINIMAL"
            if (dpm.isNetworkLoggingEnabled(admin) != net) {
                dpm.setNetworkLoggingEnabled(admin, net)
            }
        }.onFailure { Log.w(TAG, "setNetworkLoggingEnabled failed: ${it.message}") }
    }

    fun hasUsageAccess(c: Context): Boolean {
        val appOps = c.getSystemService(AppOpsManager::class.java) ?: return false
        val mode = if (Build.VERSION.SDK_INT >= 29) {
            appOps.unsafeCheckOpNoThrow(AppOpsManager.OPSTR_GET_USAGE_STATS, Process.myUid(), c.packageName)
        } else {
            @Suppress("DEPRECATION")
            appOps.checkOpNoThrow(AppOpsManager.OPSTR_GET_USAGE_STATS, Process.myUid(), c.packageName)
        }
        return mode == AppOpsManager.MODE_ALLOWED
    }

    fun sanitizePackage(pkg: String?, label: String?, privacyMode: String): Pair<String?, String?> {
        if (pkg.isNullOrBlank()) return null to null
        return when (privacyMode) {
            "MINIMAL" -> null to null
            "HASH_PACKAGES" -> {
                val digest = MessageDigest.getInstance("SHA-256").digest(pkg.toByteArray())
                val hex = digest.take(6).joinToString("") { "%02x".format(it) }
                "pkg:$hex" to "App#$hex"
            }
            else -> pkg to (label?.takeIf { it.isNotBlank() } ?: pkg)
        }
    }
}

