package com.urdms.server.domain;

import jakarta.persistence.*;
import java.time.Instant;

/** An installer (.exe / .msi) an administrator uploaded so it can be installed silently on lab PCs. */
@Entity
public class InstallerPackage {
    @Id
    public String id;
    public String name;
    public String filename;
    /** msi | inno | nsis | installshield | wix | auto | custom */
    public String kind;
    /** Silent switches; blank = the default for the kind. */
    @Column(length = 500)
    public String silentArgs;
    public String sha256;
    public long size;
    public String uploadedBy;
    public Instant uploadedAt = Instant.now();
}
