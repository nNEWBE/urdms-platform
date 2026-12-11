package com.urdms.server.domain;

import jakarta.persistence.*;
import java.time.Instant;

@Entity
public class CommandRecord {
    @Id
    public String id;
    public Long deviceId;
    public String action;
    @Column(length = 16000)
    public String argsJson;
    public String requestedBy;
    /** SENT | OK | FAILED | OFFLINE */
    public String status;
    @Column(length = 100000)
    public String output;
    public Instant createdAt = Instant.now();
    public Instant finishedAt;
}
