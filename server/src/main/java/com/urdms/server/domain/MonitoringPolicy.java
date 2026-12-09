package com.urdms.server.domain;

import jakarta.persistence.*;
import java.time.Instant;

/**
 * Enterprise privacy & telemetry policy for managed mobile devices.
 * Enforces compliant non-screen-sharing monitoring scopes and data retention.
 */
@Entity
@Table(name = "monitoring_policy")
public class MonitoringPolicy {
    @Id
    public Long id = 1L;

    public boolean telemetryEnabled = true;
    public boolean activityLoggingEnabled = true;
    public boolean securityLogsEnabled = true;
    public boolean networkMetadataEnabled = false;

    /** STANDARD | HASH_PACKAGES | MINIMAL */
    @Column(nullable = false, length = 32)
    public String privacyMode = "STANDARD";

    public int heartbeatIntervalSec = 10;
    public int activityBatchIntervalSec = 30;
    public int retentionHours = 168;

    public String updatedBy = "system";
    public Instant updatedAt = Instant.now();
}

