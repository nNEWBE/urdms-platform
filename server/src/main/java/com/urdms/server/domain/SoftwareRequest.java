package com.urdms.server.domain;

import jakarta.persistence.*;
import java.time.Instant;

@Entity
@Table(name = "software_requests")
public class SoftwareRequest {
    @Id @GeneratedValue(strategy = GenerationType.IDENTITY)
    public Long id;
    public Long deviceId;
    public String deviceName;
    public String deviceIp;
    public String studentId;
    public String software;
    /** SOFTWARE_INSTALLATION | IDE_INSTALLATION | COMPILER_INSTALLATION | SOFTWARE_UPDATE | OTHER */
    public String requestType;
    @Column(length = 2000)
    public String reason;
    /** PENDING | APPROVED | REJECTED | COMPLETED */
    public String status = "PENDING";
    @Column(length = 2000)
    public String reply;
    public String handledBy;
    public Instant createdAt = Instant.now();
    public Instant updatedAt;
}
