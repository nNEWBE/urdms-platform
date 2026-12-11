package com.urdms.server.domain;

import com.fasterxml.jackson.annotation.JsonIgnore;
import jakarta.persistence.*;
import java.time.Instant;

@Entity
@Table(name = "client_computers")
public class Device {
    @Id @GeneratedValue(strategy = GenerationType.IDENTITY)
    public Long id;
    public String name;
    public String hostname;
    /** Reported by the agent; "windows" (phones can no longer pair). */
    public String platform;
    public String os;
    public String ip;
    public String agentVersion;
    /** SHA-256 of the agent build this device is running, so "needs update" is exact, not a version guess. */
    public String agentHash;
    public String lab = "Lab 1";
    /** Seat map position (1-based). */
    public Integer seatRow;
    public Integer seatCol;
    /** Username of the client account this PC is assigned to (null = unassigned). */
    public String ownerUsername;
    @JsonIgnore
    @Column(unique = true)
    public String tokenHash;
    /** Per-PC admin password hash (PBKDF2) required before uninstalling or disabling tamper protection. */
    @JsonIgnore
    public String uninstallPasswordHash;
    /** JSON array of {key, name}: installed apps that students must not uninstall without the uninstall password. */
    @JsonIgnore
    @Column(length = 8000)
    public String protectedAppsJson;
    /** Version of the installed URDMS app on this PC as the agent reports it, e.g. "1.2.3 (build 6)". */
    public String appVersion;
    public Instant createdAt = Instant.now();
    public Instant lastSeen;

    public boolean isTamperProtected() {
        return uninstallPasswordHash != null && !uninstallPasswordHash.isBlank();
    }
}
