package com.urdms.server.ws;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ObjectNode;
import com.urdms.server.config.IceProperties;
import com.urdms.server.domain.*;
import com.urdms.server.security.UserPrincipal;
import com.urdms.server.service.AuditService;
import com.urdms.server.service.MonitoringPolicyService;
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

    record Console(WebSocketSession ws, UserPrincipal user) {}
    record RemoteSession(String id, long deviceId, String consoleWsId, String viewer, boolean control) {}

    private final ObjectMapper json;
    private final DeviceRepository devices;
    private final BlockedAppRepository blockedRepo;
    private final SoftwareRequestRepository requests;
    private final DeviceActivityLogRepository activityLogs;
    private final MonitoringPolicyService policyService;
    private final AuditService audit;
    private final IceProperties ice;

    private final Map<Long, WebSocketSession> agents = new ConcurrentHashMap<>();
    private final Map<String, Console> consoles = new ConcurrentHashMap<>();
    private final Map<Long, LiveState> live = new ConcurrentHashMap<>();
    private final Map<String, RemoteSession> sessions = new ConcurrentHashMap<>();
    private final List<Consumer<JsonNode>> commandResultListeners = new CopyOnWriteArrayList<>();
    private volatile List<BlockedApp> blocklist = List.of();

    public Hub(ObjectMapper json, DeviceRepository devices, BlockedAppRepository blockedRepo,
               SoftwareRequestRepository requests, DeviceActivityLogRepository activityLogs,
               MonitoringPolicyService policyService, AuditService audit, IceProperties ice) {
        this.json = json; this.devices = devices; this.blockedRepo = blockedRepo;
        this.requests = requests; this.activityLogs = activityLogs;
        this.policyService = policyService; this.audit = audit; this.ice = ice;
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
        n.put("online", isOnline(d.id));
        if (l.cpu != null) n.put("cpu", l.cpu);
        if (l.ramUsed != null) n.put("ramUsed", l.ramUsed);
        if (l.ramTotal != null) n.put("ramTotal", l.ramTotal);
        if (l.uptime != null) n.put("uptime", l.uptime);
        if (l.foregroundApp != null) n.put("foregroundApp", l.foregroundApp);
        if (l.foregroundTitle != null) n.put("foregroundTitle", l.foregroundTitle);
        if (l.alert != null) n.put("alert", l.alert);
        n.put("activeSessions", l.activeSessions);
        if (l.batteryLevel != null) n.put("batteryLevel", l.batteryLevel);
        if (l.charging != null) n.put("charging", l.charging);
        if (l.chargeSource != null) n.put("chargeSource", l.chargeSource);
        if (l.batteryTempC != null) n.put("batteryTempC", l.batteryTempC);
        if (l.thermalStatus != null) n.put("thermalStatus", l.thermalStatus);
        if (l.storageUsed != null) n.put("storageUsed", l.storageUsed);
        if (l.storageTotal != null) n.put("storageTotal", l.storageTotal);
        if (l.screenInteractive != null) n.put("screenInteractive", l.screenInteractive);
        if (l.powerSaveMode != null) n.put("powerSaveMode", l.powerSaveMode);
        if (l.networkType != null) n.put("networkType", l.networkType);
        if (l.networkMetered != null) n.put("networkMetered", l.networkMetered);
        if (l.vpnActive != null) n.put("vpnActive", l.vpnActive);
        if (l.managementMode != null) n.put("managementMode", l.managementMode);
        if (l.securityPatch != null) n.put("securityPatch", l.securityPatch);
        if (l.deviceEncrypted != null) n.put("deviceEncrypted", l.deviceEncrypted);
        if (l.screenLockEnforced != null) n.put("screenLockEnforced", l.screenLockEnforced);
        if (l.usageAccessGranted != null) n.put("usageAccessGranted", l.usageAccessGranted);
        if (l.accessibilityEnabled != null) n.put("accessibilityEnabled", l.accessibilityEnabled);
        if (l.securityLoggingActive != null) n.put("securityLoggingActive", l.securityLoggingActive);
        if (l.networkLoggingActive != null) n.put("networkLoggingActive", l.networkLoggingActive);
        if (l.telemetryMode != null) n.put("telemetryMode", l.telemetryMode);
        if (l.lastTelemetryAt != null) n.put("lastTelemetryAt", l.lastTelemetryAt.toString());
        if (l.battery != null) n.put("battery", l.battery);
        if (l.network != null) n.put("network", l.network);
        if (l.formFactor != null) n.put("formFactor", l.formFactor);
        if (l.controlEnabled != null) n.put("controlEnabled", l.controlEnabled);
        return n;
    }

    public void deviceChanged(Device d) {
        ObjectNode m = json.createObjectNode();
        m.put("type", "device_update");
        m.set("device", view(d));
        broadcast(m);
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
        if (old != null && old.isOpen()) try { old.close(); } catch (Exception ignored) { }
        live(deviceId).online = true;
        devices.findById(deviceId).ifPresent(d -> {
            d.ip = remoteIp;
            d.lastSeen = Instant.now();
            devices.save(d);
            deviceChanged(d);
            send(ws, Map.of("type", "welcome", "deviceId", d.id, "name", nz(d.name, d.hostname),
                    "lab", nz(d.lab, ""), "iceServers", iceServers()));
            if ("android".equalsIgnoreCase(d.platform)) {
                send(ws, policyService.toAgentMessage(policyService.current()));
            }
            pushRequestsToAgent(d.id);
        });
        log.info("Agent {} connected from {}", deviceId, remoteIp);
    }

    public void agentDisconnected(long deviceId, WebSocketSession raw) {
        WebSocketSession cur = agents.get(deviceId);
        if (cur != null && cur.getId().equals(raw.getId())) agents.remove(deviceId);
        else if (cur != null) return; // a newer connection replaced this one
        LiveState l = live(deviceId);
        l.online = false;
        l.activeSessions = 0;
        sessions.values().removeIf(s -> {
            if (s.deviceId() != deviceId) return false;
            Console c = consoles.get(s.consoleWsId());
            if (c != null) send(c.ws(), Map.of("type", "signal", "sessionId", s.id(), "deviceId", deviceId, "kind", "end"));
            return true;
        });
        devices.findById(deviceId).ifPresent(d -> { d.lastSeen = Instant.now(); devices.save(d); deviceChanged(d); });
        log.info("Agent {} disconnected", deviceId);
    }

    public void agentMessage(long deviceId, JsonNode m) {
        String type = m.path("type").asText();
        switch (type) {
            case "hello" -> devices.findById(deviceId).ifPresent(d -> {
                d.hostname = text(m, "hostname", d.hostname);
                d.os = text(m, "os", d.os);
                d.platform = java.util.Optional.ofNullable(text(m, "platform", d.platform)).map(x -> x.toLowerCase(Locale.ROOT)).orElse(null);
                d.agentVersion = text(m, "agentVersion", d.agentVersion);
                d.agentHash = text(m, "agentHash", d.agentHash);
                if (d.name == null || d.name.isBlank()) d.name = d.hostname;
                LiveState l = live(deviceId);
                if (m.hasNonNull("managementMode")) l.managementMode = text(m, "managementMode", l.managementMode);
                if (m.hasNonNull("telemetryMode")) l.telemetryMode = text(m, "telemetryMode", l.telemetryMode);
                devices.save(d);
                deviceChanged(d);
                if ("android".equalsIgnoreCase(d.platform)) {
                    sendToAgent(deviceId, policyService.toAgentMessage(policyService.current()));
                }
            });
            case "heartbeat" -> handleHeartbeat(deviceId, m);
            case "activity_logs" -> handleActivityLogs(deviceId, m);
            case "thumbnail" -> {
                LiveState l = live(deviceId);
                l.thumbnail = m.path("jpeg").asText(null);
                l.thumbnailAt = Instant.now();
                if (l.thumbnail != null) broadcast(Map.of("type", "thumbnail", "deviceId", deviceId, "jpeg", l.thumbnail));
            }
            case "command_result" -> {
                ObjectNode r = m.deepCopy();
                r.put("deviceId", deviceId);
                commandResultListeners.forEach(l -> l.accept(r));
                broadcast(r);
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

    public void ingestHttpTelemetry(Device d, JsonNode payload, String remoteIp) {
        if (remoteIp != null && !remoteIp.isBlank()) {
            d.ip = remoteIp;
        }
        if (payload.has("heartbeat") && payload.get("heartbeat").isObject()) {
            handleHeartbeat(d.id, payload.get("heartbeat"));
        } else {
            d.lastSeen = Instant.now();
            devices.save(d);
            deviceChanged(d);
        }
        if (payload.has("events")) {
            handleActivityLogs(d.id, payload);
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
        l.lastTelemetryAt = Instant.now();

        if (m.hasNonNull("batteryLevel")) l.batteryLevel = m.get("batteryLevel").asInt();
        if (m.hasNonNull("charging")) l.charging = m.get("charging").asBoolean();
        if (m.hasNonNull("chargeSource")) l.chargeSource = text(m, "chargeSource", null);
        if (m.hasNonNull("batteryTempC")) l.batteryTempC = m.get("batteryTempC").asDouble();
        if (m.hasNonNull("thermalStatus")) l.thermalStatus = text(m, "thermalStatus", null);
        if (m.hasNonNull("storageUsed")) l.storageUsed = m.get("storageUsed").asLong();
        if (m.hasNonNull("storageTotal")) l.storageTotal = m.get("storageTotal").asLong();
        if (m.hasNonNull("screenInteractive")) l.screenInteractive = m.get("screenInteractive").asBoolean();
        if (m.hasNonNull("powerSaveMode")) l.powerSaveMode = m.get("powerSaveMode").asBoolean();
        if (m.hasNonNull("networkType")) l.networkType = text(m, "networkType", null);
        if (m.hasNonNull("networkMetered")) l.networkMetered = m.get("networkMetered").asBoolean();
        if (m.hasNonNull("vpnActive")) l.vpnActive = m.get("vpnActive").asBoolean();
        if (m.hasNonNull("managementMode")) l.managementMode = text(m, "managementMode", null);
        if (m.hasNonNull("securityPatch")) l.securityPatch = text(m, "securityPatch", null);
        if (m.hasNonNull("deviceEncrypted")) l.deviceEncrypted = m.get("deviceEncrypted").asBoolean();
        if (m.hasNonNull("screenLockEnforced")) l.screenLockEnforced = m.get("screenLockEnforced").asBoolean();
        if (m.hasNonNull("usageAccessGranted")) l.usageAccessGranted = m.get("usageAccessGranted").asBoolean();
        if (m.hasNonNull("accessibilityEnabled")) l.accessibilityEnabled = m.get("accessibilityEnabled").asBoolean();
        if (m.hasNonNull("securityLoggingActive")) l.securityLoggingActive = m.get("securityLoggingActive").asBoolean();
        if (m.hasNonNull("networkLoggingActive")) l.networkLoggingActive = m.get("networkLoggingActive").asBoolean();
        if (m.hasNonNull("telemetryMode")) l.telemetryMode = text(m, "telemetryMode", null);
        // Optional mobile telemetry; PC agents never send these, so they stay null for PCs.
        l.battery = m.has("battery") && m.get("battery").canConvertToInt() ? Math.max(0, Math.min(100, m.get("battery").asInt())) : null;
        l.network = m.has("network") ? trunc(m.get("network").asText(null), 40) : null;
        l.formFactor = m.has("formFactor") ? trunc(m.get("formFactor").asText(null), 12) : null;
        l.controlEnabled = m.has("controlEnabled") ? m.get("controlEnabled").asBoolean() : null;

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
                broadcast(Map.of("type", "alert", "deviceId", deviceId, "device", deviceLabel(d), "message", alert));
            }
            deviceChanged(d);
        });
    }

    private static final Set<String> LOG_CATEGORIES = Set.of("APP_USAGE", "SCREEN_STATE", "SECURITY", "NETWORK", "POLICY");

    private void handleActivityLogs(long deviceId, JsonNode m) {
        JsonNode events = m.path("events");
        if (!events.isArray() || events.isEmpty()) return;
        List<DeviceActivityLog> batch = new ArrayList<>();
        int count = 0;
        for (JsonNode ev : events) {
            if (++count > 100) break;
            String cat = ev.path("category").asText("APP_USAGE").trim().toUpperCase(Locale.ROOT);
            if (!LOG_CATEGORIES.contains(cat)) cat = "POLICY";
            String eventType = text(ev, "eventType", "EVENT");
            if (eventType == null || eventType.isBlank()) continue;

            DeviceActivityLog row = new DeviceActivityLog();
            row.deviceId = deviceId;
            String ts = ev.path("timestamp").asText(null);
            if (ts != null && !ts.isBlank()) {
                try { row.timestamp = Instant.parse(ts); } catch (Exception ignored) { row.timestamp = Instant.now(); }
            }
            row.category = cat;
            row.eventType = eventType.length() > 64 ? eventType.substring(0, 64) : eventType;
            row.packageName = text(ev, "packageName", null);
            row.appLabel = text(ev, "appLabel", null);
            String det = ev.path("details").asText(null);
            row.details = det == null || det.isBlank() ? null : (det.length() > 1000 ? det.substring(0, 1000) : det);
            row.sourceFramework = text(ev, "sourceFramework", "UsageStatsManager");
            batch.add(row);
        }
        if (batch.isEmpty()) return;
        List<DeviceActivityLog> saved = activityLogs.saveAll(batch);
        broadcast(Map.of("type", "activity_log_batch", "deviceId", deviceId, "events", saved));
    }

    public void broadcastMonitoringPolicy(MonitoringPolicy p) {
        Map<String, Object> msg = policyService.toAgentMessage(p);
        devices.findAll().stream()
                .filter(d -> "android".equalsIgnoreCase(d.platform) && isOnline(d.id))
                .forEach(d -> sendToAgent(d.id, msg));
        broadcast(Map.of("type", "monitoring_policy", "policy", p));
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
        broadcast(Map.of("type", "request_new", "request", r));
        send(agents.get(deviceId), Map.of("type", "notice", "level", "info", "message", "Request #" + r.id + " sent to the lab admin."));
        pushRequestsToAgent(deviceId);
    }

    public void pushRequestsToAgent(long deviceId) {
        send(agents.get(deviceId), Map.of("type", "requests", "items", requests.findByDeviceIdOrderByIdDesc(deviceId)));
    }

    public void requestUpdated(SoftwareRequest r) {
        broadcast(Map.of("type", "request_update", "request", r));
        if (r.deviceId != null) {
            send(agents.get(r.deviceId), Map.of("type", "notice", "level", "info",
                    "message", "Request #" + r.id + " (" + r.software + ") is now " + r.status
                            + (r.reply != null && !r.reply.isBlank() ? ": " + r.reply : "")));
            pushRequestsToAgent(r.deviceId);
        }
    }

    /** @return false if the agent is offline. */
    public boolean sendToAgent(long deviceId, Object msg) {
        WebSocketSession ws = agents.get(deviceId);
        if (ws == null || !ws.isOpen()) return false;
        send(ws, msg);
        return true;
    }

    // ------------------------------------------------------------------ consoles

    public void consoleConnected(WebSocketSession raw, UserPrincipal user) {
        WebSocketSession ws = wrap(raw);
        consoles.put(raw.getId(), new Console(ws, user));
        List<ObjectNode> list = devices.findAll().stream().map(this::view).toList();
        send(ws, Map.of("type", "devices", "devices", list, "user", user.username(), "role", user.role().name(),
                "iceServers", iceServers()));
        live.forEach((id, l) -> {
            if (l.thumbnail != null) send(ws, Map.of("type", "thumbnail", "deviceId", id, "jpeg", l.thumbnail));
        });
    }

    public void consoleDisconnected(WebSocketSession raw) {
        consoles.remove(raw.getId());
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
            default -> log.debug("unknown console message {}", type);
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
        if (wantControl && !c.user().atLeast(Role.OPERATOR)) {
            send(c.ws(), Map.of("type", "session_error", "deviceId", deviceId, "message", "Your role can only view, not control"));
            return;
        }
        if ("camera".equals(sessionMode) && !c.user().atLeast(Role.OPERATOR)) {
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
