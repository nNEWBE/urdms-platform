package com.urdms.server.web;

import com.fasterxml.jackson.databind.JsonNode;
import com.urdms.server.domain.*;
import com.urdms.server.security.Current;
import com.urdms.server.service.AuditService;
import com.urdms.server.service.MonitoringPolicyService;
import com.urdms.server.service.Tokens;
import com.urdms.server.ws.Hub;
import jakarta.servlet.http.HttpServletRequest;
import org.springframework.data.domain.PageRequest;
import org.springframework.http.HttpStatus;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.server.ResponseStatusException;

import java.util.List;
import java.util.Locale;
import java.util.Map;

/**
 * REST endpoints for compliant background mobile telemetry ingestion,
 * structured activity logs, and enterprise privacy/monitoring policy management.
 */
@RestController
@RequestMapping("/api")
public class MobileMonitoringController {
    record PolicyUpdateReq(
            Boolean telemetryEnabled,
            Boolean activityLoggingEnabled,
            Boolean securityLogsEnabled,
            Boolean networkMetadataEnabled,
            String privacyMode,
            Integer heartbeatIntervalSec,
            Integer activityBatchIntervalSec,
            Integer retentionHours
    ) {}

    private final DeviceRepository devices;
    private final DeviceActivityLogRepository activityLogs;
    private final MonitoringPolicyService policyService;
    private final AuditService audit;
    private final Hub hub;

    public MobileMonitoringController(DeviceRepository devices, DeviceActivityLogRepository activityLogs,
                                      MonitoringPolicyService policyService, AuditService audit, Hub hub) {
        this.devices = devices;
        this.activityLogs = activityLogs;
        this.policyService = policyService;
        this.audit = audit;
        this.hub = hub;
    }

    // ------------------------------------------------------------------ console API

    @GetMapping("/devices/{id}/activity-logs")
    @PreAuthorize("hasRole('OPERATOR')")
    public List<DeviceActivityLog> activityLogs(@PathVariable long id,
                                                @RequestParam(required = false) String category,
                                                @RequestParam(defaultValue = "100") int limit) {
        devices.findById(id).orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND, "No such device"));
        int capped = Math.max(1, Math.min(limit, 200));
        PageRequest page = PageRequest.of(0, capped);
        if (category != null && !category.isBlank()) {
            return activityLogs.findByDeviceIdAndCategoryOrderByTimestampDesc(
                    id, category.trim().toUpperCase(Locale.ROOT), page);
        }
        return activityLogs.findByDeviceIdOrderByTimestampDesc(id, page);
    }

    @DeleteMapping("/devices/{id}/activity-logs")
    @PreAuthorize("hasRole('ADMIN')")
    public Map<String, Object> purgeActivityLogs(@PathVariable long id) {
        Device d = devices.findById(id).orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND, "No such device"));
        long deleted = activityLogs.deleteByDeviceId(id);
        audit.log(Current.name(), "MOBILE_LOGS_PURGED", Hub.deviceLabel(d), "deleted " + deleted + " entries");
        return Map.of("status", "purged", "deleted", deleted);
    }

    @GetMapping("/monitoring/policy")
    public MonitoringPolicy getPolicy() {
        return policyService.current();
    }

    @PutMapping("/monitoring/policy")
    @PreAuthorize("hasRole('ADMIN')")
    public MonitoringPolicy updatePolicy(@RequestBody PolicyUpdateReq req) {
        MonitoringPolicy p = policyService.current();
        if (req.telemetryEnabled() != null) p.telemetryEnabled = req.telemetryEnabled();
        if (req.activityLoggingEnabled() != null) p.activityLoggingEnabled = req.activityLoggingEnabled();
        if (req.securityLogsEnabled() != null) p.securityLogsEnabled = req.securityLogsEnabled();
        if (req.networkMetadataEnabled() != null) p.networkMetadataEnabled = req.networkMetadataEnabled();
        if (req.privacyMode() != null && !req.privacyMode().isBlank()) {
            String mode = req.privacyMode().trim().toUpperCase(Locale.ROOT);
            if (!MonitoringPolicyService.PRIVACY_MODES.contains(mode)) {
                throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "Invalid privacyMode");
            }
            p.privacyMode = mode;
        }
        if (req.heartbeatIntervalSec() != null) {
            p.heartbeatIntervalSec = Math.max(5, Math.min(req.heartbeatIntervalSec(), 300));
        }
        if (req.activityBatchIntervalSec() != null) {
            p.activityBatchIntervalSec = Math.max(15, Math.min(req.activityBatchIntervalSec(), 600));
        }
        if (req.retentionHours() != null) {
            p.retentionHours = Math.max(1, Math.min(req.retentionHours(), 8760));
        }
        p.updatedBy = Current.name();
        MonitoringPolicy saved = policyService.save(p);
        audit.log(Current.name(), "MOBILE_POLICY_UPDATED", "global",
                "privacy=" + saved.privacyMode + ", telemetry=" + saved.telemetryEnabled
                        + ", activity=" + saved.activityLoggingEnabled
                        + ", security=" + saved.securityLogsEnabled
                        + ", network=" + saved.networkMetadataEnabled);
        hub.broadcastMonitoringPolicy(saved);
        return saved;
    }

    // ------------------------------------------------------------------ background JobScheduler agent ingest

    /**
     * Allows JobScheduler-based background telemetry sync on managed mobile devices
     * when the persistent WebSocket is asleep (authenticated by device token).
     */
    @PostMapping("/agents/telemetry")
    public Map<String, Object> ingestAgentTelemetry(
            @RequestHeader(value = "X-Device-Token", required = false) String token,
            @RequestBody JsonNode payload,
            HttpServletRequest http) {
        if (token == null || token.isBlank()) {
            throw new ResponseStatusException(HttpStatus.UNAUTHORIZED, "Missing device token");
        }
        Device d = devices.findByTokenHash(Tokens.sha256(token.trim()))
                .orElseThrow(() -> new ResponseStatusException(HttpStatus.UNAUTHORIZED, "Invalid device token"));
        hub.ingestHttpTelemetry(d, payload, http.getRemoteAddr());
        return Map.of("ok", true, "policy", policyService.toAgentMessage(policyService.current()));
    }
}

