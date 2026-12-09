# Run URDMS for free (no credit card)

Two options. Use **A** today; add **B** when you want it always on.

| | A. Tailscale + your PC | B. Azure for Students VM |
|---|---|---|
| Cost | Free (Tailscale Personal plan) | Free ($100/year student credit, university email, no card) |
| Server is on | Only while your PC is on | 24/7 |
| Address | `http://100.x.y.z:8080` | `https://<name>.duckdns.org` |
| Setup time | ~10 min | ~45 min |

---

## A. Tailscale (use today)

Tailscale creates a private network ("tailnet") between your devices. Every device gets a stable `100.x.y.z`
address that works from any Wi-Fi, mobile data or university network. No port forwarding, no public exposure.

### 1. Sign up and install (you do this yourself)
1. Sign in with **Google or Microsoft** at <https://login.tailscale.com>. The Personal plan is free and needs no card.
2. Install Tailscale on **every device that talks to the server**:
   * **Server PC and lab PCs (Windows):** <https://tailscale.com/download/windows>. The installer asks for UAC approval; click Yes yourself. Sign in with the *same* account.
   * **Android phone:** install *Tailscale* from Google Play, sign in with the same account, accept the VPN prompt, and keep it connected.
3. On the server PC, find its tailnet address (the `100.x.y.z` one):
   ```powershell
   tailscale ip -4
   ```
   It is also shown in the Tailscale tray icon and at <https://login.tailscale.com/admin/machines>.

> Lab PCs you cannot sign in on can share one tailnet account, or you can use Tailscale's *Share node* feature on the server PC.

### 2. Let the server through the Windows firewall
Traffic from Tailscale arrives on the Tailscale adapter, which Windows treats as a *Public* network.
Open PowerShell **as administrator** (you approve UAC) once on the server PC:
```powershell
New-NetFirewallRule -DisplayName "URDMS server (Tailscale)" -Direction Inbound -Protocol TCP -LocalPort 8080 -RemoteAddress 100.64.0.0/10 -Action Allow
```
This allows port 8080 only from tailnet addresses, not from the open internet.

### 3. Start the server and point everything at the 100.x address
```powershell
.\run-server.cmd
```
Replace `100.x.y.z` with the address from step 1.

| Where | What to do |
|---|---|
| **Console app (phone or PC)** | On the login screen set *Server address* to `http://100.x.y.z:8080`. The app remembers it (even after a failed login). |
| **Console, web** | Open `http://100.x.y.z:8080` in a browser on any tailnet device. The address fills itself in. |
| **Windows agent** | `.\run-agent.cmd --pair http://100.x.y.z:8080 123456 --run` (code from *Lab Monitor → Add device*) |
| **Android agent** | Enter `http://100.x.y.z:8080` and the 6-digit code, tap *Pair this device*. |

### What the code needs (checked)
* **CORS / allowed origins:** the server allows every origin and WebSocket origin (`"*"`; bearer tokens, no cookies), so a `100.x` address needs no configuration.
* **Plain `http://`:** both Android apps already permit cleartext traffic. Tailscale encrypts the traffic itself (WireGuard).
* **Binding:** Spring Boot listens on all interfaces, so the Tailscale adapter is covered.
* **mDNS discovery** (`_urdms._tcp`) is LAN multicast and does **not** cross a tailnet. Always type the address and use `--pair http://100.x.y.z:8080`. Discovery still works on the lab LAN.
* **WebRTC / ICE:** with `urdms.ice-servers: []` both peers exchange *host candidates* from every network adapter. Each side has a `100.x` adapter, so they connect directly over the tailnet (Tailscale does the NAT traversal). **No TURN server is needed.**
  This follows from how WebRTC gathers candidates; it has not been confirmed on a real tailnet yet (see the report in the commit / session notes).

### Troubleshooting
* *Cannot reach server*: on the phone confirm Tailscale shows *Connected* and open `http://100.x.y.z:8080` in the phone browser. If that fails, recheck the firewall rule (step 2) and that the server is running.
* Remote screen stays black/connecting: add a public STUN fallback in `server/src/main/resources/application.yml`
  (`urdms.ice-servers: [{urls: "stun:stun.l.google.com:19302"}]`), or use option B, which ships its own TURN relay.
* Slow: run `tailscale status`; "relay" means traffic goes through Tailscale's DERP relay (works, slower).

---

## B. Always on: Azure for Students + DuckDNS + Caddy

Stack (all in `deploy/`): **Caddy** (automatic HTTPS), the **server**, **PostgreSQL**, and **coturn** (TURN relay, so
remote sessions work between different networks without Tailscale).

### 1. Azure for Students (you do this yourself)
1. Go to <https://azure.microsoft.com/free/students> and sign in with your **university email**. Verification needs no credit card; you get about $100 credit for 12 months.
2. Portal → *Virtual machines* → *Create*:
   * Image **Ubuntu Server 24.04 LTS**, size **B2s** (2 GB RAM, recommended) or **B1s** (1 GB, works with swap, see below).
   * Authentication: SSH public key (download the `.pem`) or a password.
   * Inbound ports: **SSH (22)**, **HTTP (80)**, **HTTPS (443)**.
3. After creation, VM → *Networking* → *Add inbound port rule* for each of these (source *Any*):

   | Port | Protocol | Why |
   |---|---|---|
   | 80, 443 | TCP (443 also UDP) | Caddy / HTTPS |
   | 3478 | UDP **and** TCP | STUN/TURN |
   | 49160-49200 | UDP | TURN relay range |

4. Note the VM's **public IP** (Overview) and make it static: *Public IP address* → *Configuration* → Assignment **Static**.
5. Watch the credit in *Cost Management*; deallocate the VM when you do not need it.

### 2. Free domain with DuckDNS
Sign in at <https://www.duckdns.org> with Google/GitHub, create a subdomain (e.g. `mylab`) and set its *current ip* to the VM's public IP.
Your address is `https://mylab.duckdns.org`.

### 3. Prepare the VM
```bash
ssh azureuser@<VM public IP>
curl -fsSL https://get.docker.com | sudo sh
sudo usermod -aG docker $USER && newgrp docker
```
On a 1 GB VM (B1s) add swap so the image build and the server fit in memory:
```bash
sudo fallocate -l 2G /swapfile && sudo chmod 600 /swapfile && sudo mkswap /swapfile && sudo swapon /swapfile
echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
```
Ubuntu's firewall (`ufw`) is off by default; if you enabled it, allow the same ports as in the table.

### 4. Deploy
On the VM:
```bash
git clone <your repo URL> urdms && cd urdms/deploy
cp .env.example .env && nano .env
```
Change `DOMAIN`, `PUBLIC_IP` and **every** `CHANGE_ME` value. `openssl rand -base64 48` makes a good JWT secret. `.env` is git-ignored.

Web console (recommended; the server serves it at `/`). On your PC:
```powershell
cd controller-app; flutter build web --release
scp -r build/web/* azureuser@<VM public IP>:~/urdms/deploy/web/
```
Start everything on the VM:
```bash
docker compose -f docker-compose.prod.yml up -d --build
docker compose -f docker-compose.prod.yml logs -f server
```
The first build takes several minutes (Maven downloads dependencies). Wait for `Started UrdmsServerApplication`.
Caddy fetches the HTTPS certificate on the first request; ports 80 and 443 must be reachable.

### 5. Point the apps at it
* Open `https://mylab.duckdns.org` and sign in as `admin` with your `URDMS_ADMIN_PASSWORD`.
* Console apps: *Server address* = `https://mylab.duckdns.org`.
* Windows agent: `.\run-agent.cmd --pair https://mylab.duckdns.org 123456 --run`. Android agent: same URL on the pairing screen.
* `wss://` is chosen automatically for `https://`. The TURN credentials reach the apps through the server (`deploy/application.yml`).

### Update, backup, stop
```bash
git pull && docker compose -f docker-compose.prod.yml up -d --build        # update
docker compose -f docker-compose.prod.yml exec postgres pg_dump -U urdms urdms > backup.sql
docker compose -f docker-compose.prod.yml down                             # stop (data volumes are kept)
```

### Secrets to change (all in `deploy/.env`)
`URDMS_JWT_SECRET`, `URDMS_ADMIN_PASSWORD`, `POSTGRES_PASSWORD`, `TURN_PASSWORD` (and `TURN_USER`). Never commit `.env`.

### Notes
* The server heap is capped at 384 MB (`JAVA_OPTS`); B1s is tight, B2s is comfortable.
* Azure's free credit lasts 12 months or until used up; the VM then stops. Tailscale (option A) stays free.
