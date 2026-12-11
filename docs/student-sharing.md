# Student file sharing and class features

Where to find it: **Share** and **Class** in the sidebar (bottom bar on phones). Every role sees both.
Students (role `USER`) can use everything except teacher actions; teachers (`ADMIN`, `OPERATOR`) post and manage;
`VIEWER` can read and audit.

## How files move

| Route | When | Server load |
|---|---|---|
| **Direct (WebRTC data channels)** | Both devices online. Same Wi-Fi/LAN works with no internet (only the URDMS server must be reachable for the handshake). Across the internet it uses STUN, then TURN (TCP port 80 on the VPS). | None, except a few KB of signalling |
| **Server relay** | Direct route fails (the sender falls back automatically), or the classmate is offline | Upload + download, stored until expiry |
| **Share link** (`/s/<token>`) | Anyone, in any browser, no app | Upload + downloads, stored until expiry |

Direct transfers use 4 parallel data channels, 64 KB chunks, back-pressure, a full SHA-256 check by the receiver,
and resume: if the connection drops the sender reconnects (3 tries) and the receiver tells it which chunks it already
has; if it still cannot connect, the rest goes through the server. Relay uploads are 1 MiB chunks, 4 in parallel, any
order, resumable, SHA-256 checked by the server. Relay downloads support HTTP Range (resume).

Pairing: pick a nearby device (same /24 on a LAN, or same public IP), pick a classmate by name, type a 6-digit key
(valid 5 minutes, 12 tries per minute), or scan the QR code (Android camera). Every incoming file asks the receiver
first. Executable types (exe, msi, bat, ps1, jar, apk, ...) are flagged on both sides. **URDMS does not scan for
viruses**; do not describe it as protection against malware.

### Bluetooth, honestly
Browsers cannot send files over Bluetooth, and Bluetooth is 100x slower than Wi-Fi. The Android app has an
"Android share sheet" button that hands the files to Android (Quick Share / Nearby Share / Bluetooth), and it accepts
files shared into URDMS from any other app. There is no Bluetooth code path inside URDMS itself.

### Limits (admin: Share > Admin)
Master on/off, relay on/off, links on/off, max file size (default 500 MB), per-student server quota (default 1 GB),
default/max expiry (24 h / 168 h). Expired and abandoned uploads are deleted every 5 minutes. Teachers see every
transfer (who to whom, name, size, route) under Share > Admin and in the audit log.

## Class features
Notice board (pinned notices), assignments with deadline and hand-in (late hand-ins are accepted and flagged,
resubmitting replaces), class folder (teachers upload, students download), help requests (pings every teacher live,
3 open at a time per student), timetable (weekly classes and dated exams).

## Server API (all under authenticated `/api/share/**`, `/api/class/**`; WebSocket `/ws/share`; public `/s/**`)
See `server/src/main/java/com/urdms/server/share/`. Storage: `urdms.share-dir` (default `./data/share`).

## Server cost estimate

Assumptions (per student, school day; 22 school days a month). Adjust the table if your numbers differ.
- 5 file shares a day, 8 MB average (PDFs, images, small archives). 80% happen between two devices on the same
  network, so they never touch the server. The other 20% use the relay or links: 8 MB up + 8 MB down a day.
- Class folder: 10 MB downloaded a day. Hand-ins: 3 a week, 3 MB each, kept for the term (16 weeks).
- Relay files live 24 h; the rest of the system (monitoring) is small and not included.
- Of shares that go over the internet (students at home, phones on mobile data) about 15% cannot connect directly
  and use TURN. TURN carries the traffic in and out, so it counts twice.

| | 100 students | 500 | 2000 |
|---|---|---|---|
| Server egress / month (relay downloads + class files) | ~40 GB | ~200 GB | ~800 GB |
| Server ingress / month (usually free) | ~20 GB | ~100 GB | ~400 GB |
| TURN relay share (egress, if all 20% are remote) | ~2 GB | ~10 GB | ~40 GB |
| Relay storage (peak, 24 h expiry) | ~1 GB | ~4 GB | ~16 GB |
| Hand-in storage per term | ~15 GB | ~75 GB | ~290 GB |
| Concurrent connections | 100 WebSockets | 500 | 2000 |
| VPS size | 1-2 vCPU / 2 GB | 2 vCPU / 4 GB | 4 vCPU / 8 GB |
| Disk | 40 GB | 100 GB | 400 GB (or object storage for hand-ins) |

Sample monthly prices (2026 list prices, check before buying; egress is what changes the bill):

| Provider | 100 students | 500 | 2000 |
|---|---|---|---|
| Hetzner Cloud (20 TB traffic included, EU/US) | CX22 ~EUR 4 | CX32 ~EUR 8 | CCX13/CX42 ~EUR 16-25 + 400 GB volume ~EUR 18 |
| DigitalOcean (droplet includes 2-6 TB) | 2 GB $12 | 4 GB $24 | 8 GB $48 + 400 GB volume $40 |
| AWS Lightsail (bundled transfer) | $10 | $20 | $40 |
| AWS EC2 + EBS (egress $0.09/GB) | t4g.small ~$14 + $4 egress | t4g.medium ~$28 + $18 | t4g.large ~$55 + $72 + $32 disk |
| Backblaze B2 for hand-in archive (optional) | $0.09 | $0.45 | $1.80 (storage $6/TB) |

Rule of thumb: a single 2-4 GB VPS is enough up to about 500 students. At 2000 students the disk (hand-ins) and egress are
the main costs, not CPU; the server never decodes anything and file bytes stream straight from disk.

How to keep it cheap:
1. **Peer-to-peer first.** On a school network most transfers cost nothing. Keep the TURN server on the same VPS and
   cap it (about 15% of internet shares need it).
2. **Auto-expiry.** Relay files default to 24 h; link files to 24 h (max 7 days). Lower `defaultExpiryHours` and the
   per-student quota to bound storage.
3. **Quotas and size limits.** A 1 GB quota x 2000 students is the worst case ceiling (2 TB); real use is far lower
   because files are deleted on download/expiry.
4. Pick a provider with bundled traffic (Hetzner, Lightsail, DigitalOcean) rather than metered egress.
5. Put the class folder and hand-ins on a cheaper volume or object storage if they grow.
