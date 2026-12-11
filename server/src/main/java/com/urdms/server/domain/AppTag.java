package com.urdms.server.domain;

import jakarta.persistence.*;

/** An administrator's category override for an installed app (matched by lower-case app name). */
@Entity
public class AppTag {
    @Id @GeneratedValue(strategy = GenerationType.IDENTITY)
    public Long id;
    @Column(unique = true, length = 300)
    public String appName;
    public String category;
}
