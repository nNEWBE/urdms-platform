# Enterprise Architecture: Compliant Background Monitoring for Managed Mobile Devices

## 1. Executive Summary & Design Principles

This document defines the enterprise architecture for URDMS background monitoring on managed mobile devices (`agent-android/`, `server/`, and `controller-app/`).

The core requirement is to collect **operational telemetry** and **structured activity logs** continuously via **official OS enterprise / administrative frameworks** without ever initializing user-facing **screen-sharing consent dialogs or screen-recording notifications**, while maintaining strict compliance with OS privacy policies.

### Core Architectural Guarantees
1. **Strict Separation of Telemetry from Screen Capture (`MediaProjection`)**
   - Background monitoring NEVER initializes `MediaProjectionManager`, `VirtualDisplay`, `ScreenCapturerAndroid`, or `FOREGROUND_SERVICE_MEDIA_PROJECTION`.
   - Screen capture remains strictly isolated inside on-demand, user-consented interactive remote-support sessions (`ProjectionActivity` + `RtcSession`).
2. **Official OS Administrative Frameworks Only**
   - **Android Enterprise / `DevicePolicyManager` (`EnterpriseAdminReceiver`)**: Supports **Device Owner** (`isDeviceOwnerApp`), **Profile Owner** (`isProfileOwnerApp`), and **Device Admin** (`isAdminActive`) modes, plus **Managed Configurations** (`RestrictionsManager`).
   - **Official App Usage Telemetry (`UsageStatsManager`)**: Collects foreground package transitions and screen/keyguard lifecycle events (`UsageEvents`) without accessibility screen-scraping or pixel capture.
   - **Official Background Execution (`JobScheduler` + `AgentService`)**: `TelemetrySyncJobService` provides Doze-compatible periodic telemetry sync, while `AgentService` runs with `FOREGROUND_SERVICE_TYPE_SPECIAL_USE` (MDM connection status, never `MEDIA_PROJECTION`) for real-time WebSocket telemetry and command dispatch.
3. **Privacy-by-Design & Data Minimization**
   - Zero capture of screen pixels, keystrokes, UI text, clipboard contents, or network packet payloads during background monitoring.
   - Configurable **Privacy Modes** (`STANDARD`, `HASH_PACKAGES`, `MINIMAL`) via server policy and Android Managed Configurations (`RestrictionsManager`):
     - `STANDARD`: Operational telemetry + package names + app labels + official OS events.
     - `HASH_PACKAGES`: Operational telemetry + SHA-256 salted/truncated package identifiers for third-party apps (still allowing system/compliance checks).
     - `MINIMAL`: Operational telemetry & security posture only (zero app/activity tracking).
   - Configurable **Retention & Purge**: Bounded local ring buffer (`ActivityLogBuffer`) for offline resilience and server-side retention/purge controls (`DELETE /api/devices/{id}/activity-logs`).
   - Full device-side transparency (`MainActivity`) and server-side audit logging (`AuditService`).

---

## 2. System Architecture

```
┌────────────────────────────────────────────────────────────────────────────┐
│                   ENTERPRISE CONTROL PLANE (server/)                       │
│                                                                            │
│  REST API: /api/monitoring/policy   /api/devices/{id}/activity-logs        │
│  WebSocket Hub (/ws/agent & /ws/console):                                  │
│    • Pushes MonitoringPolicy -> agents (`monitoring_policy`)               │
│    • Ingests telemetry `heartbeat` -> LiveState + Blocklist evaluation     │
│    • Ingests `activity_logs` batches -> DeviceActivityLog DB + live stream │
│  AuditService: records policy changes, log queries/purges, and commands    │
└──────────────────────────┬──────────────────────────────┬──────────────────┘
                           │ WSS /ws/agent                │ WSS /ws/console
                           │ (Device Token)               │ (JWT + RBAC)
┌──────────────────────────▼──────────────────────────────▼──────────────────┐
│  MANAGED MOBILE AGENT (agent-android/)       CONSOLE (controller-app/)     │
│                                                                            │
│  ┌────────────────────────────────────┐      • Mobile telemetry tiles      │
│  │ Official Admin & Policy Layer      │        (battery, network, mode,    │
│  │ • EnterpriseAdminReceiver (DPM)    │         no fake screen spinner)    │
│  │ • ManagedPolicyManager             │      • Compliance posture panel    │
│  │   (RestrictionsManager + Server)   │      • Live Activity & Security    │
│  └───────────────┬────────────────────┘        Logs tab                    │
│                  │                           • Enterprise Mobile Policy    │
│  ┌───────────────▼────────────────────┐        editor (Admin)              │
│  │ Compliant Telemetry Collectors     │      └─────────────────────────────┘
│  │ • TelemetryCollector               │
│  │   - BatteryManager / PowerManager  │
│  │   - ActivityManager / StatFs       │
│  │   - ConnectivityManager            │
│  │   - DPM Security Posture           │
│  │ • ActivityLogCollector             │
│  │   - UsageStatsManager.queryEvents  │
│  │   - DPM.retrieveSecurityLogs()     │
│  │   - DPM.retrieveNetworkLogs()      │
│  │ • ActivityLogBuffer (offline FIFO) │
│  └───────────────┬────────────────────┘
│                  │
│  ┌───────────────▼────────────────────┐
│  │ Background Schedulers              │      ┌─────────────────────────────┐
│  │ • AgentService (SPECIAL_USE FGS)   │      │ On-Demand Remote View ONLY  │
│  │ • TelemetrySyncJobService          │      │ (Isolated, user-consented)  │
│  │   (JobScheduler, Doze-friendly)    │      │ ProjectionActivity +        │
│  │ • BootReceiver                     │      │ MediaProjection + WebRTC    │
│  └────────────────────────────────────┘      └─────────────────────────────┘
└────────────────────────────────────────────────────────────────────────────┘
```

---

## 3. Official Framework Mapping & OS Privacy Compliance

| Capability | Official Framework / API | Privilege Scope | Screen-Share Notification? | Privacy Controls |
|---|---|---|---|---|
| **Device Provisioning & Policy** | `DevicePolicyManager`, `DeviceAdminReceiver`, `RestrictionsManager` | Device Owner / Profile Owner / Device Admin | **No** | Managed config overrides, audit log |
| **Operational Telemetry** (RAM, storage, battery, thermal, network type, VPN, screen interactive) | `ActivityManager`, `StatFs`, `BatteryManager`, `PowerManager`, `ConnectivityManager` | Standard app permissions (`ACCESS_NETWORK_STATE`) | **No** | No packet payload, no SSID/location if ungranted |
| **Foreground App & Usage Activity Logs** | `UsageStatsManager.queryEvents()` | `PACKAGE_USAGE_STATS` (auto-granted by Device Owner or Usage Access setting) | **No** | Respects `HASH_PACKAGES` / `MINIMAL` privacy mode |
| **Security & Network Audit Logs** | `DevicePolicyManager.retrieveSecurityLogs()` (API 24+), `retrieveNetworkLogs()` (API 26+) | Device Owner (`isDeviceOwnerApp`) | **No** | Policy toggleable (`securityLogsEnabled`, `networkMetadataEnabled`) |
| **Remote Lock & Silent App Uninstall** | `DevicePolicyManager.lockNow()`, `PackageInstaller.uninstall()` | Device Admin (`lock`), Device Owner (`uninstall`) | **No** | RBAC (`OPERATOR` / `ADMIN`) + server audit log |
| **Doze-Compatible Background Sync** | `JobScheduler` (`TelemetrySyncJobService`) + `BOOT_COMPLETED` | `RECEIVE_BOOT_COMPLETED` | **No** | Respects battery constraints & backoff |
| **Interactive Remote Screen (Separate)** | `MediaProjectionManager` + WebRTC | Explicit per-session user consent (`ProjectionActivity`) | Yes (by OS design, only during live support) | Never initialized by background monitoring |

---

## 4. Enrollment & Provisioning Modes

The mobile agent adapts cleanly across three official Android management tiers, reporting its active `managementMode` in telemetry:

1. **Device Owner (`DEVICE_OWNER`) — Recommended for Corporate/Lab-Owned Devices**
   - Provisioned via Android Enterprise QR/Zero-Touch enrollment or ADB on a freshly reset / non-accounted device:
     ```bash
     adb shell dpm set-device-owner com.urdms.agent/.EnterpriseAdminReceiver
     ```
   - Enables silent runtime permission policy (`PERMISSION_POLICY_AUTO_GRANT`), `PACKAGE_USAGE_STATS` AppOps grant, `DevicePolicyManager.setSecurityLoggingEnabled(true)`, `setNetworkLoggingEnabled(true)`, `lockNow()`, and silent `PackageInstaller` uninstalls.
2. **Profile Owner (`PROFILE_OWNER`) — Corporate Work Profile (COPE / BYOD)**
   - Separates enterprise monitoring strictly to the Managed Work Profile; personal apps and personal activity are isolated by the Android OS boundary.
3. **Device Admin / Standard (`DEVICE_ADMIN` / `STANDARD`) — Lightweight Managed Enrollment**
   - Uses `DevicePolicyManager` (`force-lock` when activated) and `UsageStatsManager` (when the user explicitly grants Usage Access in Android Settings).
   - If Usage Access is not granted, the agent still reports operational device health (`battery`, `ram`, `storage`, `network`, `posture`) without failing or prompting for screen capture.

---

## 5. Data Contracts

### 5.1 Agent → Server: Operational Telemetry (`heartbeat`)
```json
{
  "type": "heartbeat",
  "ramUsed": 3120000000,
  "ramTotal": 6442450944,
  "storageUsed": 28400000000,
  "storageTotal": 64000000000,
  "uptime": 84210,
  "batteryLevel": 82,
  "charging": true,
  "chargeSource": "AC",
  "batteryTempC": 31.4,
  "thermalStatus": "NONE",
  "screenInteractive": true,
  "powerSaveMode": false,
  "networkType": "WIFI",
  "networkMetered": false,
  "vpnActive": false,
  "foregroundApp": "com.android.chrome",
  "foregroundTitle": "Chrome · Battery 82%",
  "managementMode": "DEVICE_OWNER",
  "securityPatch": "2026-10-05",
  "deviceEncrypted": true,
  "screenLockEnforced": true,
  "usageAccessGranted": true,
  "accessibilityEnabled": false,
  "securityLoggingActive": true,
  "networkLoggingActive": false,
  "telemetryMode": "OFFICIAL_ADMIN_NO_CAPTURE"
}
```

### 5.2 Agent → Server: Batched Activity & Security Logs (`activity_logs`)
```json
{
  "type": "activity_logs",
  "events": [
    {
      "timestamp": "2026-12-09T01:40:12Z",
      "category": "APP_USAGE",
      "eventType": "APP_FOREGROUND",
      "packageName": "com.android.chrome",
      "appLabel": "Chrome",
      "details": "Foreground transition via UsageStatsManager",
      "sourceFramework": "UsageStatsManager"
    },
    {
      "timestamp": "2026-12-09T01:40:15Z",
      "category": "SECURITY",
      "eventType": "KEYGUARD_UNLOCKED",
      "packageName": "android",
      "appLabel": "System",
      "details": "Authentication succeeded",
      "sourceFramework": "DevicePolicyManager"
    }
  ]
}
```

### 5.3 Server → Agent: Enterprise Monitoring Policy (`monitoring_policy`)
```json
{
  "type": "monitoring_policy",
  "telemetryEnabled": true,
  "activityLoggingEnabled": true,
  "securityLogsEnabled": true,
  "networkMetadataEnabled": false,
  "privacyMode": "STANDARD",
  "heartbeatIntervalSec": 10,
  "activityBatchIntervalSec": 30,
  "retentionHours": 168
}
```

