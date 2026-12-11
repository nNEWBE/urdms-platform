package com.urdms.server.domain;

import jakarta.persistence.*;
import java.time.Instant;

/** A supervised exam running on a set of lab PCs. */
@Entity
public class ExamSession {
    @Id
    public String id;
    public String title;
    /** ACTIVE | ENDED */
    public String status = "ACTIVE";
    @Column(length = 4000)
    public String deviceIds;
    @Column(length = 20000)
    public String configJson;
    public String startedBy;
    public Instant startedAt = Instant.now();
    public Instant endsAt;
    public Instant endedAt;
    public String endedBy;
}
