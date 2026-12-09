package com.urdms.agent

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
import android.content.pm.ServiceInfo
import android.media.projection.MediaProjection
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import org.json.JSONArray
import org.json.JSONObject
import org.webrtc.*
import java.util.concurrent.TimeUnit

/**
 * Managed device background service.
 *
 * Collects operational telemetry and activity logs via official Android frameworks
 * (DevicePolicyManager, UsageStatsManager, ConnectivityManager, BatteryManager)
 * without initializing MediaProjection or screen-sharing notifications.
 *
 * Interactive remote screen viewing (MediaProjection) remains strictly isolated behind
 * explicit user consent in ProjectionActivity.
 */
class AgentService : Service() {
    companion object {
        const val ACTION_PROJECTION_RESULT = "com.urdms.agent.PROJECTION_RESULT"
        private const val TAG = "URDMS"
        private const val CH_AGENT = "agent"
        private const val CH_SESSION = "session"
        private const val NOTIF_ID = 1
    }

    private val main = Handler(Looper.getMainLooper())
    private val http = OkHttpClient.Builder().pingInterval(25, TimeUnit.SECONDS).readTimeout(0, TimeUnit.MILLISECONDS).build()
    private var ws: WebSocket? = null
    private var connected = false
    private var backoff = 1L
    private var stopped = false
    private val pendingSessions = mutableMapOf<String, JSONObject>()
    private var session: RtcSession? = null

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
            if (!stopped) {
                val intervalMs = ManagedPolicyManager.current(this@AgentService).heartbeatIntervalSec * 1000L
                main.postDelayed(this, intervalMs)
            }
        }
    }

    private val activityRunnable = object : Runnable {
        override fun run() {
            collectAndFlushActivityLogs()
            if (!stopped) {
                val intervalMs = ManagedPolicyManager.current(this@AgentService).activityBatchIntervalSec * 1000L
                main.postDelayed(this, intervalMs)
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        val nm = getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(CH_AGENT, "Managed agent connection", NotificationManager.IMPORTANCE_LOW))
        nm.createNotificationChannel(NotificationChannel(CH_SESSION, "Remote session requests", NotificationManager.IMPORTANCE_HIGH))

        ManagedPolicyManager.applyDeviceOwnerPolicies(this)
        TelemetrySyncJobService.schedule(this)
        registerReceiver(restrictionsReceiver, IntentFilter(Intent.ACTION_APPLICATION_RESTRICTIONS_CHANGED))

        startFg("Connecting to ${Prefs.server(this)}", false)
        connect()
        rescheduleMonitoring()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_PROJECTION_RESULT) onProjectionResult(intent)
        return START_STICKY
    }

    override fun onDestroy() {
        stopped = true
        main.removeCallbacks(heartbeatRunnable)
        main.removeCallbacks(activityRunnable)
        runCatching { unregisterReceiver(restrictionsReceiver) }
        session?.close(true)
        ws?.close(1000, "stopped")
        super.onDestroy()
    }

    private fun rescheduleMonitoring() {
        main.removeCallbacks(heartbeatRunnable)
        main.removeCallbacks(activityRunnable)
        if (stopped) return
        main.postDelayed(heartbeatRunnable, 2000)
        main.postDelayed(activityRunnable, 5000)
    }

    private fun startFg(text: String, projecting: Boolean) {
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        val n = Notification.Builder(this, CH_AGENT)
            .setSmallIcon(android.R.drawable.ic_menu_manage)
            .setContentTitle(if (projecting) "Your screen is being shared" else "URDMS Managed Agent")
            .setContentText(text)
            .setContentIntent(open)
            .setOngoing(true)
            .build()
        if (Build.VERSION.SDK_INT >= 29) {
            var type = if (Build.VERSION.SDK_INT >= 34) ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE else 0
            // Never attach MEDIA_PROJECTION for background telemetry/activity monitoring.
            if (projecting) type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
            startForeground(NOTIF_ID, n, type)
        } else startForeground(NOTIF_ID, n)
    }

    // ------------------------------------------------------------ connection

    private fun connect() {
        val server = Prefs.server(this) ?: return
        val token = Prefs.token(this) ?: return
        val url = server.replaceFirst("http", "ws") + "/ws/agent?token=" + Uri.encode(token)
        ws = http.newWebSocket(Request.Builder().url(url).build(), object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                connected = true; backoff = 1
                send(JSONObject().put("type", "hello")
                    .put("hostname", "${Build.MANUFACTURER} ${Build.MODEL}")
                    .put("os", "Android ${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT})")
                    .put("platform", "android")
                    .put("agentVersion", "1.1.0")
                    .put("managementMode", EnterpriseAdminReceiver.managementMode(this@AgentService))
                    .put("telemetryMode", TelemetryCollector.TELEMETRY_MODE))
                main.post {
                    startFg("Managed (${EnterpriseAdminReceiver.managementMode(this@AgentService)})", session != null)
                    sendTelemetryHeartbeat()
                    collectAndFlushActivityLogs()
                }
            }
            override fun onMessage(webSocket: WebSocket, text: String) { main.post { handle(JSONObject(text)) } }
            override fun onClosing(webSocket: WebSocket, code: Int, reason: String) { webSocket.close(code, reason) }
            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) = lost(code, reason)
            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) = lost(0, t.message ?: "error")
        })
    }

    private fun lost(code: Int, reason: String) {
        connected = false
        main.post {
            session?.close(false); session = null
            if (code == 1008) { startFg("Rejected by server ($reason). Pair again.", false); return@post }
            if (stopped) return@post
            startFg("Disconnected - retrying in ${backoff}s", false)
            main.postDelayed({ connect() }, backoff * 1000)
            backoff = (backoff * 2).coerceAtMost(30)
        }
    }

    fun send(o: JSONObject): Boolean = ws?.send(o.toString()) == true

    private fun sendTelemetryHeartbeat() {
        if (!connected) return
        val policy = ManagedPolicyManager.current(this)
        val hb = TelemetryCollector.collectHeartbeat(this, policy)
        send(hb)
    }

    private fun collectAndFlushActivityLogs(): Int {
        val policy = ManagedPolicyManager.current(this)
        val newlyCollected = ActivityLogCollector.collectUsageEvents(this, policy)
        if (connected) {
            val batch = ActivityLogBuffer.peekBatch(this, 60)
            if (batch.isNotEmpty()) {
                val ok = send(JSONObject().put("type", "activity_logs").put("events", JSONArray(batch)))
                if (ok) ActivityLogBuffer.dropFirst(this, batch.size)
            }
        }
        return newlyCollected
    }

    // ------------------------------------------------------------ messages

    private fun handle(m: JSONObject) {
        when (m.optString("type")) {
            "command" -> runCommand(m)
            "monitoring_policy" -> {
                ManagedPolicyManager.saveFromServer(this, m)
                ActivityLogCollector.recordPolicyEvent(this, "POLICY_SYNCED",
                    "privacy=${m.optString("privacyMode", "STANDARD")}, telemetry=${m.optBoolean("telemetryEnabled", true)}")
                rescheduleMonitoring()
            }
            "session_start" -> askConsent(m)
            "signal" -> {
                val sid = m.optString("sessionId")
                if (m.optString("kind") == "end" && pendingSessions.remove(sid) != null) {
                    getSystemService(NotificationManager::class.java).cancel(sid.hashCode())
                }
                if (session?.id == sid) session?.onSignal(m)
            }
            "notice" -> notify(m.optString("message"))
        }
    }

    private fun runCommand(m: JSONObject) {
        val id = m.optString("commandId")
        val action = m.optString("action")
        val args = m.optJSONObject("args") ?: JSONObject()
        val dpm = EnterpriseAdminReceiver.dpm(this)
        val admin = EnterpriseAdminReceiver.componentName(this)
        val (ok, out) = try {
            when (action) {
                "message" -> {
                    notify("Message from ${args.optString("from", "admin")}: ${args.optString("text")}")
                    true to "Notification shown"
                }
                "lock" -> {
                    if (dpm.isDeviceOwnerApp(packageName) || dpm.isAdminActive(admin)) {
                        dpm.lockNow()
                        ActivityLogCollector.recordPolicyEvent(this, "REMOTE_LOCK", "Device locked via DevicePolicyManager")
                        true to "Device locked via DevicePolicyManager"
                    } else {
                        false to "Device lock requires Enterprise Device Admin or Device Owner activation"
                    }
                }
                "sync_telemetry" -> {
                    val policy = ManagedPolicyManager.current(this)
                    val newEvents = collectAndFlushActivityLogs()
                    val hb = TelemetryCollector.collectHeartbeat(this, policy)
                    send(hb)
                    true to JSONObject()
                        .put("managementMode", hb.optString("managementMode"))
                        .put("telemetryMode", hb.optString("telemetryMode"))
                        .put("usageAccessGranted", hb.optBoolean("usageAccessGranted"))
                        .put("newActivityEvents", newEvents)
                        .put("pendingBuffer", ActivityLogBuffer.pendingCount(this))
                        .toString()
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
                                .put("version", v).put("publisher", it.packageName).put("scope", "user").put("silentUninstall", isOwner))
                        }
                    true to arr.toString()
                }
                "uninstall_app" -> {
                    val pkg = args.optString("appKey")
                    if (pkg.isBlank()) {
                        false to "appKey is required"
                    } else if (dpm.isDeviceOwnerApp(packageName)) {
                        val pi = PendingIntent.getBroadcast(
                            this, pkg.hashCode(), Intent("com.urdms.agent.UNINSTALL_RESULT"),
                            PendingIntent.FLAG_IMMUTABLE
                        )
                        packageManager.packageInstaller.uninstall(pkg, pi.intentSender)
                        ActivityLogCollector.recordPolicyEvent(this, "ENTERPRISE_UNINSTALL", "Silent uninstall initiated for $pkg")
                        true to "Silent uninstall requested via Device Owner PackageInstaller"
                    } else {
                        startActivity(Intent(Intent.ACTION_DELETE, Uri.parse("package:$pkg")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                        true to "Uninstall prompt shown to the user on the device"
                    }
                }
                else -> false to "'$action' is not supported on Android"
            }
        } catch (e: Exception) { false to (e.message ?: e.toString()) }
        send(JSONObject().put("type", "command_result").put("commandId", id).put("action", action).put("ok", ok).put("output", out))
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
            .setContentText("Tap to review and allow").setContentIntent(pi).setAutoCancel(true).build()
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
        session?.close(true)
        session = RtcSession(this, sid, req.optBoolean("control"), req.optJSONArray("iceServers") ?: JSONArray(), data) {
            session = null
            startFg(if (connected) "Managed (${EnterpriseAdminReceiver.managementMode(this)})" else "Disconnected", false)
        }
    }

    // ------------------------------------------------------------ WebRTC session

    inner class RtcSession(
        private val service: AgentService, val id: String, private val control: Boolean,
        ice: JSONArray, projection: Intent, private val onClosed: () -> Unit,
    ) {
        private val egl = EglBase.create()
        private val factory: PeerConnectionFactory
        private val capturer: ScreenCapturerAndroid
        private val pc: PeerConnection
        private val metrics = service.resources.displayMetrics
        private var downX = 0f; private var downY = 0f; private var downAt = 0L
        private var lastX = 0f; private var lastY = 0f
        private var closed = false
        private var remoteSet = false
        private val pendingIce = mutableListOf<IceCandidate>()

        init {
            PeerConnectionFactory.initialize(PeerConnectionFactory.InitializationOptions.builder(service).createInitializationOptions())
            factory = PeerConnectionFactory.builder()
                .setVideoEncoderFactory(DefaultVideoEncoderFactory(egl.eglBaseContext, true, true))
                .setVideoDecoderFactory(DefaultVideoDecoderFactory(egl.eglBaseContext))
                .createPeerConnectionFactory()
            capturer = ScreenCapturerAndroid(projection, object : MediaProjection.Callback() {
                override fun onStop() { main.post { close(true) } }
            })
            val source = factory.createVideoSource(true)
            capturer.initialize(SurfaceTextureHelper.create("capture", egl.eglBaseContext), service, source.capturerObserver)
            val scale = 1280f / maxOf(metrics.widthPixels, metrics.heightPixels).coerceAtLeast(1280)
            capturer.startCapture((metrics.widthPixels * scale).toInt(), (metrics.heightPixels * scale).toInt(), 30)
            val track = factory.createVideoTrack("screen", source)

            val servers = (0 until ice.length()).map { i ->
                val s = ice.getJSONObject(i)
                val urls = s.opt("urls")
                val list = if (urls is JSONArray) (0 until urls.length()).map { urls.getString(it) } else listOf(urls.toString())
                PeerConnection.IceServer.builder(list).setUsername(s.optString("username", "")).setPassword(s.optString("credential", "")).createIceServer()
            }
            val cfg = PeerConnection.RTCConfiguration(servers).apply { sdpSemantics = PeerConnection.SdpSemantics.UNIFIED_PLAN }
            pc = factory.createPeerConnection(cfg, object : PeerConnection.Observer {
                override fun onIceCandidate(c: IceCandidate) = signal("ice", JSONObject().put("candidate",
                    JSONObject().put("candidate", c.sdp).put("sdpMid", c.sdpMid).put("sdpMLineIndex", c.sdpMLineIndex)))
                override fun onConnectionChange(s: PeerConnection.PeerConnectionState) {
                    if (s == PeerConnection.PeerConnectionState.FAILED) main.post { close(true) }
                }
                override fun onSignalingChange(s: PeerConnection.SignalingState) {}
                override fun onIceConnectionChange(s: PeerConnection.IceConnectionState) {}
                override fun onIceConnectionReceivingChange(b: Boolean) {}
                override fun onIceGatheringChange(s: PeerConnection.IceGatheringState) {}
                override fun onIceCandidatesRemoved(c: Array<out IceCandidate>) {}
                override fun onAddStream(s: MediaStream) {}
                override fun onRemoveStream(s: MediaStream) {}
                override fun onDataChannel(d: DataChannel) {}
                override fun onRenegotiationNeeded() {}
                override fun onAddTrack(r: RtpReceiver, s: Array<out MediaStream>) {}
            })!!
            pc.addTrack(track, listOf("desktop"))
            listOf("input" to DataChannel.Init(), "mouse" to DataChannel.Init().apply { ordered = false; maxRetransmits = 0 }).forEach { (label, init) ->
                val ch = pc.createDataChannel(label, init)
                ch.registerObserver(object : DataChannel.Observer {
                    override fun onBufferedAmountChange(p: Long) {}
                    override fun onStateChange() {}
                    override fun onMessage(b: DataChannel.Buffer) {
                        if (!control) return
                        val bytes = ByteArray(b.data.remaining()).also { b.data.get(it) }
                        val msg = JSONObject(String(bytes))
                        main.post { input(msg) }
                    }
                })
            }
            pc.createOffer(object : SdpAdapter() {
                override fun onCreateSuccess(d: SessionDescription) {
                    pc.setLocalDescription(SdpAdapter(), d)
                    signal("offer", JSONObject().put("sdp", d.description))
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

        /** Maps normalized 0..1 coordinates to screen pixels; taps and swipes via the Accessibility service. */
        private fun input(m: JSONObject) {
            val ctl = ControlService.instance ?: return
            val x = (m.optDouble("x", -1.0) * metrics.widthPixels).toFloat()
            val y = (m.optDouble("y", -1.0) * metrics.heightPixels).toFloat()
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
                    val cx = metrics.widthPixels / 2f; val cy = metrics.heightPixels / 2f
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
            runCatching { capturer.stopCapture() }
            runCatching { capturer.dispose() }
            runCatching { pc.close() }
            runCatching { factory.dispose() }
            runCatching { egl.release() }
            Log.i(TAG, "session $id closed")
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
