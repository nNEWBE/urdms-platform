package com.urdms.server.domain;

import jakarta.persistence.*;
import java.time.Instant;

/** A lab / room with a rows x seats grid that PCs are placed on. Devices reference it by name. */
@Entity
@Table(name = "labs")
public class Lab {
    @Id @GeneratedValue(strategy = GenerationType.IDENTITY)
    public Long id;
    @Column(unique = true, nullable = false)
    public String name;
    public int seatRows = 4;
    public int seatsPerRow = 6;
    public Instant createdAt = Instant.now();
}
