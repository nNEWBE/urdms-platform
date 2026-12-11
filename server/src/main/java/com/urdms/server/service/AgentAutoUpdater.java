package com.urdms.server.service;

import com.urdms.server.domain.Device;
import com.urdms.server.domain.DeviceRepository;
import com.urdms.server.ws.Hub;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Service;

import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.ConcurrentHashMap;

/**
 * Keeps lab PC agents on the published build without anyone pressing "Update": when an agent says hello (it just
 * started or reconnected) or a periodic sweep finds it behind, the server sends the signed update command.
 * A PC is retried at most every 15 minutes and never while someone is in a remote session on it.
 */
@Service
public class AgentAutoUpdater {
    private static final Logger log = LoggerFactory.getLogger(AgentAutoUpdater.class);
    private static final long RETRY_MS = 15 * 60_000L;

    private final AgentReleaseService releases;
    private final DeviceRepository devices;
    private final Hub hub;
    private final boolean enabled;
    private final Map<Long, Long> lastTry = new ConcurrentHashMap<>();
    private final Map<Long, Long> lastAppTry = new ConcurrentHashMap<>();
    private final AppUpdateWatcher watcher;

    public AgentAutoUpdater(AgentReleaseService releases, DeviceRepository devices,
                            @org.springframework.context.annotation.Lazy Hub hub,
                            @org.springframework.context.annotation.Lazy AppUpdateWatcher watcher,
                            @Value("${urdms.auto-update-agents:true}") boolean enabled) {
        this.releases = releases; this.devices = devices; this.hub = hub; this.enabled = enabled; this.watcher = watcher;
    }

    public void onAgentHello(Device d) { maybeUpdate(d); maybeUpdateApp(d); }

    @Scheduled(fixedDelay = 120_000, initialDelay = 60_000)
    public void sweep() {
        if (!enabled) return;
        for (Long id : hub.onlineIds()) devices.findById(id).ifPresent(d -> { maybeUpdate(d); maybeUpdateApp(d); });
    }

    /** Forgets the retry timers so the next sweep (or an immediate call) tries every PC again. */
    public void checkNow() {
        lastTry.clear();
        lastAppTry.clear();
        sweep();
    }

    /** True when the installed app on this PC is older than the published installer. */
    public boolean appBehind(Device d) {
        var m = watcher == null ? null : watcher.manifest();
        if (m == null || d.appVersion == null || d.appVersion.isBlank()) return false;
        int[] have = nums(d.appVersion), want = nums(m.path("version").asText("") + "." + m.path("build").asInt());
        if (have == null || want == null) return false;
        for (int i = 0; i < 4; i++) if (have[i] != want[i]) return have[i] < want[i];
        return false;
    }

    private static int[] nums(String s) {
        int[] v = new int[4];
        int n = 0;
        for (String p : s.trim().split("[^0-9]+")) {
            if (p.isEmpty()) continue;
            if (n < 4) v[n++] = p.length() > 9 ? 999_999_999 : Integer.parseInt(p);
        }
        return n == 0 ? null : v;
    }

    /** Asks the agent to install the newer app (console + agent) itself: it downloads the installer and runs it silently. */
    private void maybeUpdateApp(Device d) {
        if (!enabled || !appBehind(d)) return;
        if (!hub.isOnline(d.id) || hub.live(d.id).activeSessions > 0) return;
        long now = System.currentTimeMillis();
        Long last = lastAppTry.get(d.id);
        if (last != null && now - last < 30 * 60_000L) return;
        lastAppTry.put(d.id, now);
        if (hub.sendToAgent(d.id, Map.of("type", "command", "commandId", UUID.randomUUID().toString(), "action", "update_app", "args", Map.of()))) {
            log.info("Auto-update: told agent {} to install the newer app (has {})", d.id, d.appVersion);
        }
    }

    private void maybeUpdate(Device d) {
        if (!enabled || !releases.exists()) return;
        String want = releases.sha256();
        if (want == null || want.isBlank()) return;
        String have = d.agentHash == null ? "" : d.agentHash;
        if (have.isBlank() || have.equalsIgnoreCase(want)) return; // too old to report a hash, or already current
        if (!hub.isOnline(d.id) || hub.live(d.id).activeSessions > 0) return;
        long now = System.currentTimeMillis();
        Long last = lastTry.get(d.id);
        if (last != null && now - last < RETRY_MS) return;
        lastTry.put(d.id, now);
        boolean sent = hub.sendToAgent(d.id, Map.of("type", "command", "commandId", UUID.randomUUID().toString(),
                "action", "update_agent", "args", Map.of("sha256", want, "version", String.valueOf(releases.info().get("version")))));
        if (sent) log.info("Auto-update: told agent {} ({}) to move to {}", d.id, d.agentVersion, releases.info().get("version"));
    }

    /** For the Updates page: how many online PCs are behind the published build. */
    public List<Long> behind() {
        String want = releases.exists() ? releases.sha256() : "";
        return devices.findAll().stream()
                .filter(d -> hub.isOnline(d.id) && d.agentHash != null && !d.agentHash.isBlank()
                        && !want.isBlank() && !d.agentHash.equalsIgnoreCase(want))
                .map(d -> d.id).toList();
    }
}
