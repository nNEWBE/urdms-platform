package com.urdms.server.share;

import jakarta.persistence.*;
import java.time.Instant;

/** Singleton row (id=1) holding the admin switches and limits for file sharing. */
@Entity @Table(name = "sh_settings")
class ShSettings {
    @Id public Long id = 1L;
    public boolean enabled = true;
    public boolean relayEnabled = true;
    public boolean linksEnabled = true;
    /** Largest single relayed file, MB. */
    public long maxFileMb = 500;
    /** Per-user storage on the server (live relayed files), MB. */
    public long quotaMb = 1024;
    public int defaultExpiryHours = 24;
    public int maxExpiryHours = 168;
}

@Entity @Table(name = "sh_relay")
class ShRelay {
    @Id public String id;
    public String owner;
    public String toUser;
    public String name;
    public long size;
    public String sha256;
    public String mime;
    public boolean risky;
    /** UPLOADING, READY, DELETED */
    public String status = "UPLOADING";
    public String linkToken;
    public boolean publicLink;
    public int downloads;
    public Instant createdAt = Instant.now();
    public Instant expiresAt;
}

@Entity @Table(name = "sh_log")
class ShLog {
    @Id @GeneratedValue(strategy = GenerationType.IDENTITY) public Long id;
    public Instant at = Instant.now();
    public String sender;
    public String receiver;
    public String name;
    public long size;
    /** P2P, RELAY, LINK */
    public String mode;
    public boolean ok = true;
    public String sha256;
    public boolean risky;
}

@Entity @Table(name = "sh_notice")
class ShNotice {
    @Id @GeneratedValue(strategy = GenerationType.IDENTITY) public Long id;
    public String title;
    @Column(length = 4000) public String body;
    public String author;
    public boolean pinned;
    public Instant createdAt = Instant.now();
}

@Entity @Table(name = "sh_assignment")
class ShAssignment {
    @Id @GeneratedValue(strategy = GenerationType.IDENTITY) public Long id;
    public String title;
    @Column(length = 4000) public String description;
    public String author;
    public Instant dueAt;
    public Instant createdAt = Instant.now();
}

@Entity @Table(name = "sh_submission")
class ShSubmission {
    @Id @GeneratedValue(strategy = GenerationType.IDENTITY) public Long id;
    public Long assignmentId;
    public String student;
    public String name;
    public long size;
    public String sha256;
    public boolean late;
    @Column(length = 500) public String path;
    @Column(length = 1000) public String note;
    public Instant submittedAt = Instant.now();
}

@Entity @Table(name = "sh_help")
class ShHelp {
    @Id @GeneratedValue(strategy = GenerationType.IDENTITY) public Long id;
    public String student;
    @Column(length = 1000) public String message;
    public String place;
    /** OPEN, DONE */
    public String status = "OPEN";
    @Column(length = 1000) public String reply;
    public String handledBy;
    public Instant createdAt = Instant.now();
}

@Entity @Table(name = "sh_timetable")
class ShTimetable {
    @Id @GeneratedValue(strategy = GenerationType.IDENTITY) public Long id;
    public String title;
    /** CLASS or EXAM */
    public String kind = "CLASS";
    /** 1=Mon .. 7=Sun for weekly classes; null for one-off exams. */
    public Integer dayOfWeek;
    /** yyyy-MM-dd for one-off entries. */
    public String date;
    public String startTime;
    public String endTime;
    public String room;
    @Column(length = 500) public String notes;
}

@Entity @Table(name = "sh_classfile")
class ShClassFile {
    @Id @GeneratedValue(strategy = GenerationType.IDENTITY) public Long id;
    public String name;
    public long size;
    public String uploader;
    @Column(length = 500) public String path;
    public Instant createdAt = Instant.now();
}
