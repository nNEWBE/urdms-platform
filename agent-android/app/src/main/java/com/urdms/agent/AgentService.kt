package com.urdms.agent

import android.app.ActivityManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.ServiceInfo
import android.media.projection.MediaProjection
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.BatteryManager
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
 * Foreground service: keeps the WebSocket to the URDMS server, sends heartbeats,
 * runs allow-listed commands and hosts WebRTC screen sessions (after user consent).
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

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        val nm = getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(CH_AGENT, "Agent status", NotificationManager.IMPORTANCE_LOW))
        nm.createNotificationChannel(NotificationChannel(CH_SESSION, "Remote session requests", NotificationManager.IMPORTANCE_HIGH))
        startFg("Connecting to ${Prefs.server(this)}", false)
        connect()
        main.postDelayed(object : Runnable {
            override fun run() { heartbeat(); if (!stopped) main.postDelayed(this, 5000) }
        }, 3000)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_PROJECTION_RESULT) onProjectionResult(intent)
        return START_STICKY
    }

    override fun onDestroy() {
        stopped = true
        session?.close(true)
        ws?.close(1000, "stopped")
        super.onDestroy()
    }

    private fun startFg(text: String, projecting: Boolean) {
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        val n = Notification.Builder(this, CH_AGENT)
            .setSmallIcon(android.R.drawable.ic_menu_manage)
            .setContentTitle(if (projecting) "Your screen is being shared" else "URDMS agent")
            .setContentText(text).setContentIntent(open).setOngoing(true).build()
        if (Build.VERSION.SDK_INT >= 29) {
            var type = if (Build.VERSION.SDK_INT >= 34) ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE else 0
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
                send(JSONObject().put("type", "hello").put("hostname", "${Build.MANUFACTURER} ${Build.MODEL}")
                    .put("os", "Android ${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT})").put("platform", "android").put("agentVersion", "1.0.0"))
                main.post { startFg("Connected to $server", session != null) }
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

    fun send(o: JSONObject) { ws?.send(o.toString()) }

    private fun heartbeat() {
        if (!connected) return
        val am = getSystemService(ActivityManager::class.java)
        val mi = ActivityManager.MemoryInfo().also { am.getMemoryInfo(it) }
        val bm = getSystemService(BatteryManager::class.java)
        val battery = bm.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)
        val hb = JSONObject().put("type", "heartbeat").put("ramUsed", mi.totalMem - mi.availMem).put("ramTotal", mi.totalMem)
            .put("uptime", SystemClock.elapsedRealtime() / 1000)
            .put("battery", battery).put("charging", bm.isCharging).put("network", networkType())
            .put("formFactor", if (resources.configuration.smallestScreenWidthDp >= 600) "tablet" else "phone")
            .put("controlEnabled", ControlService.instance != null)
        // Foreground app needs the (optional) Accessibility service; without it only the battery is shown.
        ControlService.foregroundPackage?.let { pkg ->
            val label = runCatching { packageManager.getApplicationLabel(packageManager.getApplicationInfo(pkg, 0)).toString() }.getOrDefault(pkg)
            hb.put("foregroundApp", pkg).put("foregroundTitle", label)
        }
        send(hb)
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
            "command" -> runCommand(m)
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
        val (ok, out) = try {
            when (action) {
                "message" -> { notify("Message from ${args.optString("from", "admin")}: ${args.optString("text")}"); true to "Notification shown" }
                "list_apps" -> {
                    val arr = JSONArray()
                    packageManager.getInstalledApplications(0)
                        .filter { it.flags and ApplicationInfo.FLAG_SYSTEM == 0 }
                        .sortedBy { packageManager.getApplicationLabel(it).toString().lowercase() }
                        .forEach {
                            val v = runCatching { packageManager.getPackageInfo(it.packageName, 0).versionName }.getOrNull()
                            arr.put(JSONObject().put("appKey", it.packageName).put("name", packageManager.getApplicationLabel(it).toString())
                                .put("version", v).put("publisher", it.packageName).put("scope", "user").put("silentUninstall", false))
                        }
                    true to arr.toString()
                }
                "lock" -> {
                    val ctl = ControlService.instance
                    if (ctl == null) false to "Cannot lock: the URDMS remote control (Accessibility) service is not enabled on the device"
                    else if (ctl.lockScreen()) true to "Screen locked" else false to "Locking needs Android 9 or newer"
                }
                "launch_app" -> {
                    val pkg = args.optString("appKey").ifBlank { args.optString("package") }
                    val intent = packageManager.getLaunchIntentForPackage(pkg)
                    if (intent == null) false to "No launchable app '$pkg'"
                    else { startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)); true to "Launch requested (Android may ask the user while the screen is locked or the app is in the background)" }
                }
                "uninstall_app" -> {
                    // Ordinary apps cannot uninstall silently: Android asks the user to confirm.
                    startActivity(Intent(Intent.ACTION_DELETE, Uri.parse("package:" + args.optString("appKey"))).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                    true to "Uninstall prompt shown to the user on the device"
                }
                else -> false to "'$action' is not supported on Android (shutdown, restart, process control and silent install need Device Owner mode)"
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
        // A failure while building the WebRTC session must end the session, not crash the whole agent.
        session = try {
            RtcSession(this, sid, req.optBoolean("control"), req.optJSONArray("iceServers") ?: JSONArray(), data) {
                session = null
                startFg(if (connected) "Connected to ${Prefs.server(this)}" else "Disconnected", false)
            }
        } catch (e: Exception) {
            Log.e(TAG, "Could not start session $sid", e)
            send(JSONObject().put("type", "signal").put("sessionId", sid).put("kind", "end").put("error", "Could not start screen sharing: ${e.message ?: e}"))
            startFg(if (connected) "Connected to ${Prefs.server(this)}" else "Disconnected", false)
            null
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
        /** Real screen size in pixels right now (follows rotation). */
        private fun screenPx(): Pair<Int, Int> {
            val dm = android.util.DisplayMetrics()
            val d = service.getSystemService(android.hardware.display.DisplayManager::class.java).getDisplay(android.view.Display.DEFAULT_DISPLAY)
            @Suppress("DEPRECATION") d.getRealMetrics(dm)
            return dm.widthPixels to dm.heightPixels
        }

        /** Capture size: long side up to 2160 px (about native on most phones) (sharp text), even numbers, never upscaled. */
        private fun captureSize(): Pair<Int, Int> {
            val (w, h) = screenPx()
            val scale = minOf(1f, 2160f / maxOf(w, h).coerceAtLeast(1))
            return ((w * scale).toInt() and 1.inv()).coerceAtLeast(2) to ((h * scale).toInt() and 1.inv()).coerceAtLeast(2)
        }
        private var lastSize = 0 to 0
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
            lastSize = captureSize()
            capturer.startCapture(lastSize.first, lastSize.second, 60)
            // Follow rotation: resize the virtual display when the screen turns between portrait and landscape.
            main.postDelayed(object : Runnable {
                override fun run() {
                    if (closed) return
                    val sz = captureSize()
                    if (sz != lastSize) { lastSize = sz; runCatching { capturer.changeCaptureFormat(sz.first, sz.second, 60) } }
                    main.postDelayed(this, 700)
                }
            }, 700)
            val track = factory.createVideoTrack("screen", source)

            val servers = (0 until ice.length()).map { i ->
                val s = ice.getJSONObject(i)
                val urls = s.opt("urls")
                val list = when (urls) {
                    is JSONArray -> (0 until urls.length()).map { urls.getString(it) }
                    is JSONObject -> urls.keys().asSequence().map { urls.getString(it) }.toList() // index-keyed map from older servers
                    else -> listOf(urls.toString())
                }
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
            val sender = pc.addTrack(track, listOf("desktop"))
            // Screen content needs bitrate for sharp text: allow up to 16 Mbps and prefer resolution over frame rate.
            runCatching {
                val p = sender.parameters
                p.degradationPreference = RtpParameters.DegradationPreference.MAINTAIN_RESOLUTION
                p.encodings.forEach { it.maxBitrateBps = 16_000_000; it.minBitrateBps = 3_000_000; it.maxFramerate = 60 }
                sender.parameters = p
            }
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
