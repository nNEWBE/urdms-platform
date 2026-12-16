package com.urdms.server.broadcast;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.urdms.server.domain.Device;
import com.urdms.server.domain.DeviceRepository;
import com.urdms.server.security.JwtService;
import com.urdms.server.security.UserPrincipal;
import com.urdms.server.service.AuditService;
import com.urdms.server.service.Tokens;
import com.urdms.server.ws.Hub;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Service;
import org.springframework.web.socket.*;
import org.springframework.web.socket.config.annotation.WebSocketConfigurer;
import org.springframework.web.socket.config.annotation.WebSocketHandlerRegistry;
import org.springframework.web.socket.handler.AbstractWebSocketHandler;
import org.springframework.web.util.UriComponentsBuilder;

import java.nio.ByteBuffer;
import java.security.SecureRandom;
import java.time.Instant;
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicLong;
import java.util.concurrent.atomic.AtomicReference;

/**
 * An admin shares their screen with every connected lab PC (or one lab).
 *
 * <p>Why a server relay of JPEG frames instead of WebRTC: one admin sending a peer-to-peer video stream to 30+ PCs
 * would need 30 uploads from the admin's 2-3 Mbps line, and through the hosted server only TURN over TCP 80 is
 * available, so every stream would be relayed anyway. Here the admin uploads each frame <em>once</em> (a few
 * frames per second, unchanged frames skipped) over the same HTTPS/WSS connection everything else uses, and the
 * server copies it to every viewer. It works the same on a LAN server and behind the VPS proxy, needs no UDP,
 * and a slow viewer only skips frames ("latest frame wins") without slowing the sender or the other viewers.
 *
 * <p>Wire format on {@code /ws/broadcast}: binary messages are frames = 16-byte header ('U','B',1,flags,
 * int seq, long captureMillis) + JPEG. Sender: {@code ?id=&key=} (key from the start call). Agents:
 * {@code ?device=<device token>&id=}. Consoles: {@code ?token=<jwt>}.
 */
@Service
public class ScreenBroadcast implements WebSocketConfigurer {
    private static final Logger log = LoggerFactory.getLogger(ScreenBroadcast.class);
    static final int HEADER = 16;
    static final int MAX_FRAME = 4 * 1024 * 1024;
    /** Without a sender connected for this long, the broadcast ends by itself (console closed, PC lost network). */
    static long senderGraceMs = 30_000;

    public record State(String id, String by, String lab, boolean lock, Instant startedAt, String key) {}

    static final class Viewer {
        final WebSocketSession ws;
        final Long deviceId;
        final String who;
        final AtomicReference<byte[]> pending = new AtomicReference<>();
        final AtomicBoolean busy = new AtomicBoolean();
        final AtomicLong sent = new AtomicLong(), dropped = new AtomicLong();
        volatile JsonNode stats;
        Viewer(WebSocketSession ws, Long deviceId, String who) { this.ws = ws; this.deviceId = deviceId; this.who = who; }
    }

    private final Hub hub;
    private final DeviceRepository devices;
    private final JwtService jwt;
    private final AuditService audit;
    private final ObjectMapper json;
    private final SecureRandom rnd = new SecureRandom();
    private final ExecutorService fanout = Executors.newVirtualThreadPerTaskExecutor();
    private final Map<String, Viewer> viewers = new ConcurrentHashMap<>();

    private volatile State cur;
    private volatile WebSocketSession sender;
    private volatile long senderSeenAt;
    private volatile byte[] lastFrame;
    private final AtomicLong framesIn = new AtomicLong(), bytesIn = new AtomicLong();
    private final ArrayDeque<long[]> recent = new ArrayDeque<>(); // {arrivalMillis, bytes} for the last 10 s

    public ScreenBroadcast(Hub hub, DeviceRepository devices, JwtService jwt, AuditService audit, ObjectMapper json) {
        this.hub = hub; this.devices = devices; this.jwt = jwt; this.audit = audit; this.json = json;
        hub.onAgentConnected(this::agentConnected);
    }

    // ------------------------------------------------------------------ control

    public State current() { return cur; }

    boolean targets(State s, Device d) {
        return s != null && (s.lab() == null || (d.lab != null && d.lab.trim().equalsIgnoreCase(s.lab())));
    }

    /** Starts a broadcast; any broadcast already running by the same admin is replaced. */
    public synchronized State start(String by, String lab, boolean lock) {
        State old = cur;
        if (old != null) {
            if (!old.by().equalsIgnoreCase(by)) throw new IllegalStateException(old.by() + " is already sharing their screen");
            stop(by, "replaced by a new broadcast");
        }
        byte[] k = new byte[24];
        rnd.nextBytes(k);
        State s = new State(Long.toString(rnd.nextLong() & Long.MAX_VALUE, 36), by,
                lab == null || lab.isBlank() ? null : lab.trim(), lock, Instant.now(),
                Base64.getUrlEncoder().withoutPadding().encodeToString(k));
        cur = s;
        lastFrame = null;
        framesIn.set(0);
        bytesIn.set(0);
        synchronized (recent) { recent.clear(); }
        senderSeenAt = System.currentTimeMillis();
        int n = 0;
        for (long id : hub.onlineIds()) {
            Device d = devices.findById(id).orElse(null);
            if (d != null && targets(s, d) && hub.sendToAgent(id, startMsg(s))) n++;
        }
        audit.log(by, "BROADCAST_START", s.lab() == null ? "all PCs" : "lab " + s.lab(),
                (lock ? "full screen, locked" : "window") + ", " + n + " PC(s) online");
        hub.broadcastTo(u -> true, statusEvent());
        log.info("Screen broadcast {} started by {} to {} ({} PCs)", s.id(), by, s.lab() == null ? "all" : s.lab(), n);
        return s;
    }

    private Map<String, Object> startMsg(State s) {
        return Map.of("type", "broadcast_start", "id", s.id(), "by", s.by(), "lock", s.lock(), "path", "/ws/broadcast");
    }

    public synchronized boolean stop(String by, String reason) {
        State s = cur;
        if (s == null) return false;
        cur = null;
        for (long id : hub.onlineIds()) hub.sendToAgent(id, Map.of("type", "broadcast_stop", "id", s.id()));
        WebSocketSession snd = sender;
        sender = null;
        if (snd != null) closeQuietly(snd, new CloseStatus(4000, "broadcast ended"));
        viewers.values().forEach(v -> closeQuietly(v.ws, new CloseStatus(4000, "broadcast ended")));
        viewers.clear();
        lastFrame = null;
        long secs = Math.max(0, Instant.now().getEpochSecond() - s.startedAt().getEpochSecond());
        audit.log(by, "BROADCAST_STOP", s.lab() == null ? "all PCs" : "lab " + s.lab(),
                "started by " + s.by() + ", " + secs + " s, " + framesIn.get() + " frames"
                        + (reason == null ? "" : ", " + reason));
        hub.broadcastTo(u -> true, statusEvent());
        log.info("Screen broadcast {} stopped by {} ({})", s.id(), by, reason);
        return true;
    }

    /** A PC that comes online (or reconnects) while a broadcast runs joins it. */
    void agentConnected(long deviceId) {
        State s = cur;
        if (s == null) return;
        devices.findById(deviceId).filter(d -> targets(s, d)).ifPresent(d -> hub.sendToAgent(deviceId, startMsg(s)));
    }

    @Scheduled(fixedDelay = 2000)
    public void tick() {
        State s = cur;
        if (s == null) return;
        WebSocketSession snd = sender;
        if ((snd == null || !snd.isOpen()) && System.currentTimeMillis() - senderSeenAt > senderGraceMs) {
            stop("system", "the sharing console disconnected");
            return;
        }
        if (snd != null && snd.isOpen()) {
            Map<String, Object> st = status(false);
            sendText(snd, Map.of("type", "stats", "viewers", st.get("viewers"), "agents", st.get("agents"),
                    "fpsIn", st.get("fpsIn"), "kbpsIn", st.get("kbpsIn")));
        }
    }

    public Map<String, Object> status(boolean detail) {
        State s = cur;
        Map<String, Object> m = new LinkedHashMap<>();
        m.put("active", s != null);
        if (s == null) return m;
        m.put("id", s.id());
        m.put("by", s.by());
        m.put("lab", s.lab());
        m.put("lock", s.lock());
        m.put("startedAt", s.startedAt().toString());
        WebSocketSession snd = sender;
        m.put("senderConnected", snd != null && snd.isOpen());
        long agents = viewers.values().stream().filter(v -> v.deviceId != null).count();
        m.put("viewers", viewers.size());
        m.put("agents", agents);
        m.put("framesIn", framesIn.get());
        long now = System.currentTimeMillis(), n = 0, bytes = 0, first = now;
        synchronized (recent) {
            while (!recent.isEmpty() && now - recent.peekFirst()[0] > 10_000) recent.pollFirst();
            for (long[] r : recent) { n++; bytes += r[1]; first = Math.min(first, r[0]); }
        }
        double span = Math.max(1.0, (now - first) / 1000.0);
        m.put("fpsIn", n < 2 ? (double) n : Math.round(n / span * 10) / 10.0);
        m.put("kbpsIn", Math.round(bytes * 8 / span / 1000));
        if (detail) {
            List<Map<String, Object>> vs = new ArrayList<>();
            for (Viewer v : viewers.values()) {
                Map<String, Object> e = new LinkedHashMap<>();
                e.put("who", v.who);
                if (v.deviceId != null) e.put("deviceId", v.deviceId);
                e.put("sent", v.sent.get());
                e.put("dropped", v.dropped.get());
                if (v.stats != null) e.put("stats", v.stats);
                vs.add(e);
            }
            m.put("viewerList", vs);
        }
        return m;
    }

    private Map<String, Object> statusEvent() {
        Map<String, Object> m = new LinkedHashMap<>(status(false));
        m.put("type", "screen_broadcast");
        return m;
    }

    // ------------------------------------------------------------------ frames

    void frame(byte[] f) {
        if (f.length < HEADER + 4 || f.length > MAX_FRAME || f[0] != 'U' || f[1] != 'B' || f[2] != 1) return;
        lastFrame = f;
        framesIn.incrementAndGet();
        bytesIn.addAndGet(f.length);
        synchronized (recent) {
            recent.addLast(new long[]{System.currentTimeMillis(), f.length});
            while (recent.size() > 600) recent.pollFirst();
        }
        for (Viewer v : viewers.values()) offer(v, f);
    }

    /** Latest frame wins: a viewer that is still receiving the previous frame skips to this one. */
    private void offer(Viewer v, byte[] f) {
        if (v.pending.getAndSet(f) != null) v.dropped.incrementAndGet();
        pump(v);
    }

    private void pump(Viewer v) {
        if (!v.busy.compareAndSet(false, true)) return;
        fanout.execute(() -> {
            try {
                byte[] f;
                while ((f = v.pending.getAndSet(null)) != null) {
                    if (!v.ws.isOpen()) break;
                    synchronized (v.ws) { v.ws.sendMessage(new BinaryMessage(ByteBuffer.wrap(f))); }
                    v.sent.incrementAndGet();
                }
            } catch (Exception e) {
                log.debug("broadcast send to {} failed: {}", v.who, e.toString());
                viewers.remove(v.ws.getId());
                closeQuietly(v.ws, CloseStatus.SESSION_NOT_RELIABLE);
            } finally {
                v.busy.set(false);
                if (v.pending.get() != null && v.ws.isOpen()) pump(v);
            }
        });
    }

    // ------------------------------------------------------------------ websocket

    @Override
    public void registerWebSocketHandlers(WebSocketHandlerRegistry r) {
        r.addHandler(new Handler(), "/ws/broadcast").setAllowedOriginPatterns("*");
    }

    private static String q(WebSocketSession s, String name) {
        return s.getUri() == null ? null : UriComponentsBuilder.fromUri(s.getUri()).build().getQueryParams().getFirst(name);
    }

    class Handler extends AbstractWebSocketHandler {
        @Override
        public void afterConnectionEstablished(WebSocketSession s) {
            State st = cur;
            if (st == null) { closeQuietly(s, new CloseStatus(4004, "no broadcast")); return; }
            String key = q(s, "key"), device = q(s, "device"), token = q(s, "token");
            if (key != null) {
                if (!java.security.MessageDigest.isEqual(key.getBytes(), st.key().getBytes()) || !st.id().equals(q(s, "id"))) {
                    closeQuietly(s, CloseStatus.POLICY_VIOLATION.withReason("bad broadcast key"));
                    return;
                }
                s.getAttributes().put("role", "sender");
                s.setBinaryMessageSizeLimit(MAX_FRAME);
                WebSocketSession old = sender;
                sender = s;
                senderSeenAt = System.currentTimeMillis();
                if (old != null && old.isOpen()) closeQuietly(old, new CloseStatus(4001, "replaced"));
                log.info("Broadcast {} sender connected", st.id());
                return;
            }
            Viewer v;
            if (device != null) {
                Device d = devices.findByTokenHash(Tokens.sha256(device)).orElse(null);
                if (d == null || !targets(st, d)) {
                    closeQuietly(s, CloseStatus.POLICY_VIOLATION.withReason("not part of this broadcast"));
                    return;
                }
                v = new Viewer(s, d.id, Hub.deviceLabel(d));
            } else {
                UserPrincipal u = jwt.verify(token);
                if (u == null) { closeQuietly(s, CloseStatus.POLICY_VIOLATION.withReason("invalid login")); return; }
                v = new Viewer(s, null, "console:" + u.username());
            }
            s.getAttributes().put("role", "viewer");
            viewers.put(s.getId(), v);
            byte[] f = lastFrame;
            if (f != null) offer(v, f); // show the current picture at once, not at the next change
        }

        @Override
        protected void handleBinaryMessage(WebSocketSession s, BinaryMessage m) {
            if (s != sender) return;
            senderSeenAt = System.currentTimeMillis();
            ByteBuffer b = m.getPayload();
            byte[] f = new byte[b.remaining()];
            b.get(f);
            frame(f);
        }

        @Override
        protected void handleTextMessage(WebSocketSession s, TextMessage m) {
            try {
                JsonNode n = json.readTree(m.getPayload());
                if (s == sender) senderSeenAt = System.currentTimeMillis();
                Viewer v = viewers.get(s.getId());
                if (v != null && "stats".equals(n.path("type").asText())) v.stats = n;
            } catch (Exception ignored) { }
        }

        @Override
        public void afterConnectionClosed(WebSocketSession s, CloseStatus status) {
            viewers.remove(s.getId());
            if (s == sender) { sender = null; senderSeenAt = System.currentTimeMillis(); }
        }
    }

    private void sendText(WebSocketSession s, Object msg) {
        try {
            synchronized (s) { if (s.isOpen()) s.sendMessage(new TextMessage(json.writeValueAsString(msg))); }
        } catch (Exception ignored) { }
    }

    private static void closeQuietly(WebSocketSession s, CloseStatus st) {
        try { s.close(st); } catch (Exception ignored) { }
    }
}
