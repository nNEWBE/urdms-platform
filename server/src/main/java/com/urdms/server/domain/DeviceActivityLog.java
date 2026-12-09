package com.urdms.server.domain;

import jakarta.persistence.*;
import java.time.Instant;

/**
 * Structured activity and security log entry reported by managed mobile devices
 * via official OS frameworks (UsageStatsManager / DevicePolicyManager) without screen capture.
 */
@Entity
@Table(name = "device_activity_logs", indexes = {
        @Index(name = "idx_activity_device_ts", columnList = "deviceId,timestamp"),
        @Index(name = "idx_activity_ts", columnList = "timestamp")
})
public class DeviceActivityLog {
    @Id @GeneratedValue(strategy = GenerationType.IDENTITY)
    public Long id;

    @Column(nullable = false)
    public Long deviceId;

    @Column(nullable = false)
    public Instant timestamp = Instant.now();

    /** APP_USAGE | SCREEN_STATE | SECURITY | NETWORK | POLICY */
    @Column(nullable = false, length = 32)
    public String category;

    @Column(nullable = false, length = 64)
    public String eventType;

    @Column(length = 255)
    public String packageName;

    @Column(length = 255)
    public String appLabel;

    @Column(length = 1000)
    public String details;

    /** UsageStatsManager | DevicePolicyManager | ConnectivityManager | AgentPolicy */
    @Column(length = 64)
    public String sourceFramework;

    public Instant createdAt = Instant.now();
}

