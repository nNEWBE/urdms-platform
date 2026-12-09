package com.urdms.agent

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build

/**
 * Restarts the agent and its background telemetry scheduler after a reboot or an app update,
 * if the device is paired and the user has not stopped the agent.
 */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        if (action != Intent.ACTION_BOOT_COMPLETED &&
            action != Intent.ACTION_LOCKED_BOOT_COMPLETED &&
            action != Intent.ACTION_MY_PACKAGE_REPLACED
        ) return

        val enabled = runCatching { Prefs.token(context) != null && Prefs.enabled(context) }.getOrDefault(false)
        if (!enabled) return

        TelemetrySyncJobService.schedule(context)
        val i = Intent(context, AgentService::class.java)
        runCatching {
            if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(i) else context.startService(i)
        }
    }
}
