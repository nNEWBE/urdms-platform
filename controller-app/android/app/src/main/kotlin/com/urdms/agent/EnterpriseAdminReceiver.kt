package com.urdms.agent

import android.app.admin.DeviceAdminReceiver
import android.app.admin.DevicePolicyManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.util.Log

/**
 * Official Android Enterprise DeviceAdminReceiver.
 *
 * Supports Device Owner, Profile Owner, and Device Admin modes to query security posture,
 * collect official OS security/network audit logs (when Device Owner), and execute
 * administrative commands (such as device lock) without screen capture.
 */
class EnterpriseAdminReceiver : DeviceAdminReceiver() {
    companion object {
        private const val TAG = "URDMS-Admin"

        fun componentName(context: Context): ComponentName =
            ComponentName(context.applicationContext, EnterpriseAdminReceiver::class.java)

        fun dpm(context: Context): DevicePolicyManager =
            context.getSystemService(DevicePolicyManager::class.java)

        fun managementMode(context: Context): String {
            val dpm = dpm(context)
            val pkg = context.packageName
            return when {
                dpm.isDeviceOwnerApp(pkg) -> "DEVICE_OWNER"
                dpm.isProfileOwnerApp(pkg) -> "PROFILE_OWNER"
                dpm.isAdminActive(componentName(context)) -> "DEVICE_ADMIN"
                else -> "STANDARD"
            }
        }
    }

    override fun onEnabled(context: Context, intent: Intent) {
        super.onEnabled(context, intent)
        Log.i(TAG, "Enterprise Device Admin enabled (${managementMode(context)})")
        ManagedPolicyManager.applyDeviceOwnerPolicies(context)
        ActivityLogCollector.recordPolicyEvent(context, "ADMIN_ENABLED", "Management mode: ${managementMode(context)}")
    }

    override fun onDisabled(context: Context, intent: Intent) {
        super.onDisabled(context, intent)
        Log.i(TAG, "Enterprise Device Admin disabled")
        ActivityLogCollector.recordPolicyEvent(context, "ADMIN_DISABLED", "Admin privileges revoked")
    }

    override fun onProfileProvisioningComplete(context: Context, intent: Intent) {
        super.onProfileProvisioningComplete(context, intent)
        Log.i(TAG, "Enterprise provisioning complete (${managementMode(context)})")
        ManagedPolicyManager.applyDeviceOwnerPolicies(context)
        TelemetrySyncJobService.schedule(context)
    }

    override fun onSecurityLogsAvailable(context: Context, intent: Intent) {
        super.onSecurityLogsAvailable(context, intent)
        val policy = ManagedPolicyManager.current(context)
        if (!policy.activityLoggingEnabled || !policy.securityLogsEnabled || policy.privacyMode == "MINIMAL") return
        val dpm = dpm(context)
        if (!dpm.isDeviceOwnerApp(context.packageName)) return
        runCatching {
            val logs = dpm.retrieveSecurityLogs(componentName(context))
            if (logs != null && logs.isNotEmpty()) {
                ActivityLogCollector.ingestSecurityLogs(context, logs, policy)
            }
        }.onFailure { Log.w(TAG, "retrieveSecurityLogs failed: ${it.message}") }
    }

    override fun onNetworkLogsAvailable(context: Context, intent: Intent, batchToken: Long, networkLogsCount: Int) {
        super.onNetworkLogsAvailable(context, intent, batchToken, networkLogsCount)
        val policy = ManagedPolicyManager.current(context)
        if (!policy.activityLoggingEnabled || !policy.networkMetadataEnabled || policy.privacyMode == "MINIMAL") return
        val dpm = dpm(context)
        if (!dpm.isDeviceOwnerApp(context.packageName)) return
        runCatching {
            val logs = dpm.retrieveNetworkLogs(componentName(context), batchToken)
            if (logs != null && logs.isNotEmpty()) {
                ActivityLogCollector.ingestNetworkLogs(context, logs, policy)
            }
        }.onFailure { Log.w(TAG, "retrieveNetworkLogs failed: ${it.message}") }
    }
}

