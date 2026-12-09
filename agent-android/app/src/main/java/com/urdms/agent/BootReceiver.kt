package com.urdms.agent

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build

/**
 * Restores the compliant telemetry scheduler and managed agent service after boot or update.
 */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        if (action != Intent.ACTION_BOOT_COMPLETED && action != Intent.ACTION_MY_PACKAGE_REPLACED) return
        if (Prefs.token(context).isNullOrBlank() || Prefs.server(context).isNullOrBlank()) return

        TelemetrySyncJobService.schedule(context)
        val svc = Intent(context, AgentService::class.java)
        runCatching {
            if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(svc)
            else context.startService(svc)
        }
    }
}

