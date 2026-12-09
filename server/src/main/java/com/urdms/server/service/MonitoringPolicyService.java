package com.urdms.server.service;

import com.urdms.server.domain.DeviceActivityLogRepository;
import com.urdms.server.domain.MonitoringPolicy;
import com.urdms.server.domain.MonitoringPolicyRepository;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Service;

import java.time.Instant;
import java.time.temporal.ChronoUnit;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Set;

/**
 * Manages the enterprise mobile monitoring policy and enforces OS-privacy retention limits.
 */
@Service
public class MonitoringPolicyService {
    private static final Logger log = LoggerFactory.getLogger(MonitoringPolicyService.class);
    public static final Set<String> PRIVACY_MODES = Set.of("STANDARD", "HASH_PACKAGES", "MINIMAL");

    private final MonitoringPolicyRepository repo;
    private final DeviceActivityLogRepository activityLogs;

    public MonitoringPolicyService(MonitoringPolicyRepository repo, DeviceActivityLogRepository activityLogs) {
        this.repo = repo;
        this.activityLogs = activityLogs;
    }

    public MonitoringPolicy current() {
        return repo.findById(1L).orElseGet(() -> repo.save(new MonitoringPolicy()));
    }

    public MonitoringPolicy save(MonitoringPolicy p) {
        p.id = 1L;
        p.updatedAt = Instant.now();
        return repo.save(p);
    }

    public Map<String, Object> toAgentMessage(MonitoringPolicy p) {
        Map<String, Object> m = new LinkedHashMap<>();
        m.put("type", "monitoring_policy");
        m.put("telemetryEnabled", p.telemetryEnabled);
        m.put("activityLoggingEnabled", p.activityLoggingEnabled);
        m.put("securityLogsEnabled", p.securityLogsEnabled);
        m.put("networkMetadataEnabled", p.networkMetadataEnabled);
        m.put("privacyMode", p.privacyMode);
        m.put("heartbeatIntervalSec", p.heartbeatIntervalSec);
        m.put("activityBatchIntervalSec", p.activityBatchIntervalSec);
        m.put("retentionHours", p.retentionHours);
        return m;
    }

    @Scheduled(fixedDelay = 3_600_000, initialDelay = 60_000)
    public void enforceRetention() {
        MonitoringPolicy p = current();
        Instant cutoff = Instant.now().minus(Math.max(1, p.retentionHours), ChronoUnit.HOURS);
        long deleted = activityLogs.deleteByTimestampBefore(cutoff);
        if (deleted > 0) {
            log.info("Retention cleanup removed {} activity log(s) older than {}h", deleted, p.retentionHours);
        }
    }
}

