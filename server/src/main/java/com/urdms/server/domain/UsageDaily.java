package com.urdms.server.domain;

import jakarta.persistence.*;
import java.time.LocalDate;

/**
 * Per-day usage counters. metric: "online" (seconds PCs of a lab were online), "app" (seconds an app was in the
 * foreground; name = app), "session" (remote sessions; name = view|control|camera), "alert" (blocked-app alerts).
 */
@Entity
@Table(name = "usage_daily", uniqueConstraints = @UniqueConstraint(columnNames = {"usage_day", "metric", "lab", "name"}))
public class UsageDaily {
    @Id @GeneratedValue(strategy = GenerationType.IDENTITY)
    public Long id;
    @Column(name = "usage_day", nullable = false)
    public LocalDate day;
    @Column(nullable = false)
    public String metric;
    @Column(nullable = false)
    public String lab = "";
    @Column(nullable = false)
    public String name = "";
    public long amount;
}
