package com.urdms.server.ws;

import java.time.Instant;

/** In-memory, non-persistent state of a connected device (refreshed by heartbeats). */
public class LiveState {
    public volatile boolean online;
    public volatile Double cpu;
    public volatile Long ramUsed;
    public volatile Long ramTotal;
    public volatile Long uptime;
    public volatile String foregroundApp;
    public volatile String foregroundTitle;
    public volatile String alert;
    public volatile String thumbnail;
    public volatile Instant thumbnailAt;
    public volatile int activeSessions;
    /** Optional mobile-agent telemetry (Android): battery %, charging, network type, phone|tablet, accessibility control on. */
    public volatile Integer battery;
    public volatile Boolean charging;
    public volatile String network;
    public volatile String formFactor;
    public volatile Boolean controlEnabled;
}
