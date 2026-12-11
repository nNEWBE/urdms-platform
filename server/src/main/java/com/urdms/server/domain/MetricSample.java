package com.urdms.server.domain;

import jakarta.persistence.*;
import java.time.Instant;

/** One snapshot per minute of the fleet, for the analytics timeline. */
@Entity
@Table(name = "metric_sample", indexes = @Index(columnList = "at"))
public class MetricSample {
    @Id @GeneratedValue(strategy = GenerationType.IDENTITY)
    public Long id;
    public Instant at = Instant.now();
    public int total;
    public int online;
    public int sessions;
    public int alerts;
    public double avgCpu;
}
