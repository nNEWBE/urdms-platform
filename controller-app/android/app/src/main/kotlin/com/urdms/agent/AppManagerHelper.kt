package com.urdms.agent

import android.app.PendingIntent
import android.app.usage.UsageStatsManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageInstaller
import android.graphics.Bitmap
import android.graphics.Canvas
import android.net.Uri
import android.util.Base64
import java.io.ByteArrayOutputStream
import android.os.Build
import androidx.core.content.FileProvider
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * Handles official Android app install, uninstall, batch uninstall,
 * and recent active app enumeration. Uses Device Owner PackageInstaller silently
 * when provisioned, or official system dialogs in standard mode.
 */
object AppManagerHelper {
    private const val ACTION_INSTALL_RESULT = "com.urdms.agent.INSTALL_RESULT"
    private const val ACTION_UNINSTALL_RESULT = "com.urdms.agent.UNINSTALL_RESULT"

    private val dlHttp = OkHttpClient.Builder()
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(120, TimeUnit.SECONDS)
        .followRedirects(true)
        .build()

    /** Android 10+ silently drops activity starts from the background, so also post a tap-to-open notification. */
    fun startUi(c: Context, intent: Intent, title: String, text: String) {
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        runCatching { (ControlService.instance ?: c).startActivity(intent) }
        runCatching {
            val id = (System.nanoTime() % 100000).toInt()
            val pi = PendingIntent.getActivity(c, id, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            val n = android.app.Notification.Builder(c, "session").setSmallIcon(android.R.drawable.ic_dialog_info)
                .setContentTitle(title).setContentText(text).setContentIntent(pi).setFullScreenIntent(pi, true).setAutoCancel(true).build()
            c.getSystemService(android.app.NotificationManager::class.java).notify(id, n)
        }
    }

    fun iconB64(pm: android.content.pm.PackageManager, pkg: String): String? = runCatching {
        val s = 40
        val bmp = Bitmap.createBitmap(s, s, Bitmap.Config.ARGB_8888)
        pm.getApplicationIcon(pkg).also { it.setBounds(0, 0, s, s) }.draw(Canvas(bmp))
        val out = ByteArrayOutputStream()
        bmp.compress(Bitmap.CompressFormat.PNG, 100, out)
        bmp.recycle()
        Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP)
    }.getOrNull()

    fun installApp(c: Context, args: JSONObject): Pair<Boolean, String> {
        val pkg = args.optString("packageName").trim()
        val name = args.optString("name", pkg).ifBlank { pkg }
        val apkUrl = args.optString("apkUrl").trim()

        if (apkUrl.isBlank()) {
            if (pkg.isBlank()) return false to "apkUrl or packageName is required"
            val market = Intent(Intent.ACTION_VIEW, Uri.parse("market://details?id=$pkg"))
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            val web = Intent(Intent.ACTION_VIEW, Uri.parse("https://play.google.com/store/apps/details?id=$pkg"))
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startUi(c, market, "Install $name", "Tap to open the Play Store listing")
            return true to "Opened Play Store listing for $name ($pkg) on device"
        }

        if (!apkUrl.startsWith("http://") && !apkUrl.startsWith("https://")) {
            return false to "apkUrl must be http(s)"
        }

        val dir = File(c.cacheDir, "apks").apply { mkdirs() }
        val safeName = (pkg.ifBlank { "app" }).replace(Regex("[^A-Za-z0-9._-]"), "_") + ".apk"
        val apkFile = File(dir, safeName)

        dlHttp.newCall(Request.Builder().url(apkUrl).build()).execute().use { res ->
            if (!res.isSuccessful) return false to "Download failed: HTTP ${res.code}"
            val body = res.body ?: return false to "Empty APK response"
            apkFile.outputStream().use { out -> body.byteStream().copyTo(out) }
        }

        val dpm = EnterpriseAdminReceiver.dpm(c)
        return if (dpm.isDeviceOwnerApp(c.packageName)) {
            installSilent(c, apkFile, name)
        } else {
            val uri = FileProvider.getUriForFile(c, "${c.packageName}.fileprovider", apkFile)
            val intent = Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, "application/vnd.android.package-archive")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            startUi(c, intent, "Install $name", "Tap to install the app")
            true to "Install prompt shown on device for $name"
        }
    }

    private fun installSilent(c: Context, apkFile: File, label: String): Pair<Boolean, String> {
        val installer = c.packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        val sessionId = installer.createSession(params)
        val latch = CountDownLatch(1)
        var ok = false
        var msg = "Timed out waiting for PackageInstaller"

        val action = "$ACTION_INSTALL_RESULT.$sessionId"
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
                val statusMsg = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE) ?: ""
                ok = status == PackageInstaller.STATUS_SUCCESS
                msg = if (ok) "Installed $label silently via Device Owner PackageInstaller"
                else "Install failed ($status): $statusMsg"
                latch.countDown()
            }
        }
        registerReceiverCompat(c, receiver, action)
        return try {
            installer.openSession(sessionId).use { session ->
                apkFile.inputStream().use { input ->
                    session.openWrite("base.apk", 0, apkFile.length()).use { out ->
                        input.copyTo(out)
                        session.fsync(out)
                    }
                }
                val pi = PendingIntent.getBroadcast(
                    c, sessionId, Intent(action).setPackage(c.packageName),
                    PendingIntent.FLAG_MUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
                )
                session.commit(pi.intentSender)
            }
            latch.await(90, TimeUnit.SECONDS)
            if (ok) ActivityLogCollector.recordPolicyEvent(c, "ENTERPRISE_INSTALL", "Installed $label")
            ok to msg
        } finally {
            runCatching { c.unregisterReceiver(receiver) }
            apkFile.delete()
        }
    }

    fun uninstallApp(c: Context, pkg: String): Pair<Boolean, String> {
        if (pkg.isBlank()) return false to "appKey is required"
        if (pkg == c.packageName) return false to "Refusing to uninstall active URDMS app"

        val dpm = EnterpriseAdminReceiver.dpm(c)
        if (!dpm.isDeviceOwnerApp(c.packageName)) {
            startUi(c, Intent(Intent.ACTION_DELETE, Uri.parse("package:$pkg")), "Uninstall $pkg", "An administrator asked to remove this app - tap to continue")
            return true to "Uninstall prompt shown to user for $pkg"
        }

        val latch = CountDownLatch(1)
        var ok = false
        var msg = "Timed out waiting for uninstall result"
        val reqCode = pkg.hashCode()
        val action = "$ACTION_UNINSTALL_RESULT.$reqCode"
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
                val statusMsg = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE) ?: ""
                ok = status == PackageInstaller.STATUS_SUCCESS
                msg = if (ok) "Uninstalled $pkg silently" else "Uninstall failed ($status): $statusMsg"
                latch.countDown()
            }
        }
        registerReceiverCompat(c, receiver, action)
        return try {
            val pi = PendingIntent.getBroadcast(
                c, reqCode, Intent(action).setPackage(c.packageName),
                PendingIntent.FLAG_MUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            )
            c.packageManager.packageInstaller.uninstall(pkg, pi.intentSender)
            latch.await(45, TimeUnit.SECONDS)
            if (ok) ActivityLogCollector.recordPolicyEvent(c, "ENTERPRISE_UNINSTALL", "Uninstalled $pkg")
            ok to msg
        } finally {
            runCatching { c.unregisterReceiver(receiver) }
        }
    }

    fun batchUninstall(c: Context, keys: JSONArray?): Pair<Boolean, String> {
        if (keys == null || keys.length() == 0) return false to "appKeys is required"
        val results = JSONArray()
        var succeeded = 0
        var failed = 0
        for (i in 0 until keys.length()) {
            val pkg = keys.optString(i).trim()
            if (pkg.isEmpty()) continue
            val (ok, out) = runCatching { uninstallApp(c, pkg) }.getOrElse { false to (it.message ?: it.toString()) }
            if (ok) succeeded++ else failed++
            results.put(JSONObject().put("appKey", pkg).put("ok", ok).put("output", out))
        }
        val summary = JSONObject()
            .put("total", results.length())
            .put("succeeded", succeeded)
            .put("failed", failed)
            .put("results", results)
        return (failed == 0 && succeeded > 0) to summary.toString()
    }

    fun recentActiveApps(c: Context, limit: Int = 50): Pair<Boolean, String> {
        if (!ManagedPolicyManager.hasUsageAccess(c)) {
            return false to "UsageStats access is not granted on this device"
        }
        val usm = c.getSystemService(UsageStatsManager::class.java)
            ?: return false to "UsageStatsManager unavailable"
        val now = System.currentTimeMillis()
        val stats = usm.queryUsageStats(UsageStatsManager.INTERVAL_DAILY, now - 15 * 60_000L, now)
            .orEmpty()
            .filter { it.lastTimeUsed > now - 15 * 60_000L }
            .sortedByDescending { it.lastTimeUsed }
            .distinctBy { it.packageName }
            .take(limit.coerceIn(1, 100))

        val arr = JSONArray()
        stats.forEach { st ->
            val label = runCatching {
                val ai = c.packageManager.getApplicationInfo(st.packageName, 0)
                c.packageManager.getApplicationLabel(ai).toString()
            }.getOrDefault(st.packageName)
            arr.put(JSONObject()
                .put("name", label)
                .put("pid", 0)
                .put("memoryMb", (st.totalTimeInForeground / 60_000L).toInt())
                .put("user", st.packageName))
        }
        return true to arr.toString()
    }

    private fun registerReceiverCompat(c: Context, r: BroadcastReceiver, action: String) {
        val filter = IntentFilter(action)
        if (Build.VERSION.SDK_INT >= 33) {
            c.registerReceiver(r, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            c.registerReceiver(r, filter)
        }
    }
}
