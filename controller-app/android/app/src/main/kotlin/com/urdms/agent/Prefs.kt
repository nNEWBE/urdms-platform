package com.urdms.agent

import android.content.Context

/**
 * Device-mode settings, in their own SharedPreferences file. The console's operator login lives in
 * Flutter's "FlutterSharedPreferences" file, so the two "token" keys never meet.
 */
object Prefs {
    private fun p(c: Context) = c.getSharedPreferences("urdms_agent", Context.MODE_PRIVATE)
    fun server(c: Context) = p(c).getString("server", null)
    fun token(c: Context) = p(c).getString("token", null)
    fun deviceId(c: Context) = p(c).getLong("deviceId", 0)
    fun save(c: Context, server: String, token: String, id: Long) =
        p(c).edit().putString("server", server).putString("token", token).putLong("deviceId", id).putBoolean("enabled", true).apply()
    /** The lab/room name the admin assigned when generating the pairing code (server's "welcome" message). */
    fun lab(c: Context) = p(c).getString("lab", null)
    fun saveLab(c: Context, lab: String?) = p(c).edit().putString("lab", lab).apply()
    /** Keep the approved screen capture between viewer sessions (so the user is asked once, not every time). */
    fun keepAccess(c: Context) = p(c).getBoolean("keepAccess", true)
    fun setKeepAccess(c: Context, v: Boolean) = p(c).edit().putBoolean("keepAccess", v).apply()
    /** False after the user stops the agent in Device mode; then it is not restarted after a reboot or update. */
    fun enabled(c: Context) = p(c).getBoolean("enabled", true)
    fun setEnabled(c: Context, v: Boolean) = p(c).edit().putBoolean("enabled", v).apply()
    fun clear(c: Context) = p(c).edit().clear().apply()
}
