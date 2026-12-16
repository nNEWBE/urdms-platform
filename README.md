# URDMS: Unified Remote Device Management System

URDMS monitors, views, controls and manages Windows lab PCs from a web, mobile or desktop console.
It works on a LAN with no internet and can also run over the internet.

See **[plan.md](plan.md)** for the architecture, protocol, API and roadmap.

```
server/          Core Server     Java 21 · Spring Boot · WebSocket hub · JWT/RBAC · audit · H2/PostgreSQL
agent-windows/   Windows agent   Java 21 · WebRTC screen streaming · SendInput · registry scan · winget
                 (also shipped inside the Windows console app as "Device mode")
controller-app/  Console         Flutter: Web · Android · iOS · Windows · macOS · Linux
```

---

## 1. Requirements

| Component | Needs |
|---|---|
| Server, Windows agent | JDK 21+ (tested with 25), Maven 3.9 (a copy is in `.tools/`) |
| Console (web) | Flutter 3.x. The server serves the built web app, so browsers need nothing. |
| Console (Windows app) | Visual Studio with the *Desktop development with C++* workload, plus Windows **Developer Mode** (Flutter plugins need symlinks) |
| Console (Android app) | Android SDK + Windows **Developer Mode** |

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

### Local network (no internet, no pairing codes)

1. On the teacher's PC open the Windows console and choose **Start a server on this PC** on the sign-in screen. It runs the bundled server and signs you in.
2. On each lab PC open the console, choose **Use this PC as a managed device**, then **Ask to join**. (Or run `java -jar urdms-agent.jar --enroll`; with no address it finds the server itself.)
3. The PC appears under **Lab Monitor → "PCs want to join"**. Approve it into a lab. It then shows in the list like any paired PC, and exam mode, remote control, files and folders all work.

**Ethernet only, no internet and no router.** This works too. With a plain switch, Windows gives each PC a 169.254.x.x address, and discovery, joining, remote control, files and exam mode all use those addresses. If the server PC comes back with a different address, each agent finds it again by its beacon within about a minute. It only reconnects to a server that confirms it knows that PC. Two things do need internet: installing software from the winget catalog, and app updates from the website.

The server sends a UDP broadcast on port **47808** every 2 seconds (plus mDNS), and consoles and agents listen for it. Allow UDP 47808 and TCP 8080 through the firewall on the server PC. Joining is only accepted from private/LAN addresses and always needs an admin's approval. The 6-digit code still works.

### Windows console app (one app for both roles)

The Windows console can also be a managed device. The agent is a Java program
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
* **Console app (controller only):** `cd controller-app; flutter build apk`, or just open `http://SERVER:8080` in the phone browser.
  Phones and tablets cannot be managed devices; only Windows PCs can be paired.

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
| Labs and seats | Admins create labs, set rows x seats and drag PCs onto seats (picker on phones) |
| Roles | Admin (everything), Operator, Viewer (watch only), Client (sees and controls only their own PCs); enforced in REST and WebSocket |
| Analytics | Online over time, hours per lab, top apps, alerts, sessions (24 h / 7 d / 30 d) |
| App updates | The Windows app shows an update pop-up and updates in place; agents update themselves when idle. Release: `python tools/bump-version.py minor` then `tools/release.sh [--deploy]` |
| Security | BCrypt, JWT, roles (Admin / Operator-teacher / Viewer), hashed revocable device tokens, single-use pairing codes, rate limits, full audit log, command allow-list |
| Transparency | A red "Screen viewed by …" banner on the PC and a tray icon. |

---

### Windows Firewall (no "Allow access" pop-up)

Remote sessions need inbound UDP for the agent's bundled Java. The installer (when run as administrator, `/ALLUSERS`) and `install-autostart.cmd` (as administrator) add an inbound allow rule named `URDMS Agent` and remove any saved Block rule left by a cancelled prompt. An elevated agent also re-adds it at startup. On a PC set up without admin rights, Device mode shows a hint; an administrator can fix it once with:

```powershell
netsh advfirewall firewall add rule name="URDMS Agent" dir=in action=allow program="C:\Program Files\URDMS\agent\jre\bin\javaw.exe" enable=yes profile=any
```

For a whole lab, push the same rule with Group Policy (Computer Configuration > Windows Settings > Security Settings > Windows Defender Firewall > Inbound Rules > New Rule > Program) or run the command from your deployment tool. Check with `netsh advfirewall firewall show rule name="URDMS Agent"`.

## 4a. Run it for free (no credit card)
* **Today, from your own PC:** install **Tailscale** (free) on the server PC, lab PCs and your phone (for the console), then use `http://100.x.y.z:8080` everywhere.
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
* Phones and tablets (Android, iOS) are **controllers** only; they cannot be managed devices.
