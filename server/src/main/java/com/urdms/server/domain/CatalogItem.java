package com.urdms.server.domain;

import jakarta.persistence.*;

/** Admin-approved software that may be installed remotely (Windows winget or Android APK/Play Store). */
@Entity
public class CatalogItem {
    @Id @GeneratedValue(strategy = GenerationType.IDENTITY)
    public Long id;
    public String name;
    @Column(unique = true)
    public String wingetId;
    public String category;
    /** windows | android */
    @Column(length = 20)
    public String platform = "windows";
    public String packageName;
    @Column(length = 1000)
    public String apkUrl;
}
