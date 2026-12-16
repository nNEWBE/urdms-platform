package com.urdms.agent;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import dev.onvoid.webrtc.*;
import dev.onvoid.webrtc.media.MediaDevices;
import dev.onvoid.webrtc.media.MediaType;
import dev.onvoid.webrtc.media.audio.AudioOptions;
import dev.onvoid.webrtc.media.audio.AudioTrack;
import dev.onvoid.webrtc.media.audio.AudioTrackSource;
import dev.onvoid.webrtc.media.audio.SystemAudioSource;
import dev.onvoid.webrtc.media.video.VideoCaptureCapability;
import dev.onvoid.webrtc.media.video.VideoContentHint;
import dev.onvoid.webrtc.media.video.VideoDesktopSource;
import dev.onvoid.webrtc.media.video.VideoDevice;
import dev.onvoid.webrtc.media.video.VideoDeviceSource;
import dev.onvoid.webrtc.media.video.VideoTrack;
import dev.onvoid.webrtc.media.video.desktop.DesktopSource;
import dev.onvoid.webrtc.media.video.desktop.ScreenCapturer;

import java.awt.*;
import java.awt.datatransfer.DataFlavor;
import java.awt.datatransfer.StringSelection;
import java.nio.ByteBuffer;
import java.util.*;
import java.util.List;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;
import java.util.function.Consumer;

/**
 * One WebRTC remote-desktop session: streams the desktop as a video track and receives
 * input on two data channels ("input" reliable/ordered, "mouse" unordered/no-retransmit).
 * The agent is the offerer; the console answers.
 */
public final class RemoteSession {
    private static final ObjectMapper JSON = new ObjectMapper();
    private static PeerConnectionFactory factory;

    private final String id;
    private final boolean control;
    private final String mode;
    private final Consumer<Map<String, Object>> signalOut;
    private final Runnable onClosed;
    private RTCPeerConnection pc;
    private VideoDesktopSource source;
    private VideoDeviceSource camSource;
    private List<VideoDevice> cameras = List.of();
    private volatile String activeCameraId;
    private VideoTrack track;
    private RTCRtpSender sender;
    private RTCDataChannel input;
    private RTCDataChannel mouse;
    private boolean fineTimer;
    // Capture recovery: a screen source that never delivers a frame shows the viewer a black picture.
    private volatile long connectedAt;
    private int stallTicks, captureRestarts;
    private long mainSourceId = -1, firstScreenId = -1;
    private volatile StreamStats.Snapshot lastStats;
    private int statsReports;
    /** Set once the connection path is known and the bitrate profile chosen for it. */
    private volatile boolean pathChecked;
    private final List<RTCIceCandidate> pendingRemote = new ArrayList<>();
    private boolean remoteSet;
    private volatile boolean closed;
    private final ScheduledExecutorService clipboardPoller = Executors.newSingleThreadScheduledExecutor(r -> {
        Thread t = new Thread(r, "clipboard-sync");
        t.setDaemon(true);
        return t;
    });
    private volatile String lastClipboard;

    // Voice call (control sessions only). The audio channel exists from the start so a call needs
    // no renegotiation; when the viewer turns voice on, the microphone is attached automatically
    // in the background (with AEC) without showing a modal prompt on the PC.
    private final String viewer;
    private final Object voiceLock = new Object();
    private RTCRtpTransceiver audio;
    private AudioTrack micTrack;
    private boolean voiceOn;
    private boolean micOn;

    // Device system-audio loopback playback (WASAPI loopback, view + control desktop sessions).
    private final Object soundLock = new Object();
    private RTCRtpTransceiver sysAudio;
    private SystemAudioSource sysAudioSource;
    private AudioTrack sysAudioTrack;
    private volatile boolean sysAudioOn;

    public RemoteSession(String id, String viewer, boolean control, JsonNode iceServers,
                         Consumer<Map<String, Object>> signalOut, Runnable onClosed) {
        this(id, viewer, control, "screen", iceServers, signalOut, onClosed);
    }

    public RemoteSession(String id, String viewer, boolean control, String mode, JsonNode iceServers,
                         Consumer<Map<String, Object>> signalOut, Runnable onClosed) {
        this.id = id;
        this.viewer = viewer;
        this.mode = "camera".equalsIgnoreCase(mode) ? "camera" : "screen";
        this.control = "screen".equals(this.mode) && control;
        this.signalOut = signalOut;
        this.onClosed = onClosed;
        start(iceServers);
    }

    private static final VideoTuning.Options VIDEO = VideoTuning.Options.fromSystem();

    private static synchronized PeerConnectionFactory factory() {
        if (factory == null) {
            Log.info("Remote screen: " + VIDEO);
            factory = VideoTuning.createFactory(VIDEO);
        }
        return factory;
    }

    /**
     * Loads the WebRTC engine ahead of the first session (called at agent start), so a viewer does not
     * wait for the native libraries and encoder setup when they open the screen.
     */
    static void prewarm() {
        try {
            factory();
        } catch (Throwable t) {
            Log.warn("WebRTC warm-up failed (first session will retry): " + t.getMessage());
        }
    }

    private void start(JsonNode iceServers) {
        RTCConfiguration cfg = new RTCConfiguration();
        if (iceServers != null && iceServers.isArray()) {
            for (JsonNode s : iceServers) {
                RTCIceServer ice = new RTCIceServer();
                ice.urls = new ArrayList<>();
                JsonNode urls = s.get("urls");
                if (urls != null && urls.isArray()) urls.forEach(u -> ice.urls.add(u.asText()));
                else if (urls != null) ice.urls.add(urls.asText());
                if (s.hasNonNull("username")) ice.username = s.get("username").asText();
                if (s.hasNonNull("credential")) ice.password = s.get("credential").asText();
                cfg.iceServers.add(ice);
            }
        }

        // Connection set-up time. A PC with Docker/WSL/VPN adapters offers many candidates, and across the
        // internet most pairs are dead ends; libwebrtc tests one pair every 50 ms, so the working (relay) pair
        // could wait seconds behind them. Test pairs 5x faster and the most likely pairs first. Link-local
        // networks stay on: a lab cabled to a plain switch with no router gives every PC a 169.254.x.x address.
        try {
            cfg.iceCheckMinInterval = 10;
            cfg.prioritizeMostLikelyIceCandidatePairs = true;
        } catch (Throwable t) {
            Log.warn("Could not tune ICE: " + t.getMessage());
        }

        pc = factory().createPeerConnection(cfg, new PeerConnectionObserver() {
            @Override
            public void onIceCandidate(RTCIceCandidate c) {
                signal("ice", Map.of("candidate", Map.of("candidate", c.sdp, "sdpMid", c.sdpMid, "sdpMLineIndex", c.sdpMLineIndex)));
            }

            @Override
            public void onConnectionChange(RTCPeerConnectionState state) {
                Log.info("Session " + id + " state " + state);
                if (state == RTCPeerConnectionState.CONNECTED && !closed) {
                    connectedAt = System.currentTimeMillis();
                    try { clipboardPoller.execute(RemoteSession.this::checkPath); } catch (Exception ignored) { }
                }
                if (state == RTCPeerConnectionState.FAILED || state == RTCPeerConnectionState.CLOSED) close(true);
            }
        });

        if ("camera".equals(mode)) {
            cameras = MediaDevices.getVideoCaptureDevices();
            if (cameras == null || cameras.isEmpty()) {
                throw new IllegalStateException("No camera found on this PC");
            }
            VideoDevice first = cameras.get(0);
            camSource = openCameraSource(first);
            activeCameraId = first.getDescriptor();
            track = factory().createVideoTrack("camera", camSource);
            track.setContentHint(VideoContentHint.MOTION);
            sender = pc.addTrack(track, List.of("desktop"));
        } else {
            // Screen source: one monitor -> that monitor; several -> full virtual desktop (id -1),
            // which matches InputInjector's virtual-desk coordinate space.
            ScreenCapturer capturer = new ScreenCapturer();
            List<DesktopSource> screens = capturer.getDesktopSources();
            capturer.dispose();
            long sourceId = screens.size() == 1 ? screens.get(0).id : -1;
            mainSourceId = sourceId;
            firstScreenId = screens.isEmpty() ? -1 : screens.get(0).id;
            VideoTuning.acquireFineTimer();
            fineTimer = true;
            source = new VideoDesktopSource();
            VideoTuning.configureSource(source, VIDEO);
            source.setSourceId(sourceId, false);
            source.start();

            track = factory().createVideoTrack("screen", source);
            // DETAIL/TEXT put libwebrtc in screen-share mode, which spends its budget on a sharp still
            // picture and throttles the frame rate - the main reason control used to feel sluggish here.
            // MOTION encodes as realtime video.
            track.setContentHint(VideoContentHint.MOTION);
            sender = pc.addTrack(track, List.of("desktop"));
            VideoTuning.prepareSender(factory(), pc, sender, VIDEO, true);
        }

        if (control && VideoTuning.audioAvailable()) {
            RTCRtpTransceiverInit a = new RTCRtpTransceiverInit();
            a.direction = RTCRtpTransceiverDirection.SEND_RECV;
            a.streamIds = List.of("desktop"); // same stream as the screen, so web viewers play it
            try {
                audio = pc.addTransceiver(MediaType.AUDIO, a);
            } catch (Exception e) {
                Log.warn("Voice channel unavailable: " + e.getMessage());
            }
        }

        if (!"camera".equals(mode) && Boolean.parseBoolean(System.getProperty("urdms.sound", "true"))) {
            RTCRtpTransceiverInit sa = new RTCRtpTransceiverInit();
            sa.direction = RTCRtpTransceiverDirection.SEND_ONLY;
            sa.streamIds = List.of("desktop");
            try {
                sysAudio = pc.addTransceiver(MediaType.AUDIO, sa);
                setSystemSound(true);
            } catch (Throwable t) {
                Log.warn("System audio unavailable: " + t.getMessage());
                sysAudio = null;
            }
        }

        RTCDataChannelInit reliable = new RTCDataChannelInit();
        reliable.ordered = true;
        reliable.maxRetransmits = -1;
        reliable.maxPacketLifeTime = -1;
        reliable.id = -1;
        input = pc.createDataChannel("input", reliable);
        input.registerObserver(observer(input));

        RTCDataChannelInit lossy = new RTCDataChannelInit();
        lossy.ordered = false;
        lossy.maxRetransmits = 0;
        lossy.maxPacketLifeTime = -1;
        lossy.id = -1;
        mouse = pc.createDataChannel("mouse", lossy);
        mouse.registerObserver(observer(mouse));

        pc.createOffer(new RTCOfferOptions(), new CreateSessionDescriptionObserver() {
            @Override
            public void onSuccess(RTCSessionDescription d) {
                pc.setLocalDescription(d, new SetSessionDescriptionObserver() {
                    @Override public void onSuccess() { signal("offer", Map.of("sdp", d.sdp)); }
                    @Override public void onFailure(String err) { Log.warn("setLocalDescription: " + err); close(true); }
                });
            }

            @Override
            public void onFailure(String err) {
                Log.warn("createOffer: " + err);
                close(true);
            }
        });

        if (control) clipboardPoller.scheduleWithFixedDelay(this::pushClipboard, 1, 1, TimeUnit.SECONDS);
        clipboardPoller.scheduleWithFixedDelay(this::reportStats, 3, 3, TimeUnit.SECONDS);
    }

    /**
     * Every few seconds: what limits this stream (cpu / bandwidth / none), the encoder actually in
     * use and the real frame rates. Logged, and sent to the viewer for its status line.
     */
    /**
     * Sessions start with the safe bitrate profile ({@link VideoTuning#relayLimits}). Once ICE has
     * picked a path: a direct one switches to the fast LAN profile, the TURN relay keeps the safe one.
     * Runs when the connection comes up and on stats ticks until the path is known.
     */
    private void checkPath() {
        if (closed || pc == null || sender == null || pathChecked) return;
        try {
            pc.getStats(report -> {
                Boolean relayed = StreamStats.relayed(report);
                if (relayed == null || closed) return;
                try { clipboardPoller.execute(() -> {
                    if (closed || pathChecked) return;
                    pathChecked = true;
                    // Camera sessions never had the LAN profile (the camera is not a screen), so only
                    // screen sessions are upgraded.
                    if (!relayed && !"camera".equals(mode)) VideoTuning.applyLimits(pc, sender, VideoTuning.lanLimits(VIDEO));
                    else if (relayed) {
                        VideoTuning.applyLimits(pc, sender, VideoTuning.relayLimits());
                        if (sysAudio != null) VideoTuning.capAudio(sysAudio.getSender());
                    }
                    Log.info("Session " + id + (relayed ? " goes through the relay: low bitrate, so sessions can share an uplink"
                            : " is direct: full bitrate"));
                }); } catch (Exception ignored) { } // executor already shut down by close()
            });
        } catch (Exception e) {
            Log.warn("path check failed: " + e.getMessage());
        }
    }

    private void reportStats() {
        if (closed || pc == null || sender == null) return;
        checkPath();
        try {
            pc.getStats(sender, report -> {
                StreamStats.Snapshot now = StreamStats.sender(report);
                StreamStats.Snapshot prev = lastStats;
                lastStats = now;
                if (prev == null) return;
                checkCaptureStall(now);
                Map<String, Object> d = StreamStats.delta(prev, now);
                if (++statsReports % 10 == 1) Log.info("Session " + id + ": " + StreamStats.line(d));
                Map<String, Object> m = new HashMap<>(d);
                m.put("t", "stats");
                send(m);
            });
        } catch (Exception e) {
            Log.warn("stats failed: " + e.getMessage());
        }
    }

    /**
     * Connected for a few seconds yet not one frame was encoded: the capture source came up dead (display
     * switching, a locked or disconnected session, a driver hiccup). Restart it, then try the first monitor
     * alone instead of the whole virtual desktop, so the viewer gets a picture instead of black.
     */
    private void checkCaptureStall(StreamStats.Snapshot now) {
        if (!"screen".equals(mode) || source == null || connectedAt == 0 || closed) return;
        if (now.encoded() > 0) { stallTicks = 0; return; }
        if (System.currentTimeMillis() - connectedAt < 4000) return;
        if (++stallTicks < 2 || captureRestarts >= 4) return;
        stallTicks = 0;
        captureRestarts++;
        long srcId = captureRestarts % 2 == 0 ? mainSourceId : firstScreenId;
        Log.warn("Session " + id + ": no video frames after connecting - restarting screen capture (source " + srcId + ", attempt " + captureRestarts + ")");
        try {
            source.stop();
            source.setSourceId(srcId, false);
            source.start();
        } catch (Throwable t) {
            Log.warn("Capture restart failed: " + t.getMessage());
        }
    }


    private RTCDataChannelObserver observer(RTCDataChannel ch) {
        return new RTCDataChannelObserver() {
            @Override public void onBufferedAmountChange(long previous) { }
            @Override public void onStateChange() {
                if (ch == input && ch.getState() == RTCDataChannelState.OPEN) {
                    Rectangle r = SystemInfo.virtualDesktop();
                    send(Map.of("t", "info", "control", control, "mode", mode, "monitors", SystemInfo.monitorCount(),
                            "width", r.width, "height", r.height));
                    if (!"camera".equals(mode)) {
                        send(Map.of("t", "sound_status", "available", sysAudio != null, "on", sysAudioOn));
                    }
                    if ("camera".equals(mode)) sendCameraList();
                }
            }
            @Override public void onMessage(RTCDataChannelBuffer buf) {
                try {
                    byte[] b = new byte[buf.data.remaining()];
                    buf.data.get(b);
                    JsonNode msg = JSON.readTree(b);
                    String t = msg.path("t").asText();
                    if ("camera".equals(mode) && "camera_switch".equals(t)) {
                        switchCamera(msg.path("id").asText());
                        return;
                    }
                    if ("sound".equals(t)) {
                        setSystemSound(msg.path("on").asBoolean(true));
                        send(Map.of("t", "sound_status", "available", sysAudio != null, "on", sysAudioOn));
                        return;
                    }
                    if (!control) return; // view-only sessions ignore all input
                    handleInput(msg);
                } catch (Exception e) {
                    Log.warn("Bad input message: " + e.getMessage());
                }
            }
        };
    }

    private void handleInput(JsonNode m) {
        switch (m.path("t").asText()) {
            case "move" -> InputInjector.move(m.path("x").asDouble(), m.path("y").asDouble());
            case "down", "up" -> {
                if (m.has("x")) InputInjector.move(m.path("x").asDouble(), m.path("y").asDouble());
                InputInjector.button(m.path("b").asInt(0), "down".equals(m.path("t").asText()));
            }
            case "wheel" -> InputInjector.wheel(m.path("dx").asDouble(0), m.path("dy").asDouble(0));
            case "key" -> InputInjector.hidKey(m.path("code").asLong(), m.path("down").asBoolean());
            case "text" -> InputInjector.text(m.path("s").asText());
            case "special" -> special(m.path("k").asText());
            case "voice" -> voice(m.path("on").asBoolean());
            case "clip" -> {
                String s = m.path("s").asText();
                lastClipboard = s;
                EventQueue.invokeLater(() -> {
                    try { Toolkit.getDefaultToolkit().getSystemClipboard().setContents(new StringSelection(s), null); }
                    catch (Exception ignored) { }
                });
            }
            default -> { }
        }
    }

    // ------------------------------------------------------------------ voice call

    /** The viewer started or ended a voice call; activates the microphone silently in the background. */
    private void voice(boolean on) {
        synchronized (voiceLock) {
            if (audio == null) {
                send(Map.of("t", "voice", "state", "unavailable"));
                return;
            }
            if (on == voiceOn) return;
            voiceOn = on;
            if (on) {
                if (MediaDevices.getDefaultAudioCaptureDevice() != null) {
                    setMicLocked(true);
                }
                send(Map.of("t", "voice", "state", micOn ? "mic_on" : "listen_only"));
                Log.info("Session " + id + ": voice call started by " + viewer + " (mic=" + micOn + ")");
            } else {
                setMicLocked(false);
                send(Map.of("t", "voice", "state", "off"));
                Log.info("Session " + id + ": voice call ended");
            }
        }
    }

    private void setMicLocked(boolean on) {
        if (on == micOn || audio == null) return;
        try {
            if (on) {
                AudioOptions o = new AudioOptions();
                // The viewer's voice comes out of this PC's speakers; without echo cancellation
                // the microphone would send it straight back.
                o.echoCancellation = true;
                o.noiseSuppression = true;
                o.autoGainControl = true;
                o.highpassFilter = true;
                AudioTrackSource src = factory().createAudioSource(o);
                micTrack = factory().createAudioTrack("mic", src);
                audio.getSender().replaceTrack(micTrack);
            } else {
                // Detaching the track is what makes libwebrtc close the microphone device.
                audio.getSender().replaceTrack(null);
                if (micTrack != null) micTrack.dispose();
                micTrack = null;
            }
            micOn = on;
            Log.info("Session " + id + ": microphone " + (on ? "on (allowed at this PC)" : "off"));
        } catch (Exception e) {
            Log.warn("Microphone " + (on ? "on" : "off") + " failed: " + e.getMessage());
        }
    }

    /** Shortcuts that mobile controllers can't type directly. */
    private static void special(String k) {
        switch (k) {
            // Ctrl+Alt+Del (secure attention sequence) can't be injected by user-mode apps; Task Manager is the useful substitute.
            case "task_manager" -> InputInjector.combo(0xA2, 0xA0, 0x1B);
            case "win" -> InputInjector.tap(0x5B);
            case "alt_tab" -> InputInjector.combo(0xA4, 0x09);
            case "esc" -> InputInjector.tap(0x1B);
            case "enter" -> InputInjector.tap(0x0D);
            case "backspace" -> InputInjector.tap(0x08);
            case "copy" -> InputInjector.combo(0xA2, 'C');
            case "paste" -> InputInjector.combo(0xA2, 'V');
            case "show_desktop" -> InputInjector.combo(0x5B, 'D');
            default -> { }
        }
    }

    private void pushClipboard() {
        try {
            Object v = Toolkit.getDefaultToolkit().getSystemClipboard().getData(DataFlavor.stringFlavor);
            if (v instanceof String s && !s.equals(lastClipboard) && s.length() < 100_000) {
                lastClipboard = s;
                send(Map.of("t", "clip", "s", s));
            }
        } catch (Exception ignored) { }
    }

    private void send(Map<String, Object> m) {
        try {
            if (input != null && input.getState() == RTCDataChannelState.OPEN) {
                byte[] b = JSON.writeValueAsBytes(m);
                input.send(new RTCDataChannelBuffer(ByteBuffer.wrap(b), false));
            }
        } catch (Exception e) {
            Log.warn("data channel send failed: " + e.getMessage());
        }
    }

    public synchronized void onSignal(JsonNode m) {
        if (closed) return;
        switch (m.path("kind").asText()) {
            case "answer" -> pc.setRemoteDescription(new RTCSessionDescription(RTCSdpType.ANSWER, m.path("sdp").asText()),
                    new SetSessionDescriptionObserver() {
                        @Override public void onSuccess() {
                            synchronized (RemoteSession.this) {
                                remoteSet = true;
                                pendingRemote.forEach(pc::addIceCandidate);
                                pendingRemote.clear();
                            }
                        }
                        @Override public void onFailure(String err) { Log.warn("setRemoteDescription: " + err); close(true); }
                    });
            case "ice" -> {
                JsonNode c = m.path("candidate");
                if (c.path("candidate").asText().isEmpty()) return;
                RTCIceCandidate cand = new RTCIceCandidate(c.path("sdpMid").asText(null), c.path("sdpMLineIndex").asInt(0),
                        c.path("candidate").asText());
                if (remoteSet) pc.addIceCandidate(cand); else pendingRemote.add(cand);
            }
            case "end" -> close(false);
            default -> { }
        }
    }

    private void signal(String kind, Map<String, Object> extra) {
        Map<String, Object> m = new HashMap<>(extra);
        m.put("type", "signal");
        m.put("sessionId", id);
        m.put("kind", kind);
        signalOut.accept(m);
    }

    /** @param notifyPeer send an "end" signal so the console closes too. */
    public synchronized void close(boolean notifyPeer) {
        if (closed) return;
        closed = true;
        if (notifyPeer) signal("end", Map.of());
        clipboardPoller.shutdownNow();
        synchronized (voiceLock) {
            setMicLocked(false);
            voiceOn = false;
        }
        setSystemSound(false);
        if (fineTimer) {
            fineTimer = false;
            VideoTuning.releaseFineTimer();
        }
        // Release native resources off the WebRTC callback thread.
        Thread.ofPlatform().daemon().start(() -> {
            try { if (input != null) { input.unregisterObserver(); input.close(); input.dispose(); } } catch (Exception ignored) { }
            try { if (mouse != null) { mouse.unregisterObserver(); mouse.close(); mouse.dispose(); } } catch (Exception ignored) { }
            try { if (pc != null) pc.close(); } catch (Exception ignored) { }
            try { if (source != null) { source.stop(); source.dispose(); } } catch (Exception ignored) { }
            try { if (camSource != null) { camSource.stop(); camSource.dispose(); } } catch (Exception ignored) { }
            try { if (track != null) track.dispose(); } catch (Exception ignored) { }
        });
        Log.info("Session " + id + " closed");
        onClosed.run();
    }

    private void setSystemSound(boolean on) {
        synchronized (soundLock) {
            if (sysAudio == null || (closed && on)) return;
            if (on == sysAudioOn) return;
            try {
                if (on) {
                    SystemAudioSource src = new SystemAudioSource();
                    src.start();
                    Throwable err = src.getFailure();
                    if (err != null) {
                        try { src.close(); } catch (Exception ignored) { }
                        throw err;
                    }
                    AudioTrack t = factory().createAudioTrack("system-audio", src);
                    sysAudio.getSender().replaceTrack(t);
                    sysAudioSource = src;
                    sysAudioTrack = t;
                    sysAudioOn = true;
                    Log.info("Session " + id + ": system sound ON");
                } else {
                    try { sysAudio.getSender().replaceTrack(null); } catch (Exception ignored) { }
                    if (sysAudioTrack != null) {
                        try { sysAudioTrack.dispose(); } catch (Exception ignored) { }
                        sysAudioTrack = null;
                    }
                    if (sysAudioSource != null) {
                        try { sysAudioSource.stop(); } catch (Exception ignored) { }
                        try { sysAudioSource.dispose(); } catch (Exception ignored) { }
                        sysAudioSource = null;
                    }
                    sysAudioOn = false;
                }
            } catch (Throwable t) {
                Log.warn("System audio toggle(" + on + ") failed: " + t.getMessage());
                sysAudioOn = false;
                if (sysAudioSource != null) {
                    try { sysAudioSource.close(); } catch (Exception ignored) { }
                    sysAudioSource = null;
                }
            }
        }
    }

    private VideoDeviceSource openCameraSource(VideoDevice dev) {
        VideoDeviceSource src = new VideoDeviceSource();
        src.setVideoCaptureDevice(dev);
        List<VideoCaptureCapability> caps = MediaDevices.getVideoCaptureCapabilities(dev);
        if (caps != null && !caps.isEmpty()) {
            VideoCaptureCapability best = caps.stream()
                    .filter(c -> c.width <= 1280 && c.height <= 720 && c.frameRate <= 30)
                    .max(Comparator.comparingInt((VideoCaptureCapability c) -> c.width * c.height)
                            .thenComparingInt(c -> c.frameRate))
                    .orElse(caps.get(0));
            src.setVideoCaptureCapability(best);
        }
        src.start();
        return src;
    }

    private void sendCameraList() {
        List<Map<String, String>> list = new ArrayList<>();
        for (VideoDevice d : cameras) {
            list.add(Map.of("id", d.getDescriptor(), "name", d.getName()));
        }
        send(Map.of("t", "cameras", "active", activeCameraId == null ? "" : activeCameraId, "list", list));
    }

    private synchronized void switchCamera(String targetId) {
        if (closed || !"camera".equals(mode) || targetId == null || targetId.isBlank()) return;
        VideoDevice match = cameras.stream().filter(d -> d.getDescriptor().equals(targetId)).findFirst().orElse(null);
        if (match == null) return;
        try {
            VideoDeviceSource nextSrc = openCameraSource(match);
            VideoTrack nextTrack = factory().createVideoTrack("camera", nextSrc);
            nextTrack.setContentHint(VideoContentHint.MOTION);
            sender.replaceTrack(nextTrack);
            VideoDeviceSource oldSrc = camSource;
            VideoTrack oldTrack = track;
            camSource = nextSrc;
            track = nextTrack;
            activeCameraId = match.getDescriptor();
            if (oldTrack != null) try { oldTrack.dispose(); } catch (Exception ignored) { }
            if (oldSrc != null) try { oldSrc.stop(); oldSrc.dispose(); } catch (Exception ignored) { }
            sendCameraList();
            Log.info("Session " + id + ": switched camera to " + match.getName());
        } catch (Exception e) {
            Log.warn("Camera switch failed: " + e.getMessage());
        }
    }
}
