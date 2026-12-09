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
    /** windows | android */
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
    @JsonIgnore
    @Column(unique = true)
    public String tokenHash;
    public Instant createdAt = Instant.now();
    public Instant lastSeen;
}
