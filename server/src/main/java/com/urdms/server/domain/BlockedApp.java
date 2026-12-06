package com.urdms.server.domain;

import jakarta.persistence.*;

/** Process-name pattern (case-insensitive substring) that raises an alert when in the foreground. */
@Entity
public class BlockedApp {
    @Id @GeneratedValue(strategy = GenerationType.IDENTITY)
    public Long id;
    @Column(unique = true)
    public String pattern;
    public String label;
}
