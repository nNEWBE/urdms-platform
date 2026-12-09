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

    // Enterprise mobile operational telemetry & compliance posture (populated without screen capture)
    public volatile Integer batteryLevel;
    public volatile Boolean charging;
    public volatile String chargeSource;
    public volatile Double batteryTempC;
    public volatile String thermalStatus;
    public volatile Long storageUsed;
    public volatile Long storageTotal;
    public volatile Boolean screenInteractive;
    public volatile Boolean powerSaveMode;
    public volatile String networkType;
    public volatile Boolean networkMetered;
    public volatile Boolean vpnActive;
    public volatile String managementMode;
    public volatile String securityPatch;
    public volatile Boolean deviceEncrypted;
    public volatile Boolean screenLockEnforced;
    public volatile Boolean usageAccessGranted;
    public volatile Boolean accessibilityEnabled;
    public volatile Boolean securityLoggingActive;
    public volatile Boolean networkLoggingActive;
    public volatile String telemetryMode;
    public volatile Instant lastTelemetryAt;

    /** Optional mobile-agent telemetry (Android): battery %, charging, network type, phone|tablet, accessibility control on. */
    public volatile Integer battery;
    public volatile String network;
    public volatile String formFactor;
    public volatile Boolean controlEnabled;
}
