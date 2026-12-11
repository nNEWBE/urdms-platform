package com.urdms.server.domain;

import jakarta.persistence.*;

/** Admin-approved software that may be installed remotely on Windows PCs (winget). */
@Entity
public class CatalogItem {
    @Id @GeneratedValue(strategy = GenerationType.IDENTITY)
    public Long id;
    public String name;
    @Column(unique = true)
    public String wingetId;
    public String category;
    /** Always "windows"; kept for older consoles that show it. */
    @Column(length = 20)
    public String platform = "windows";
}
