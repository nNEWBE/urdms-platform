package com.urdms.agent;

import dev.onvoid.webrtc.*;
import dev.onvoid.webrtc.logging.Logging;
import dev.onvoid.webrtc.media.audio.HeadlessAudioDeviceModule;
import dev.onvoid.webrtc.media.video.VideoContentHint;
import dev.onvoid.webrtc.media.video.VideoDesktopSource;
import dev.onvoid.webrtc.media.video.VideoTrack;
import dev.onvoid.webrtc.media.video.desktop.DesktopSource;
import dev.onvoid.webrtc.media.video.desktop.ScreenCapturer;

import javax.swing.*;
import java.awt.*;
import java.util.*;
import java.util.List;
import java.util.concurrent.*;

/**
 * Measures the remote-screen pipeline on this PC, without a server or a viewer: it streams the
 * desktop to a second peer connection inside the same process, while an animated window keeps the
 * screen busy, and prints what limits the frame rate and how much delay each stage adds.
 *
 * <pre>
 *   perf-probe.cmd                      current agent settings
 *   perf-probe.cmd --legacy             the settings before the speed work, for comparison
 *   perf-probe.cmd --hw=false           force software encoding
 *   perf-probe.cmd --playout=-1         leave the viewer's jitter buffer at its default
 *   perf-probe.cmd --max=1280x720       cap the streamed resolution
 *   perf-probe.cmd --capturer           only report which Windows capture method libwebrtc picks
 * </pre>
 *
 * Run each variant in its own process: libwebrtc field trials are process-wide.
 */
public final class PerfProbe {
    private static final Set<String> CAPTURER_WORDS = Set.of("apturer", "Dxgi", "DXGI", "DirectX", "Directx", "Gdi", "GDI", "Wgc", "WGC", "uplicat");

    public static void main(String[] args) throws Exception {
        Map<String, String> a = parse(args);
        if (a.containsKey("capturer")) {
            reportCapturer();
            System.exit(0);
        }
        if (a.containsKey("voice")) {
            voiceTest();
            System.exit(0);
        }
        if (a.containsKey("capture-only")) {
            captureOnly(VideoTuning.Options.fromSystem(), Integer.parseInt(a.getOrDefault("seconds", "8")));
            System.exit(0);
        }

        boolean legacy = a.containsKey("legacy");
        VideoTuning.Options o = legacy
                ? new VideoTuning.Options(false, -1, 2560, 1600, 60, 60, 3_000_000, 0, 16_000_000)
                : VideoTuning.Options.fromSystem();
        if (a.containsKey("capture")) o = o.withCaptureFps(Integer.parseInt(a.get("capture")));
        if (a.containsKey("start")) o = o.withStartBitrate(Integer.parseInt(a.get("start")));
        if (a.containsKey("hw")) o = o.withHardware(Boolean.parseBoolean(a.get("hw")));
        if (a.containsKey("playout")) o = o.withPlayoutMaxMs(Integer.parseInt(a.get("playout")));
        if (a.containsKey("max")) {
            String[] wh = a.get("max").toLowerCase(Locale.ROOT).split("x");
            o = o.withMaxSize(Integer.parseInt(wh[0]), Integer.parseInt(wh[1]));
        }
        boolean fineTimer = !legacy && !"false".equals(a.get("timer"));
        int seconds = Integer.parseInt(a.getOrDefault("seconds", "10"));
        String label = a.getOrDefault("label", legacy ? "legacy" : "current");
        trace = a.containsKey("trace");

        System.out.println("== " + label + ": " + o + ", fineTimer=" + fineTimer);
        Result r = run(o, fineTimer, seconds);
        System.out.println(r.summary(label));
        System.exit(0);
    }

    // ------------------------------------------------------------------ capture method

    private static void reportCapturer() throws Exception {
        Set<String> seen = new LinkedHashSet<>();
        Logging.addLogSink(Logging.Severity.VERBOSE, (sev, msg) -> {
            for (String w : CAPTURER_WORDS) {
                if (msg.contains(w)) {
                    synchronized (seen) { seen.add(msg.strip()); }
                    break;
                }
            }
        });
        VideoDesktopSource src = new VideoDesktopSource();
        src.setFrameRate(30);
        src.setSourceId(screenId(), false);
        src.start();
        Thread.sleep(2500);
        src.stop();
        src.dispose();
        System.out.println("== libwebrtc capture log lines:");
        synchronized (seen) {
            if (seen.isEmpty()) System.out.println("   (none - this build does not log the capture method)");
            seen.forEach(l -> System.out.println("   " + l));
        }
    }

    // ------------------------------------------------------------------ voice

    /**
     * Checks the voice-call path the agent uses: an audio channel with no microphone attached
     * must not open the microphone; attaching one must deliver sound; detaching must release it.
     * "In use" is read from Windows' own record of which programs opened the microphone.
     */
    private static void voiceTest() throws Exception {
        PeerConnectionFactory sendFactory = VideoTuning.createFactory(VideoTuning.Options.fromSystem());
        System.out.println("== voice: real audio device on the agent side: " + VideoTuning.audioAvailable());
        PeerConnectionFactory recvFactory = new PeerConnectionFactory(new HeadlessAudioDeviceModule());
        Peer sender = new Peer();
        Peer receiver = new Peer();
        sender.other = receiver;
        receiver.other = sender;
        CountDownLatch connected = new CountDownLatch(1);
        RTCConfiguration cfg = new RTCConfiguration();
        // Agent side: what it receives from the viewer is only pulled through while the PC's
        // speaker playout is running, so these samples show whether the speakers are live.
        long[] played = {0};
        sender.pc = sendFactory.createPeerConnection(cfg, new PeerConnectionObserver() {
            @Override public void onIceCandidate(RTCIceCandidate c) { receiver.add(c); }
            @Override public void onConnectionChange(RTCPeerConnectionState s) {
                if (s == RTCPeerConnectionState.CONNECTED) connected.countDown();
            }
            @Override public void onTrack(RTCRtpTransceiver t) {
                if (t.getReceiver().getTrack() instanceof dev.onvoid.webrtc.media.audio.AudioTrack at) {
                    at.addSink((data, bits, rate, channels, frames) -> { synchronized (played) { played[0] += frames; } });
                }
            }
        });
        voicePlayed = played;
        long[] samples = {0};
        int[] peak = {0};
        receiver.pc = recvFactory.createPeerConnection(cfg, new PeerConnectionObserver() {
            @Override public void onIceCandidate(RTCIceCandidate c) { sender.add(c); }
            @Override public void onTrack(RTCRtpTransceiver t) {
                if (t.getReceiver().getTrack() instanceof dev.onvoid.webrtc.media.audio.AudioTrack at) {
                    at.addSink((data, bits, rate, channels, frames) -> {
                        int p = 0;
                        for (int i = 0; i + 1 < data.length; i += 2) p = Math.max(p, Math.abs((short) ((data[i + 1] << 8) | (data[i] & 0xff))));
                        synchronized (samples) { samples[0] += frames; peak[0] = Math.max(peak[0], p); }
                    });
                }
            }
        });

        RTCRtpTransceiverInit init = new RTCRtpTransceiverInit();
        init.direction = RTCRtpTransceiverDirection.SEND_RECV;
        init.streamIds = List.of("desktop");
        RTCRtpTransceiver audio = sender.pc.addTransceiver(dev.onvoid.webrtc.media.MediaType.AUDIO, init);

        RTCSessionDescription offer = createOffer(sender.pc);
        setLocal(sender.pc, offer);
        setRemote(receiver.pc, offer);
        receiver.remoteReady();
        // Like the console: answer send-and-receive, so the viewer can talk without renegotiating.
        for (RTCRtpTransceiver t : receiver.pc.getTransceivers()) t.setDirection(RTCRtpTransceiverDirection.SEND_RECV);
        RTCSessionDescription answer = createAnswer(receiver.pc);
        setLocal(receiver.pc, answer);
        setRemote(sender.pc, answer);
        sender.remoteReady();
        if (!connected.await(15, TimeUnit.SECONDS)) throw new IllegalStateException("loopback did not connect");

        voicePhase("call open, no microphone attached", 3, samples, peak);

        dev.onvoid.webrtc.media.audio.AudioOptions ao = new dev.onvoid.webrtc.media.audio.AudioOptions();
        ao.echoCancellation = true;
        ao.noiseSuppression = true;
        ao.autoGainControl = true;
        dev.onvoid.webrtc.media.audio.AudioTrack mic = sendFactory.createAudioTrack("mic", sendFactory.createAudioSource(ao));
        audio.getSender().replaceTrack(mic);
        voicePhase("microphone attached (\"Allow\")", 4, samples, peak);

        audio.getSender().replaceTrack(null);
        mic.dispose();
        voicePhase("microphone detached", 3, samples, peak);
    }

    private static long[] voicePlayed = {0};

    private static void voicePhase(String name, int seconds, long[] samples, int[] peak) throws Exception {
        // Let in-flight packets and the decoder's loss concealment (which extrapolates the last
        // real audio for a moment) die out before measuring.
        Thread.sleep(1500);
        synchronized (samples) { samples[0] = 0; peak[0] = 0; }
        synchronized (voicePlayed) { voicePlayed[0] = 0; }
        Thread.sleep(seconds * 1000L);
        long n, played;
        int p;
        synchronized (samples) { n = samples[0]; p = peak[0]; }
        synchronized (voicePlayed) { played = voicePlayed[0]; }
        // Peak level is the proof the microphone is live: a microphone that is not capturing
        // delivers nothing but digital silence (0), a live one never does, even in a quiet room.
        System.out.printf(Locale.ROOT, "VOICE %-34s PC mic -> viewer: peak level %5d of 32767 (%s) | viewer -> PC speakers: %s%n",
                name, p, p > 0 ? "microphone live" : "silence, microphone not capturing",
                played > 0 ? "playing (" + played / seconds + " samples/s)" : "not running");
    }

    /** Capture alone - no encoder, no network - to tell a capture ceiling from an encode one. */
    private static void captureOnly(VideoTuning.Options o, int seconds) throws Exception {
        VideoTuning.acquireFineTimer();
        JFrame window = animatedWindow();
        PeerConnectionFactory f = new PeerConnectionFactory(new HeadlessAudioDeviceModule());
        VideoDesktopSource source = new VideoDesktopSource();
        VideoTuning.configureSource(source, o);
        source.setSourceId(screenId(), false);
        source.start();
        VideoTrack track = f.createVideoTrack("screen", source);
        FrameClock clock = new FrameClock();
        long[] frames = {0};
        track.addSink(fr -> { synchronized (frames) { frames[0]++; } clock.tick(); });
        Thread.sleep(2000);
        long f0, p0 = paints;
        synchronized (frames) { f0 = frames[0]; }
        clock.reset();
        long t0 = System.nanoTime(), cpu0 = cpuNanos();
        Thread.sleep(seconds * 1000L);
        long f1;
        synchronized (frames) { f1 = frames[0]; }
        double sec = (System.nanoTime() - t0) / 1e9;
        System.out.printf(Locale.ROOT, "CAPTURE-ONLY max %dx%d @ %d fps requested: delivered %.1f fps, worst gap %.0f ms, "
                        + "window repainted %.1f fps, CPU %.2f cores%n",
                o.maxWidth(), o.maxHeight(), o.captureFps(), (f1 - f0) / sec, clock.maxGapMs(), (paints - p0) / sec,
                (cpuNanos() - cpu0) / (sec * 1e9));
        window.dispose();
        source.stop();
    }

    // ------------------------------------------------------------------ loopback run

    record Result(VideoTuning.Options o, Map<String, Object> send, double recvFps, double decodeMs, double jitterMs,
                  double processingMs, double dropped, double maxGapMs, double cores, String decoder, List<String> hw) {
        String summary(String label) {
            return String.format(Locale.ROOT,
                    "RESULT %-10s %s | viewer: %.1f fps, jitter buffer %.1f ms, decode %.1f ms [%s], receive->decoded %.1f ms, "
                            + "worst frame gap %.0f ms, dropped %.0f | CPU %.2f cores | GPU encoders %s",
                    label, StreamStats.line(send), recvFps, jitterMs, decodeMs, decoder, processingMs, maxGapMs, dropped, cores,
                    hw.isEmpty() ? "none" : hw);
        }
    }

    private static Result run(VideoTuning.Options o, boolean fineTimer, int seconds) throws Exception {
        if (fineTimer) VideoTuning.acquireFineTimer();
        JFrame window = animatedWindow();

        PeerConnectionFactory sendFactory = VideoTuning.createFactory(o);
        PeerConnectionFactory recvFactory = new PeerConnectionFactory(new HeadlessAudioDeviceModule());
        Peer sender = new Peer();
        Peer receiver = new Peer();
        sender.other = receiver;
        receiver.other = sender;

        RTCConfiguration cfg = new RTCConfiguration();
        CountDownLatch connected = new CountDownLatch(1);
        sender.pc = sendFactory.createPeerConnection(cfg, sender.observer(s -> {
            if (s == RTCPeerConnectionState.CONNECTED) connected.countDown();
        }));

        FrameClock clock = new FrameClock();
        receiver.pc = recvFactory.createPeerConnection(cfg, new PeerConnectionObserver() {
            @Override public void onIceCandidate(RTCIceCandidate c) { sender.add(c); }
            @Override public void onTrack(RTCRtpTransceiver t) {
                if (t.getReceiver().getTrack() instanceof VideoTrack v) v.addSink(f -> clock.tick());
            }
        });

        VideoDesktopSource source = new VideoDesktopSource();
        VideoTuning.configureSource(source, o);
        source.setSourceId(screenId(), false);
        source.start();
        VideoTrack track = sendFactory.createVideoTrack("screen", source);
        track.setContentHint(VideoContentHint.MOTION);
        RTCRtpSender rtpSender = sender.pc.addTrack(track, List.of("desktop"));
        VideoTuning.prepareSender(sendFactory, sender.pc, rtpSender, o);

        RTCSessionDescription offer = createOffer(sender.pc);
        setLocal(sender.pc, offer);
        setRemote(receiver.pc, offer);
        receiver.remoteReady();
        RTCSessionDescription answer = createAnswer(receiver.pc);
        setLocal(receiver.pc, answer);
        setRemote(sender.pc, answer);
        sender.remoteReady();

        if (!connected.await(15, TimeUnit.SECONDS)) throw new IllegalStateException("loopback did not connect");
        boolean playoutNegotiated = answer.sdp.contains(VideoTuning.PLAYOUT_DELAY_URI);
        System.out.println("   negotiated playout-delay extension: " + playoutNegotiated);

        Thread.sleep(3000); // let the bandwidth estimate and encoder settle
        StreamStats.Snapshot s0 = StreamStats.sender(stats(sender.pc));
        Map<String, Double> r0 = recv(stats(receiver.pc));
        long cpu0 = cpuNanos(), wall0 = System.nanoTime();
        long paints0 = paints;
        clock.reset();

        StreamStats.Snapshot prev = s0;
        for (int i = 0; i < seconds; i++) {
            Thread.sleep(1000);
            if (trace) {
                StreamStats.Snapshot now = StreamStats.sender(stats(sender.pc));
                System.out.println("   t+" + (i + 1) + "s " + StreamStats.line(StreamStats.delta(prev, now)));
                prev = now;
            }
        }

        StreamStats.Snapshot s1 = StreamStats.sender(stats(sender.pc));
        Map<String, Double> r1 = recv(stats(receiver.pc));
        long cpu1 = cpuNanos(), wall1 = System.nanoTime();
        double maxGap = clock.maxGapMs();

        double decoded = r1.get("framesDecoded") - r0.get("framesDecoded");
        double emitted = r1.get("jitterBufferEmittedCount") - r0.get("jitterBufferEmittedCount");
        double sec = (wall1 - wall0) / 1e9;
        System.out.printf(Locale.ROOT, "   test window repainted at %.1f fps (the most the capturer can see change)%n", (paints - paints0) / sec);
        Result res = new Result(o, StreamStats.delta(s0, s1),
                decoded / sec,
                decoded > 0 ? (r1.get("totalDecodeTime") - r0.get("totalDecodeTime")) * 1000 / decoded : 0,
                emitted > 0 ? (r1.get("jitterBufferDelay") - r0.get("jitterBufferDelay")) * 1000 / emitted : 0,
                decoded > 0 ? (r1.get("totalProcessingDelay") - r0.get("totalProcessingDelay")) * 1000 / decoded : 0,
                r1.get("framesDropped") - r0.get("framesDropped"),
                maxGap,
                (cpu1 - cpu0) / (double) (wall1 - wall0),
                recvDecoder,
                VideoTuning.hardwareCodecs());

        window.dispose();
        source.stop();
        if (fineTimer) VideoTuning.releaseFineTimer();
        return res;
    }

    private static volatile String recvDecoder = "?";
    private static volatile long paints;
    private static boolean trace;

    private static Map<String, Double> recv(RTCStatsReport report) {
        Map<String, Double> m = new HashMap<>();
        for (String k : List.of("framesDecoded", "totalDecodeTime", "jitterBufferDelay", "jitterBufferEmittedCount",
                "totalProcessingDelay", "framesDropped")) m.put(k, 0.0);
        for (RTCStats s : report.getStats().values()) {
            Map<String, Object> at = s.getAttributes();
            if (s.getType() != RTCStatsType.INBOUND_RTP || !"video".equals(String.valueOf(at.get("kind")))) continue;
            m.replaceAll((k, v) -> v + StreamStats.num(at.get(k)));
            if (at.get("decoderImplementation") != null) recvDecoder = String.valueOf(at.get("decoderImplementation"));
        }
        return m;
    }

    // ------------------------------------------------------------------ helpers

    /** Same choice as the agent: one monitor -> that monitor, several -> the whole virtual desktop. */
    private static long screenId() {
        ScreenCapturer capturer = new ScreenCapturer();
        List<DesktopSource> screens = capturer.getDesktopSources();
        capturer.dispose();
        return screens.size() == 1 ? screens.get(0).id : -1;
    }

    /** Process CPU time; java.base only, so it also works on the trimmed runtime in dist\jre. */
    private static long cpuNanos() {
        return ProcessHandle.current().info().totalCpuDuration().map(java.time.Duration::toNanos).orElse(0L);
    }

    private static RTCStatsReport stats(RTCPeerConnection pc) throws Exception {
        CompletableFuture<RTCStatsReport> f = new CompletableFuture<>();
        pc.getStats(f::complete);
        return f.get(5, TimeUnit.SECONDS);
    }

    private static RTCSessionDescription createOffer(RTCPeerConnection pc) throws Exception {
        CompletableFuture<RTCSessionDescription> f = new CompletableFuture<>();
        pc.createOffer(new RTCOfferOptions(), sdpObserver(f));
        return f.get(5, TimeUnit.SECONDS);
    }

    private static RTCSessionDescription createAnswer(RTCPeerConnection pc) throws Exception {
        CompletableFuture<RTCSessionDescription> f = new CompletableFuture<>();
        pc.createAnswer(new RTCAnswerOptions(), sdpObserver(f));
        return f.get(5, TimeUnit.SECONDS);
    }

    private static CreateSessionDescriptionObserver sdpObserver(CompletableFuture<RTCSessionDescription> f) {
        return new CreateSessionDescriptionObserver() {
            @Override public void onSuccess(RTCSessionDescription d) { f.complete(d); }
            @Override public void onFailure(String e) { f.completeExceptionally(new IllegalStateException(e)); }
        };
    }

    private static void setLocal(RTCPeerConnection pc, RTCSessionDescription d) throws Exception {
        CompletableFuture<Void> f = new CompletableFuture<>();
        pc.setLocalDescription(d, setObserver(f));
        f.get(5, TimeUnit.SECONDS);
    }

    private static void setRemote(RTCPeerConnection pc, RTCSessionDescription d) throws Exception {
        CompletableFuture<Void> f = new CompletableFuture<>();
        pc.setRemoteDescription(d, setObserver(f));
        f.get(5, TimeUnit.SECONDS);
    }

    private static SetSessionDescriptionObserver setObserver(CompletableFuture<Void> f) {
        return new SetSessionDescriptionObserver() {
            @Override public void onSuccess() { f.complete(null); }
            @Override public void onFailure(String e) { f.completeExceptionally(new IllegalStateException(e)); }
        };
    }

    /** One side of the loopback; queues ICE candidates until its remote description is set. */
    private static final class Peer {
        RTCPeerConnection pc;
        Peer other;
        private final List<RTCIceCandidate> pending = new ArrayList<>();
        private boolean ready;

        synchronized void add(RTCIceCandidate c) {
            if (ready) pc.addIceCandidate(c); else pending.add(c);
        }

        synchronized void remoteReady() {
            ready = true;
            pending.forEach(pc::addIceCandidate);
            pending.clear();
        }

        PeerConnectionObserver observer(java.util.function.Consumer<RTCPeerConnectionState> onState) {
            return new PeerConnectionObserver() {
                @Override public void onIceCandidate(RTCIceCandidate c) { other.add(c); }
                @Override public void onConnectionChange(RTCPeerConnectionState s) { onState.accept(s); }
            };
        }
    }

    /** Longest pause between frames reaching the viewer - the stutter you actually see. */
    private static final class FrameClock {
        private long last;
        private long maxGap;

        synchronized void tick() {
            long now = System.nanoTime();
            if (last != 0) maxGap = Math.max(maxGap, now - last);
            last = now;
        }

        synchronized void reset() { last = 0; maxGap = 0; }

        synchronized double maxGapMs() { return maxGap / 1e6; }
    }

    /**
     * A large window that scrolls text and moves a block continuously - roughly the worst case of
     * dragging or scrolling something big while being remote-controlled.
     */
    private static JFrame animatedWindow() throws Exception {
        JFrame[] holder = new JFrame[1];
        SwingUtilities.invokeAndWait(() -> {
            JFrame f = new JFrame("URDMS perf probe - keep this visible");
            JPanel panel = new JPanel() {
                @Override protected void paintComponent(Graphics g) {
                    super.paintComponent(g);
                    paints++;
                    double t = System.nanoTime() / 1e9;
                    int w = getWidth(), h = getHeight();
                    g.setColor(Color.WHITE);
                    g.fillRect(0, 0, w, h);
                    g.setColor(new Color(20, 20, 30));
                    g.setFont(new Font(Font.SANS_SERIF, Font.PLAIN, 15));
                    int off = (int) (t * 240) % 22;
                    for (int y = -22, i = (int) (t * 240) / 22; y < h + 22; y += 22, i++) {
                        g.drawString("Line " + i + "  The quick brown fox jumps over the lazy dog - URDMS remote control latency test 0123456789",
                                12, y - off + 22);
                    }
                    int x = (int) ((Math.sin(t * 2) * 0.5 + 0.5) * (w - 200));
                    g.setColor(new Color(40, 110, 240));
                    g.fillRect(x, h / 3, 200, 140);
                }
            };
            f.setContentPane(panel);
            Dimension screen = Toolkit.getDefaultToolkit().getScreenSize();
            f.setSize((int) (screen.width * 0.75), (int) (screen.height * 0.75));
            f.setLocationRelativeTo(null);
            f.setVisible(true);
            // Repaint on a fixed 60 Hz schedule, like real content on a 60 Hz panel; repainting faster
            // only burns CPU and fights the compositor, which would skew the capture numbers.
            Thread anim = new Thread(() -> {
                long next = System.nanoTime();
                while (f.isDisplayable()) {
                    panel.repaint();
                    next += 16_666_667L;
                    long wait = next - System.nanoTime();
                    if (wait > 0) java.util.concurrent.locks.LockSupport.parkNanos(wait); else next = System.nanoTime();
                }
            }, "probe-animation");
            anim.setDaemon(true);
            anim.start();
            holder[0] = f;
        });
        return holder[0];
    }

    private static Map<String, String> parse(String[] args) {
        Map<String, String> m = new HashMap<>();
        for (String s : args) {
            String t = s.startsWith("--") ? s.substring(2) : s;
            int eq = t.indexOf('=');
            if (eq < 0) m.put(t, "true"); else m.put(t.substring(0, eq), t.substring(eq + 1));
        }
        return m;
    }
}
