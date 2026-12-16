package com.urdms.server.ws;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ObjectNode;
import com.urdms.server.config.IceProperties;
import com.urdms.server.domain.*;
import com.urdms.server.security.UserPrincipal;
import com.urdms.server.service.AgentAutoUpdater;
import com.urdms.server.service.AnalyticsService;
import com.urdms.server.service.AuditService;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Service;
import org.springframework.web.socket.CloseStatus;
import org.springframework.web.socket.TextMessage;
import org.springframework.web.socket.WebSocketSession;
import org.springframework.web.socket.handler.ConcurrentWebSocketSessionDecorator;

import java.time.Instant;
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.function.Consumer;

/**
 * Central real-time hub. Tracks connected agents and consoles, relays WebRTC signaling
 * between them, fans out live device state, and routes commands/results.
 * Video itself never passes through here — it is peer-to-peer.
 */
@Service
public class Hub {
    private static final Logger log = LoggerFactory.getLogger(Hub.class);

    /**
     * @param watched devices whose thumbnails this console shows; null for an old console that never
     *                says (it gets every thumbnail, as before)
     */
    record Console(WebSocketSession ws, UserPrincipal user, Set<Long> watched) {}
    record RemoteSession(String id, long deviceId, String consoleWsId, String viewer, boolean control) {}

    private final ObjectMapper json;
    private final DeviceRepository devices;
    private final BlockedAppRepository blockedRepo;
    private final SoftwareRequestRepository requests;
    private final AuditService audit;
    private final IceProperties ice;
    private final AnalyticsService analytics;
    private final AgentAutoUpdater autoUpdater;

    private final Map<Long, WebSocketSession> agents = new ConcurrentHashMap<>();
    private final Map<String, Console> consoles = new ConcurrentHashMap<>();
    private final Map<Long, LiveState> live = new ConcurrentHashMap<>();
    private final Map<String, RemoteSession> sessions = new ConcurrentHashMap<>();
    private final List<Consumer<JsonNode>> commandResultListeners = new CopyOnWriteArrayList<>();
    private volatile List<BlockedApp> blocklist = List.of();
    /** Thumbnail interval last sent to each agent (ms, 0 = off). */
    private final Map<Long, Integer> thumbIntervalSent = new ConcurrentHashMap<>();

    // Thumbnails on demand. A Windows agent used to send a 360 px JPEG (~14 KB) every 2 s whether or not
    // anyone looked, and every console received every one: measured with 100 simulated agents, 5.2 Mbps of
    // lab upload and 5.3 Mbps into every console, even an idle one. Now each console says which devices it
    // shows; agents send only while some console shows them, and slower when a console shows many, so one
    // console never receives more than about THUMBS_PER_SEC_PER_CONSOLE thumbnails per second.
    static final int THUMB_MIN_INTERVAL_MS = 2_000;
    static final int THUMBS_PER_SEC_PER_CONSOLE = 10;
    static final int MAX_WATCHED = 1_000;

    public Hub(ObjectMapper json, DeviceRepository devices, BlockedAppRepository blockedRepo,
               SoftwareRequestRepository requests, AuditService audit, IceProperties ice,
               @org.springframework.context.annotation.Lazy AnalyticsService analytics,
               @org.springframework.context.annotation.Lazy AgentAutoUpdater autoUpdater) {
        this.json = json; this.devices = devices; this.blockedRepo = blockedRepo;
        this.requests = requests; this.audit = audit; this.ice = ice;
        this.analytics = analytics; this.autoUpdater = autoUpdater;
    }

    // ------------------------------------------------------------------ helpers

    static WebSocketSession wrap(WebSocketSession ws) {
        // Thread-safe sends; drop messages (e.g. thumbnails) instead of killing slow clients.
        return new ConcurrentWebSocketSessionDecorator(ws, 10_000, 4 * 1024 * 1024,
                ConcurrentWebSocketSessionDecorator.OverflowStrategy.DROP);
    }

    private void send(WebSocketSession ws, Object msg) {
        if (ws == null || !ws.isOpen()) return;
        try {
            ws.sendMessage(new TextMessage(msg instanceof String s ? s : json.writeValueAsString(msg)));
        } catch (Exception e) {
            log.debug("send failed: {}", e.getMessage());
        }
    }

    private void broadcast(Object msg) {
        try {
            String s = json.writeValueAsString(msg);
            consoles.values().forEach(c -> send(c.ws(), s));
        } catch (Exception e) {
            log.warn("broadcast failed", e);
        }
    }

    /** Pushes an event (e.g. an exam violation) to every console used by operators and admins. */
    public void broadcastStaff(Object msg) { broadcastTo(u -> u.atLeast(Role.OPERATOR), msg); }

    /** Sends to consoles whose user passes {@code filter}; the JSON is built once. */
    public void broadcastTo(java.util.function.Predicate<UserPrincipal> filter, Object msg) {
        try {
            String s = json.writeValueAsString(msg);
            consoles.values().forEach(c -> { if (filter.test(c.user())) send(c.ws(), s); });
        } catch (Exception e) {
            log.warn("broadcast failed", e);
        }
    }

    /** Only the consoles allowed to see this device (staff, or the account it is assigned to). */
    private void broadcastDevice(long deviceId, Object msg) {
        String owner = ownerOf(deviceId);
        broadcastTo(u -> u.canSee(owner), msg);
    }

    /** Owner username of a device ("" when unassigned), from the live mirror or, failing that, the database. */
    public String ownerOf(long deviceId) {
        LiveState l = live(deviceId);
        if (l.owner == null) l.owner = devices.findById(deviceId).map(d -> d.ownerUsername == null ? "" : d.ownerUsername).orElse("");
        return l.owner.isEmpty() ? null : l.owner;
    }

    /** Admin consoles reload the list of PCs waiting to join (LAN enrollment). */
    public void enrollmentsChanged() { broadcastTo(u -> u.atLeast(Role.ADMIN), Map.of("type", "enrollments_changed")); }

    /** Staff consoles reload their lab list. */
    public void labsChanged() { broadcastTo(UserPrincipal::isStaff, Map.of("type", "labs_changed")); }

    /** Every console (apps update themselves, so clients too) hears that a new release is on the site. */
    public void appUpdateAvailable(Object manifest) {
        broadcastTo(u -> true, Map.of("type", "app_update", "manifest", manifest));
    }

    public Set<Long> onlineIds() {
        Set<Long> ids = new HashSet<>();
        agents.forEach((id, s) -> { if (s.isOpen()) ids.add(id); });
        return ids;
    }

    /** A client that just lost a PC (reassigned elsewhere) should see it disappear. */
    public void deviceHiddenFrom(String username, long deviceId) {
        if (username == null) return;
        broadcastTo(u -> !u.isStaff() && u.username().equalsIgnoreCase(username),
                Map.of("type", "device_removed", "deviceId", deviceId));
    }

    public boolean canSee(UserPrincipal u, long deviceId) { return u.canSee(ownerOf(deviceId)); }

    public LiveState live(long deviceId) { return live.computeIfAbsent(deviceId, k -> new LiveState()); }

    public boolean isOnline(long deviceId) {
        WebSocketSession s = agents.get(deviceId);
        return s != null && s.isOpen();
    }

    public List<Map<String, Object>> iceServers() {
        // Spring binds a nested YAML list inside Map<String,Object> as an index-keyed Map ({"0":..,"1":..}).
        // WebRTC clients need "urls" as a string or array, so turn such maps back into lists.
        List<Map<String, Object>> out = new ArrayList<>();
        for (Map<String, Object> s : ice.getIceServers()) {
            Map<String, Object> c = new LinkedHashMap<>(s);
            if (c.get("urls") instanceof Map<?, ?> m) c.put("urls", new ArrayList<>(m.values()));
            out.add(c);
        }
        out.add(Map.of("urls", List.of("stun:stun.l.google.com:19302", "stun:stun.cloudflare.com:3478")));
        return out;
    }

    /** Device + live state as a flat JSON object for consoles. */
    public ObjectNode view(Device d) {
        ObjectNode n = json.valueToTree(d);
        LiveState l = live(d.id);
        l.owner = d.ownerUsername == null ? "" : d.ownerUsername;
        l.lab = d.lab;
        n.put("online", isOnline(d.id));
        if (l.cpu != null) n.put("cpu", l.cpu);
        if (l.ramUsed != null) n.put("ramUsed", l.ramUsed);
        if (l.ramTotal != null) n.put("ramTotal", l.ramTotal);
        if (l.uptime != null) n.put("uptime", l.uptime);
        if (l.foregroundApp != null) n.put("foregroundApp", l.foregroundApp);
        if (l.foregroundTitle != null) n.put("foregroundTitle", l.foregroundTitle);
        if (l.alert != null) n.put("alert", l.alert);
        n.put("activeSessions", l.activeSessions);
        n.put("tamperProtected", d.isTamperProtected());
        n.set("protectedApps", protectedApps(d));
        if (d.appVersion != null && !d.appVersion.isBlank()) n.put("appVersion", d.appVersion);
        return n;
    }

    public void deviceChanged(Device d) {
        ObjectNode m = json.createObjectNode();
        m.put("type", "device_update");
        m.set("device", view(d));
        broadcastTo(u -> u.canSee(d.ownerUsername), m);
    }

    public void deviceRemoved(long id) {
        WebSocketSession s = agents.remove(id);
        if (s != null) try { s.close(CloseStatus.POLICY_VIOLATION.withReason("revoked")); } catch (Exception ignored) { }
        live.remove(id);
        broadcast(Map.of("type", "device_removed", "deviceId", id));
    }

    public void onCommandResult(Consumer<JsonNode> l) { commandResultListeners.add(l); }

    @Scheduled(fixedDelay = 30_000, initialDelay = 0)
    public void refreshBlocklist() { blocklist = blockedRepo.findAll(); }

    // ------------------------------------------------------------------ agents

    public void agentConnected(long deviceId, WebSocketSession raw, String remoteIp) {
        WebSocketSession ws = wrap(raw);
        WebSocketSession old = agents.put(deviceId, ws);
        // A PC that lost power leaves a half-open connection behind. Closing it can block on the dead socket,
        // so do it off this thread: the new connection must be marked online and announced immediately.
        if (old != null) Thread.ofVirtual().name("close-stale-agent").start(() -> {
            try { old.close(); } catch (Exception ignored) { }
        });
        LiveState ls = live(deviceId);
        ls.online = true;
        ls.lastMsgAt = System.currentTimeMillis();
        try {
            devices.findById(deviceId).ifPresent(d -> {
                d.ip = remoteIp;
                d.lastSeen = Instant.now();
                devices.save(d);
                deviceChanged(d);
                send(ws, Map.of("type", "welcome", "deviceId", d.id, "name", nz(d.name, d.hostname),
                        "lab", nz(d.lab, ""), "iceServers", iceServers(),
                        "tamperProtected", d.isTamperProtected(),
                        "uninstallHash", nz(d.uninstallPasswordHash, ""),
                        "protectedApps", protectedApps(d)));
                pushRequestsToAgent(d.id);
            });
        } catch (RuntimeException e) {
            log.warn("Agent {} connected but its record could not be updated: {}", deviceId, e.toString());
        }
        thumbIntervalSent.remove(deviceId);
        updateThumbnailDemand();
        log.info("Agent {} connected from {}", deviceId, remoteIp);
        for (java.util.function.LongConsumer l : agentConnectListeners) {
            try { l.accept(deviceId); } catch (RuntimeException e) { log.warn("agent-connect listener failed: {}", e.toString()); }
        }
    }

    private final List<java.util.function.LongConsumer> agentConnectListeners = new java.util.concurrent.CopyOnWriteArrayList<>();

    /** Called after an agent (re)connects and got its welcome, e.g. to re-send an ongoing screen broadcast. */
    public void onAgentConnected(java.util.function.LongConsumer l) { agentConnectListeners.add(l); }

    public void agentDisconnected(long deviceId, WebSocketSession raw) {
        WebSocketSession cur = agents.get(deviceId);
        if (cur != null && cur.getId().equals(raw.getId())) agents.remove(deviceId);
        else if (cur != null) return; // a newer connection replaced this one
        thumbIntervalSent.remove(deviceId);
        LiveState l = live(deviceId);
        l.online = false;
        l.activeSessions = 0;
        sessions.values().removeIf(s -> {
            if (s.deviceId() != deviceId) return false;
            Console c = consoles.get(s.consoleWsId());
            if (c != null) send(c.ws(), Map.of("type", "signal", "sessionId", s.id(), "deviceId", deviceId, "kind", "end"));
            return true;
        });
        try {
            devices.findById(deviceId).ifPresent(d -> { d.lastSeen = Instant.now(); devices.save(d); deviceChanged(d); });
        } catch (RuntimeException e) {
            log.warn("Agent {} disconnected; record not updated: {}", deviceId, e.toString());
        }
        log.info("Agent {} disconnected", deviceId);
    }

    /**
     * Drops agents that stopped talking. A PC that loses power or network never sends a close frame, so without
     * this the server keeps showing it online until the TCP stack gives up (minutes), and a half-open leftover can
     * linger. Heartbeats arrive every 3 s, so 20 s of silence means the link is dead.
     */
    @Scheduled(fixedDelay = 5_000, initialDelay = 15_000)
    public void dropSilentAgents() {
        long now = System.currentTimeMillis();
        for (Map.Entry<Long, WebSocketSession> e : agents.entrySet()) {
            LiveState l = live(e.getKey());
            if (l.lastMsgAt > 0 && now - l.lastMsgAt > 20_000) {
                log.info("Agent {} silent for {} s - marking offline", e.getKey(), (now - l.lastMsgAt) / 1000);
                WebSocketSession s = e.getValue();
                agentDisconnected(e.getKey(), s);
                Thread.ofVirtual().start(() -> { try { s.close(CloseStatus.GOING_AWAY.withReason("silent")); } catch (Exception ignored) { } });
            }
        }
    }

    public void agentMessage(long deviceId, JsonNode m) {
        String type = m.path("type").asText();
        live(deviceId).lastMsgAt = System.currentTimeMillis();
        switch (type) {
            case "hello" -> devices.findById(deviceId).ifPresent(d -> {
                d.hostname = text(m, "hostname", d.hostname);
                d.os = text(m, "os", d.os);
                d.platform = java.util.Optional.ofNullable(text(m, "platform", d.platform)).map(x -> x.toLowerCase(Locale.ROOT)).orElse(null);
                d.agentVersion = text(m, "agentVersion", d.agentVersion);
                d.agentHash = text(m, "agentHash", d.agentHash);
                d.appVersion = text(m, "appVersion", d.appVersion);
                if (d.name == null || d.name.isBlank()) d.name = d.hostname;
                devices.save(d);
                deviceChanged(d);
                autoUpdater.onAgentHello(d);
            });
            case "heartbeat" -> handleHeartbeat(deviceId, m);
            case "update_progress" -> {
                ObjectNode r = json.createObjectNode();
                r.put("type", "agent_update");
                r.put("deviceId", deviceId);
                r.put("stage", m.path("stage").asText(""));
                r.put("percent", m.path("percent").asInt(0));
                r.put("message", m.path("message").asText(""));
                broadcastTo(u -> u.atLeast(Role.OPERATOR), r);
            }
            case "thumbnail" -> {
                LiveState l = live(deviceId);
                l.thumbnail = m.path("jpeg").asText(null);
                l.thumbnailAt = Instant.now();
                if (l.thumbnail != null) sendThumbnail(deviceId, l.thumbnail);
            }
            case "command_result" -> {
                ObjectNode r = m.deepCopy();
                r.put("deviceId", deviceId);
                commandResultListeners.forEach(l -> l.accept(r));
                broadcastTo(u -> u.atLeast(Role.OPERATOR), r);
            }
            case "signal" -> {
                RemoteSession s = sessions.get(m.path("sessionId").asText());
                if (s == null || s.deviceId() != deviceId) return;
                Console c = consoles.get(s.consoleWsId());
                ObjectNode fwd = m.deepCopy();
                fwd.put("deviceId", deviceId);
                if (c != null) send(c.ws(), fwd);
                if ("end".equals(m.path("kind").asText())) endSession(s, "agent");
            }
            case "software_request" -> handleSoftwareRequest(deviceId, m);
            default -> log.debug("unknown agent message {}", type);
        }
    }

    private void handleHeartbeat(long deviceId, JsonNode m) {
        LiveState l = live(deviceId);
        l.cpu = m.has("cpu") ? m.get("cpu").asDouble() : null;
        l.ramUsed = m.has("ramUsed") ? m.get("ramUsed").asLong() : null;
        l.ramTotal = m.has("ramTotal") ? m.get("ramTotal").asLong() : null;
        l.uptime = m.has("uptime") ? m.get("uptime").asLong() : null;
        l.foregroundApp = m.path("foregroundApp").asText(null);
        l.foregroundTitle = m.path("foregroundTitle").asText(null);

        String hay = (nz(l.foregroundApp, "") + " " + nz(l.foregroundTitle, "")).toLowerCase(Locale.ROOT).replace(" ", "");
        final String alert = blocklist.stream()
                .filter(b -> b.pattern != null && !b.pattern.isBlank()
                        && hay.contains(b.pattern.toLowerCase(Locale.ROOT).replace(" ", "")))
                .map(b -> "Blocked app in use: " + nz(b.label, b.pattern))
                .findFirst().orElse(null);
        String prev = l.alert;
        l.alert = alert;
        devices.findById(deviceId).ifPresent(d -> {
            d.lastSeen = Instant.now();
            devices.save(d);
            if (alert != null && !alert.equals(prev)) {
                audit.log("system", "BLOCKED_APP", deviceLabel(d), alert + " (" + l.foregroundApp + ")");
                analytics.alert(d.lab);
                broadcastTo(u -> u.isStaff(), Map.of("type", "alert", "deviceId", deviceId, "device", deviceLabel(d), "message", alert));
            }
            deviceChanged(d);
        });
    }

    private void handleSoftwareRequest(long deviceId, JsonNode m) {
        Device d = devices.findById(deviceId).orElse(null);
        if (d == null) return;
        String software = m.path("software").asText("").trim();
        String studentId = m.path("studentId").asText("").trim();
        String type = m.path("requestType").asText("OTHER").trim();
        String reason = m.path("reason").asText("").trim();
        if (software.isEmpty() || software.length() > 200 || studentId.isEmpty() || studentId.length() > 64
                || reason.length() > 2000 || !Set.of("SOFTWARE_INSTALLATION", "IDE_INSTALLATION",
                "COMPILER_INSTALLATION", "SOFTWARE_UPDATE", "OTHER").contains(type)) {
            send(agents.get(deviceId), Map.of("type", "notice", "level", "error", "message", "Invalid request: check all fields."));
            return;
        }
        SoftwareRequest r = new SoftwareRequest();
        r.deviceId = deviceId;
        r.deviceName = deviceLabel(d);
        r.deviceIp = d.ip;
        r.studentId = studentId;
        r.software = software;
        r.requestType = type;
        r.reason = reason;
        requests.save(r);
        audit.log("student:" + studentId, "REQUEST_CREATED", deviceLabel(d), software + " (" + type + ")");
        broadcastTo(u -> u.atLeast(Role.OPERATOR), Map.of("type", "request_new", "request", r));
        send(agents.get(deviceId), Map.of("type", "notice", "level", "info", "message", "Request #" + r.id + " sent to the lab admin."));
        pushRequestsToAgent(deviceId);
    }

    public void pushRequestsToAgent(long deviceId) {
        send(agents.get(deviceId), Map.of("type", "requests", "items", requests.findByDeviceIdOrderByIdDesc(deviceId)));
    }

    public void requestUpdated(SoftwareRequest r) {
        broadcastTo(u -> u.atLeast(Role.OPERATOR), Map.of("type", "request_update", "request", r));
        if (r.deviceId != null) {
            send(agents.get(r.deviceId), Map.of("type", "notice", "level", "info",
                    "message", "Request #" + r.id + " (" + r.software + ") is now " + r.status
                            + (r.reply != null && !r.reply.isBlank() ? ": " + r.reply : "")));
            pushRequestsToAgent(r.deviceId);
        }
    }

    /** Sends updated per-PC uninstall password protection config to the paired agent (if online). */
    public void pushTamperConfig(Device d) {
        sendToAgent(d.id, Map.of("type", "tamper_config",
                "tamperProtected", d.isTamperProtected(),
                "uninstallHash", nz(d.uninstallPasswordHash, ""),
                "protectedApps", protectedApps(d)));
    }

    /** The PC's protected-software list as a JSON array of {key, name} (empty when none). */
    public com.fasterxml.jackson.databind.JsonNode protectedApps(Device d) {
        try {
            if (d.protectedAppsJson != null && !d.protectedAppsJson.isBlank()) return json.readTree(d.protectedAppsJson);
        } catch (Exception ignored) { }
        return json.createArrayNode();
    }

    /** @return false if the agent is offline. */
    public boolean sendToAgent(long deviceId, Object msg) {
        WebSocketSession ws = agents.get(deviceId);
        if (ws == null || !ws.isOpen()) return false;
        send(ws, msg);
        return true;
    }

    // ------------------------------------------------------------------ consoles

    /** @param watchesThumbnails the console will say which thumbnails it shows (watch_thumbnails) */
    public void consoleConnected(WebSocketSession raw, UserPrincipal user, boolean watchesThumbnails) {
        WebSocketSession ws = wrap(raw);
        Console c = new Console(ws, user, watchesThumbnails ? ConcurrentHashMap.newKeySet() : null);
        consoles.put(raw.getId(), c);
        List<ObjectNode> list = devices.findAll().stream().filter(d -> user.canSee(d.ownerUsername)).map(this::view).toList();
        send(ws, Map.of("type", "devices", "devices", list, "user", user.username(), "role", user.role().name(),
                "iceServers", iceServers()));
        if (c.watched() == null) {
            live.forEach((id, l) -> {
                if (l.thumbnail != null && user.canSee(ownerOf(id))) send(ws, Map.of("type", "thumbnail", "deviceId", id, "jpeg", l.thumbnail));
            });
            updateThumbnailDemand();
        }
    }

    public void consoleDisconnected(WebSocketSession raw) {
        Console gone = consoles.remove(raw.getId());
        if (gone != null) updateThumbnailDemand();
        sessions.values().stream().filter(s -> s.consoleWsId().equals(raw.getId())).toList()
                .forEach(s -> {
                    sendToAgent(s.deviceId(), Map.of("type", "signal", "sessionId", s.id(), "kind", "end"));
                    endSession(s, "console closed");
                });
    }

    public void consoleMessage(WebSocketSession raw, JsonNode m) {
        Console c = consoles.get(raw.getId());
        if (c == null) return;
        String type = m.path("type").asText();
        switch (type) {
            case "open_session" -> openSession(c, raw.getId(), m.path("deviceId").asLong(),
                    m.path("control").asBoolean(false), m.path("mode").asText("screen"));
            case "signal" -> {
                RemoteSession s = sessions.get(m.path("sessionId").asText());
                if (s == null || !s.consoleWsId().equals(raw.getId())) return;
                ObjectNode fwd = m.deepCopy();
                fwd.remove("deviceId");
                sendToAgent(s.deviceId(), fwd);
                if ("end".equals(m.path("kind").asText())) endSession(s, "viewer");
            }
            case "ping" -> send(c.ws(), Map.of("type", "pong"));
            case "watch_thumbnails" -> watchThumbnails(c, m.path("deviceIds"));
            default -> log.debug("unknown console message {}", type);
        }
    }

    // ------------------------------------------------------------------ thumbnails on demand

    private void sendThumbnail(long deviceId, String jpeg) {
        String msg;
        try {
            msg = json.writeValueAsString(Map.of("type", "thumbnail", "deviceId", deviceId, "jpeg", jpeg));
        } catch (Exception e) {
            return;
        }
        consoles.values().forEach(c -> {
            if (!c.user().canSee(ownerOf(deviceId))) return;
            if (c.watched() == null || c.watched().contains(deviceId)) send(c.ws(), msg);
        });
    }

    private void watchThumbnails(Console c, JsonNode ids) {
        Set<Long> w = c.watched();
        if (w == null || !ids.isArray()) return;
        Set<Long> next = new HashSet<>();
        for (JsonNode id : ids) {
            if (id.canConvertToLong() && canSee(c.user(), id.asLong())) next.add(id.asLong());
            if (next.size() >= MAX_WATCHED) break;
        }
        for (Long id : next) {
            if (w.contains(id)) continue;
            // Show the last picture at once instead of waiting for the agent's next one.
            LiveState l = live.get(id);
            if (l != null && l.thumbnail != null) send(c.ws(), Map.of("type", "thumbnail", "deviceId", id, "jpeg", l.thumbnail));
        }
        w.retainAll(next);
        w.addAll(next);
        updateThumbnailDemand();
    }

    /**
     * Works out how often each online agent should send a thumbnail and tells the agents whose
     * interval changed: the fastest any watching console needs, 0 (off) when nobody watches.
     */
    private synchronized void updateThumbnailDemand() {
        Map<Long, Integer> want = new HashMap<>();
        for (Console c : consoles.values()) {
            Set<Long> w = c.watched();
            Collection<Long> ids = w == null
                    ? agents.keySet().stream().filter(id -> c.user().canSee(ownerOf(id))).toList() : w;
            int every = Math.max(THUMB_MIN_INTERVAL_MS, ids.size() * 1000 / THUMBS_PER_SEC_PER_CONSOLE);
            for (Long id : ids) want.merge(id, every, Math::min);
        }
        for (Long id : agents.keySet()) {
            int every = want.getOrDefault(id, 0);
            Integer sent = thumbIntervalSent.get(id);
            if (sent != null && sent == every) continue;
            thumbIntervalSent.put(id, every);
            sendToAgent(id, Map.of("type", "thumbnails", "intervalMs", every));
        }
    }

    private void openSession(Console c, String wsId, long deviceId, boolean control, String mode) {
        String sessionMode = "camera".equalsIgnoreCase(mode) ? "camera" : "screen";
        boolean wantControl = "screen".equals(sessionMode) && control;
        Device d = devices.findById(deviceId).orElse(null);
        if (d == null || !isOnline(deviceId)) {
            send(c.ws(), Map.of("type", "session_error", "deviceId", deviceId, "message", "Device is offline"));
            return;
        }
        if (!c.user().canSee(d.ownerUsername)) {
            send(c.ws(), Map.of("type", "session_error", "deviceId", deviceId, "message", "You do not have access to this PC"));
            return;
        }
        // Staff need OPERATOR to control; a client (USER) controls only the PCs assigned to them (checked above).
        if (wantControl && c.user().role() != Role.USER && !c.user().atLeast(Role.OPERATOR)) {
            send(c.ws(), Map.of("type", "session_error", "deviceId", deviceId, "message", "Your role can only view, not control"));
            return;
        }
        if ("camera".equals(sessionMode) && !c.user().atLeast(Role.OPERATOR)) { // clients never get the camera
            send(c.ws(), Map.of("type", "session_error", "deviceId", deviceId, "message", "Camera access requires operator or admin role"));
            return;
        }
        String id = UUID.randomUUID().toString();
        RemoteSession s = new RemoteSession(id, deviceId, wsId, c.user().username(), wantControl);
        sessions.put(id, s);
        live(deviceId).activeSessions++;
        send(c.ws(), Map.of("type", "session_created", "sessionId", id, "deviceId", deviceId, "control", wantControl,
                "mode", sessionMode, "iceServers", iceServers()));
        sendToAgent(deviceId, Map.of("type", "session_start", "sessionId", id, "viewer", c.user().username(),
                "control", wantControl, "mode", sessionMode, "iceServers", iceServers()));
        String auditAction = "camera".equals(sessionMode)
                ? "REMOTE_CAMERA_START"
                : (wantControl ? "REMOTE_CONTROL_START" : "REMOTE_VIEW_START");
        audit.log(c.user().username(), auditAction, deviceLabel(d), "session " + id);
        analytics.session(d.lab, "camera".equals(sessionMode) ? "camera" : (wantControl ? "control" : "view"));
        deviceChanged(d);
    }

    private void endSession(RemoteSession s, String by) {
        if (sessions.remove(s.id()) == null) return;
        LiveState l = live(s.deviceId());
        l.activeSessions = Math.max(0, l.activeSessions - 1);
        devices.findById(s.deviceId()).ifPresent(d -> {
            audit.log(s.viewer(), "REMOTE_SESSION_END", deviceLabel(d), "ended by " + by);
            deviceChanged(d);
        });
    }

    // ------------------------------------------------------------------ util

    public static String deviceLabel(Device d) {
        String n = nz(d.name, nz(d.hostname, "device-" + d.id));
        return d.seatRow != null && d.seatCol != null ? n + " (R" + d.seatRow + "-S" + d.seatCol + ")" : n;
    }

    private static String nz(String a, String b) { return a == null || a.isBlank() ? b : a; }

    private static String trunc(String v, int max) {
        return v == null ? null : (v.length() > max ? v.substring(0, max) : v);
    }

    private static String text(JsonNode m, String f, String def) {
        String v = m.path(f).asText(null);
        return v == null || v.isBlank() ? def : (v.length() > 255 ? v.substring(0, 255) : v);
    }
}
