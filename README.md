# URDMS: Unified Remote Device Management System

URDMS monitors, views, controls and manages lab PCs and Android devices from a web, mobile or desktop console.
It includes a Gemini-powered **JARVIS** assistant. It works on a LAN with no internet and can also run over the internet.

See **[plan.md](plan.md)** for the architecture, protocol, API and roadmap.

```
server/          Core Server     Java 21 · Spring Boot · WebSocket hub · JWT/RBAC · audit · H2/PostgreSQL
agent-windows/   Windows agent   Java 21 · WebRTC screen streaming · SendInput · registry scan · winget
                 (also shipped inside the Windows console app as "Device mode")
controller-app/  Console         Flutter: Web · Android · iOS · Windows · macOS · Linux
                 + Android agent (Kotlin, in the same app: "Device mode") · MediaProjection · WebRTC · AccessibilityService
ai-service/      JARVIS          Python · FastAPI · Gemini function calling · approval gate · voice
```

---

## 1. Requirements

| Component | Needs |
|---|---|
| Server, Windows agent | JDK 21+ (tested with 25), Maven 3.9 (a copy is in `.tools/`) |
| Console (web) | Flutter 3.x. The server serves the built web app, so browsers need nothing. |
| Console (Windows app) | Visual Studio with the *Desktop development with C++* workload, plus Windows **Developer Mode** (Flutter plugins need symlinks) |
| Console (Android app) | Android SDK + Windows **Developer Mode** |
| Android agent | Android SDK, Gradle (wrapper included) |
| JARVIS | Python 3.11+, a `GEMINI_API_KEY` for Gemini (optional; it falls back to an offline rule-based mode) |

> **Windows username with a space?** Java 25's NIO fails with *"Unable to establish loopback connection"* when the
> temp path contains a space. All `run-*.cmd` scripts already pass `-Djdk.net.unixdomain.tmpdir=%ProgramData%\URDMS\tmp`.
> For Gradle, run `set JAVA_TOOL_OPTIONS=-Djdk.net.unixdomain.tmpdir=C:/urdms-tmp` first.

---

## 2. Quick start (one PC, LAN)

```powershell
# 1) Build the web console once (the server serves it)
cd controller-app; flutter build web --release; cd ..

# 2) Start the server  ->  http://<this-PC-IP>:8080
.\run-server.cmd
```
Sign in with **admin / admin123** and **change the password** under Settings. You can also set
`URDMS_ADMIN_PASSWORD` before the first start.

```powershell
# 3) On every lab PC: build and start the agent
cd agent-windows; ..\.tools\apache-maven-3.9.16\bin\mvn -q package; .\run-agent.cmd
```
In the console, click **Lab Monitor → Add device**, set the row and seat, and enter the 6-digit code on the PC.
For a silent rollout:

```powershell
.\run-agent.cmd --pair http://192.168.1.10:8080 123456 --run
.\install-autostart.cmd        # elevated prompt: start at every logon with admin rights (needed for winget)
```

```powershell
# 4) JARVIS (optional)
cd ai-service; $env:GEMINI_API_KEY="..."; $env:URDMS_SERVER="http://localhost:8080"; .\run-ai.cmd
```

### Windows console app (one app for both roles)

The Windows console can also be a managed device, like the Android app. The agent is a Java program
(its WebRTC and Win32 parts are native), so it is **bundled inside the app folder** rather than compiled
into the .exe, and **Device mode** pairs and runs it:

```powershell
cd agent-windows; .\build-dist.cmd      # agent jar + a private Java runtime -> agent-windows\dist
cd ..\controller-app; flutter build windows --release
```

The build copies `dist\` into `build\windows\x64\runner\Release\agent\`. Ship that whole `Release`
folder; the target PC needs no Java. In the app, **Device mode** (sign-in screen: *Use this PC as a
managed device*, or the menu when signed in) pairs with a code from **Lab Monitor → Add device** and
starts the agent. Skip `build-dist.cmd` and the app still builds, but Device mode says the agent is missing.

A browser cannot be a managed device: a web page cannot inject input, list or kill processes, run
winget or lock the workstation. The web console is a controller only.

### Android
* **One app for both roles:** `cd controller-app; flutter build apk`. The **URDMS** app is the console, and its
  **Device mode** screen (on the sign-in screen: *Use this phone as a managed device*) pairs the phone as a managed device.
  Pair with a code, and enable *URDMS remote control* under Accessibility if you want touch control.
  Android asks the device user to **Allow** screen capture for every session.
  The console's **Mobile devices** page has an *Add mobile device* flow with a code and QR; see [docs/mobile-devices.md](docs/mobile-devices.md) for enrolment, what works on Android and a manual test list.
* **Console app (controller):** `cd controller-app; flutter build apk`, or just open `http://SERVER:8080` in the phone browser.

---

## 3. Features

| Area | What you get |
|---|---|
| Lab monitor | Seat map (row × seat), live thumbnails every 2 s, foreground app, CPU/RAM, online status, search, list view |
| Blocked apps | Patterns such as `candycrush` or `steam`. The seat turns red, a pop-up alert appears, and an audit entry is written. |
| Remote screen | WebRTC peer-to-peer, H.264/VP8, 60 fps target, up to 16 Mbps; under load the picture scales down to hold the frame rate; view-only or control |
| Remote control | Mouse, wheel, full keyboard (physical keys), touch (tap, two-finger scroll, right-click mode), soft-keyboard text, special keys, two-way clipboard |
| Commands | Lock, message, restart/shutdown (30 s warning, cancelable), logoff, list/kill processes, launch app |
| Software | Registry scan of installed apps (HKLM 64/32 + HKCU), **silent install from an approved winget catalog**, uninstall (MSI/quiet-uninstall aware) |
| Student requests | Tray icon on the PC → request form → admin approves/rejects/replies/**installs** → student is notified |
| Agent updates | **Admin → Updates**: publish the agent that ships with the Windows console, then push it to every lab PC that is not on that build. Each agent downloads it from its own server, checks the SHA-256 and restarts into it |
| JARVIS | Text or push-to-talk voice (Gemini), spoken replies, tool calling with **human confirmation** for risky actions, offline fallback |
| Security | BCrypt, JWT, roles (Admin / Operator-teacher / Viewer), hashed revocable device tokens, single-use pairing codes, rate limits, full audit log, command allow-list |
| Transparency | A red "Screen viewed by …" banner on the PC and a tray icon. On Android, the system consent dialog and a notification. |

---

## 4a. Run it for free (no credit card)
* **Today, from your own PC:** install **Tailscale** (free) on the server PC, lab PCs and phones, then use `http://100.x.y.z:8080` everywhere.
* **Always on:** an **Azure for Students** VM (no card) running `deploy/docker-compose.prod.yml` (Caddy HTTPS + PostgreSQL + coturn) with a free **DuckDNS** name.

Step-by-step guide: **[docs/free-hosting.md](docs/free-hosting.md)**.

---

## 4. Internet mode
1. Run the server on a VPS (or port-forward it) behind HTTPS (Caddy/nginx). Agents then use `https://…`, and `wss://` is chosen automatically.
2. Run `docker compose up -d coturn` and add it to `server/src/main/resources/application.yml`:
   ```yaml
   urdms:
     ice-servers:
       - urls: stun:your-host:3478
       - urls: turn:your-host:3478
         username: urdms
         credential: change-this-turn-password
   ```
3. Use PostgreSQL: `docker compose up -d postgres` and start the server with `SPRING_PROFILES_ACTIVE=postgres`.

---

## 5. Known limits
* Ctrl+Alt+Del and UAC prompts can't be controlled, because the agent runs in the user session. A SYSTEM service plus a session helper is on the roadmap.
* Android: silent install/uninstall and remote lock need **Device Owner** (Android Enterprise) provisioning. A normal install shows a prompt to the user.
* iOS can be a **controller** only. Apple does not allow remote control of iPhones.
