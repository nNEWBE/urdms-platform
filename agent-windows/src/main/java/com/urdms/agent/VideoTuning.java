package com.urdms.agent;

import com.sun.jna.Library;
import com.sun.jna.Native;
import dev.onvoid.webrtc.*;
import dev.onvoid.webrtc.media.MediaType;
import dev.onvoid.webrtc.media.MediaDevices;
import dev.onvoid.webrtc.media.audio.AudioDevice;
import dev.onvoid.webrtc.media.audio.AudioDeviceModule;
import dev.onvoid.webrtc.media.audio.AudioDeviceModuleBase;
import dev.onvoid.webrtc.media.audio.HeadlessAudioDeviceModule;
import dev.onvoid.webrtc.media.video.VideoDesktopSource;
import dev.onvoid.webrtc.media.video.codec.HardwareVideoEncoderFactory;
import dev.onvoid.webrtc.media.video.codec.VideoCodecInfo;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

/**
 * Everything that decides how fast remote control feels, in one place, so the agent and
 * {@link PerfProbe} run exactly the same pipeline. Background and measurements:
 * docs/remote-performance.md.
 *
 * <p>Every knob can be overridden with a system property, e.g.
 * {@code -Durdms.video.hardware=false} or {@code -Durdms.video.maxWidth=2560}.
 */
public final class VideoTuning {
    /** RTP header extension that lets the sender tell the viewer how long it may buffer frames. */
    static final String PLAYOUT_DELAY_URI = "http://www.webrtc.org/experiments/rtp-hdrext/playout-delay";

    private VideoTuning() {}

    /**
     * @param hardware      encode on the GPU (NVENC / Media Foundation) instead of software VP8
     * @param playoutMaxMs  cap on the viewer's jitter buffer in ms; negative leaves the viewer's default
     * @param fps           frames per second sent to the viewer
     * @param captureFps    how often the desktop is polled; see {@link #fromSystem()}
     * @param startBitrate  where the bandwidth estimate starts; 0 leaves libwebrtc's default
     */
    public record Options(boolean hardware, int playoutMaxMs, int maxWidth, int maxHeight, int fps, int captureFps,
                          int minBitrate, int startBitrate, int maxBitrate) {

        public static Options fromSystem() {
            int fps = integer("urdms.video.fps", 60);
            return new Options(
                    hardwareDefault(),
                    integer("urdms.video.playoutMaxMs", 40),
                    // 1920x1200 fits both 16:9 (-> 1920x1080) and 16:10 (-> 1920x1200) screens. Larger
                    // desktops are scaled down: encoding 4 MP at 60 fps in software is a full CPU core.
                    integer("urdms.video.maxWidth", 1920),
                    integer("urdms.video.maxHeight", 1200),
                    fps,
                    // Polling at exactly the display rate misses about one refresh in six (measured:
                    // 49 of 60 fps). Polling at twice the rate catches nearly every one (56 of 60); the
                    // encoder still sends at most `fps`, and DXGI produces nothing new between refreshes.
                    integer("urdms.video.captureFps", fps * 2),
                    integer("urdms.video.minBitrate", 3_000_000),
                    // From the 3 Mbps floor the estimate needs ~15 s to reach a sharp 1080p (measured),
                    // and the picture is scaled down to 720p meanwhile. Starting at 10 Mbps suits a LAN;
                    // over a slow link the estimator backs off within a second.
                    integer("urdms.video.startBitrate", 10_000_000),
                    integer("urdms.video.maxBitrate", 16_000_000));
        }

        public Options withHardware(boolean v) { return new Options(v, playoutMaxMs, maxWidth, maxHeight, fps, captureFps, minBitrate, startBitrate, maxBitrate); }
        public Options withPlayoutMaxMs(int v) { return new Options(hardware, v, maxWidth, maxHeight, fps, captureFps, minBitrate, startBitrate, maxBitrate); }
        public Options withMaxSize(int w, int h) { return new Options(hardware, playoutMaxMs, w, h, fps, captureFps, minBitrate, startBitrate, maxBitrate); }
        public Options withCaptureFps(int v) { return new Options(hardware, playoutMaxMs, maxWidth, maxHeight, fps, v, minBitrate, startBitrate, maxBitrate); }
        public Options withStartBitrate(int v) { return new Options(hardware, playoutMaxMs, maxWidth, maxHeight, fps, captureFps, minBitrate, v, maxBitrate); }

        @Override public String toString() {
            return String.format(Locale.ROOT, "hw=%s playoutMax=%s max=%dx%d fps=%d capture=%d bitrate=%d/%d/%d kbps",
                    hardware, playoutMaxMs < 0 ? "default" : playoutMaxMs + "ms", maxWidth, maxHeight, fps, captureFps,
                    minBitrate / 1000, startBitrate / 1000, maxBitrate / 1000);
        }
    }

    /**
     * {@code urdms.video.hardware} = true (default) | false.
     *
     * <p>Measured at 1080p on an AMD Radeon laptop GPU (3 runs each, perf-probe): Media Foundation
     * H.264 sent 45-48 fps with 7 ms from receive to decoded frame on half the CPU; software VP8 sent
     * 41-43 fps with 19-20 ms. A GPU without a usable encoder falls back to software by itself.
     * Run perf-probe.cmd --hw=true and --hw=false on a lab PC to check its GPU.
     */
    private static boolean hardwareDefault() {
        return Boolean.parseBoolean(System.getProperty("urdms.video.hardware", "true").trim());
    }

    private static int integer(String key, int def) {
        try {
            String v = System.getProperty(key);
            return v == null ? def : Integer.parseInt(v.trim());
        } catch (NumberFormatException e) {
            return def;
        }
    }

    // ------------------------------------------------------------------ factory

    /** Codec names the GPU encodes on this machine (empty when hardware is off or unavailable). */
    private static volatile List<String> hardwareCodecs = List.of();

    public static List<String> hardwareCodecs() { return hardwareCodecs; }

    /**
     * Builds the factory: GPU encoders when available (each falls back to software per session if
     * the driver refuses), plus the sender-side playout-delay trial. libwebrtc never sends the
     * playout-delay extension unless this trial forces it, and without it the viewer's jitter
     * buffer is tuned for video calls and adds tens of milliseconds to every frame.
     */
    public static PeerConnectionFactory createFactory(Options o) {
        Map<String, String> trials = new HashMap<>();
        if (o.playoutMaxMs() >= 0) trials.put("WebRTC-ForceSendPlayoutDelay", "min_ms:0,max_ms:" + o.playoutMaxMs());

        if (o.hardware()) {
            try {
                HardwareVideoEncoderFactory hw = new HardwareVideoEncoderFactory();
                List<String> names = new ArrayList<>();
                for (VideoCodecInfo c : hw.getHardwareCodecs()) {
                    if (!names.contains(c.getName())) names.add(c.getName());
                }
                hardwareCodecs = List.copyOf(names);
                Log.info("GPU video encoders: " + (names.isEmpty() ? "none (software encoding)" : String.join(", ", names)));
                return PeerConnectionFactory.builder()
                        .setAudioDeviceModule(audioModule())
                        .setVideoEncoderFactory(hw)
                        .setFieldTrials(trials)
                        .build();
            } catch (Throwable t) {
                Log.warn("Hardware video encoding unavailable, using software: " + t);
            }
        }
        hardwareCodecs = List.of();
        return PeerConnectionFactory.builder()
                .setAudioDeviceModule(audioModule())
                .setFieldTrials(trials)
                .build();
    }

    private static volatile boolean realAudio;

    /** True when voice calls can use this PC's speakers and microphone. */
    public static boolean audioAvailable() { return realAudio; }

    /**
     * The PC's real speakers and microphone, for voice calls. libwebrtc only opens the speakers
     * while a call's audio is being received and the microphone only while a microphone track is
     * attached - so a session without voice never touches either. Falls back to a silent device
     * on a PC without audio hardware (or with {@code -Durdms.voice=false}).
     */
    private static AudioDeviceModuleBase audioModule() {
        if (Boolean.parseBoolean(System.getProperty("urdms.voice", "true"))) {
            try {
                AudioDeviceModule adm = new AudioDeviceModule();
                AudioDevice speaker = MediaDevices.getDefaultAudioRenderDevice();
                AudioDevice mic = MediaDevices.getDefaultAudioCaptureDevice();
                if (speaker != null) {
                    // Only *select* the devices. Nothing is initialised here: libwebrtc initialises
                    // and starts the microphone itself when a microphone track is attached (which
                    // happens only after "Allow"), and stops it when the track is detached.
                    adm.setPlayoutDevice(speaker);
                    if (mic != null) adm.setRecordingDevice(mic);
                    realAudio = true;
                    Log.info("Voice: speaker \"" + speaker.getName() + "\", microphone "
                            + (mic == null ? "none" : "\"" + mic.getName() + "\""));
                    return adm;
                }
                Log.info("Voice unavailable: no speakers on this PC");
                adm.dispose();
            } catch (Throwable t) {
                Log.warn("Voice unavailable: " + t);
            }
        }
        realAudio = false;
        return new HeadlessAudioDeviceModule();
    }

    // ------------------------------------------------------------------ source and sender

    public static void configureSource(VideoDesktopSource source, Options o) {
        source.setFrameRate(Math.min(o.captureFps(), VideoDesktopSource.MAX_FRAME_RATE));
        source.setMaxFrameSize(o.maxWidth(), o.maxHeight());
    }

    /** Bandwidth-estimate floor, start point and cap, in bits per second. */
    record Limits(int min, int start, int max) {}

    /** The fast profile, for a direct (LAN or hole-punched) connection. */
    static Limits lanLimits(Options o) { return new Limits(o.minBitrate(), o.startBitrate(), o.maxBitrate()); }

    /**
     * The safe profile: every session starts with it and keeps it while it runs through the TURN
     * relay. The relay is TCP port 80 on the server, so loss turns into delay instead of drops, and
     * the LAN profile's 3 Mbps floor kept the bandwidth estimator from backing off. A few sessions
     * sharing one site's upload then saturated it and all of them timed out (measured on a 2.7 Mbps
     * uplink: 2 sessions survived, 4 did not). Starting at 10 Mbps was just as harmful: before the
     * path is known, one second at that rate queues megabytes in the TCP buffers, i.e. seconds of lag.
     */
    static Limits relayLimits() {
        return new Limits(integer("urdms.video.relayMinBitrate", 100_000),
                integer("urdms.video.relayStartBitrate", 500_000),
                integer("urdms.video.relayMaxBitrate", 1_200_000));
    }

    /** Applies bitrate limits to a live connection (bandwidth estimate and the encoder). */
    static void applyLimits(RTCPeerConnection pc, RTCRtpSender sender, Limits l) {
        try {
            pc.setBitrate(l.min(), l.start(), l.max());
        } catch (Throwable e) {
            Log.warn("Could not set the bitrate: " + e.getMessage());
        }
        try {
            RTCRtpSendParameters p = sender.getParameters();
            for (RTCRtpEncodingParameters e : p.encodings) {
                e.maxBitrate = l.max();
                // Without a floor the bandwidth estimator starts low and takes seconds to ramp up.
                e.minBitrate = l.min();
            }
            sender.setParameters(p);
        } catch (Exception e) {
            Log.warn("Could not set encoder limits: " + e.getMessage());
        }
    }

    /**
     * Caps an audio sender (the PC's system sound) on the relay. Audio is not throttled by the
     * video bandwidth estimate, and with 8 relayed sessions on a 2.7 Mbps uplink the system sound
     * alone kept the link queued (round trips of 7-17 s); without it all 8 stayed at ~100 ms.
     */
    static void capAudio(RTCRtpSender audio) {
        try {
            RTCRtpSendParameters p = audio.getParameters();
            for (RTCRtpEncodingParameters e : p.encodings) e.maxBitrate = integer("urdms.audio.relayMaxBitrate", 24_000);
            audio.setParameters(p);
        } catch (Exception e) {
            Log.warn("Could not cap the system sound bitrate: " + e.getMessage());
        }
    }

    /** Same as {@link #prepareSender(PeerConnectionFactory, RTCPeerConnection, RTCRtpSender, Options, boolean)} with the LAN profile. */
    public static void prepareSender(PeerConnectionFactory factory, RTCPeerConnection pc, RTCRtpSender sender, Options o) {
        prepareSender(factory, pc, sender, o, false);
    }

    /**
     * Codec order, header extensions, encoder limits and the starting bandwidth estimate for the
     * screen track. Call after addTrack and before createOffer.
     *
     * @param startSafe start with {@link #relayLimits()}; the caller switches to {@link #lanLimits}
     *                  once the connection turns out to be direct
     */
    public static void prepareSender(PeerConnectionFactory factory, RTCPeerConnection pc, RTCRtpSender sender, Options o,
                                     boolean startSafe) {
        Limits limits = startSafe ? relayLimits() : lanLimits(o);
        if (startSafe || o.startBitrate() > 0) {
            try {
                pc.setBitrate(limits.min(), limits.start(), limits.max());
            } catch (Throwable e) {
                Log.warn("Could not set the start bitrate: " + e.getMessage());
            }
        }
        RTCRtpTransceiver t = transceiverOf(pc, sender);
        if (t != null) {
            try {
                t.setCodecPreferences(codecOrder(factory));
            } catch (Throwable e) {
                Log.warn("Could not set codec preferences: " + e.getMessage());
            }
            if (o.playoutMaxMs() >= 0) {
                try {
                    List<RTCRtpHeaderExtensionCapability> exts = new ArrayList<>();
                    for (RTCRtpHeaderExtensionCapability e : t.getHeaderExtensionsToNegotiate()) {
                        exts.add(PLAYOUT_DELAY_URI.equals(e.getUri()) ? e.withDirection(RTCRtpTransceiverDirection.SEND_RECV) : e);
                    }
                    t.setHeaderExtensionsToNegotiate(exts);
                } catch (Throwable e) {
                    Log.warn("Could not negotiate playout delay: " + e.getMessage());
                }
            }
        }

        try {
            RTCRtpSendParameters p = sender.getParameters();
            // Remote control is judged on smoothness, so when the link or the CPU cannot keep up,
            // scale the picture down rather than drop to a slideshow.
            p.degradationPreference = RTCDegradationPreference.MAINTAIN_FRAMERATE;
            for (RTCRtpEncodingParameters e : p.encodings) {
                e.maxBitrate = limits.max();
                e.minBitrate = limits.min();
                e.maxFramerate = (double) o.fps();
                e.networkPriority = RTCPriorityType.HIGH;
            }
            sender.setParameters(p);
        } catch (Exception e) {
            Log.warn("Could not set encoder parameters: " + e.getMessage());
        }
    }

    private static RTCRtpTransceiver transceiverOf(RTCPeerConnection pc, RTCRtpSender sender) {
        String id = sender.getId();
        for (RTCRtpTransceiver t : pc.getTransceivers()) {
            RTCRtpSender s = t.getSender();
            if (s != null && id.equals(s.getId())) return t;
        }
        return null;
    }

    /**
     * H.264 first when the GPU encodes it - near-zero CPU, and every viewer decodes it in hardware.
     * Otherwise VP8 first: in software it keeps small text sharper than OpenH264 at the same bitrate.
     * The other codecs stay in the list, so a viewer that lacks the first choice still connects.
     */
    static List<RTCRtpCodecCapability> codecOrder(PeerConnectionFactory factory) {
        String first = hardwareCodecs.contains("H264") ? "H264" : "VP8";
        List<RTCRtpCodecCapability> preferred = new ArrayList<>();
        List<RTCRtpCodecCapability> rest = new ArrayList<>();
        for (RTCRtpCodecCapability c : factory.getRtpSenderCapabilities(MediaType.VIDEO).getCodecs()) {
            (first.equalsIgnoreCase(c.getName()) ? preferred : rest).add(c);
        }
        if ("H264".equals(first)) {
            // Constrained Baseline + packetization mode 1 is what the GPU encoders produce and what
            // browsers and Android decode in hardware.
            preferred.sort((a, b) -> Integer.compare(h264Rank(a), h264Rank(b)));
        }
        preferred.addAll(rest);
        return preferred;
    }

    private static int h264Rank(RTCRtpCodecCapability c) {
        Map<String, String> f = c.getSDPFmtp();
        int rank = 0;
        if (f == null || !"1".equals(f.get("packetization-mode"))) rank += 2;
        String profile = f == null ? null : f.get("profile-level-id");
        if (profile == null || !profile.toLowerCase(Locale.ROOT).startsWith("42e0")) rank += 1;
        return rank;
    }

    /** Human-readable codec name from an RTP payload type's mime type, e.g. "video/H264" -> "H264". */
    static String shortCodec(String mime) {
        if (mime == null) return "?";
        int i = mime.indexOf('/');
        return i < 0 ? mime : mime.substring(i + 1);
    }

    // ------------------------------------------------------------------ Windows timer resolution

    private interface WinMM extends Library {
        int timeBeginPeriod(int ms);
        int timeEndPeriod(int ms);
    }

    private static WinMM winmm;
    private static int timerUsers;

    /**
     * Windows wakes sleeping threads every 15.6 ms by default, so a 60 fps (16.7 ms) capture timer
     * fires every other tick and lands near 30 fps. Raising the resolution to 1 ms while a session
     * is open lets the capturer actually keep its schedule. Counted, so overlapping sessions work.
     */
    public static synchronized void acquireFineTimer() {
        try {
            if (timerUsers++ == 0) {
                if (winmm == null) winmm = Native.load("winmm", WinMM.class);
                winmm.timeBeginPeriod(1);
            }
        } catch (Throwable t) {
            Log.warn("timeBeginPeriod failed: " + t.getMessage());
        }
    }

    public static synchronized void releaseFineTimer() {
        try {
            if (timerUsers > 0 && --timerUsers == 0 && winmm != null) winmm.timeEndPeriod(1);
        } catch (Throwable t) {
            Log.warn("timeEndPeriod failed: " + t.getMessage());
        }
    }
}
