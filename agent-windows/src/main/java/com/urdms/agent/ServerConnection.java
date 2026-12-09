package com.urdms.agent;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.java_websocket.client.WebSocketClient;
import org.java_websocket.handshake.ServerHandshake;

import java.net.URI;
import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;
import java.util.function.Consumer;

/**
 * Persistent WebSocket connection to the Core Server with automatic reconnect (exponential backoff).
 * Sends hello, heartbeats (every 3 s) and thumbnails (every 2 s); dispatches commands and signaling.
 */
public final class ServerConnection {
    public static final String VERSION = "1.0.0";
    private static final ObjectMapper JSON = new ObjectMapper();

    private final AgentConfig cfg;
    private final CommandExecutor commands;
    private final Map<String, RemoteSession> sessions = new ConcurrentHashMap<>();
    private final ScheduledExecutorService timers = Executors.newScheduledThreadPool(2, r -> {
        Thread t = new Thread(r, "agent-timer");
        t.setDaemon(true);
        return t;
    });
    private volatile WebSocketClient ws;
    private volatile boolean connected;
    private volatile boolean revoked;
    private int backoff = 1;
    private Consumer<String> statusListener = s -> { };
    private Consumer<JsonNode> noticeListener = n -> { };
    private Consumer<JsonNode> requestsListener = n -> { };

    public ServerConnection(AgentConfig cfg) { this.cfg = cfg; this.commands = new CommandExecutor(cfg); }

    public void onStatus(Consumer<String> l) { statusListener = l; }

    public void onNotice(Consumer<JsonNode> l) { noticeListener = l; }

    public void onRequests(Consumer<JsonNode> l) { requestsListener = l; }

    public boolean isConnected() { return connected; }

    public void start() {
        connect();
        timers.scheduleWithFixedDelay(this::heartbeat, 3, 3, TimeUnit.SECONDS);
        timers.scheduleWithFixedDelay(this::thumbnail, 2, 2, TimeUnit.SECONDS);
    }

    private void connect() {
        if (revoked) return;
        try {
            ws = new WebSocketClient(new URI(cfg.wsUrl())) {
                @Override
                public void onOpen(ServerHandshake h) {
                    connected = true;
                    backoff = 1;
                    statusListener.accept("Connected to " + cfg.serverUrl);
                    Log.info("Connected to " + cfg.serverUrl);
                    sendJson(Map.of("type", "hello", "hostname", SystemInfo.hostname(), "os", SystemInfo.osName(),
                            "platform", "windows", "agentVersion", VERSION, "agentHash", AgentUpdater.selfHash()));
                    heartbeat();
                }

                @Override
                public void onMessage(String message) {
                    try {
                        handle(JSON.readTree(message));
                    } catch (Exception e) {
                        Log.error("Bad server message", e);
                    }
                }

                @Override
                public void onClose(int code, String reason, boolean remote) {
                    connected = false;
                    sessions.values().forEach(s -> s.close(false));
                    sessions.clear();
                    if (code == 1008) {
                        revoked = true;
                        statusListener.accept("Rejected by server: " + reason + ". Re-pair this PC.");
                        Log.warn("Server rejected this device: " + reason);
                        return;
                    }
                    statusListener.accept("Disconnected - retrying in " + backoff + "s");
                    scheduleReconnect();
                }

                @Override
                public void onError(Exception ex) {
                    Log.warn("WebSocket error: " + ex.getMessage());
                }
            };
            ws.setConnectionLostTimeout(30);
            ws.connect();
        } catch (Exception e) {
            Log.error("Connect failed", e);
            scheduleReconnect();
        }
    }

    private void scheduleReconnect() {
        int delay = backoff;
        backoff = Math.min(backoff * 2, 30);
        timers.schedule(this::connect, delay, TimeUnit.SECONDS);
    }

    public boolean isRevoked() { return revoked; }

    public void sendJson(Object msg) {
        WebSocketClient c = ws;
        if (c == null || !c.isOpen()) return;
        try {
            c.send(JSON.writeValueAsString(msg));
        } catch (Exception e) {
            Log.warn("send failed: " + e.getMessage());
        }
    }

    private void heartbeat() {
        if (!connected) return;
        try {
            String[] fg = SystemInfo.foreground();
            Map<String, Object> m = new HashMap<>();
            m.put("type", "heartbeat");
            m.put("cpu", SystemInfo.cpuPercent());
            m.put("ramUsed", SystemInfo.ramUsed());
            m.put("ramTotal", SystemInfo.ramTotal());
            m.put("uptime", SystemInfo.uptimeSeconds());
            if (fg[0] != null) m.put("foregroundApp", fg[0]);
            if (fg[1] != null) m.put("foregroundTitle", fg[1]);
            sendJson(m);
        } catch (Throwable t) {
            Log.error("heartbeat failed", t);
        }
    }

    private void thumbnail() {
        if (!connected) return;
        String jpeg = SystemInfo.thumbnailBase64(360, 0.55f);
        if (jpeg != null) sendJson(Map.of("type", "thumbnail", "jpeg", jpeg));
    }

    private void handle(JsonNode m) {
        switch (m.path("type").asText()) {
            case "welcome" -> Log.info("Registered as device " + m.path("deviceId").asLong() + " (" + m.path("name").asText() + ")");
            case "command" -> {
                String id = m.path("commandId").asText();
                String action = m.path("action").asText();
                Log.info("Command " + action + " " + m.path("args"));
                commands.execute(action, m.path("args"), (ok, out) -> {
                    Map<String, Object> r = new HashMap<>();
                    r.put("type", "command_result");
                    r.put("commandId", id);
                    r.put("action", action);
                    r.put("ok", ok);
                    r.put("output", out);
                    sendJson(r);
                });
            }
            case "session_start" -> {
                String sid = m.path("sessionId").asText();
                try {
                    RemoteSession s = new RemoteSession(sid, m.path("viewer").asText("admin"), m.path("control").asBoolean(),
                            m.get("iceServers"), this::sendJson, () -> sessions.remove(sid));
                    sessions.put(sid, s);
                } catch (Throwable t) {
                    Log.error("Could not start remote session", t);
                    SessionBanner.remove(sid);
                    sendJson(Map.of("type", "signal", "sessionId", sid, "kind", "end", "error", String.valueOf(t.getMessage())));
                }
            }
            case "signal" -> {
                RemoteSession s = sessions.get(m.path("sessionId").asText());
                if (s != null) s.onSignal(m);
            }
            case "notice" -> noticeListener.accept(m);
            case "requests" -> requestsListener.accept(m.path("items"));
            default -> { }
        }
    }
}
