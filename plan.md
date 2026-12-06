# URDMS — Unified Remote Device Management System

A LAN-first, internet-capable platform to **monitor, view, control and manage**
Windows PCs (and Android devices) from a web, mobile or desktop controller,
with a **JARVIS-style Gemini voice/text agent** on top.

Primary use case: university computer labs. The teacher sees a **seat map**
(row × seat), live thumbnails, and the foreground app of every PC. In the
example, the 3rd row, 2nd PC is running Candy Crush, so its seat turns red. One
click opens the live screen and takes control.

---

## 1. Architecture

```
                    ┌───────────────────────────────────────┐
                    │  CORE SERVER  (server/, Spring Boot)  │
                    │  JWT auth · RBAC · device pairing     │
                    │  WebSocket hub: signaling + commands  │
                    │  thumbnails · alerts · audit · DB     │
                    │  serves the web controller (static)   │
                    └──────┬─────────────────────┬──────────┘
          WSS /ws/agent    │                     │  REST /api/*
          WSS /ws/console  │                     │
   ┌───────────────────────┴──────┐      ┌───────┴──────────────────┐
   │ CONTROLLER (controller-app/) │◄────►│ AI SERVICE (ai-service/) │
   │ Flutter: Web · Android ·     │ HTTP │ FastAPI + Gemini tools   │
   │ Windows · iOS · macOS        │      │ approval gate for risky  │
   └──────────────┬───────────────┘      └──────────────────────────┘
                  │ WebRTC P2P  (video track + DataChannels "input")
                  │ LAN: direct host candidates · Internet: STUN/TURN
   ┌──────────────┴───────────────┐      ┌──────────────────────────┐
   │ WINDOWS AGENT                │      │ ANDROID AGENT            │
   │ (agent-windows/, Java 21)    │      │ (agent-android/, Kotlin) │
   │ webrtc-java desktop capture  │      │ MediaProjection + WebRTC │
   │ Robot/SendInput input        │      │ AccessibilityService     │
   │ OSHI stats · JNA registry    │      │ gestures                 │
   │ winget install/uninstall     │      │                          │
   └──────────────────────────────┘      └──────────────────────────┘
```

### Design rules
1. **Video never goes through the server.** It travels peer-to-peer over
   WebRTC. If no direct path exists, it falls back to a self-hosted TURN relay (coturn).
2. **The server only relays signaling.** It is the single authority for auth,
   permissions and the audit log.
3. **The AI never touches an OS.** It calls typed, allow-listed tools on the
   Core Server REST API. Destructive actions (uninstall, shutdown, restart) return
   `PENDING_CONFIRMATION`, and a human must confirm them in the UI.
4. **No stealth mode.** While a remote session is active, the agent always shows
   a visible "Being viewed by …" banner and a tray icon.
5. **LAN-first.** The whole stack runs on one lab PC with no internet. Gemini
   voice is the only feature that needs internet.

---

## 2. Tech stack

| Component | Tech |
|---|---|
| Core Server | Java 21, Spring Boot 3.5, Spring Security (JWT), Spring WebSocket, Spring Data JPA, H2 file DB (default) / PostgreSQL (profile `postgres`), JmDNS (LAN discovery) |
| Windows Agent | Java 21, webrtc-java (libwebrtc), JNA (Win32), OSHI (system stats), Java-WebSocket, Jackson |
| Controller | Flutter 3 (Dart), flutter_webrtc, web_socket_channel, http, shared_preferences, record (voice) |
| Android Agent | Kotlin, Android WebRTC SDK, MediaProjection, AccessibilityService, OkHttp WebSocket |
| AI Service | Python 3.12, FastAPI, google-genai (Gemini), httpx |
| Infra | Docker Compose: postgres, coturn (optional) |
| Build | Maven (Java), Gradle (Android), Flutter CLI, pip |

---

## 3. Protocol (shared contract)

All WebSocket messages are JSON: `{"type": "...", ...}`.

### Agent ⇄ Server (`/ws/agent?token=<deviceToken>`)
| type | direction | fields |
|---|---|---|
| `hello` | A→S | `hostname, os, platform (windows/android), agentVersion, ip` |
| `heartbeat` | A→S | `cpu, ramUsed, ramTotal, uptime, foregroundApp, foregroundTitle` |
| `thumbnail` | A→S | `jpeg` (base64, ~320 px wide) |
| `command` | S→A | `commandId, action, args{}` |
| `command_result` | A→S | `commandId, ok, output` |
| `signal` | both | `sessionId, kind (offer/answer/ice/end), sdp?, candidate?` |
| `session_start` | S→A | `sessionId, viewer, control (bool), iceServers[]` |

### Console ⇄ Server (`/ws/console?token=<jwt>`)
| type | direction | fields |
|---|---|---|
| `devices` | S→C | full device list snapshot |
| `device_update` | S→C | one device (status, stats, foreground app, alert) |
| `thumbnail` | S→C | `deviceId, jpeg` |
| `open_session` | C→S | `deviceId, control` → server sends `session_start` to the agent |
| `signal` | both | same as above, plus `deviceId` |
| `command_result` | S→C | the result of a command the console issued |
| `alert` | S→C | `deviceId, message` (blocked app detected, etc.) |

### Input DataChannel `input` (Controller → Agent, JSON)
`{t:"move",x,y}` (normalized 0..1) · `{t:"down"/"up",b:0|1|2}` ·
`{t:"wheel",dy}` · `{t:"key",code:<USB HID usage>,down}` · `{t:"text",s}` ·
`{t:"clip",s}`

### Commands (`action`)
`lock, restart, shutdown, logoff, message, list_apps, install_app, uninstall_app,
list_processes, kill_process, launch_app` (plus `cancel_shutdown`).

---

## 4. REST API (Core Server)

| Method | Path | Role |
|---|---|---|
| POST | `/api/auth/login` | public → JWT |
| GET  | `/api/me` | any |
| GET  | `/api/devices` | VIEWER+ |
| PUT  | `/api/devices/{id}` | ADMIN (name, row, seat, lab) |
| DELETE | `/api/devices/{id}` | ADMIN (revoke) |
| POST | `/api/pairing-codes` | ADMIN → 6-digit code valid for 10 min |
| POST | `/api/agents/pair` | public: code → device token |
| POST | `/api/devices/{id}/commands` | OPERATOR+ (risky ones need ADMIN) |
| GET  | `/api/commands/{id}` | OPERATOR+ |
| GET/POST/DELETE | `/api/catalog` | approved software catalog |
| GET/POST/DELETE | `/api/blocklist` | blocked process names |
| GET/POST | `/api/requests`, PUT `/api/requests/{id}` | software requests (student → admin) |
| GET  | `/api/audit` | ADMIN |
| GET/POST | `/api/users` | ADMIN |
| GET  | `/api/ice` | ICE server config |

Roles: `ADMIN` (everything) · `OPERATOR` (view, control, safe commands) · `VIEWER` (watch only).

---

## 5. Phases & status

| # | Phase | Status |
|---|---|---|
| 0 | Monorepo, protocol, plan | ✅ |
| 1 | Core Server: auth, pairing, devices, WS hub, commands, audit, catalog, blocklist, requests, mDNS | ✅ |
| 2 | Windows Agent: pairing, heartbeat, thumbnails, foreground app, commands, winget | ✅ |
| 3 | Remote desktop: WebRTC screen + DataChannel input, session banner | ✅ |
| 4 | Controller (Flutter): login, seat map, live thumbnails, alerts, device detail, remote view, catalog, requests, audit, JARVIS | ✅ Web verified. Windows/Android builds need Developer Mode (+ Visual Studio C++ for Windows) |
| 5 | AI Service: Gemini tool calling + approval gate + voice (push-to-talk) + offline fallback | ✅ offline mode verified; Gemini path needs `GEMINI_API_KEY` |
| 6 | Android Agent: pairing, heartbeat, MediaProjection screen share, gesture control | ✅ APK builds; not yet tested on a device |
| 7 | Internet mode: coturn + server on VPS + TLS reverse proxy | docs + compose ready |
| 8 | LangGraph multi-step workflows, memory | next |
| 9 | Windows service (SYSTEM) + secure-desktop/UAC control, MSI via jpackage, code signing | next |
| 10 | File transfer, multi-monitor picker, session recording (with notice) | next |

---

## 6. Running it (dev)

See `README.md` for full commands. Short version:

1. `server/` → `mvn spring-boot:run` → http://localhost:8080 (default admin `admin` / `admin123`; change it right after first login).
2. In the web console: **Devices → Add device** shows a 6-digit pairing code.
3. On each lab PC: `agent-windows/` → `mvn package` → `run-agent.cmd`, then enter the server URL and code once.
4. `ai-service/` → set `GEMINI_API_KEY` and `URDMS_SERVER`, then `uvicorn app.main:app --port 8090`.
5. Flutter controller: `flutter run -d chrome` (or `-d android`, `-d windows`).

---

## 7. Platform matrix

| Platform | Controller | Agent (controlled) |
|---|---|---|
| Web (Chrome/Edge/Firefox/Safari) | ✅ Flutter web, served by the server | — |
| Windows | ✅ web console; native Flutter build needs Visual Studio "Desktop C++" workload | ✅ Java agent |
| Android | ✅ Flutter APK | ✅ Kotlin agent (MediaProjection consent per session; Accessibility for touch) |
| iOS | ✅ Flutter (build on macOS) | ❌ (Apple doesn't allow it; view-only via ReplayKit later) |
| macOS / Linux | ✅ web / Flutter | Possible later (webrtc-java supports both) |

---

## 8. Security checklist
- BCrypt passwords, JWT (HS256, 12 h), role checks on every endpoint and WS message.
- Device tokens are random 256-bit values, stored hashed (SHA-256) on the server, and can be revoked.
- Pairing codes are single-use and expire after 10 min.
- Every command, session and login is written to the audit log.
- Commands are an allow-list. There's no arbitrary shell. `install_app` only accepts winget IDs from the approved catalog.
- WebRTC media and data are encrypted (DTLS-SRTP).
- Production: put the server behind TLS (Caddy/nginx); agents then use `wss://`.
