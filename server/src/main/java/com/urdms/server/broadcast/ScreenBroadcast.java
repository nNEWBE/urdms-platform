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

    /**
     * One running broadcast. {@code deviceIds} non-null = exactly these PCs (picked by hand, lab ignored);
     * {@code exclude} = PCs never shown it (the sharing admin's own PC, so it does not mirror itself).
     */
    public record State(String id, String by, String lab, boolean lock, Instant startedAt, String key,
                        Set<Long> deviceIds, Set<Long> exclude) {}

    /** A PC that was told to open its viewer but has no viewer socket after this long is shown as failed. */
    static long joinTimeoutMs = 20_000;
    /** Close code an agent uses when the student closed the (non-locked) viewer window. */
    static final int CLOSED_BY_USER = 4010;

    static final class Viewer {
        final WebSocketSession ws;
        final Long deviceId;
        final String who;
        final AtomicReference<byte[]> pending = new AtomicReference<>();
        final AtomicBoolean busy = new AtomicBoolean();
        final AtomicLong sent = new AtomicLong(), dropped = new AtomicLong();
        final long connectedAt = System.currentTimeMillis();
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
    /** Per broadcast: when each PC was (last) told to open its viewer, and which PCs' students closed it. */
    private final Map<Long, Long> invitedAt = new ConcurrentHashMap<>();
    private final Set<Long> closedByUser = ConcurrentHashMap.newKeySet();
    private final ArrayDeque<long[]> recent = new ArrayDeque<>(); // {arrivalMillis, bytes} for the last 10 s

    public ScreenBroadcast(Hub hub, DeviceRepository devices, JwtService jwt, AuditService audit, ObjectMapper json) {
        this.hub = hub; this.devices = devices; this.jwt = jwt; this.audit = audit; this.json = json;
        hub.onAgentConnected(this::agentConnected);
    }

    // ------------------------------------------------------------------ control

    public State current() { return cur; }

    boolean targets(State s, Device d) {
        if (s == null || d == null || d.id == null) return false;
        if (s.exclude().contains(d.id)) return false;
        // Only the Windows agent has a viewer; phones and tablets would just show up as "failed".
        if (d.platform != null && !d.platform.isBlank() && !"windows".equalsIgnoreCase(d.platform.trim())) return false;
        if (s.deviceIds() != null) return s.deviceIds().contains(d.id);
        return s.lab() == null || (d.lab != null && d.lab.trim().equalsIgnoreCase(s.lab()));
    }

    /** Starts a broadcast to all PCs or one lab; any broadcast already running by the same admin is replaced. */
    public State start(String by, String lab, boolean lock) { return start(by, lab, lock, null, null); }

    /**
     * Starts a broadcast. {@code deviceIds} (non-empty) limits it to those PCs; {@code exclude} keeps PCs out
     * (the console sends its own PC). Any broadcast already running by the same admin is replaced.
     */
    public synchronized State start(String by, String lab, boolean lock, Collection<Long> deviceIds, Collection<Long> exclude) {
        State old = cur;
        if (old != null) {
            if (!old.by().equalsIgnoreCase(by)) throw new IllegalStateException(old.by() + " is already sharing their screen");
            stop(by, "replaced by a new broadcast");
        }
        byte[] k = new byte[24];
        rnd.nextBytes(k);
        Set<Long> picked = deviceIds == null || deviceIds.isEmpty() ? null : Set.copyOf(new HashSet<>(deviceIds));
        Set<Long> ex = exclude == null ? Set.of() : Set.copyOf(new HashSet<>(exclude));
        State s = new State(Long.toString(rnd.nextLong() & Long.MAX_VALUE, 36), by,
                picked != null || lab == null || lab.isBlank() ? null : lab.trim(), lock, Instant.now(),
                Base64.getUrlEncoder().withoutPadding().encodeToString(k), picked, ex);
        invitedAt.clear();
        closedByUser.clear();
        cur = s;
        lastFrame = null;
        framesIn.set(0);
        bytesIn.set(0);
        synchronized (recent) { recent.clear(); }
        senderSeenAt = System.currentTimeMillis();
        int n = 0;
        for (long id : hub.onlineIds()) {
            Device d = devices.findById(id).orElse(null);
            if (d != null && targets(s, d) && hub.sendToAgent(id, startMsg(s))) { invitedAt.put(id, System.currentTimeMillis()); n++; }
        }
        audit.log(by, "BROADCAST_START", scope(s),
                (lock ? "full screen, locked" : "window") + ", " + n + " PC(s) online");
        hub.broadcastTo(u -> true, statusEvent());
        log.info("Screen broadcast {} started by {} to {} ({} PCs)", s.id(), by, scope(s), n);
        return s;
    }

    private static String scope(State s) {
        if (s.deviceIds() != null) return s.deviceIds().size() + " picked PC(s)";
        return s.lab() == null ? "all PCs" : "lab " + s.lab();
    }

    /**
     * Asks one PC to open its viewer again (it failed to join, or the student closed the window). Sends stop then
     * start, which every agent version handles: the old viewer (if any) closes and a fresh one opens.
     */
    public synchronized boolean retry(long deviceId) {
        State s = cur;
        if (s == null) return false;
        Device d = devices.findById(deviceId).orElse(null);
        if (d == null || !targets(s, d)) return false;
        for (Viewer v : viewers.values()) {
            if (Objects.equals(v.deviceId, deviceId)) { viewers.remove(v.ws.getId()); closeQuietly(v.ws, new CloseStatus(4000, "restarting")); }
        }
        hub.sendToAgent(deviceId, Map.of("type", "broadcast_stop", "id", s.id()));
        if (!hub.sendToAgent(deviceId, startMsg(s))) return false;
        closedByUser.remove(deviceId);
        invitedAt.put(deviceId, System.currentTimeMillis());
        return true;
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
        invitedAt.clear();
        closedByUser.clear();
        audit.log(by, "BROADCAST_STOP", scope(s),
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
        devices.findById(deviceId).filter(d -> targets(s, d)).ifPresent(d -> {
            if (closedByUser.contains(deviceId)) return; // the student closed it; only a retry reopens it
            if (hub.sendToAgent(deviceId, startMsg(s))) invitedAt.put(deviceId, System.currentTimeMillis());
        });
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
        m.put("picked", s.deviceIds() == null ? null : s.deviceIds().size());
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
            m.put("targets", targetList(s));
        }
        return m;
    }

    /**
     * One row per PC this broadcast is meant for, with what it is doing: watching (pictures arrive), connecting
     * (told to open, or viewer open but no picture yet), failed (no viewer after {@link #joinTimeoutMs}), closed
     * (the student closed the window) or offline.
     */
    private List<Map<String, Object>> targetList(State s) {
        Set<Long> online = hub.onlineIds();
        Map<Long, Viewer> byDevice = new HashMap<>();
        for (Viewer v : viewers.values()) if (v.deviceId != null) byDevice.merge(v.deviceId, v, (a, b) -> a.connectedAt >= b.connectedAt ? a : b);
        List<Device> ds = s.deviceIds() != null ? devices.findAllById(s.deviceIds()) : devices.findAll();
        long now = System.currentTimeMillis();
        boolean haveFrame = lastFrame != null;
        List<Map<String, Object>> out = new ArrayList<>();
        for (Device d : ds) {
            if (!targets(s, d)) continue;
            Map<String, Object> e = new LinkedHashMap<>();
            e.put("deviceId", d.id);
            e.put("name", Hub.deviceLabel(d));
            e.put("lab", d.lab);
            Viewer v = byDevice.get(d.id);
            String state;
            if (v != null) {
                JsonNode st = v.stats;
                long decoded = st == null ? 0 : st.path("frames").asLong();
                if (decoded > 0 || (v.sent.get() > 0 && now - v.connectedAt > 8000)) state = "watching";
                else state = "connecting";
                if (st != null) {
                    e.put("fps", st.path("fps").asDouble());
                    long lat = st.path("latencyMs").asLong(-1);
                    if (lat >= 0) e.put("latencyMs", lat);
                }
                e.put("sent", v.sent.get());
                e.put("dropped", v.dropped.get());
                if (!haveFrame) e.put("note", "waiting for the first picture");
            } else if (closedByUser.contains(d.id)) {
                state = "closed";
            } else if (!online.contains(d.id)) {
                state = "offline";
            } else {
                Long at = invitedAt.get(d.id);
                state = at != null && now - at < joinTimeoutMs ? "connecting" : "failed";
                if (at == null) e.put("note", "not asked yet");
            }
            e.put("state", state);
            out.add(e);
        }
        out.sort(Comparator.comparing((Map<String, Object> e) -> String.valueOf(e.get("lab")))
                .thenComparing(e -> String.valueOf(e.get("name"))));
        return out;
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
                String wanted = q(s, "id");
                if (d != null && wanted != null && !wanted.equals(st.id())) {
                    // A viewer of an earlier broadcast reconnecting: end it; the agent is invited to the new one.
                    closeQuietly(s, new CloseStatus(4000, "broadcast ended"));
                    return;
                }
                if (d == null || !targets(st, d)) {
                    closeQuietly(s, CloseStatus.POLICY_VIOLATION.withReason("not part of this broadcast"));
                    return;
                }
                v = new Viewer(s, d.id, Hub.deviceLabel(d));
                closedByUser.remove(d.id);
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
            Viewer v = viewers.remove(s.getId());
            if (v != null && v.deviceId != null && status.getCode() == CLOSED_BY_USER && cur != null) closedByUser.add(v.deviceId);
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
