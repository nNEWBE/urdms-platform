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
    /** Last time anything arrived from the agent; the watchdog drops agents that go silent (power cut, cable pulled). */
    public volatile long lastMsgAt;
    /** Owner username, mirrored from the device row so the hub can filter without a database lookup. */
    public volatile String owner;
    /** Lab name mirrored from the device row (for per-lab analytics without a database lookup). */
    public volatile String lab;

}
