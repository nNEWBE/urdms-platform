package com.urdms.server.domain;

import jakarta.persistence.*;

/** Admin-approved software that may be installed remotely (via winget id). */
@Entity
public class CatalogItem {
    @Id @GeneratedValue(strategy = GenerationType.IDENTITY)
    public Long id;
    public String name;
    @Column(unique = true)
    public String wingetId;
    public String category;
}
