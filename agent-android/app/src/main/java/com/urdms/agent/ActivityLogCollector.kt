package com.urdms.agent

import android.app.admin.ConnectEvent
import android.app.admin.DnsEvent
import android.app.admin.NetworkEvent
import android.app.admin.SecurityLog
import android.app.usage.UsageEvents
import android.app.usage.UsageStatsManager
import android.content.Context
import android.os.Build
import org.json.JSONObject
import java.time.Instant

/**
 * Collects structured OS activity, security, and network-metadata logs strictly from
 * official Android frameworks (UsageStatsManager and DevicePolicyManager).
 * Never captures screen pixels, keystrokes, or UI window text.
 */
object ActivityLogCollector {

    fun collectUsageEvents(c: Context, policy: ManagedPolicyManager.MonitoringPolicy = ManagedPolicyManager.current(c)): Int {
        if (!policy.activityLoggingEnabled || policy.privacyMode == "MINIMAL") return 0
        if (!ManagedPolicyManager.hasUsageAccess(c)) return 0

        val usm = c.getSystemService(UsageStatsManager::class.java) ?: return 0
        val now = System.currentTimeMillis()
        val prev = ActivityLogBuffer.lastUsageTimestamp(c)
        val start = if (prev > 0L && prev < now) prev + 1L else now - 5 * 60_000L

        val events = runCatching { usm.queryEvents(start, now) }.getOrNull() ?: return 0
        val ev = UsageEvents.Event()
        val collected = mutableListOf<JSONObject>()
        var newestTs = prev

        while (events.hasNextEvent()) {
            events.getNextEvent(ev)
            if (ev.timeStamp > newestTs) newestTs = ev.timeStamp

            val mapped = mapUsageEvent(c, ev, policy.privacyMode) ?: continue
            collected.add(mapped)
        }

        if (newestTs > prev) {
            ActivityLogBuffer.setLastUsageTimestamp(c, newestTs)
        }
        if (collected.isNotEmpty()) {
            ActivityLogBuffer.append(c, collected)
        }
        return collected.size
    }

    private fun mapUsageEvent(c: Context, ev: UsageEvents.Event, privacyMode: String): JSONObject? {
        val (category, typeName, details) = when {
            isForeground(ev) -> Triple("APP_USAGE", "APP_FOREGROUND", "Activity resumed via UsageStatsManager")
            isBackground(ev) -> Triple("APP_USAGE", "APP_BACKGROUND", "Activity paused via UsageStatsManager")
            ev.eventType == UsageEvents.Event.SCREEN_INTERACTIVE -> Triple("SCREEN_STATE", "SCREEN_ON", "Display became interactive")
            ev.eventType == UsageEvents.Event.SCREEN_NON_INTERACTIVE -> Triple("SCREEN_STATE", "SCREEN_OFF", "Display became non-interactive")
            ev.eventType == UsageEvents.Event.KEYGUARD_SHOWN -> Triple("SCREEN_STATE", "DEVICE_LOCKED", "Keyguard locked")
            ev.eventType == UsageEvents.Event.KEYGUARD_HIDDEN -> Triple("SCREEN_STATE", "DEVICE_UNLOCKED", "Keyguard unlocked")
            else -> return null
        }

        val item = JSONObject()
            .put("timestamp", Instant.ofEpochMilli(ev.timeStamp).toString())
            .put("category", category)
            .put("eventType", typeName)
            .put("details", details)
            .put("sourceFramework", "UsageStatsManager")

        if (category == "APP_USAGE" && !ev.packageName.isNullOrBlank()) {
            val rawLabel = runCatching {
                val ai = c.packageManager.getApplicationInfo(ev.packageName, 0)
                c.packageManager.getApplicationLabel(ai).toString()
            }.getOrNull()
            val (pkg, label) = ManagedPolicyManager.sanitizePackage(ev.packageName, rawLabel, privacyMode)
            if (pkg != null) item.put("packageName", pkg)
            if (label != null) item.put("appLabel", label)
        }
        return item
    }

    private fun isForeground(ev: UsageEvents.Event): Boolean =
        if (Build.VERSION.SDK_INT >= 29) ev.eventType == UsageEvents.Event.ACTIVITY_RESUMED
        else @Suppress("DEPRECATION") (ev.eventType == UsageEvents.Event.MOVE_TO_FOREGROUND)

    private fun isBackground(ev: UsageEvents.Event): Boolean =
        if (Build.VERSION.SDK_INT >= 29) ev.eventType == UsageEvents.Event.ACTIVITY_PAUSED
        else @Suppress("DEPRECATION") (ev.eventType == UsageEvents.Event.MOVE_TO_BACKGROUND)

    fun ingestSecurityLogs(c: Context, logs: List<SecurityLog.SecurityEvent>, policy: ManagedPolicyManager.MonitoringPolicy) {
        if (!policy.activityLoggingEnabled || !policy.securityLogsEnabled || policy.privacyMode == "MINIMAL") return
        val items = logs.takeLast(50).map { ev ->
            val label = securityTagLabel(ev.tag)
            JSONObject()
                .put("timestamp", Instant.ofEpochMilli(ev.timeNanos / 1_000_000L).toString())
                .put("category", "SECURITY")
                .put("eventType", label)
                .put("details", "Android SecurityLog tag=${ev.tag}")
                .put("sourceFramework", "DevicePolicyManager")
        }
        ActivityLogBuffer.append(c, items)
    }

    fun ingestNetworkLogs(c: Context, logs: List<NetworkEvent>, policy: ManagedPolicyManager.MonitoringPolicy) {
        if (!policy.activityLoggingEnabled || !policy.networkMetadataEnabled || policy.privacyMode == "MINIMAL") return
        val items = logs.takeLast(50).mapNotNull { ev ->
            val rawPkg = ev.packageName
            val (pkg, appLabel) = ManagedPolicyManager.sanitizePackage(rawPkg, rawPkg, policy.privacyMode)
            val (type, detail) = when (ev) {
                is DnsEvent -> "DNS_QUERY" to "host=${ev.hostname}"
                is ConnectEvent -> "TCP_CONNECT" to "dest=${ev.inetAddress?.hostAddress}:${ev.port}"
                else -> return@mapNotNull null
            }
            JSONObject()
                .put("timestamp", Instant.ofEpochMilli(ev.timestamp).toString())
                .put("category", "NETWORK")
                .put("eventType", type)
                .put("details", detail)
                .put("sourceFramework", "DevicePolicyManager")
                .apply {
                    if (pkg != null) put("packageName", pkg)
                    if (appLabel != null) put("appLabel", appLabel)
                }
        }
        ActivityLogBuffer.append(c, items)
    }

    fun recordPolicyEvent(c: Context, eventType: String, details: String) {
        ActivityLogBuffer.append(c, listOf(
            JSONObject()
                .put("timestamp", Instant.now().toString())
                .put("category", "POLICY")
                .put("eventType", eventType)
                .put("details", details)
                .put("sourceFramework", "AgentPolicy")
        ))
    }

    private fun securityTagLabel(tag: Int): String = when (tag) {
        SecurityLog.TAG_ADB_SHELL_INTERACTIVE -> "ADB_SHELL_INTERACTIVE"
        SecurityLog.TAG_ADB_SHELL_CMD -> "ADB_SHELL_CMD"
        SecurityLog.TAG_SYNC_RECV_FILE -> "ADB_SYNC_RECV_FILE"
        SecurityLog.TAG_SYNC_SEND_FILE -> "ADB_SYNC_SEND_FILE"
        SecurityLog.TAG_APP_PROCESS_START -> "APP_PROCESS_START"
        SecurityLog.TAG_KEYGUARD_DISMISSED -> "KEYGUARD_DISMISSED"
        SecurityLog.TAG_KEYGUARD_DISMISS_AUTH_ATTEMPT -> "KEYGUARD_AUTH_ATTEMPT"
        SecurityLog.TAG_KEYGUARD_SECURED -> "KEYGUARD_SECURED"
        SecurityLog.TAG_OS_STARTUP -> "OS_STARTUP"
        SecurityLog.TAG_OS_SHUTDOWN -> "OS_SHUTDOWN"
        SecurityLog.TAG_LOGGING_STARTED -> "SECURITY_LOGGING_STARTED"
        SecurityLog.TAG_LOGGING_STOPPED -> "SECURITY_LOGGING_STOPPED"
        SecurityLog.TAG_CERT_AUTHORITY_INSTALLED -> "CA_CERT_INSTALLED"
        SecurityLog.TAG_CERT_AUTHORITY_REMOVED -> "CA_CERT_REMOVED"
        SecurityLog.TAG_WIPE_FAILURE -> "WIPE_FAILURE"
        else -> "SECURITY_EVENT_$tag"
    }
}

