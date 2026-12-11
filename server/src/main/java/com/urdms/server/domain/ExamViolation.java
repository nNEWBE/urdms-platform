package com.urdms.server.domain;

import jakarta.persistence.*;
import java.time.Instant;

@Entity
public class ExamViolation {
    @Id @GeneratedValue(strategy = GenerationType.IDENTITY)
    public Long id;
    public String examId;
    public Long deviceId;
    public String deviceName;
    public String type;
    /** info | low | medium | high */
    public String severity;
    @Column(length = 1000)
    public String detail;
    public Instant at = Instant.now();
}
