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

    public AgentAutoUpdater(AgentReleaseService releases, DeviceRepository devices,
                            @org.springframework.context.annotation.Lazy Hub hub,
                            @Value("${urdms.auto-update-agents:true}") boolean enabled) {
        this.releases = releases; this.devices = devices; this.hub = hub; this.enabled = enabled;
    }

    public void onAgentHello(Device d) { maybeUpdate(d); }

    @Scheduled(fixedDelay = 120_000, initialDelay = 60_000)
    public void sweep() {
        if (!enabled || !releases.exists()) return;
        for (Long id : hub.onlineIds()) devices.findById(id).ifPresent(this::maybeUpdate);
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
