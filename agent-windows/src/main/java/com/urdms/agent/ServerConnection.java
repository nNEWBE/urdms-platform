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
 * Sends hello, heartbeats (every 3 s) and thumbnails (as often as the server asks: only while a
 * console shows this PC; every 2 s with an older server that never asks); dispatches commands and signaling.
 */
public final class ServerConnection {
    public static final String VERSION = "1.3.11";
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
    /** Failed attempts in a row; after a few, a LAN server is looked for again (its address may have changed). */
    private volatile int failures;
    private volatile long lastRediscoverAt;
    /** Bumped for every connection attempt; callbacks of an attempt that was superseded are ignored. */
    private final java.util.concurrent.atomic.AtomicInteger generation = new java.util.concurrent.atomic.AtomicInteger();
    private final java.util.concurrent.atomic.AtomicBoolean reconnectPending = new java.util.concurrent.atomic.AtomicBoolean();
    private volatile long attemptStartedAt;
    private volatile long lastTrafficAt;
    private Consumer<String> statusListener = s -> { };
    private Consumer<JsonNode> noticeListener = n -> { };
    private Consumer<JsonNode> requestsListener = n -> { };

    public ServerConnection(AgentConfig cfg) {
        this.cfg = cfg;
        this.commands = new CommandExecutor(cfg);
        AgentUpdater.progressSink = this::sendJson;
        AppSelfUpdate.idle = sessions::isEmpty;
    }

    public void onStatus(Consumer<String> l) { statusListener = l; }

    public void onNotice(Consumer<JsonNode> l) { noticeListener = l; }

    public void onRequests(Consumer<JsonNode> l) { requestsListener = l; }

    public boolean isConnected() { return connected; }

    public void start() {
        connect();
        timers.scheduleWithFixedDelay(this::heartbeat, 3, 3, TimeUnit.SECONDS);
        timers.scheduleWithFixedDelay(this::thumbnail, 1, 1, TimeUnit.SECONDS);
        timers.scheduleWithFixedDelay(this::watchdog, 10, 10, TimeUnit.SECONDS);
    }

    /**
     * Last line of defence for "the PC is on and online but the console still shows it offline": whatever went
     * wrong in a callback (a connect that never completes, a missed close event, a network that came up late
     * after boot), this notices a connection that is not working and starts a fresh one.
     */
    private void watchdog() {
        try {
            if (revoked) return;
            long now = System.currentTimeMillis();
            if (connected) {
                // The server answers pings; silence for a minute means the link is dead even if TCP says it is open.
                if (lastTrafficAt > 0 && now - lastTrafficAt > 60_000) {
                    Log.warn("No traffic from the server for 60 s - reconnecting");
                    forceReconnect();
                }
            } else if (!reconnectPending.get() && now - attemptStartedAt > 45_000) {
                Log.warn("Not connected and no attempt in progress - reconnecting");
                forceReconnect();
            }
        } catch (Throwable t) {
            Log.error("watchdog failed", t);
        }
    }

    private void forceReconnect() {
        WebSocketClient old = ws;
        generation.incrementAndGet();
        connected = false;
        if (old != null) try { old.close(); } catch (Exception ignored) { }
        sessions.values().forEach(s -> s.close(false));
        sessions.clear();
        backoff = 1;
        reconnectPending.set(false);
        timers.execute(this::connect);
    }

    private void connect() {
        if (revoked) return;
        reconnectPending.set(false);
        attemptStartedAt = System.currentTimeMillis();
        final int gen = generation.incrementAndGet();
        try {
            ws = new WebSocketClient(new URI(cfg.wsUrl()), new org.java_websocket.drafts.Draft_6455(), null, 15_000) {
                @Override
                public void onOpen(ServerHandshake h) {
                    if (gen != generation.get()) { close(); return; }
                    connected = true;
                    lastTrafficAt = System.currentTimeMillis();
                    backoff = 1;
                    failures = 0;
                    thumbIntervalMs = 2000; // until the server says otherwise (an older server never does)
                    statusListener.accept("Connected to " + cfg.serverUrl);
                    Log.info("Connected to " + cfg.serverUrl);
                    sendJson(Map.of("type", "hello", "hostname", SystemInfo.hostname(), "os", SystemInfo.osName(),
                            "platform", "windows", "agentVersion", VERSION, "agentHash", AgentUpdater.selfHash(),
                            "appVersion", AppSelfUpdate.installedVersionText()));
                    heartbeat();
                }

                @Override
                public void onWebsocketPong(org.java_websocket.WebSocket conn, org.java_websocket.framing.Framedata f) {
                    lastTrafficAt = System.currentTimeMillis(); // the library pings every 20 s
                    super.onWebsocketPong(conn, f);
                }

                @Override
                public void onMessage(String message) {
                    if (gen != generation.get()) return;
                    lastTrafficAt = System.currentTimeMillis();
                    try {
                        handle(JSON.readTree(message));
                    } catch (Exception e) {
                        Log.error("Bad server message", e);
                    }
                }

                @Override
                public void onClose(int code, String reason, boolean remote) {
                    if (gen != generation.get()) return; // an attempt that was already replaced
                    connected = false;
                    sessions.values().forEach(s -> s.close(false));
                    sessions.clear();
                    // Only a real rejection is final. A proxy, a restart or a policy close must never leave the PC
                    // offline for good, so everything else just reconnects.
                    boolean rejected = code == 1008 && reason != null
                            && (reason.contains("invalid device token") || reason.contains("revoked"));
                    if (rejected) {
                        revoked = true;
                        statusListener.accept("Removed by an administrator - unpairing this PC");
                        Log.warn("Server rejected this device: " + reason);
                        Thread.ofPlatform().daemon().name("urdms-unpair").start(() -> {
                            if (!RevokedUnpair.run(cfg)) { revoked = false; scheduleReconnect(); }
                        });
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
            ws.setConnectionLostTimeout(20);
            ws.connect();
        } catch (Exception e) {
            Log.error("Connect failed", e);
            scheduleReconnect();
        }
    }

    private void scheduleReconnect() {
        if (!reconnectPending.compareAndSet(false, true)) return; // one pending retry is enough
        failures++;
        if (failures >= 3 && System.currentTimeMillis() - lastRediscoverAt > 30_000 && LanMove.isLanServer(cfg.serverUrl)) {
            lastRediscoverAt = System.currentTimeMillis();
            timers.execute(() -> {
                String moved = LanMove.find(cfg);
                if (moved != null) {
                    Log.info("The lab server moved to " + moved + " - reconnecting there");
                    cfg.serverUrl = moved;
                    try { cfg.save(); } catch (Exception e) { Log.warn("Could not save the new server address: " + e.getMessage()); }
                    backoff = 1;
                }
            });
        }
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

    /** How often the server wants a thumbnail, in ms; 0 = nobody is looking, send none. */
    private volatile long thumbIntervalMs = 2000;
    private volatile long lastThumbAt;

    private synchronized void thumbnail() {
        if (!connected) return;
        long every = thumbIntervalMs;
        long now = System.currentTimeMillis();
        if (every <= 0 || now - lastThumbAt < every - 100) return;
        lastThumbAt = now;
        String jpeg = SystemInfo.thumbnailBase64(360, 0.55f);
        if (jpeg != null) sendJson(Map.of("type", "thumbnail", "jpeg", jpeg));
    }

    private void handle(JsonNode m) {
        switch (m.path("type").asText()) {
            case "welcome" -> {
                Log.info("Registered as device " + m.path("deviceId").asLong() + " (" + m.path("name").asText() + ")");
                applyTamperConfig(m.path("tamperProtected").asBoolean(false), m.path("uninstallHash").asText(""));
                ProtectedApps.update(m.path("protectedApps"));
            }
            case "tamper_config" -> {
                applyTamperConfig(m.path("tamperProtected").asBoolean(false), m.path("uninstallHash").asText(""));
                ProtectedApps.update(m.path("protectedApps"));
            }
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
                            m.path("mode").asText("screen"), m.get("iceServers"), this::sendJson, () -> sessions.remove(sid));
                    sessions.put(sid, s);
                } catch (Throwable t) {
                    Log.error("Could not start remote session", t);
                    sendJson(Map.of("type", "signal", "sessionId", sid, "kind", "end", "error", String.valueOf(t.getMessage())));
                }
            }
            case "signal" -> {
                RemoteSession s = sessions.get(m.path("sessionId").asText());
                if (s != null) s.onSignal(m);
            }
            case "thumbnails" -> {
                long before = thumbIntervalMs;
                thumbIntervalMs = Math.max(0, m.path("intervalMs").asLong(2000));
                // Someone just started looking: send a fresh picture now rather than at the next tick.
                if (before <= 0 && thumbIntervalMs > 0) { lastThumbAt = 0; timers.execute(this::thumbnail); }
            }
            case "broadcast_start" -> BroadcastViewer.start(cfg, m);
            case "broadcast_stop" -> BroadcastViewer.stop(m.path("id").asText());
            case "notice" -> noticeListener.accept(m);
            case "requests" -> requestsListener.accept(m.path("items"));
            default -> { }
        }
    }

    private void applyTamperConfig(boolean tamperProtected, String uninstallHash) {
        if (tamperProtected) {
            TamperGuard.hardenCurrentProcess();
        }
        if (Autostart.isAdmin()) {
            try { TamperGuard.saveConfig(cfg, tamperProtected, uninstallHash); } catch (Exception ignored) { }
        }
        WatchdogService.triggerSync();
    }
}
