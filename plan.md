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
   │ (agent-windows/, Java 21;    │      │ (Kotlin, inside the      │
   │  also bundled in the console │      │  controller-app APK)     │
   │  app folder as "Device mode")│      │                          │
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
| Web (Chrome/Edge/Firefox/Safari) | ✅ Flutter web, served by the server | ❌ a browser cannot inject input or manage processes |
| Windows | ✅ web console; native Flutter build needs Visual Studio "Desktop C++" workload | ✅ Java agent, standalone or bundled in the console app ("Device mode") |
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

---

## 9. Version 2: commercial architecture (public users + institutions)

Version 1 (above) is a working LAN-first system for university labs. Version 2 turns it into a
product for **public users** (connect by ID, like AnyDesk or TeamViewer) and **institutions**
(labs, companies, MSPs), with SSO, multi-tenancy, a global relay network and end-to-end encryption.

```
            ┌──────────────── CLOUD / ON-PREM CONTROL PLANE ─────────────────┐
            │  Keycloak (SSO, MFA)   API (Spring Boot, Java 21)  AI (LangGraph)│
            │  PostgreSQL · Redis · NATS · ClickHouse · S3/MinIO              │
            │  Signaling/Presence gateway (Go)    Relay/TURN edge (Go, global)│
            └───────────────┬──────────────────────────────┬─────────────────┘
                            │ signaling (WSS, mTLS)        │ relay only if P2P fails
     ┌──────────────────────┴──────┐   P2P WebRTC (E2E)   ┌┴──────────────────────────┐
     │ CLIENT APPS (viewer)        │◄────────────────────►│ AGENTS (controlled)       │
     │ Flutter UI + Rust core      │  H.264/H.265/AV1     │ Rust service (Win/mac/Lx) │
     │ Win·mac·Linux·Android·iOS   │  + data channels     │ Kotlin (Android + Knox)   │
     │ Web admin portal (React)    │                      │                           │
     └─────────────────────────────┘                      └───────────────────────────┘
```

### 9.1 Stack

| Component | Choice | Why |
|---|---|---|
| Desktop agent | **Rust**: Windows service (SYSTEM) + per-session helper | Small single binary, no runtime, controls login screen / UAC / Ctrl+Alt+Del, unattended access |
| Screen capture | DXGI Desktop Duplication / Windows.Graphics.Capture · ScreenCaptureKit (macOS) · PipeWire (Linux) | Native, GPU-side capture |
| Encoding | Hardware H.264 / H.265 / AV1 (NVENC, QSV, AMF, VideoToolbox, VAAPI), VP9 fallback | Low latency, low CPU |
| Transport | libwebrtc via Rust bindings (e.g. LiveKit `webrtc` crate) | Browser-compatible P2P, DTLS-SRTP |
| Agent install/update | Signed MSI/MSIX (WiX), **EV code signing**, signed delta auto-update | SmartScreen / antivirus trust |
| Android agent | Kotlin: MediaProjection + Accessibility (public) · **Samsung Knox Remote Support SDK** · **Android Enterprise Device Owner + Android Management API** (institutions) | Real control on Samsung; silent install, lock, wipe, policy |
| iOS | View-only (ReplayKit broadcast) + MDM via Apple Business Manager | Apple forbids remote control |
| Viewer apps | **Flutter UI + Rust core** via `flutter_rust_bridge` | One UI for 5 platforms; Rust core shared with the agent (decode, GPU render, input, file transfer, crypto) |
| Admin portal | **React + TypeScript (Next.js)** | Large data grids, SSO redirects, fast load; browser viewer uses native WebRTC |
| Core API | **Spring Boot 3 / Java 21** (evolved from v1) | Existing code + virtual threads |
| Signaling & presence | **Go** WebSocket gateway | 100k+ connections per node |
| Relay / TURN | **Go relay + coturn**, multi-region (Singapore, Mumbai, EU, US) | Low latency when P2P fails |
| Connect by ID | 9-digit device ID + one-time password | Public users need no account |
| Database | **PostgreSQL** with row-level security (multi-tenant) | Orgs, devices, policies |
| Cache / events | **Redis** (presence) + **NATS** (cross-node events) | Horizontal scaling |
| Analytics | **ClickHouse** | Session logs, reports, billing metering |
| Files / recordings | **S3 / MinIO** | File transfer, session recordings |
| Identity | **Keycloak** (or Zitadel): OIDC + SAML SSO (Google Workspace, Entra ID), MFA, realm per org | Institutional sales requirement |
| Device identity | Per-device Ed25519 keys, certificates from step-ca, mTLS | Strong, revocable device trust |
| Encryption | WebRTC DTLS-SRTP + key fingerprint verification (E2E) | Relay cannot see screens |
| AI (JARVIS) | Python + **LangGraph**, **Gemini Live API** (real-time voice), URDMS exposed as an **MCP server**, approval gate kept | Multi-step workflows, any AI client |
| Deployment | SaaS: Kubernetes + Helm, Cloudflare front · On-prem: single box (Docker Compose / k3s), works fully offline | Differentiator for labs |
| Observability | OpenTelemetry, Prometheus, Grafana, Loki | Ops |
| Billing | Stripe (international) + SSLCommerz / bKash (Bangladesh); per-device / per-seat licences | Revenue |
| Compliance | GDPR now; SOC 2 / ISO 27001 later | Enterprise sales |

### 9.2 What carries over from v1

| v1 | v2 |
|---|---|
| Spring Boot server | ✅ Keep and evolve (PostgreSQL, Keycloak, multi-tenancy) |
| Protocol, roles, audit, pairing, catalog, requests | ✅ Keep the concepts |
| Flutter console UI | ✅ Keep for viewer apps; add the Rust core |
| AI service | ✅ Keep; add LangGraph, Gemini Live, MCP |
| Kotlin Android agent | ✅ Keep; add Knox and Device Owner |
| Java Windows agent | 🔁 Replace with Rust (biggest single upgrade) |
| Flutter web admin | 🔁 Replace with React/Next.js portal |
| Hand-rolled JWT, H2 | 🔁 Replace with Keycloak and PostgreSQL |

### 9.3 Build order

| # | Milestone | Outcome |
|---|---|---|
| v2.1 | Rust Windows agent: service + session helper, hardware encoding, login-screen control | Biggest gain in speed and feel |
| v2.2 | Connect-by-ID, global relay, end-to-end encryption | Usable by the public over the internet |
| v2.3 | Keycloak SSO, multi-tenancy, PostgreSQL RLS | Sellable to institutions |
| v2.4 | Flutter + Rust viewers, React admin portal | Polished clients |
| v2.5 | Android Knox / Device Owner, macOS agent, Gemini Live JARVIS, billing | Feature-complete product |
| v2.6 | Code signing, auto-update, monitoring, compliance | Production-ready |

Estimate: 4–6 engineers, 9–12 months for a solid v2.0.
