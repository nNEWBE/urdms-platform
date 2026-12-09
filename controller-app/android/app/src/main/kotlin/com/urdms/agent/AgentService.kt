package com.urdms.agent

import android.app.ActivityManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageFormat
import android.graphics.Matrix
import android.graphics.Rect
import android.graphics.YuvImage
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.media.projection.MediaProjection
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SystemClock
import android.util.Base64
import android.util.Log
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import org.json.JSONArray
import org.json.JSONObject
import org.webrtc.*
import org.webrtc.audio.JavaAudioDeviceModule
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/**
 * Foreground service: keeps the WebSocket to the URDMS server, sends heartbeats,
 * runs allow-listed commands and hosts WebRTC screen sessions (after user consent).
 * Managed-device monitoring (telemetry, activity logs, policy) uses official Android APIs only and never touches
 * screen capture; screen viewing stays behind the per-session consent below.
 * Control sessions can carry a two-way voice call; the microphone opens only after the person
 * at the device taps "Allow mic" (see [RtcSession.voice] and [VoiceActivity]).
 */
class AgentService : Service() {
    companion object {
        const val ACTION_PROJECTION_RESULT = "com.urdms.agent.PROJECTION_RESULT"
        const val ACTION_REVOKE_CAPTURE = "com.urdms.agent.REVOKE_CAPTURE"
        /** Turns this device's microphone off in the current voice call (extra "on" = false). */
        const val ACTION_VOICE_MIC = "com.urdms.agent.VOICE_MIC"
        const val ACTION_CAMERA_DECLINE = "com.urdms.agent.CAMERA_DECLINE"
        private const val TAG = "URDMS"
        private const val CH_AGENT = "agent"
        private const val CH_SESSION = "session"
        private const val NOTIF_ID = 1
        private const val VOICE_NOTIF_ID = 2

        /** Live status for the in-app Device mode screen: stopped, connecting, connected, disconnected, rejected. */
        @Volatile var state = "stopped"; private set
        /** Viewer name while a session is live. */
        @Volatile var sharingWith: String? = null; private set
        /** A screen-capture approval is being kept between sessions. */
        @Volatile var accessApproved = false; private set
        @Volatile var onChange: (() -> Unit)? = null
        /** The running service, so [VoiceActivity] can open the mic while it is on screen (Android only lets a
         *  foreground service start using the microphone while the app is visible). */
        @Volatile var instance: AgentService? = null; private set
    }

    private fun publish(newState: String = state) {
        state = newState
        sharingWith = session?.viewer ?: cameraSession?.viewer
        accessApproved = host != null
        main.post { onChange?.invoke() }
    }

    private val main = Handler(Looper.getMainLooper())
    private val http = OkHttpClient.Builder().pingInterval(25, TimeUnit.SECONDS).readTimeout(0, TimeUnit.MILLISECONDS).build()
    private var ws: WebSocket? = null
    private var connected = false
    private var connecting = false
    private var backoff = 1L
    private var stopped = false
    private val pendingSessions = mutableMapOf<String, JSONObject>()
    private val pendingCameraSessions = mutableMapOf<String, JSONObject>()
    private var session: RtcSession? = null
    private var cameraSession: DeviceCameraSession? = null
    private var host: CaptureHost? = null

    private val reconnectRunnable = Runnable { connect() }

    private val networkCallback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) = reconnectNow()
        override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
            if (caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)) reconnectNow()
        }
    }

    private fun reconnectNow() {
        main.post {
            if (stopped || connected || connecting) return@post
            backoff = 1L
            main.removeCallbacks(reconnectRunnable)
            connect()
        }
    }

    /** An EMM changed the managed configuration: re-apply the policy and restart the monitoring timers. */
    private val restrictionsReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            ManagedPolicyManager.applyDeviceOwnerPolicies(context)
            ActivityLogCollector.recordPolicyEvent(context, "MANAGED_CONFIG_CHANGED", "EMM Restrictions updated")
            rescheduleMonitoring()
        }
    }

    private val heartbeatRunnable = object : Runnable {
        override fun run() {
            sendTelemetryHeartbeat()
            if (!stopped) main.postDelayed(this, ManagedPolicyManager.current(this@AgentService).heartbeatIntervalSec * 1000L)
        }
    }

    private val activityRunnable = object : Runnable {
        override fun run() {
            collectAndFlushActivityLogs()
            if (!stopped) main.postDelayed(this, ManagedPolicyManager.current(this@AgentService).activityBatchIntervalSec * 1000L)
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
        val nm = getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(CH_AGENT, "Lab monitoring status", NotificationManager.IMPORTANCE_LOW))
        nm.createNotificationChannel(NotificationChannel(CH_SESSION, "Lab monitoring: remote session requests", NotificationManager.IMPORTANCE_HIGH))
        ManagedPolicyManager.applyDeviceOwnerPolicies(this)
        TelemetrySyncJobService.schedule(this)
        registerReceiver(restrictionsReceiver, IntentFilter(Intent.ACTION_APPLICATION_RESTRICTIONS_CHANGED))
        runCatching { getSystemService(ConnectivityManager::class.java)?.registerDefaultNetworkCallback(networkCallback) }
        startFg("Connecting to ${Prefs.server(this)}", false)
        publish("connecting")
        connect()
        rescheduleMonitoring()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_PROJECTION_RESULT) onProjectionResult(intent)
        if (intent?.action == ACTION_VOICE_MIC) session?.userMic(intent.getBooleanExtra("on", false))
        if (intent?.action == ACTION_CAMERA_DECLINE) {
            val sid = intent.getStringExtra("sessionId")
            if (sid != null) onCameraConsent(sid, false)
        }
        if (intent?.action == ACTION_REVOKE_CAPTURE) { session?.close(true); releaseHost(); startFg(if (connected) "Connected to ${Prefs.server(this)}" else "Disconnected", false); publish() }
        return START_STICKY
    }

    override fun onDestroy() {
        stopped = true
        instance = null
        main.removeCallbacks(heartbeatRunnable)
        main.removeCallbacks(activityRunnable)
        main.removeCallbacks(reconnectRunnable)
        runCatching { getSystemService(ConnectivityManager::class.java)?.unregisterNetworkCallback(networkCallback) }
        runCatching { unregisterReceiver(restrictionsReceiver) }
        session?.close(true)
        cameraSession?.close(true)
        releaseHost()
        ws?.close(1000, "stopped")
        publish("stopped")
        super.onDestroy()
    }

    /** Shown at all times in the persistent notification, so this device's lab/room monitoring is never silent. */
    private fun labTitle(): String {
        val lab = Prefs.lab(this)
        return if (lab.isNullOrBlank()) "Lab monitoring active" else "Lab monitoring active — $lab"
    }

    private fun startFg(text: String, projectingNow: Boolean) {
        val projecting = projectingNow || host != null
        // Opens the app (console + Device mode); the agent no longer has an activity of its own.
        val launch = packageManager.getLaunchIntentForPackage(packageName) ?: Intent()
        val open = PendingIntent.getActivity(this, 0, launch, PendingIntent.FLAG_IMMUTABLE)
        val n = Notification.Builder(this, CH_AGENT)
            .setSmallIcon(android.R.drawable.ic_menu_manage)
            .setContentTitle(when {
                camLive -> "Your camera is being viewed"
                session != null || projectingNow -> "Your screen is being shared"
                host != null -> "Screen access approved"
                else -> labTitle()
            })
            .setContentText(text).setContentIntent(open).setOngoing(true).build()
        if (Build.VERSION.SDK_INT >= 29) {
            var type = if (Build.VERSION.SDK_INT >= 34) ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE else 0
            if (projecting) type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
            // While the device user has their mic on in a voice call; without this type Android 11+ records silence.
            val mic = if (Build.VERSION.SDK_INT >= 30) ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE else 0
            if (micLive) type = type or mic
            val cam = if (Build.VERSION.SDK_INT >= 30) ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA else 0
            if (camLive) type = type or cam
            try {
                startForeground(NOTIF_ID, n, type)
            } catch (e: Exception) {
                Log.w(TAG, "Foreground service type adjustment failed: ${e.message}")
                val fallback = type and mic.inv() and cam.inv()
                startForeground(NOTIF_ID, n, fallback)
            }
        } else startForeground(NOTIF_ID, n)
    }

    /** The device user's microphone is attached to a voice call right now. */
    private var micLive = false
    /** The device camera is streaming to a viewer right now. */
    private var camLive = false

    /** Status line of the persistent notification while a session is live. */
    private fun sessionText(s: RtcSession): String = "Shared with ${s.viewer}" + when (s.voiceState) {
        "mic_on" -> " · voice call, your mic is ON"
        "asking", "listen_only" -> " · voice call, your mic is off"
        else -> ""
    }

    // ------------------------------------------------------------ connection

    private fun connect() {
        if (stopped || connected || connecting) return
        val server = Prefs.server(this) ?: return
        val token = Prefs.token(this) ?: return
        connecting = true
        main.removeCallbacks(reconnectRunnable)
        val url = server.replaceFirst("http", "ws") + "/ws/agent?token=" + Uri.encode(token)
        ws = http.newWebSocket(Request.Builder().url(url).build(), object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                connecting = false; connected = true; backoff = 1
                send(JSONObject().put("type", "hello").put("hostname", "${Build.MANUFACTURER} ${Build.MODEL}")
                    .put("os", "Android ${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT})").put("platform", "android").put("agentVersion", "1.1.0")
                    .put("managementMode", EnterpriseAdminReceiver.managementMode(this@AgentService))
                    .put("telemetryMode", TelemetryCollector.TELEMETRY_MODE))
                main.post {
                    startFg("Connected to $server", session != null)
                    sendTelemetryHeartbeat()
                    collectAndFlushActivityLogs()
                }
                publish("connected")
            }
            override fun onMessage(webSocket: WebSocket, text: String) { main.post { handle(JSONObject(text)) } }
            override fun onClosing(webSocket: WebSocket, code: Int, reason: String) { webSocket.close(code, reason) }
            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) = lost(code, reason)
            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) = lost(0, t.message ?: "error")
        })
    }

    private fun lost(code: Int, reason: String) {
        connecting = false
        connected = false
        main.post {
            session?.close(false); session = null
            if (stopped) return@post
            if (code == 1008) { startFg("Rejected by server ($reason). Pair again.", false); publish("rejected"); return@post }
            startFg("Disconnected - retrying in ${backoff}s", false)
            publish("disconnected")
            main.removeCallbacks(reconnectRunnable)
            main.postDelayed(reconnectRunnable, backoff * 1000)
            backoff = (backoff * 2).coerceAtMost(30)
        }
    }

    fun send(o: JSONObject): Boolean = ws?.send(o.toString()) == true

    /** Managed-device telemetry, plus the fields the console shows for every phone (kind, touch control, foreground app). */
    private fun sendTelemetryHeartbeat() {
        if (!connected) return
        val hb = TelemetryCollector.collectHeartbeat(this, ManagedPolicyManager.current(this))
        hb.optInt("batteryLevel", -1).takeIf { it >= 0 }?.let { hb.put("battery", it) }
        hb.put("network", networkType())
            .put("formFactor", if (resources.configuration.smallestScreenWidthDp >= 600) "tablet" else "phone")
            .put("controlEnabled", ControlService.instance != null)
        // Foreground app needs the (optional) Accessibility service; without it only the battery is shown.
        ControlService.foregroundPackage?.let { pkg ->
            val label = runCatching { packageManager.getApplicationLabel(packageManager.getApplicationInfo(pkg, 0)).toString() }.getOrDefault(pkg)
            hb.put("foregroundApp", pkg).put("foregroundTitle", label)
        }
        send(hb)
    }

    /** Reads new usage events into the local buffer and sends what is waiting; returns how many events were new. */
    private fun collectAndFlushActivityLogs(): Int {
        val policy = ManagedPolicyManager.current(this)
        val newlyCollected = ActivityLogCollector.collectUsageEvents(this, policy)
        if (connected) {
            val batch = ActivityLogBuffer.peekBatch(this, 60)
            if (batch.isNotEmpty() && send(JSONObject().put("type", "activity_logs").put("events", JSONArray(batch)))) {
                ActivityLogBuffer.dropFirst(this, batch.size)
            }
        }
        return newlyCollected
    }

    private fun rescheduleMonitoring() {
        main.removeCallbacks(heartbeatRunnable)
        main.removeCallbacks(activityRunnable)
        if (stopped) return
        main.postDelayed(heartbeatRunnable, 2000)
        main.postDelayed(activityRunnable, 5000)
    }

    private fun networkType(): String {
        val cm = getSystemService(ConnectivityManager::class.java)
        val caps = cm.getNetworkCapabilities(cm.activeNetwork) ?: return "Offline"
        return when {
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "Wi-Fi"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "Mobile data"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "Ethernet"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) -> "VPN"
            else -> "Other"
        }
    }

    // ------------------------------------------------------------ messages

    private fun handle(m: JSONObject) {
        when (m.optString("type")) {
            "welcome" -> {
                val lab = m.optString("lab", "")
                if (lab != Prefs.lab(this)) { Prefs.saveLab(this, lab); startFg(if (connected) "Connected to ${Prefs.server(this)}" else "Disconnected", false); publish() }
            }
            "command" -> runCommand(m)
            "monitoring_policy" -> {
                ManagedPolicyManager.saveFromServer(this, m)
                ActivityLogCollector.recordPolicyEvent(this, "POLICY_SYNCED",
                    "privacy=${m.optString("privacyMode", "STANDARD")}, telemetry=${m.optBoolean("telemetryEnabled", true)}")
                rescheduleMonitoring()
            }
            "session_start" -> {
                if (m.optString("mode", "screen") == "camera") {
                    startOrAskCamera(m)
                } else if (host != null) {
                    startSession(m.optString("sessionId"), m)
                } else {
                    askConsent(m)
                }
            }
            "signal" -> {
                val sid = m.optString("sessionId")
                if (m.optString("kind") == "end") {
                    if (pendingSessions.remove(sid) != null || pendingCameraSessions.remove(sid) != null) {
                        getSystemService(NotificationManager::class.java).cancel(sid.hashCode())
                    }
                }
                if (session?.id == sid) session?.onSignal(m)
                if (cameraSession?.id == sid) cameraSession?.onSignal(m)
            }
            "notice" -> notify(m.optString("message"))
        }
    }

    private fun runCommand(m: JSONObject) {
        val id = m.optString("commandId")
        val action = m.optString("action")
        val args = m.optJSONObject("args") ?: JSONObject()
        thread(name = "urdms-cmd-$action") {
            val dpm = EnterpriseAdminReceiver.dpm(this)
            val admin = EnterpriseAdminReceiver.componentName(this)
            val (ok, out) = try {
                when (action) {
                    "message" -> {
                        val text = "Message from ${args.optString("from", "admin")}: ${args.optString("text")}"
                        main.post { android.widget.Toast.makeText(this, text, android.widget.Toast.LENGTH_LONG).show() }
                        if (!getSystemService(NotificationManager::class.java).areNotificationsEnabled()) {
                            false to "Notifications are turned off for the URDMS app on this device - enable them in Android settings"
                        } else {
                            notify(text)
                            true to "Notification shown"
                        }
                    }
                    "list_apps" -> {
                        val arr = JSONArray()
                        val isOwner = dpm.isDeviceOwnerApp(packageName)
                        packageManager.getInstalledApplications(0)
                            .filter { it.flags and ApplicationInfo.FLAG_SYSTEM == 0 }
                            .sortedBy { packageManager.getApplicationLabel(it).toString().lowercase() }
                            .forEach {
                                val v = runCatching { packageManager.getPackageInfo(it.packageName, 0).versionName }.getOrNull()
                                arr.put(JSONObject().put("appKey", it.packageName).put("name", packageManager.getApplicationLabel(it).toString())
                                    .put("version", v).put("publisher", it.packageName).put("scope", "user").put("silentUninstall", isOwner)
                                    .put("icon", AppManagerHelper.iconB64(packageManager, it.packageName)))
                            }
                        true to arr.toString()
                    }
                    "list_processes" -> AppManagerHelper.recentActiveApps(this, args.optInt("limit", 50))
                    "lock" -> {
                        val ctl = ControlService.instance
                        if (dpm.isDeviceOwnerApp(packageName) || dpm.isAdminActive(admin)) {
                            dpm.lockNow()
                            ActivityLogCollector.recordPolicyEvent(this, "REMOTE_LOCK", "Device locked via DevicePolicyManager")
                            true to "Device locked via DevicePolicyManager"
                        } else if (ctl != null) {
                            if (ctl.lockScreen()) true to "Screen locked" else false to "Locking needs Android 9 or newer"
                        } else false to "Cannot lock: activate the Enterprise Device Admin, or enable the URDMS remote control (Accessibility) service, on the device"
                    }
                    "restart" -> {
                        if (dpm.isDeviceOwnerApp(packageName)) {
                            ActivityLogCollector.recordPolicyEvent(this, "REMOTE_REBOOT", "Reboot triggered via DevicePolicyManager")
                            main.postDelayed({ runCatching { dpm.reboot(admin) } }, 1000)
                            true to "Device rebooting via DevicePolicyManager"
                        } else {
                            false to "Remote reboot requires Device Owner mode"
                        }
                    }
                    "sync_telemetry" -> {
                        val newEvents = collectAndFlushActivityLogs()
                        val hb = TelemetryCollector.collectHeartbeat(this, ManagedPolicyManager.current(this))
                        send(hb)
                        true to JSONObject()
                            .put("managementMode", hb.optString("managementMode"))
                            .put("telemetryMode", hb.optString("telemetryMode"))
                            .put("usageAccessGranted", hb.optBoolean("usageAccessGranted"))
                            .put("newActivityEvents", newEvents)
                            .put("pendingBuffer", ActivityLogBuffer.pendingCount(this))
                            .toString()
                    }
                    "launch_app" -> {
                        val pkg = args.optString("packageName").ifBlank { args.optString("appKey").ifBlank { args.optString("package") } }
                        val intent = packageManager.getLaunchIntentForPackage(pkg)
                        if (intent == null) false to "No launchable app '$pkg'"
                        else { AppManagerHelper.startUi(this, intent, "Open $pkg", "An administrator asked to open this app - tap to continue"); true to "Launch requested for $pkg" }
                    }
                    "install_app" -> AppManagerHelper.installApp(this, args)
                    "uninstall_app" -> AppManagerHelper.uninstallApp(this, args.optString("appKey"))
                    "batch_uninstall" -> AppManagerHelper.batchUninstall(this, args.optJSONArray("appKeys"))
                    "list_files" -> FileManagerHelper.listFiles(this, args.optString("path", ""))
                    "mkdir" -> FileManagerHelper.mkdir(args.optString("path", ""))
                    "delete_file" -> FileManagerHelper.deleteFile(args.optString("path", ""))
                    "pull_file" -> FileManagerHelper.pullFile(this, args.optString("transferId", ""), args.optString("path", ""))
                    "upload_file" -> FileManagerHelper.uploadFile(this, args.optString("transferId", ""),
                        args.optString("targetDir", ""), args.optString("filename", ""), args.optString("sha256", ""))
                    else -> false to "'$action' is not supported on Android"
                }
            } catch (e: Exception) { false to (e.message ?: e.toString()) }
            send(JSONObject().put("type", "command_result").put("commandId", id).put("action", action).put("ok", ok).put("output", out))
        }
    }

    private fun notify(text: String) {
        val n = Notification.Builder(this, CH_SESSION).setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentTitle("URDMS").setContentText(text).setStyle(Notification.BigTextStyle().bigText(text)).setAutoCancel(true).build()
        getSystemService(NotificationManager::class.java).notify((System.currentTimeMillis() % 100000).toInt(), n)
    }

    /** Remote viewing always needs the device user's consent (Android's screen-capture dialog). */
    private fun askConsent(m: JSONObject) {
        val sid = m.optString("sessionId")
        pendingSessions[sid] = m
        val i = Intent(this, ProjectionActivity::class.java).putExtra("sessionId", sid).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        val pi = PendingIntent.getActivity(this, sid.hashCode(), i, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val n = Notification.Builder(this, CH_SESSION).setSmallIcon(android.R.drawable.ic_menu_view)
            .setContentTitle("${m.optString("viewer")} wants to ${if (m.optBoolean("control")) "control" else "view"} your screen")
            .setContentText("Tap to review and allow").setContentIntent(pi)
            .addAction(Notification.Action.Builder(null, "Allow", pi).build())
            .setCategory(Notification.CATEGORY_CALL)
            .setAutoCancel(true).build()
        getSystemService(NotificationManager::class.java).notify(sid.hashCode(), n)
    }

    private fun onProjectionResult(intent: Intent) {
        val sid = intent.getStringExtra("sessionId") ?: return
        val req = pendingSessions.remove(sid) ?: return
        @Suppress("DEPRECATION") val data: Intent? = intent.getParcelableExtra("data")
        if (intent.getIntExtra("resultCode", 0) != android.app.Activity.RESULT_OK || data == null) {
            send(JSONObject().put("type", "signal").put("sessionId", sid).put("kind", "end").put("error", "User declined screen sharing"))
            return
        }
        startFg("Shared with ${req.optString("viewer")}", true)
        releaseHost()
        try {
            host = CaptureHost(data)
        } catch (e: Exception) {
            Log.e(TAG, "Could not start screen capture", e)
            send(JSONObject().put("type", "signal").put("sessionId", sid).put("kind", "end").put("error", "Could not start screen capture: ${e.message ?: e}"))
            startFg(if (connected) "Connected to ${Prefs.server(this)}" else "Disconnected", false)
            return
        }
        startSession(sid, req)
    }

    /** Starts a viewer session on the (already approved) screen capture. */
    private fun startSession(sid: String, req: JSONObject) {
        val h = host ?: return
        startFg("Shared with ${req.optString("viewer")}", true)
        replacing = true
        session?.close(true)
        replacing = false
        h.setActive(true)
        // A failure while building the WebRTC session must end the session, not crash the whole agent.
        session = try {
            RtcSession(this, sid, req.optString("viewer"), req.optBoolean("control"), req.optJSONArray("iceServers") ?: JSONArray(), h) { sessionEnded() }
        } catch (e: Exception) {
            Log.e(TAG, "Could not start session $sid", e)
            send(JSONObject().put("type", "signal").put("sessionId", sid).put("kind", "end").put("error", "Could not start screen sharing: ${e.message ?: e}"))
            sessionEnded()
            null
        }
        publish()
    }

    private var replacing = false

    private fun sessionEnded() {
        session = null
        if (replacing) return
        host?.setActive(false)
        // Unless the user chose to remember the approval, the next session asks again.
        if (!Prefs.keepAccess(this)) releaseHost()
        if (!stopped) startFg(if (host != null) "Screen access approved, waiting for a viewer" else if (connected) "Connected to ${Prefs.server(this)}" else "Disconnected", false)
        publish()
    }

    /** Stops the screen capture (the user revoked access, or Android ended the projection). */
    fun releaseHost() {
        val h = host ?: return
        host = null
        h.release()
        publish()
    }

    /** Called by [VoiceActivity] while it is on screen: the device user chose whether the viewer may hear them. */
    fun userMic(on: Boolean) { session?.userMic(on) }

    /** A voice call is waiting for, or has, the device user's answer. */
    val voiceCallActive: Boolean get() = session?.voiceState.let { it == "asking" || it == "mic_on" || it == "listen_only" }

    private fun screenPx(): Pair<Int, Int> {
        val dm = android.util.DisplayMetrics()
        val d = getSystemService(android.hardware.display.DisplayManager::class.java).getDisplay(android.view.Display.DEFAULT_DISPLAY)
        @Suppress("DEPRECATION") d.getRealMetrics(dm)
        return dm.widthPixels to dm.heightPixels
    }

    /** Builds WebRTC ICE servers from signaling payload plus public STUN fallbacks for P2P NAT traversal. */
    private fun buildIceServers(ice: JSONArray): List<PeerConnection.IceServer> {
        val out = (0 until ice.length()).map { i ->
            val s = ice.getJSONObject(i)
            val urls = s.opt("urls")
            val list = when (urls) {
                is JSONArray -> (0 until urls.length()).map { urls.getString(it) }
                is JSONObject -> urls.keys().asSequence().map { urls.getString(it) }.toList()
                else -> listOf(urls.toString())
            }
            PeerConnection.IceServer.builder(list)
                .setUsername(s.optString("username", ""))
                .setPassword(s.optString("credential", ""))
                .createIceServer()
        }.toMutableList()
        out.add(PeerConnection.IceServer.builder(listOf("stun:stun.l.google.com:19302", "stun:stun1.l.google.com:19302", "stun:stun.cloudflare.com:3478")).createIceServer())
        return out
    }

    /** Capture size: long side up to 1600 px, even numbers, never upscaled. */
    private fun captureSize(div: Int = 1): Pair<Int, Int> {
        val (w, h) = screenPx()
        val scale = minOf(1f, 1600f / maxOf(w, h).coerceAtLeast(1)) / div
        return ((w * scale).toInt() and 1.inv()).coerceAtLeast(2) to ((h * scale).toInt() and 1.inv()).coerceAtLeast(2)
    }

    /**
     * The screen capture itself. Android allows one virtual display per approval (Android 14+), so when the user
     * opts in ("remember approval") the capture stays alive between viewer sessions at a tiny size and 1 fps,
     * and nothing is sent anywhere until a viewer session attaches. Android keeps its own "screen is being captured"
     * indicator visible the whole time.
     */
    inner class CaptureHost(projection: Intent) {
        val egl: EglBase = EglBase.create()
        val factory: PeerConnectionFactory
        /** Speaker and microphone for voice calls. It records only while a mic track is attached to a sender. */
        val adm: JavaAudioDeviceModule
        val capturer: ScreenCapturerAndroid
        val track: VideoTrack
        private var released = false
        private var active = false
        private var lastSize = 0 to 0
        private var lastFps = 0
        private var thumbSink: VideoSink? = null
        private var lastThumbAt = 0L

        init {
            PeerConnectionFactory.initialize(PeerConnectionFactory.InitializationOptions.builder(this@AgentService).createInitializationOptions())
            // The viewer's voice plays from this phone's speaker; without echo cancellation the mic would send it back.
            adm = JavaAudioDeviceModule.builder(this@AgentService)
                .setUseHardwareAcousticEchoCanceler(true)
                .setUseHardwareNoiseSuppressor(true)
                .setAudioRecordErrorCallback(object : JavaAudioDeviceModule.AudioRecordErrorCallback {
                    override fun onWebRtcAudioRecordInitError(m: String?) { Log.w(TAG, "Mic init failed: $m") }
                    override fun onWebRtcAudioRecordStartError(c: JavaAudioDeviceModule.AudioRecordStartErrorCode?, m: String?) { Log.w(TAG, "Mic start failed: $m") }
                    override fun onWebRtcAudioRecordError(m: String?) { Log.w(TAG, "Mic error: $m") }
                })
                .setAudioRecordStateCallback(object : JavaAudioDeviceModule.AudioRecordStateCallback {
                    override fun onWebRtcAudioRecordStart() { Log.i(TAG, "Microphone opened") }
                    override fun onWebRtcAudioRecordStop() { Log.i(TAG, "Microphone closed") }
                })
                .createAudioDeviceModule()
            factory = PeerConnectionFactory.builder()
                .setAudioDeviceModule(adm)
                .setVideoEncoderFactory(DefaultVideoEncoderFactory(egl.eglBaseContext, true, true))
                .setVideoDecoderFactory(DefaultVideoDecoderFactory(egl.eglBaseContext))
                .createPeerConnectionFactory()
            capturer = ScreenCapturerAndroid(projection, object : MediaProjection.Callback() {
                override fun onStop() { main.post { session?.close(true); if (host === this@CaptureHost) releaseHost() } }
            })
            val source = factory.createVideoSource(true)
            capturer.initialize(SurfaceTextureHelper.create("capture", egl.eglBaseContext), this@AgentService, source.capturerObserver)
            lastSize = captureSize(6)
            lastFps = 1
            capturer.startCapture(lastSize.first, lastSize.second, lastFps)
            track = factory.createVideoTrack("screen", source)
            // Follow rotation while a viewer is attached.
            main.postDelayed(object : Runnable {
                override fun run() {
                    if (released) return
                    if (active) apply(captureSize(), 30)
                    main.postDelayed(this, 700)
                }
            }, 700)
        }

        private fun apply(sz: Pair<Int, Int>, fps: Int) {
            if (sz == lastSize && fps == lastFps) return
            lastSize = sz
            lastFps = fps
            runCatching { capturer.changeCaptureFormat(sz.first, sz.second, fps) }
        }

        /** Full quality while a viewer is attached, tiny and 1 fps otherwise. */
        fun setActive(on: Boolean) {
            if (released) return
            active = on
            if (on) {
                apply(captureSize(), 30)
                if (thumbSink == null) { thumbSink = VideoSink { onThumbFrame(it) }; track.addSink(thumbSink) }
            } else {
                apply(captureSize(6), 1)
                thumbSink?.let { track.removeSink(it) }
                thumbSink = null
            }
        }

        /** Every few seconds while a viewer is actually watching, a small JPEG for the dashboard's live
         *  preview - the same privacy boundary as the screen share itself: nothing is captured, let alone
         *  sent, unless the device user has already approved an active viewing session. */
        private fun onThumbFrame(frame: VideoFrame) {
            val now = SystemClock.elapsedRealtime()
            if (now - lastThumbAt < 3000) return
            lastThumbAt = now
            val jpeg = runCatching { frameToJpeg(frame) }.getOrNull() ?: return
            send(JSONObject().put("type", "thumbnail").put("jpeg", jpeg))
        }

        private fun frameToJpeg(frame: VideoFrame): String? {
            val srcW = frame.buffer.width
            val srcH = frame.buffer.height
            if (srcW <= 0 || srcH <= 0) return null
            val targetW = minOf(360, srcW)
            val targetH = (srcH.toFloat() / srcW * targetW).toInt().coerceAtLeast(1)
            val scaled = frame.buffer.cropAndScale(0, 0, srcW, srcH, targetW, targetH)
            try {
                val i420 = scaled.toI420() ?: return null
                try {
                    val w = i420.width
                    val h = i420.height
                    val ySize = w * h
                    val nv21 = ByteArray(ySize + ySize / 2)
                    var pos = 0
                    val yPlane = i420.dataY
                    val yStride = i420.strideY
                    for (row in 0 until h) {
                        yPlane.position(row * yStride)
                        yPlane.get(nv21, pos, w)
                        pos += w
                    }
                    val uPlane = i420.dataU
                    val vPlane = i420.dataV
                    val uStride = i420.strideU
                    val vStride = i420.strideV
                    val chromaW = (w + 1) / 2
                    val chromaH = (h + 1) / 2
                    for (row in 0 until chromaH) {
                        for (col in 0 until chromaW) {
                            nv21[pos++] = vPlane.get(row * vStride + col)
                            nv21[pos++] = uPlane.get(row * uStride + col)
                        }
                    }
                    val jpegOut = ByteArrayOutputStream()
                    YuvImage(nv21, ImageFormat.NV21, w, h, null).compressToJpeg(Rect(0, 0, w, h), 55, jpegOut)
                    var bytes = jpegOut.toByteArray()
                    // The capture buffer ignores device rotation; fix it up like the on-screen preview does.
                    if (frame.rotation != 0) {
                        val bmp = BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
                        val rotated = Bitmap.createBitmap(bmp, 0, 0, bmp.width, bmp.height, Matrix().apply { postRotate(frame.rotation.toFloat()) }, true)
                        val rotatedOut = ByteArrayOutputStream()
                        rotated.compress(Bitmap.CompressFormat.JPEG, 55, rotatedOut)
                        bytes = rotatedOut.toByteArray()
                        rotated.recycle(); bmp.recycle()
                    }
                    return Base64.encodeToString(bytes, Base64.NO_WRAP)
                } finally {
                    i420.release()
                }
            } finally {
                scaled.release()
            }
        }

        fun release() {
            if (released) return
            released = true
            thumbSink?.let { runCatching { track.removeSink(it) } }
            thumbSink = null
            runCatching { capturer.stopCapture() }
            runCatching { capturer.dispose() }
            runCatching { factory.dispose() }
            runCatching { adm.release() }
            runCatching { egl.release() }
        }
    }

    // ------------------------------------------------------------ WebRTC session

    inner class RtcSession(
        private val service: AgentService, val id: String, val viewer: String, private val control: Boolean,
        ice: JSONArray, private val host: CaptureHost, private val onClosed: () -> Unit,
    ) {
        private val pc: PeerConnection
        private var downX = 0f; private var downY = 0f; private var downAt = 0L
        private var lastX = 0f; private var lastY = 0f
        private var closed = false
        private var remoteSet = false
        private val pendingIce = mutableListOf<IceCandidate>()
        /** Reliable channel the viewer sends input and `voice` on; replies go back the same way. */
        private var inputCh: DataChannel? = null

        // Voice call (control sessions only). The audio channel is in the offer from the start so a call needs no
        // renegotiation, but no microphone track is attached - so libwebrtc never opens the mic - until the person
        // at this device allows it.
        private var audio: RtpTransceiver? = null
        private var micSource: AudioSource? = null
        private var micTrack: AudioTrack? = null
        private var voiceOn = false
        private var micOn = false
        /** off | asking | mic_on | listen_only | unavailable, as last sent to the viewer. */
        var voiceState = "off"; private set
        private var savedAudioMode: Int? = null

        init {
            val factory = host.factory
            val track = host.track

            val servers = buildIceServers(ice)
            val cfg = PeerConnection.RTCConfiguration(servers).apply { sdpSemantics = PeerConnection.SdpSemantics.UNIFIED_PLAN }
            pc = factory.createPeerConnection(cfg, object : PeerConnection.Observer {
                override fun onIceCandidate(c: IceCandidate) = signal("ice", JSONObject().put("candidate",
                    JSONObject().put("candidate", c.sdp).put("sdpMid", c.sdpMid).put("sdpMLineIndex", c.sdpMLineIndex)))
                override fun onConnectionChange(s: PeerConnection.PeerConnectionState) {
                    Log.i(TAG, "session $id peer state: $s")
                    if (s == PeerConnection.PeerConnectionState.FAILED) {
                        signal("end", JSONObject().put("error", "Peer-to-peer connection failed (check network / TURN relay)"))
                        main.post { close(false) }
                    }
                }
                override fun onSignalingChange(s: PeerConnection.SignalingState) {}
                override fun onIceConnectionChange(s: PeerConnection.IceConnectionState) {
                    Log.i(TAG, "session $id ice state: $s")
                    if (s == PeerConnection.IceConnectionState.FAILED) {
                        signal("end", JSONObject().put("error", "ICE connection failed (mobile/Wi-Fi NAT blocked peer-to-peer)"))
                        main.post { close(false) }
                    }
                }
                override fun onIceConnectionReceivingChange(b: Boolean) {}
                override fun onIceGatheringChange(s: PeerConnection.IceGatheringState) {}
                override fun onIceCandidatesRemoved(c: Array<out IceCandidate>) {}
                override fun onAddStream(s: MediaStream) {}
                override fun onRemoveStream(s: MediaStream) {}
                override fun onDataChannel(d: DataChannel) {}
                override fun onRenegotiationNeeded() {}
                override fun onAddTrack(r: RtpReceiver, s: Array<out MediaStream>) {}
            })!!
            val sender = pc.addTrack(track, listOf("desktop"))
            runCatching {
                val p = sender.parameters
                p.degradationPreference = RtpParameters.DegradationPreference.MAINTAIN_FRAMERATE
                p.encodings.forEach {
                    it.maxBitrateBps = 8_000_000
                    it.minBitrateBps = 250_000
                    it.maxFramerate = 30
                    it.networkPriority = 3 // PRIORITY_HIGH: video before anything else on the connection
                }
                sender.parameters = p
            }
            if (control) {
                audio = try {
                    pc.addTransceiver(MediaStreamTrack.MediaType.MEDIA_TYPE_AUDIO, RtpTransceiver.RtpTransceiverInit(
                        RtpTransceiver.RtpTransceiverDirection.SEND_RECV, listOf("desktop"))) // same stream as the screen
                } catch (e: Exception) { Log.w(TAG, "Voice channel unavailable: ${e.message}"); null }
                // Silent until the viewer starts a call.
                audio?.receiver?.track()?.setEnabled(false)
            }
            listOf("input" to DataChannel.Init(), "mouse" to DataChannel.Init().apply { ordered = false; maxRetransmits = 0 }).forEach { (label, init) ->
                val ch = pc.createDataChannel(label, init)
                if (label == "input") inputCh = ch
                ch.registerObserver(object : DataChannel.Observer {
                    override fun onBufferedAmountChange(p: Long) {}
                    override fun onStateChange() {}
                    override fun onMessage(b: DataChannel.Buffer) {
                        if (!control) return
                        val bytes = ByteArray(b.data.remaining()).also { b.data.get(it) }
                        val msg = runCatching { JSONObject(String(bytes)) }.getOrNull() ?: return
                        if (msg.optString("t") == "voice") main.post { voice(msg.optBoolean("on")) }
                        else main.post { input(msg) }
                    }
                })
            }
            pc.createOffer(object : SdpAdapter() {
                override fun onCreateSuccess(d: SessionDescription) {
                    pc.setLocalDescription(object : SdpAdapter() {
                        override fun onSetSuccess() {
                            signal("offer", JSONObject().put("sdp", d.description))
                        }
                        override fun onSetFailure(e: String?) {
                            Log.w(TAG, "session $id setLocalDescription failed: $e")
                            signal("end", JSONObject().put("error", "SDP setup failed: ${e ?: "unknown"}"))
                            main.post { close(false) }
                        }
                    }, d)
                }
                override fun onCreateFailure(e: String?) {
                    Log.w(TAG, "session $id createOffer failed: $e")
                    signal("end", JSONObject().put("error", "Offer failed: ${e ?: "unknown"}"))
                    main.post { close(false) }
                }
            }, MediaConstraints())
        }

        private fun signal(kind: String, extra: JSONObject) {
            extra.put("type", "signal").put("sessionId", id).put("kind", kind)
            service.send(extra)
        }

        fun onSignal(m: JSONObject) {
            when (m.optString("kind")) {
                "answer" -> pc.setRemoteDescription(object : SdpAdapter() {
                    override fun onSetSuccess() { main.post { remoteSet = true; pendingIce.forEach { pc.addIceCandidate(it) }; pendingIce.clear() } }
                }, SessionDescription(SessionDescription.Type.ANSWER, m.optString("sdp")))
                "ice" -> m.optJSONObject("candidate")?.let {
                    val c = IceCandidate(it.optString("sdpMid"), it.optInt("sdpMLineIndex"), it.optString("candidate"))
                    if (remoteSet) pc.addIceCandidate(c) else pendingIce.add(c)
                }
                "end" -> close(false)
            }
        }

        /** Sends a message to the viewer on the reliable channel. */
        private fun reply(o: JSONObject) {
            val ch = inputCh ?: return
            if (ch.state() != DataChannel.State.OPEN) return
            ch.send(DataChannel.Buffer(ByteBuffer.wrap(o.toString().toByteArray()), false))
        }

        private fun voiceReply(state: String) {
            voiceState = state
            reply(JSONObject().put("t", "voice").put("state", state))
            if (!closed) startFg(sessionText(this), true)
        }

        // ------------------------------------------------------------ voice call

        /** The viewer started or ended a voice call. Their voice plays at once; this device's mic stays closed. */
        fun voice(on: Boolean) {
            if (closed) return
            val a = audio
            if (a == null) { voiceReply("unavailable"); return }
            if (on == voiceOn) return
            voiceOn = on
            if (on) {
                a.receiver.track()?.setEnabled(true)
                routeToSpeaker(true)
                voiceReply("asking")
                showVoiceNotification()
                Log.i(TAG, "session $id: voice call started by $viewer")
            } else {
                setMicLocked(false)
                a.receiver.track()?.setEnabled(false)
                routeToSpeaker(false)
                cancelVoiceNotification()
                voiceReply("off")
                Log.i(TAG, "session $id: voice call ended")
            }
        }

        /** The device user allowed or turned off their microphone ([VoiceActivity] or a notification action). */
        fun userMic(on: Boolean) {
            if (!voiceOn || closed) return
            setMicLocked(on)
            voiceReply(if (micOn) "mic_on" else "listen_only")
            showVoiceNotification()
        }

        private fun setMicLocked(on: Boolean) {
            val a = audio ?: return
            if (on == micOn) return
            if (on) {
                if (checkSelfPermission(android.Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                    Log.w(TAG, "session $id: microphone permission not granted, staying listen-only"); return
                }
                try {
                    // Declare the microphone foreground-service type before anything records.
                    micLive = true
                    startFg(sessionText(this), true)
                    val c = MediaConstraints().apply {
                        mandatory.add(MediaConstraints.KeyValuePair("googEchoCancellation", "true"))
                        mandatory.add(MediaConstraints.KeyValuePair("googNoiseSuppression", "true"))
                        mandatory.add(MediaConstraints.KeyValuePair("googAutoGainControl", "true"))
                        mandatory.add(MediaConstraints.KeyValuePair("googHighpassFilter", "true"))
                    }
                    val src = host.factory.createAudioSource(c).also { micSource = it }
                    val t = host.factory.createAudioTrack("mic", src).also { micTrack = it }
                    if (!a.sender.setTrack(t, false)) throw IllegalStateException("sender refused the mic track") // replaceTrack(micTrack)
                    micOn = true
                    Log.i(TAG, "session $id: microphone on (allowed on this device)")
                } catch (e: Exception) {
                    Log.w(TAG, "Microphone on failed: ${e.message}")
                    releaseMic(a)
                }
            } else {
                releaseMic(a)
                Log.i(TAG, "session $id: microphone off")
            }
        }

        /** Detaching the track is what makes libwebrtc close the microphone. */
        private fun releaseMic(a: RtpTransceiver) {
            runCatching { a.sender.setTrack(null, false) } // replaceTrack(null)
            micTrack?.let { runCatching { it.dispose() } }
            micSource?.let { runCatching { it.dispose() } }
            micTrack = null; micSource = null
            micOn = false
            // Drop the microphone foreground-service type (after close, sessionEnded() refreshes the notification).
            if (micLive) { micLive = false; if (!closed) startFg(sessionText(this), true) }
        }

        /** Call audio: communication mode (so echo cancellation works) on the loudspeaker; restored afterwards. */
        @Suppress("DEPRECATION") // isSpeakerphoneOn below API 31
        private fun routeToSpeaker(on: Boolean) {
            val am = getSystemService(AudioManager::class.java) ?: return
            runCatching {
                if (on) {
                    if (savedAudioMode == null) savedAudioMode = am.mode
                    am.mode = AudioManager.MODE_IN_COMMUNICATION
                    if (Build.VERSION.SDK_INT >= 31) {
                        am.availableCommunicationDevices.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
                            ?.let { am.setCommunicationDevice(it) }
                    } else {
                        am.isSpeakerphoneOn = true
                    }
                } else {
                    if (Build.VERSION.SDK_INT >= 31) am.clearCommunicationDevice()
                    else { am.isSpeakerphoneOn = false }
                    savedAudioMode?.let { am.mode = it }
                    savedAudioMode = null
                }
            }
        }

        /** The consent prompt and, afterwards, the way to turn the mic on or off again. */
        private fun showVoiceNotification() {
            val flags = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            fun activity(code: Int, mode: String) = PendingIntent.getActivity(service, code,
                Intent(service, VoiceActivity::class.java).putExtra("viewer", viewer).putExtra("mode", mode)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK), flags)
            val off = PendingIntent.getService(service, 22,
                Intent(service, AgentService::class.java).setAction(ACTION_VOICE_MIC).putExtra("on", false), flags)
            val b = Notification.Builder(service, CH_SESSION).setSmallIcon(android.R.drawable.ic_btn_speak_now)
                .setCategory(Notification.CATEGORY_CALL).setOngoing(true).setContentIntent(activity(20, "ask"))
            when (voiceState) {
                "mic_on" -> b.setContentTitle("Voice call with $viewer").setContentText("Your microphone is ON - they can hear you")
                    .setOnlyAlertOnce(true)
                    .addAction(Notification.Action.Builder(null, "Turn my mic off", off).build())
                "listen_only" -> b.setContentTitle("Voice call with $viewer").setContentText("Your microphone is off - they cannot hear you")
                    .setOnlyAlertOnce(true)
                    .addAction(Notification.Action.Builder(null, "Turn my mic on", activity(21, "allow")).build())
                else -> b.setContentTitle("$viewer started a voice call")
                    .setContentText("You can hear them now. Let them hear you?")
                    .addAction(Notification.Action.Builder(null, "Allow mic", activity(21, "allow")).build())
                    .addAction(Notification.Action.Builder(null, "Keep my mic off", off).build())
            }
            getSystemService(NotificationManager::class.java).notify(VOICE_NOTIF_ID, b.build())
        }

        private fun cancelVoiceNotification() = getSystemService(NotificationManager::class.java).cancel(VOICE_NOTIF_ID)

        /** Maps normalized 0..1 coordinates to screen pixels; taps and swipes via the Accessibility service. */
        private fun input(m: JSONObject) {
            if (m.optString("t") == "clip") {
                val s = m.optString("s")
                main.post { runCatching { getSystemService(android.content.ClipboardManager::class.java).setPrimaryClip(android.content.ClipData.newPlainText("URDMS", s)) } }
                return
            }
            val ctl = ControlService.instance ?: return
            val (sw, sh) = screenPx()
            val x = (m.optDouble("x", -1.0) * sw).toFloat()
            val y = (m.optDouble("y", -1.0) * sh).toFloat()
            when (m.optString("t")) {
                "down" -> { downX = x; downY = y; downAt = SystemClock.uptimeMillis(); lastX = x; lastY = y }
                "move" -> if (x >= 0) { lastX = x; lastY = y }
                "up" -> {
                    val ux = if (x >= 0) x else lastX; val uy = if (y >= 0) y else lastY
                    val dur = SystemClock.uptimeMillis() - downAt
                    if (m.optInt("b") == 2) ctl.global("back")
                    else ctl.gesture(downX, downY, ux, uy, if (Math.hypot((ux - downX).toDouble(), (uy - downY).toDouble()) < 15) 50 else dur.coerceIn(80, 1500))
                }
                "wheel" -> {
                    val cx = sw / 2f; val cy = sh / 2f
                    val dy = (-m.optDouble("dy") * 2).toFloat().coerceIn(-cy + 10, cy - 10)
                    ctl.gesture(cx, cy, cx, cy + dy, 250)
                }
                "text" -> ctl.text(m.optString("s"))
                "special" -> when (val k = m.optString("k")) {
                    "backspace" -> ctl.text(null, backspace = true)
                    else -> ctl.global(k)
                }
            }
        }

        fun close(notify: Boolean) {
            if (closed) return
            closed = true
            if (notify) signal("end", JSONObject())
            // The microphone never outlives the session.
            audio?.let { releaseMic(it) }
            if (voiceOn) { voiceOn = false; voiceState = "off"; routeToSpeaker(false); cancelVoiceNotification() }
            runCatching { pc.close() }
            Log.i(TAG, "session $id closed")
            onClosed()
        }
    }

    // ------------------------------------------------------------ camera streaming

    private fun startOrAskCamera(m: JSONObject) {
        val sid = m.optString("sessionId")
        val viewer = m.optString("viewer", "The administrator")
        val hasPerm = checkSelfPermission(android.Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
        val isDeviceOwner = EnterpriseAdminReceiver.dpm(this).isDeviceOwnerApp(packageName)
        if (hasPerm && isDeviceOwner) {
            // Device Owner apps with pre-granted CAMERA permission can elevate camera FGS without waiting on dialog.
            if (tryStartCameraForeground(viewer)) {
                startCameraSession(sid, m)
                return
            }
        }
        askCameraConsent(sid, viewer, m)
    }

    private fun askCameraConsent(sid: String, viewer: String, req: JSONObject) {
        pendingCameraSessions[sid] = req
        val flags = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        fun actIntent(code: Int, mode: String) = PendingIntent.getActivity(this, sid.hashCode() + code,
            Intent(this, CameraActivity::class.java)
                .putExtra("sessionId", sid)
                .putExtra("viewer", viewer)
                .putExtra("mode", mode)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK), flags)
        val decline = PendingIntent.getService(this, sid.hashCode() + 3,
            Intent(this, AgentService::class.java).setAction(ACTION_CAMERA_DECLINE).putExtra("sessionId", sid), flags)
        val n = Notification.Builder(this, CH_SESSION).setSmallIcon(android.R.drawable.ic_menu_camera)
            .setContentTitle("$viewer wants to view your camera")
            .setContentText("Tap to review and allow camera access")
            .setContentIntent(actIntent(1, "ask"))
            .addAction(Notification.Action.Builder(null, "Allow camera", actIntent(2, "allow")).build())
            .addAction(Notification.Action.Builder(null, "Decline", decline).build())
            .setAutoCancel(true).build()
        getSystemService(NotificationManager::class.java).notify(sid.hashCode(), n)
    }

    fun onCameraConsent(sid: String, allowed: Boolean) {
        getSystemService(NotificationManager::class.java).cancel(sid.hashCode())
        val req = pendingCameraSessions.remove(sid) ?: return
        if (!allowed) {
            send(JSONObject().put("type", "signal").put("sessionId", sid).put("kind", "end").put("error", "User declined camera access"))
            return
        }
        if (checkSelfPermission(android.Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
            send(JSONObject().put("type", "signal").put("sessionId", sid).put("kind", "end").put("error", "Camera permission denied"))
            return
        }
        if (!tryStartCameraForeground(req.optString("viewer", "The administrator"))) {
            send(JSONObject().put("type", "signal").put("sessionId", sid).put("kind", "end").put("error", "Android blocked background camera foreground service"))
            return
        }
        startCameraSession(sid, req)
    }

    private fun tryStartCameraForeground(viewer: String): Boolean {
        camLive = true
        return try {
            val launch = packageManager.getLaunchIntentForPackage(packageName) ?: Intent()
            val open = PendingIntent.getActivity(this, 0, launch, PendingIntent.FLAG_IMMUTABLE)
            val n = Notification.Builder(this, CH_AGENT)
                .setSmallIcon(android.R.drawable.ic_menu_camera)
                .setContentTitle("Your camera is being viewed")
                .setContentText("Camera shared with $viewer")
                .setContentIntent(open)
                .setOngoing(true)
                .build()
            if (Build.VERSION.SDK_INT >= 30) {
                var type = if (Build.VERSION.SDK_INT >= 34) ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE else 0
                if (host != null) type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
                if (micLive) type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
                type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA
                startForeground(NOTIF_ID, n, type)
            } else {
                startForeground(NOTIF_ID, n)
            }
            true
        } catch (e: Exception) {
            Log.w(TAG, "Camera foreground service failed: ${e.message}")
            camLive = false
            false
        }
    }

    private fun startCameraSession(sid: String, req: JSONObject) {
        replacingCamera = true
        cameraSession?.close(true)
        replacingCamera = false
        val viewer = req.optString("viewer", "admin")
        cameraSession = try {
            DeviceCameraSession(this, sid, viewer, req.optJSONArray("iceServers") ?: JSONArray()) { cameraSessionEnded() }
        } catch (e: Exception) {
            Log.e(TAG, "Could not start camera session $sid", e)
            send(JSONObject().put("type", "signal").put("sessionId", sid).put("kind", "end").put("error", e.message ?: e.toString()))
            cameraSessionEnded()
            null
        }
        publish()
    }

    private var replacingCamera = false

    private fun cameraSessionEnded() {
        cameraSession = null
        if (replacingCamera) return
        camLive = false
        if (!stopped) startFg(if (session != null) sessionText(session!!) else if (host != null) "Screen access approved, waiting for a viewer" else if (connected) "Connected to ${Prefs.server(this)}" else "Disconnected", session != null)
        publish()
    }

    inner class DeviceCameraSession(
        private val service: AgentService,
        val id: String,
        val viewer: String,
        ice: JSONArray,
        private val onClosed: () -> Unit,
    ) {
        private val egl: EglBase = EglBase.create()
        private val factory: PeerConnectionFactory
        private val capturer: CameraVideoCapturer
        private val surfaceHelper: SurfaceTextureHelper
        private val videoSource: VideoSource
        private val videoTrack: VideoTrack
        private val pc: PeerConnection
        private var inputCh: DataChannel? = null
        private val cameraList = mutableListOf<JSONObject>()
        private var activeCameraId: String
        private var remoteSet = false
        private val pendingIce = mutableListOf<IceCandidate>()
        private var closed = false

        init {
            PeerConnectionFactory.initialize(PeerConnectionFactory.InitializationOptions.builder(service).createInitializationOptions())
            factory = PeerConnectionFactory.builder()
                .setVideoEncoderFactory(DefaultVideoEncoderFactory(egl.eglBaseContext, true, true))
                .setVideoDecoderFactory(DefaultVideoDecoderFactory(egl.eglBaseContext))
                .createPeerConnectionFactory()

            val enumerator = Camera2Enumerator(service)
            val names = enumerator.deviceNames
            if (names.isEmpty()) {
                factory.dispose(); egl.release()
                throw IllegalStateException("No camera found on this device")
            }
            for (n in names) {
                val facing = when {
                    enumerator.isFrontFacing(n) -> "front"
                    enumerator.isBackFacing(n) -> "back"
                    else -> "external"
                }
                val label = when (facing) {
                    "front" -> "Front camera ($n)"
                    "back" -> "Back camera ($n)"
                    else -> "Camera $n"
                }
                cameraList.add(JSONObject().put("id", n).put("name", label).put("facing", facing))
            }
            activeCameraId = names.firstOrNull { enumerator.isBackFacing(it) } ?: names[0]
            capturer = enumerator.createCapturer(activeCameraId, null)
                ?: run { factory.dispose(); egl.release(); throw IllegalStateException("Could not open camera") }
            surfaceHelper = SurfaceTextureHelper.create("cam-capture", egl.eglBaseContext)
            videoSource = factory.createVideoSource(false)
            capturer.initialize(surfaceHelper, service, videoSource.capturerObserver)
            try {
                capturer.startCapture(1280, 720, 30)
            } catch (_: Exception) {
                capturer.startCapture(640, 480, 15)
            }
            videoTrack = factory.createVideoTrack("camera", videoSource)

            val servers = buildIceServers(ice)
            val cfg = PeerConnection.RTCConfiguration(servers).apply { sdpSemantics = PeerConnection.SdpSemantics.UNIFIED_PLAN }
            pc = factory.createPeerConnection(cfg, object : PeerConnection.Observer {
                override fun onIceCandidate(c: IceCandidate) = signal("ice", JSONObject().put("candidate",
                    JSONObject().put("candidate", c.sdp).put("sdpMid", c.sdpMid).put("sdpMLineIndex", c.sdpMLineIndex)))
                override fun onConnectionChange(s: PeerConnection.PeerConnectionState) {
                    if (s == PeerConnection.PeerConnectionState.FAILED) {
                        signal("end", JSONObject().put("error", "Camera peer-to-peer connection failed"))
                        main.post { close(false) }
                    }
                }
                override fun onSignalingChange(s: PeerConnection.SignalingState) {}
                override fun onIceConnectionChange(s: PeerConnection.IceConnectionState) {
                    if (s == PeerConnection.IceConnectionState.FAILED) {
                        signal("end", JSONObject().put("error", "Camera ICE connection failed"))
                        main.post { close(false) }
                    }
                }
                override fun onIceConnectionReceivingChange(b: Boolean) {}
                override fun onIceGatheringChange(s: PeerConnection.IceGatheringState) {}
                override fun onIceCandidatesRemoved(c: Array<out IceCandidate>) {}
                override fun onAddStream(s: MediaStream) {}
                override fun onRemoveStream(s: MediaStream) {}
                override fun onDataChannel(d: DataChannel) {}
                override fun onRenegotiationNeeded() {}
                override fun onAddTrack(r: RtpReceiver, s: Array<out MediaStream>) {}
            })!!
            pc.addTrack(videoTrack, listOf("desktop"))
            val input = pc.createDataChannel("input", DataChannel.Init())
            inputCh = input
            input.registerObserver(object : DataChannel.Observer {
                override fun onBufferedAmountChange(p: Long) {}
                override fun onStateChange() {
                    if (input.state() == DataChannel.State.OPEN) {
                        sendChannel(JSONObject().put("t", "info").put("control", false).put("mode", "camera"))
                        sendCameras()
                    }
                }
                override fun onMessage(b: DataChannel.Buffer) {
                    val bytes = ByteArray(b.data.remaining()).also { b.data.get(it) }
                    val msg = runCatching { JSONObject(String(bytes)) }.getOrNull() ?: return
                    if (msg.optString("t") == "camera_switch") {
                        main.post { switchCamera(msg.optString("id")) }
                    }
                }
            })
            pc.createOffer(object : SdpAdapter() {
                override fun onCreateSuccess(d: SessionDescription) {
                    pc.setLocalDescription(object : SdpAdapter() {
                        override fun onSetSuccess() {
                            signal("offer", JSONObject().put("sdp", d.description))
                        }
                        override fun onSetFailure(e: String?) {
                            signal("end", JSONObject().put("error", "Camera SDP failed: ${e ?: "unknown"}"))
                            main.post { close(false) }
                        }
                    }, d)
                }
            }, MediaConstraints())
        }

        private fun signal(kind: String, extra: JSONObject) {
            extra.put("type", "signal").put("sessionId", id).put("kind", kind)
            service.send(extra)
        }

        private fun sendChannel(o: JSONObject) {
            val ch = inputCh ?: return
            if (ch.state() != DataChannel.State.OPEN) return
            ch.send(DataChannel.Buffer(ByteBuffer.wrap(o.toString().toByteArray()), false))
        }

        private fun sendCameras() {
            sendChannel(JSONObject().put("t", "cameras").put("active", activeCameraId).put("list", JSONArray(cameraList)))
        }

        private fun switchCamera(targetId: String) {
            if (closed || targetId.isBlank()) return
            capturer.switchCamera(object : CameraVideoCapturer.CameraSwitchHandler {
                override fun onCameraSwitchDone(isFront: Boolean) {
                    activeCameraId = targetId
                    sendCameras()
                }
                override fun onCameraSwitchError(err: String?) {
                    Log.w(TAG, "Camera switch error: $err")
                }
            }, targetId)
        }

        fun onSignal(m: JSONObject) {
            when (m.optString("kind")) {
                "answer" -> pc.setRemoteDescription(object : SdpAdapter() {
                    override fun onSetSuccess() { main.post { remoteSet = true; pendingIce.forEach { pc.addIceCandidate(it) }; pendingIce.clear() } }
                }, SessionDescription(SessionDescription.Type.ANSWER, m.optString("sdp")))
                "ice" -> m.optJSONObject("candidate")?.let {
                    val c = IceCandidate(it.optString("sdpMid"), it.optInt("sdpMLineIndex"), it.optString("candidate"))
                    if (remoteSet) pc.addIceCandidate(c) else pendingIce.add(c)
                }
                "end" -> close(false)
            }
        }

        fun close(notify: Boolean) {
            if (closed) return
            closed = true
            if (notify) signal("end", JSONObject())
            runCatching { pc.close() }
            runCatching { capturer.stopCapture() }
            runCatching { capturer.dispose() }
            runCatching { surfaceHelper.dispose() }
            runCatching { videoTrack.dispose() }
            runCatching { videoSource.dispose() }
            runCatching { factory.dispose() }
            runCatching { egl.release() }
            Log.i(TAG, "camera session $id closed")
            onClosed()
        }
    }

    open class SdpAdapter : SdpObserver {
        override fun onCreateSuccess(d: SessionDescription) {}
        override fun onSetSuccess() {}
        override fun onCreateFailure(e: String?) { Log.w(TAG, "SDP create failed: $e") }
        override fun onSetFailure(e: String?) { Log.w(TAG, "SDP set failed: $e") }
    }
}
