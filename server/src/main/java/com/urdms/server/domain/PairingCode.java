package com.urdms.server.domain;

import jakarta.persistence.*;
import java.time.Instant;

@Entity
public class PairingCode {
    @Id
    public String code;
    public String lab;
    public Integer seatRow;
    public Integer seatCol;
    public String createdBy;
    public Instant expiresAt;
    public boolean used;
}
