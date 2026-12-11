package com.urdms.server.share;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ObjectNode;
import com.urdms.server.config.IceProperties;
import com.urdms.server.security.JwtService;
import com.urdms.server.security.UserPrincipal;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Service;
import org.springframework.web.socket.CloseStatus;
import org.springframework.web.socket.TextMessage;
import org.springframework.web.socket.WebSocketSession;
import org.springframework.web.socket.config.annotation.WebSocketConfigurer;
import org.springframework.web.socket.config.annotation.WebSocketHandlerRegistry;
import org.springframework.web.socket.handler.ConcurrentWebSocketSessionDecorator;
import org.springframework.web.socket.handler.TextWebSocketHandler;
import org.springframework.web.util.UriComponentsBuilder;

import java.net.InetSocketAddress;
import java.security.SecureRandom;
import java.time.Instant;
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;

/**
 * Real-time side of student sharing: presence ("who is online / nearby"), 6-digit pairing keys, and a dumb
 * signaling relay so two browsers/apps can open a WebRTC data channel to each other. File bytes never pass here.
 * Also pushes class events (notice, help request, incoming relayed file) to the right people.
 */
@Service
public class ShareHub implements WebSocketConfigurer {
    private static final Logger log = LoggerFactory.getLogger(ShareHub.class);
    record Peer(String id, WebSocketSession ws, UserPrincipal user, String device, String group) {}
    record Key(String peerId, Instant expires) {}

    private final ObjectMapper json;
    private final JwtService jwt;
    private final IceProperties ice;
    private final ShareSettingsService settings;
    private final Map<String, Peer> peers = new ConcurrentHashMap<>();
    private final Map<String, Key> keys = new ConcurrentHashMap<>();
    private final Map<String, int[]> joinTries = new ConcurrentHashMap<>();
    private final SecureRandom rnd = new SecureRandom();

    public ShareHub(ObjectMapper json, JwtService jwt, IceProperties ice, ShareSettingsService settings) {
        this.json = json; this.jwt = jwt; this.ice = ice; this.settings = settings;
    }

    // ---------------------------------------------------------------- outbound helpers

    private void send(Peer p, Object msg) {
        try {
            if (p.ws().isOpen()) p.ws().sendMessage(new TextMessage(json.writeValueAsString(msg)));
        } catch (Exception e) { log.debug("share send failed: {}", e.getMessage()); }
    }

    public void toUser(String username, Object msg) {
        peers.values().forEach(p -> { if (p.user().username().equalsIgnoreCase(username)) send(p, msg); });
    }
    public void toStaff(Object msg) {
        peers.values().forEach(p -> { if (p.user().isStaff()) send(p, msg); });
    }
    public void toAll(Object msg) { peers.values().forEach(p -> send(p, msg)); }
    public boolean isOnline(String username) {
        return peers.values().stream().anyMatch(p -> p.user().username().equalsIgnoreCase(username));
    }

    private List<Map<String, Object>> listFor(Peer me) {
        List<Map<String, Object>> out = new ArrayList<>();
        for (Peer p : peers.values()) {
            if (p.id().equals(me.id())) continue;
            Map<String, Object> m = new LinkedHashMap<>();
            m.put("peerId", p.id());
            m.put("user", p.user().username());
            m.put("role", p.user().role().name());
            m.put("device", p.device());
            m.put("nearby", p.group().equals(me.group()));
            out.add(m);
        }
        return out;
    }

    private void broadcastPeers() { peers.values().forEach(p -> send(p, Map.of("type", "peers", "peers", listFor(p)))); }

    // ---------------------------------------------------------------- inbound

    static String group(WebSocketSession s) {
        String ip = null;
        Object fwd = s.getHandshakeHeaders().getFirst("X-Forwarded-For");
        if (fwd != null) ip = fwd.toString().split(",")[0].trim();
        if (ip == null || ip.isEmpty()) {
            InetSocketAddress a = s.getRemoteAddress();
            ip = a == null ? "?" : a.getAddress().getHostAddress();
        }
        // On a LAN the server sees private addresses: same /24 = same Wi-Fi. Behind a proxy it sees the school's public IP.
        if (ip.matches("(10|192\\.168|172\\.(1[6-9]|2\\d|3[01]))\\..*") || ip.startsWith("169.254.")) {
            int i = ip.lastIndexOf('.');
            return "lan:" + ip.substring(0, i);
        }
        if (ip.equals("127.0.0.1") || ip.equals("0:0:0:0:0:0:0:1") || ip.equals("::1")) return "lan:localhost";
        return "ip:" + ip;
    }

    void connected(WebSocketSession raw, UserPrincipal user, String device) {
        WebSocketSession ws = new ConcurrentWebSocketSessionDecorator(raw, 10_000, 1024 * 1024);
        String id = Long.toString(rnd.nextLong() & Long.MAX_VALUE, 36).substring(0, 8);
        Peer p = new Peer(id, ws, user, device == null || device.isBlank() ? "Device" : device.substring(0, Math.min(40, device.length())), group(raw));
        raw.getAttributes().put("peer", p);
        peers.put(id, p);
        ObjectNode w = json.createObjectNode().put("type", "welcome").put("peerId", id)
                .put("enabled", settings.get().enabled).put("user", user.username());
        w.set("iceServers", json.valueToTree(ice.getIceServers()));
        send(p, w);
        broadcastPeers();
    }

    void closed(WebSocketSession raw) {
        Peer p = (Peer) raw.getAttributes().get("peer");
        if (p == null) return;
        peers.remove(p.id());
        keys.entrySet().removeIf(e -> e.getValue().peerId().equals(p.id()));
        broadcastPeers();
    }

    void message(WebSocketSession raw, JsonNode m) {
        Peer me = (Peer) raw.getAttributes().get("peer");
        if (me == null) return;
        String type = m.path("type").asText();
        if (!settings.get().enabled && !type.equals("ping")) { send(me, Map.of("type", "disabled")); return; }
        switch (type) {
            case "ping" -> send(me, Map.of("type", "pong"));
            case "key_create" -> {
                keys.entrySet().removeIf(e -> e.getValue().peerId().equals(me.id()));
                String code;
                do { code = String.format("%06d", rnd.nextInt(1_000_000)); } while (keys.containsKey(code));
                keys.put(code, new Key(me.id(), Instant.now().plusSeconds(300)));
                send(me, Map.of("type", "key", "code", code, "ttl", 300));
            }
            case "key_join" -> {
                int[] t = joinTries.computeIfAbsent(me.id(), k -> new int[]{0});
                if (++t[0] > 12) { send(me, Map.of("type", "key_error", "message", "Too many tries. Wait a minute.")); return; }
                Key k = keys.get(m.path("code").asText().trim());
                Peer owner = k == null || k.expires().isBefore(Instant.now()) ? null : peers.get(k.peerId());
                if (owner == null || owner.id().equals(me.id())) {
                    send(me, Map.of("type", "key_error", "message", "That key is wrong or has expired."));
                    return;
                }
                send(me, Map.of("type", "key_ok", "peerId", owner.id(), "user", owner.user().username(), "device", owner.device()));
                send(owner, Map.of("type", "key_joined", "peerId", me.id(), "user", me.user().username(), "device", me.device()));
            }
            case "sig" -> {
                // Opaque relay of offer/answer/ice/request/accept/decline/cancel/resume between two peers.
                Peer to = peers.get(m.path("to").asText());
                if (to == null) { send(me, Map.of("type", "sig_fail", "to", m.path("to").asText(), "transferId", m.path("transferId").asText(""))); return; }
                ObjectNode out = ((ObjectNode) m).deepCopy();
                out.put("from", me.id()).put("fromUser", me.user().username()).put("fromDevice", me.device());
                send(to, out);
            }
            default -> { }
        }
    }

    @Scheduled(fixedDelay = 60_000)
    void sweep() {
        Instant now = Instant.now();
        keys.entrySet().removeIf(e -> e.getValue().expires().isBefore(now));
        joinTries.clear();
    }

    public int onlineCount() { return peers.size(); }

    // ---------------------------------------------------------------- endpoint

    @Override
        public void registerWebSocketHandlers(WebSocketHandlerRegistry r) {
            r.addHandler(new TextWebSocketHandler() {
                @Override public void afterConnectionEstablished(WebSocketSession s) throws Exception {
                    var q = UriComponentsBuilder.fromUri(s.getUri()).build().getQueryParams();
                    UserPrincipal u = jwt.verify(q.getFirst("token"));
                    if (u == null) { s.close(CloseStatus.POLICY_VIOLATION.withReason("invalid login")); return; }
                    String dev = q.getFirst("device");
                    if (dev != null) dev = java.net.URLDecoder.decode(dev, java.nio.charset.StandardCharsets.UTF_8);
                    connected(s, u, dev);
                }
                @Override protected void handleTextMessage(WebSocketSession s, TextMessage msg) {
                    try { message(s, json.readTree(msg.getPayload())); } catch (Exception e) { log.debug("bad share msg {}", e.getMessage()); }
                }
                @Override public void afterConnectionClosed(WebSocketSession s, CloseStatus st) { closed(s); }
            }, "/ws/share").setAllowedOriginPatterns("*");
        }
}
