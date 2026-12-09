# Remote control performance: how AnyDesk and TeamViewer do it, and how close URDMS can get

Written 2026-12-09. Audience: the project owner.

Sections 1–4 are research about AnyDesk and TeamViewer; numbers there are other people's
measurements or vendor claims, and say which. **Section 0 is measured on a real PC** with the
probe that now ships with the agent (`agent-windows/perf-probe.cmd`), and it corrected two of
my research-based predictions — noted where they appear.

---

## 0. Measured results, and what changed

### The test

`perf-probe.cmd` streams the desktop from the agent's real pipeline to a second libwebrtc peer
in the same process (the same engine as Chrome and `flutter_webrtc`), while a window scrolls
text and moves a block at 60 Hz. It reports capture rate, the encoder actually used, encode
time, the viewer's jitter-buffer delay, decode time and the worst stall.

Test PC: AMD Ryzen 7 5700U laptop, integrated Radeon graphics, 1920×1080 at 60 Hz — roughly a
lab PC with integrated graphics. Loopback means no network, so these are pipeline numbers; the
LAN adds about 1 ms. The decoder runs on the same CPU, so the CPU figures include the viewer.

### Before vs after (1080p-capable desktop, 60 Hz moving content)

| | Before | After |
|---|---|---|
| Streamed resolution | **720p** (scaled down while bandwidth ramped up) | **1080p from the first second** |
| Frames per second sent | 50 | **42–48** (median of 3 runs: 46) |
| Codec / encoder | VP8 software (libvpx) | **H.264 on the GPU** (Media Foundation, AMD) |
| Viewer jitter buffer | 14–27 ms; **121 ms** with H.264 and no fix | **0.7–0.8 ms** |
| Receive → decoded frame | 23–38 ms; **128 ms** with H.264 and no fix | **7 ms** |
| Worst stall in 10 s | 50–75 ms | 36–46 ms |
| CPU (sender + viewer together) | 3.0–3.2 cores | **2.4–2.5 cores** |

In plain words: **2.25× the pixels, about a third of the delay, less CPU**, and slightly fewer
frames per second than the 720p stream had.

### What was changed, and what each one measured as

1. **Sender-side playout delay** — the agent stamps every frame "display me within 0–40 ms" via
   the `playout-delay` RTP header extension (forced with libwebrtc's
   `WebRTC-ForceSendPlayoutDelay` field trial, which `webrtc-java` 1.0.2 exposes). Measured:
   jitter buffer **121 ms → 15 ms** on the first try, **0.7 ms** once the start bitrate was
   fixed too. This is the biggest *feel* improvement, and it works for every viewer — web,
   Windows, Android — without touching `flutter_webrtc`, which has no API for it.
2. **GPU encoding** — `HardwareVideoEncoderFactory`, already in `webrtc-java` 1.0.2. H.264 is
   offered first when the GPU encodes it; VP8 stays in the list so any viewer still connects.
   Measured at 1080p over 3 runs each: hardware **45–48 fps, 7 ms, 2.5 cores** vs software VP8
   **41–43 fps, 19–20 ms, 5 cores**. On by default; `-Durdms.video.hardware=false` turns it off.
3. **Start bitrate 10 Mbps** — the bandwidth estimate used to climb from the 3 Mbps floor and
   took ~15 s to reach sharp 1080p, scaling the picture to 720p meanwhile. Now full quality from
   the start; on a slow link the estimator backs off within a second.
4. **Capture polled at 120 Hz, sent at 60** — polling exactly at the display rate missed about
   one refresh in six (49 of 60 fps captured); polling twice as often caught 53–56 of 60.
5. **Resolution capped at 1920×1200** (was 2560×1600) — fits 16:9 and 16:10 screens.
6. **1 ms Windows timer** during sessions (`timeBeginPeriod`). Measured effect on capture was
   within noise on this PC; kept because it is free and helps on machines where the default
   15.6 ms timer tick is in force.
7. **Input**: the viewer no longer drops the last mouse position (a quick flick used to stop
   short), sends moves at up to ~120 Hz instead of 80, and desktop touchpads scroll — they
   arrive as pan gestures, which the page ignored. The agent turns small scroll steps into smooth
   sub-notch wheel input instead of a full notch per event.
8. **Live stats** — the agent logs, and sends to the viewer, what limits the stream; the
   viewer's status line now reads like `1920×1080 · 46 fps · H264 GPU · 1 ms buffer · 6400 kbps`.

### Two predictions the measurements overturned

- **Capture is not GDI.** I predicted libwebrtc's GDI default; `perf-probe --capturer` shows
  `webrtc-java` creates `ScreenCapturerWinDirectx` — DXGI Desktop Duplication, with GDI only as
  a fallback. Capture is not the disaster §1 and §5 below assumed.
- **Hardware H.264 is not automatically better.** At 720p, AMD's encoder lost to software VP8
  (43 vs 49 fps). It wins at 1080p, which is the default, so it stays on — but it is a
  per-GPU question, and the probe is how you answer it for a lab PC.

### So, is it faster than AnyDesk or TeamViewer?

Honestly: **not provably, and not at 60 fps yet.**

- **Latency** — the pipeline after capture is now ~7 ms + ~15 ms encode on this PC. That is in
  the band published measurements put AnyDesk and TeamViewer in on a LAN (20–60 ms, §3), but
  nobody, including me, has measured URDMS input-to-photon on two real machines yet. Do the
  photo test in §7 before claiming a win.
- **Frame rate** — 42–48 fps at 1080p, not 60. The ceiling is now **capture**: in every run the
  sent rate equals the captured rate, and capture alone tops out at 53–56 fps here. libwebrtc's
  DXGI capturer copies every frame from the GPU to system memory and converts it on the CPU;
  that is the remaining cost, and `webrtc-java` gives no way around it.
- **What would get to a steady 60**: capture that keeps frames on the GPU and hands them to
  the encoder directly. That is the Rust agent in `plan.md` §9 (or a custom native capturer
  fed into a `CustomVideoSource`). It is the honest remaining gap.

### Re-run it yourself

```powershell
cd agent-windows; .\perf-probe.cmd --legacy; .\perf-probe.cmd
```

On a lab PC with the console app installed, `perf-probe.cmd` is in the `agent` folder. Compare
`--hw=true` with `--hw=false` there: GPUs differ (an Intel or NVIDIA lab PC may do better or
worse than this AMD laptop).

### Full screen and voice calls

**Full screen.** The remote-control page has a full-screen button in its toolbar. **F11** also
toggles it and is never sent to the remote PC. In full screen the toolbars hide, and the remote
screen fills the display. A slim bar slides down when the pointer touches the top edge, or after
a tap on the handle on touch screens. It holds: status, talk, keyboard (mobile), special keys,
exit full screen, and end session. It hides again after 2.5 s. **Esc** leaves full screen only
in view-only mode; while controlling, Esc goes to the remote PC.

| Viewer | What "full screen" does |
| --- | --- |
| Web | Browser Fullscreen API. The browser's own Esc exit is detected and the toolbars come back |
| Windows | Borderless window covering the monitor (runner channel `urdms/window`) |
| macOS | Native full screen (`toggleFullScreen`), same channel. **Not compiled or tested here** |
| Android / iOS | Sticky immersive mode: system bars hidden, edge swipe shows them briefly |
| Linux | In-app only: the toolbars hide, the window stays as it is |

**Voice.** The talk button (mic icon) starts a two-way call over the same WebRTC connection: an
Opus audio track in each direction. Nothing new to install, and nothing goes through the server.

1. The viewer's microphone opens (the OS asks for permission the first time), and the PC's
   user hears the viewer through the PC's speakers straight away.
2. The PC shows a small always-on-top window: *"<viewer> started a voice call … Let them hear
   you?"* with **Allow microphone** / **Keep my mic off**. Closing it means no.
3. **The PC's microphone stays closed until its user clicks Allow.** They can turn it off and on
   again from the same window at any time. The banner on the PC also says "voice call (your mic
   is ON / off)". The viewer's status line shows which, too.
4. Ending the call (or the session) closes both microphones.

This was measured with `perf-probe.cmd --voice`, on real devices, in three phases. Before the
mic was attached, the received peak was 0 and no capture was running. With it attached, the peak
was 148–426 and Windows reported the PC's mic in use. After detaching, the peak was 0 again.
In every phase, the PC's speakers played the viewer's audio at 48 kHz. Echo cancellation,
noise suppression and auto-gain are on for the PC's mic.

Limits:
- **PCs without speakers** (or the agent started with `-Durdms.voice=false`) offer no audio
  channel, so the viewer shows no talk button for them. View-only sessions have no voice either.
- **The Android device agent has no voice yet.** Its offer carries no audio, so the viewer hides
  the talk button for Android devices.
- macOS and iOS viewers ask for the microphone with the new `NSMicrophoneUsageDescription`.
  The macOS sandbox also gained `network.client`, which it had been missing: without it the
  macOS viewer could not connect at all.

---

## 1. Capture — what they grab the screen with

### What exists on Windows, fastest first

1. **DXGI Desktop Duplication API** (Windows 8+). The compositor hands you the finished
   desktop surface *on the GPU*, plus a dirty-rectangle list and the mouse shape separately.
   ~3–5 ms per frame, 1.8–3.2% CPU at 60 fps in the benchmark above. If you keep the surface
   on the GPU and feed it straight to a hardware encoder, the pixels never touch system RAM.
   This is what every serious low-latency stack uses — Sunshine, Parsec, Moonlight-side hosts
   ([Sunshine's capture notes](https://deepwiki.com/qiin2333/foundation-sunshine/4.1.1-windows-capture-methods)).
2. **Windows.Graphics.Capture (WGC)** (Windows 10 1809+). Similar performance, nicer for
   single-window capture, handles some cases DXGI refuses.
3. **GDI `BitBlt`** — the legacy path. Reads the framebuffer back into CPU memory. Works
   everywhere, including the lock screen and some protected-content cases, which is why
   everyone keeps it as a fallback. Slow and CPU-hungry at high resolution.
4. **Mirror drivers** — a fake display driver that receives drawing commands. This was the
   fast path in the Windows XP/7 era. Windows 8 disabled legacy XDDM mirror drivers and
   pointed developers at Desktop Duplication instead, so mirror drivers are legacy-only now.

### What each product uses

- **TeamViewer** uses Desktop Duplication (DXGI) by default and keeps the older mirror-driver
  / GDI path as a fallback. You can see this in its own troubleshooting surface: setting
  `DisableDuplicationAPI` under `HKLM\SOFTWARE\Wow6432Node\TeamViewer` forces the legacy
  method, and that is the standard fix for "the screen cannot be captured at the moment" on
  misbehaving GPU drivers
  ([writeup](https://www.helpwire.app/blog/teamviewer-screen-cannot-be-captured-at-the-moment/)).
  When a machine's WDDM stack is broken, TeamViewer hangs at "Starting Remote Session"
  precisely because its `IDXGIOutputDuplication` path cannot enumerate adapters
  ([bug report](https://github.com/IGCIT/Intel-GPU-Community-Issue-Tracker-IGCIT/issues/1439)).
  So: DXGI primary, legacy fallback.
- **AnyDesk** does not publish its capture path, but its own requirements page is revealing:
  it asks for "Direct3D or DirectDraw graphics hardware with 32 MB or more VRAM", recommends
  a GPU that supports hardware acceleration, says it benefits from Windows Aero (hardware
  compositing) being enabled, and notes that **on Windows Server and Windows XP the Mirror
  Driver substantially improves capture performance** — i.e. the mirror driver is the
  *fallback for old platforms*, and the modern path is the Direct3D/compositor one
  ([AnyDesk performance page](https://anydesk.com/en/performance)).

### Why this matters more than it sounds

Capture cost is paid **every frame, on the machine being controlled**, and it lands before
encoding can even start. At 60 fps you have 16.7 ms total. If capture takes 40 ms you are
capped at 25 fps no matter what you tell the encoder, and you have also burnt a core on a lab
PC that a student is using. DXGI's dirty rectangles are a second, quieter win: the encoder can
be told "only this region changed", which is most of why remote desktop over 100 kbit/s is
possible at all.

### Where URDMS stands

`agent-windows` uses `VideoDesktopSource` from `webrtc-java`, which wraps libwebrtc's
`desktop_capture` module. Upstream libwebrtc's `DesktopCaptureOptions` has
`allow_directx_capturer_ = false` as its default, and `screen_capturer_win.cc` says in a
comment that the default capturer with no options enabled is GDI — it logs
`ScreenCapturerWinGdi` and constructs it. Chromium opts in explicitly with
`set_allow_directx_capturer(true)`
([source](https://webrtc.googlesource.com/src/+/4ef980bc2c70834276c791e71e7834b8809f24ad/modules/desktop_capture/screen_capturer_win.cc),
[options header](https://webrtc.googlesource.com/src/+/be1f852337ae12be27c3f60bf621849d3bbcc56f/modules/desktop_capture/desktop_capture_options.h)).

`webrtc-java`'s documented desktop-capture API exposes `setFrameRate`, `setMaxFrameSize`,
`setSourceId` and `setUseSystemPicker` — and **nothing for choosing the Windows capture
backend** ([docs](https://jrtc.dev/guide/video/desktop-capture)).

> **Measured — this prediction was wrong.** `perf-probe.cmd --capturer` shows `webrtc-java`
> does enable DirectX internally: libwebrtc logs `creates DesktopCapturer of type
> ScreenCapturerWinDirectx`, with GDI kept only as a fallback. Capture is DXGI Desktop
> Duplication. It still copies each frame to system memory, which is why it tops out at 53–56
> of 60 fps on the test PC (§0), but it is nowhere near the GDI worst case described above.

---

## 2. Codec — DeskRT, TeamViewer's stack, and why generic VP8 is a handicap

### AnyDesk's DeskRT

DeskRT is AnyDesk's proprietary codec and its actual differentiator. It is closed-source;
there is no public spec, so anything below about its internals is inference from vendor
material, not from a paper.

What the vendor material consistently says: it is built **for GUI content rather than
camera video**. It analyses what is actually changing on screen and spends bits there, rather
than treating every frame as a fresh photograph
([AnyDesk blog](https://blog.anydesk.com/what-makes-anydesk-special/)). That matters because
desktop content is pathological for a camera codec: huge flat regions, razor-sharp
high-contrast text edges, content that is pixel-identical for seconds and then scrolls
wholesale. A codec written for this can lean hard on exact-match region copies, palette-ish
handling of flat areas, and long-term reference frames — things H.264/VP8 either lack or
express clumsily.

It is also notable what DeskRT is *not*: it is not a "send drawing commands" protocol like
early RDP. Command-based protocols are extremely cheap on classic Win32 widgets and fall apart
on modern GPU-composited, animated, video-playing UIs. DeskRT sits deliberately in between.

### TeamViewer's codec stack

TeamViewer publishes much less. From its behaviour and its options UI it clearly runs
**multiple codecs and picks per situation** — a command/primitive-ish path for simple desktop
content, and H.264 for high-motion content and video, with hardware acceleration where the
GPU offers it. Its quality settings ("optimize speed" / "optimize quality" / custom, and a
colour-depth control) are the user-visible face of that choice. I could not find
authoritative vendor documentation of the codec stack, so treat this paragraph as weaker than
the rest of this document.

### Hardware vs software encoders

Both products lean on hardware encoders where available, and both keep software paths.
Hardware H.264 (NVENC / Quick Sync / AMF) is a fixed-function block: it encodes a 1080p60
stream at essentially zero CPU and a few milliseconds of latency. The trade is quality —
roughly 1–4 VMAF points behind a good software encoder at the same bitrate
([overview](https://www.forasoft.com/learn/video-encoding/articles/hardware-acceleration-nvenc-vpu-asic)).

One caveat worth knowing before you get excited, because it affects you specifically:
**Intel and AMD hardware H.264 has a poor reputation on screen content** — text can go mushy
and high-motion regions can block up, to the point that some stacks prefer software for
desktop sharing. NVENC is better. So "switch on hardware encoding" is a real win for frame
rate and CPU, but you should look at the text quality afterwards, not assume it improved
everything.

### Why generic VP8 is a handicap for you

Your agent currently negotiates whatever `DefaultVideoEncoderFactory` offers, which in
practice means **software VP8 via libvpx** in realtime mode. VP8 has no screen-content
extensions worth the name. VP9 and AV1 do have screen-content tools; H.264 has none, but is
cheap and universally hardware-accelerated. None of them knows about dirty rectangles the way
DeskRT does.

The one thing you *did* get right this week is the content hint. `DETAIL`/`TEXT` puts
libwebrtc in screen-share mode, which deliberately trades frame rate for a sharp still
picture; `MOTION` tells it to behave like realtime video. For remote *control*, `MOTION` is
correct, and switching it is plausibly a large part of your sluggishness. Still unmeasured.

---

## 3. Actual numbers — what is vendor claim and what is measurement

### Vendor claims (treat as best-case marketing)

- **AnyDesk**: "60 frames per second on local networks and most internet connections",
  "latency below 16 ms", "bandwidth as low as 100 kbit/s"
  ([AnyDesk performance page](https://anydesk.com/en/performance)). Note the 16 ms figure is
  one 60 Hz frame interval — it is a *frame-pacing* claim dressed as a latency claim. It is
  not input-to-photon latency, which necessarily includes capture, encode, network RTT,
  decode and display and cannot be 16 ms end to end.
- AnyDesk also cites a **2020 PassMark** comparative test where it led on frame rate and
  latency against TeamViewer and LogMeIn. PassMark testing is methodical, but this one was
  commissioned/promoted by the vendor, so it is a claim with a measurement attached rather
  than independent work.

### Conditions under which AnyDesk's 60 fps actually holds

From AnyDesk's own requirements plus third-party reporting:

- A **dual- or quad-core** CPU is recommended for 60 fps in normal mode; on single-core
  machines AnyDesk **automatically drops to a lower-quality 16-bit-per-pixel mode**.
- A GPU with hardware acceleration and Direct3D/DirectDraw support is required; Aero/hardware
  compositing on; full-screen viewer recommended.
- One third-party review reports **consistent 60 fps on LAN but 30–45 fps over typical
  broadband** ([review](https://digi-tools.info/articles/anydesk-review)).

Read plainly: 60 fps is a LAN-and-decent-hardware number, it degrades to 30–45 over the
internet, and the 100 kbit/s figure and the 60 fps figure are not simultaneous — 100 kbit/s
buys you 60 fps of a *nearly static* desktop, which is a real and useful property, but not
60 fps of a video playing.

### Independent-ish measurements

There is remarkably little rigorous public work here. The best I found:

- A hobbyist lab test using the photograph-two-monitors method (60 Hz displays, so ±16 ms
  intrinsic error) measured **median latency: TeamViewer 17 ms, AnyDesk 32 ms**. Interesting
  because it *contradicts* the marketing ordering, and because the error bar is as large as
  the difference. Do not over-read it.
- Gaming-grade stacks, measured on a LAN with NVENC: **Moonlight 8–12 ms median
  (14–22 ms p95), Parsec 10–16 ms (18–28 ms p95)**; at 50 ms internet RTT, 60–75 ms and
  65–85 ms ([Tenvo comparison](https://tenvoai.com/blog/moonlight-vs-parsec), which does
  describe its method).
- Various roundups put TeamViewer around 40–60 ms and AnyDesk around 40 ms on LAN, with RDP
  at 30–120 ms. These are SEO pages with no stated method — I include them only to show the
  rough band everyone agrees on.

**The honest summary**: on a LAN, the gaming stacks are ~10 ms, the business remote-desktop
tools are somewhere in the **20–60 ms** band, and nobody has published a careful
head-to-head. Your target should be "comfortably under 100 ms and visibly smooth", not
"beat Moonlight".

---

## 4. Transport — and why "feel" is mostly latency, not frame rate

AnyDesk and TeamViewer both run **their own UDP protocols** with their own congestion control
and their own relay networks, and both do direct P2P when they can (hole punching) and relay
when they cannot. TeamViewer additionally falls back to TCP/443 through proxies, which is why
it works on hostile corporate networks and why it is sometimes slow there.

URDMS uses **WebRTC**, which is a reasonable choice and in some respects the same choice:
DTLS-SRTP over UDP, ICE for hole punching, TURN (your coturn) as relay. Where WebRTC differs,
and where it hurts you:

- **Bandwidth estimation ramps up slowly.** GCC starts conservative and climbs over seconds.
  That is correct for a video call and wrong for remote control, where the first three
  seconds are exactly when the user forms their opinion. Your new 3 Mbps `minBitrate` floor
  attacks this directly and is a good instinct.
- **The receiver's jitter buffer is tuned for conversational video**, which means it
  deliberately holds frames to smooth out network jitter. Chromium-family stacks add roughly
  **50–150 ms** here. In a video call you never notice. In remote control it is the single
  thing that makes a cursor feel like it is dragging through syrup
  ([explanation](https://lazyharu.com/en/webrtc-playout-delay/)).
- **Frame pacing.** libwebrtc also paces packet transmission to smooth bursts, adding a few
  more milliseconds.

### Latency vs frame rate — the thing to internalise

These are two different complaints and you have probably been conflating them:

- **Frame rate** is how smooth motion looks. 30 fps looks like a slideshow when dragging a
  window; 60 fps looks fine.
- **Input-to-photon latency** is the delay between moving your mouse and seeing it move. This
  is what makes a session feel "slow", "laggy", "underwater". It is the sum of:
  input → network → injection → next capture → encode → pace → network → jitter buffer →
  decode → render → display.

You can have 60 fps with 300 ms of latency, and it will feel awful. You can have 30 fps with
40 ms of latency, and it will feel responsive but choppy. AnyDesk feels good because it is
decent at both; its jitter handling is tuned for interaction, not for conversation.

**For your sluggishness complaint, latency is the more likely culprit than frame rate** — and
the jitter buffer is the biggest single term you are not currently touching.

---

## 5. Is it achievable here? The arithmetic

### 5.1 Can software VP8/H.264 sustain 60 fps at 2560×1600?

**No. Not on a typical lab PC, and not while that PC is also being used.**

The closest public measurement I found: libvpx VP8 in realtime mode at **1080p60 costs about
8 ms of CPU per frame on a single thread** — about half a core, roughly half the 16.7 ms
budget ([measurement](https://github.com/Toby-Faucher/vesper/pull/271)). Extra threads cut
wall-clock time only slightly while multiplying total CPU substantially.

2560×1600 is 4.1 megapixels — **about 2× 1080p**. Linear-scaling that figure gives roughly
**16 ms per frame of pure encode on one core**, which is the entire 60 fps budget, with
nothing left for capture, scaling, packetisation, or the rest of the agent (OSHI stats,
thumbnails, the JVM). libwebrtc would throw more threads at it — its heuristic gives 8 threads
above 1920×1080 on >8-core machines — but that converts a frame-rate problem into "URDMS eats
four cores of the student's PC", which for a lab deployment is its own failure.

And that is *before* capture. If capture is GDI at 4.1 megapixels you are plausibly paying
30–60 ms per frame there, which alone caps you somewhere between 15 and 30 fps.

### 5.2 Where does 60 fps become realistic?

My estimates, to be checked against §7, for a typical lab PC (4-core, integrated graphics,
student logged in and working):

| Resolution | Software VP8 | Hardware H.264 (NVENC/QSV/AMF) |
|---|---|---|
| 1280×720 (0.9 MP) | **60 fps, comfortably.** ~4 ms/frame encode, modest CPU | 60 fps, near-zero CPU |
| 1600×900 (1.4 MP) | 60 fps, tight on a busy machine | 60 fps easily |
| 1920×1080 (2.1 MP) | ~40–60 fps, one core mostly consumed; will dip under load | **60 fps, the sweet spot** |
| 2560×1440/1600 (3.7–4.1 MP) | 20–35 fps realistically | 60 fps *if* capture is DXGI; still capture-limited if GDI |

So the practical answer: **set `setMaxFrameSize(1920, 1080)` and stop asking for 2560×1600.**
You lose nothing a teacher watching a lab PC cares about — the viewer is scaling it into a
window anyway — and you get back half your encode budget. This is the cheapest single change
in this document.

### 5.3 Is the viewer side a real bottleneck too?

**Yes, for latency — and it is the part you have least control over right now.**

Three separate concerns:

**The jitter buffer.** This is the big one. There is an open `flutter_webrtc` feature request
to expose `RTCRtpReceiver.jitterBufferTarget`
([issue #2202](https://github.com/flutter-webrtc/flutter-webrtc/issues/2202)) — and the use
case in that issue is *literally yours*: a remote-desktop controller setting
`jitterBufferTarget = 20 ms` on the video receiver, combined with the SDP playout-delay header
extension, reporting latency dropping **from ~200 ms to ~50 ms**. That is a 150 ms win sitting
on the table, and today `flutter_webrtc` gives you no API for it.

Important nuances before you chase it:

- `jitterBufferTarget` is only a *hint* and is clamped by what the network actually demands.
  At least one project found that forcing all the delay hints to zero caused **stutter at
  higher resolutions** — the buffer sometimes genuinely needs to grow.
- The **stronger lever is sender-side**: the playout-delay RTP header extension
  (`http://www.webrtc.org/experiments/rtp-hdrext/playout-delay`), where the *sender* stamps a
  (min, max) window on every frame that the receiver must respect. An explicit sender
  instruction outranks the receiver's estimator. libwebrtc never sets this extension by
  default; it has to be forced, e.g. via the `WebRTC-ForceSendPlayoutDelay` field trial. One
  project measured median pre-decode wait falling from 9–13 ms to 0.19 ms with immediate
  delivery.
- That is interesting for you because **your sender is `webrtc-java`, where `1.0.2` added
  `PeerConnectionFactory.builder()` with field-trial support** — so the sender-side fix may be
  reachable in Java even though the receiver-side one is not reachable in Flutter. This needs
  verifying; I have not confirmed the field trial is plumbed through.

**Decode.** Software VP8 decode of 4.1 megapixels at 60 fps is cheaper than encode but not
free. The web console in Chrome will generally get hardware decode for H.264 and often for
VP8/VP9; the native Flutter Windows build depends on what `flutter_webrtc` links. Another
argument for H.264 over VP8: hardware decode support is near-universal.

**Rendering.** `RTCVideoView` in [remote_page.dart:430](controller-app/lib/ui/remote_page.dart:430)
goes through a platform texture, which is the right mechanism — frames are not crossing the
Dart boundary. Flutter rendering is unlikely to be your bottleneck, *provided* the widget tree
around it is not rebuilding on every frame. Worth a quick check, not a redesign.

### 5.4 What the single biggest limiter is

> **Superseded by measurement (§0).** The ranking below was my prediction before measuring.
> What the probe actually found, in order: (1) the viewer's jitter buffer — **121 ms**, now
> ~1 ms; (2) bandwidth ramp-up keeping the stream at 720p for ~15 s, now fixed with a start
> bitrate; (3) software encoding cost, now on the GPU; (4) capture — DXGI, not GDI, and the
> remaining ceiling at 53–56 fps. Item 1 below was wrong.

Ranked by how much I believed each was costing you before measuring:

1. ~~**GDI screen capture at 4.1 megapixels**~~ — it is DXGI, see §1.
2. **The viewer's jitter buffer** — 100–150 ms of invisible latency, no Flutter API.
3. **Software VP8 at 4.1 megapixels** — ~16 ms/frame of CPU, fixable two ways (drop
   resolution, or hardware H.264).
4. **Bandwidth ramp-up** — seconds of bad first impression.
5. The content hint, already fixed before this work.

---

## 6. What would actually close the gap, ranked by payoff vs effort

### 6.1 Switch on hardware H.264 — highest payoff, low effort, **available in your current version**

This is the headline finding of this research and it is better news than I expected.
`webrtc-java` **1.0.2 — the version you already depend on** — ships
`HardwareVideoEncoderFactory` and `HardwareVideoDecoderFactory`
([docs](https://jrtc.dev/guide/advanced/video-codecs)):

- On Windows: **NVENC** on NVIDIA (H.264, H.265, AV1 on RTX 40+), **Media Foundation** on AMD
  and Intel (H.264, H.265 where supported).
- Set via `PeerConnectionFactory.builder().setVideoEncoderFactory(new HardwareVideoEncoderFactory())`
  instead of your current `new PeerConnectionFactory(new HeadlessAudioDeviceModule())`.
- `getHardwareCodecs()` tells you what the GPU on that machine actually handles — useful for
  logging across a heterogeneous lab.
- It is designed to degrade safely: the hardware encoder only takes over formats the software
  encoder also offers (H.264 Constrained Baseline/Baseline, packetization mode 1), with a
  fallback wrapper to software. **Negotiation never depends on the GPU**, so a lab PC with no
  usable encoder still works.
- NVENC needs NVIDIA driver 522+ on Windows.

Expect: encode CPU on the agent falling to near zero, and 1080p60 becoming comfortable.

Watch out for: (a) hardware H.264 baseline on text-heavy screen content can look softer than
VP8 — check readability of small text before declaring victory, particularly on Intel/AMD;
(b) hardware encoders here produce a **single layer** only; (c) a known bug class where an
odd-sized first frame makes the hardware encoder reject init and silently strand the whole
session on OpenH264 — so log which encoder you actually ended up on;
(d) the viewer must accept H.264 — Chrome and `flutter_webrtc` do, but verify the negotiated
codec rather than assuming.

### 6.2 Cap the resolution at 1920×1080 — high payoff, trivial effort

One line: `source.setMaxFrameSize(1920, 1080)`. Halves encode and capture cost. Nobody
watching a lab PC in a window notices. Do this today, regardless of anything else.

Consider making it adaptive later: 1280×720 for the thumbnail/monitor view, 1920×1080 when
someone actually takes control.

### 6.3 Attack the jitter buffer — high payoff on *feel*, medium effort, partly blocked

Two routes, in order of promise:

1. **Sender-side**: try forcing the playout-delay header extension from the agent via field
   trials on `PeerConnectionFactory.builder()` (e.g. `WebRTC-ForceSendPlayoutDelay`). If this
   works it fixes every viewer at once — web, Windows, Android — with no Flutter changes. I
   have not verified it is reachable; this is the highest-value thing to *try* after §6.1.
2. **Receiver-side**: on the **web** console you can reach `playoutDelayHint` /
   `jitterBufferTarget` through JS interop, bypassing the missing Dart API. On native Flutter
   you would need a patch to `flutter_webrtc` (see issue #2202, which includes a sketch of the
   implementation).

Do not force everything to zero — tune it, and watch for stutter at higher resolutions.

### 6.4 Prefer H.264 over VP8 — medium payoff, low effort

Even in software, this buys you near-universal hardware *decode* on the viewer, and it is the
prerequisite for §6.1 anyway. Reorder the codec preference in the SDP. Caveat: OpenH264
baseline is noticeably worse than VP8 on sharp text at low bitrate, so only prefer H.264 once
hardware encoding is on, or where you have the bitrate to spare.

### 6.5 GPU-resident capture — the remaining gap to a steady 60 fps

> **Updated after measuring.** `webrtc-java` already uses DXGI (§1), so "switch to DXGI" is
> done. What remains is that libwebrtc's DXGI capturer copies every frame from the GPU into
> system memory and converts it on the CPU before the encoder — measured ceiling 53–56 of
> 60 fps on the test PC, and the sent rate equals the captured rate in every run.

Getting past that means keeping the captured texture on the GPU and handing it straight to the
hardware encoder (zero-copy). Two ways: a custom native DXGI capturer feeding `webrtc-java`'s
`CustomVideoSource` (still copies once, so a partial win), or the Rust agent, which does it
natively. This is the honest remaining distance to a steady 60.

### 6.6 Jitter/pacing polish and measurement plumbing — low payoff each, low effort

Keep `MAINTAIN_FRAMERATE`, keep the bitrate floor, both good. Add a stats overlay (§7) so you
stop guessing. Make sure the viewer widget tree is not rebuilding per frame.

### 6.7 The Rust agent (`plan.md` §9, milestone v2.1) — the only path to actual parity

`plan.md` already names this as "the biggest gain in speed and feel", and the research
supports that judgement. The Rust path gives you, natively and together:

- DXGI / Windows.Graphics.Capture, GPU-side, with dirty rectangles;
- zero-copy handoff from capture surface to hardware encoder;
- full control over the sender's playout-delay and pacing;
- a service running as SYSTEM, so the login screen and UAC prompts work — a *correctness*
  gap, not just a speed one;
- no JVM on the student's PC.

**Be straight about this: matching AnyDesk's feel needs that rewrite.** What you can do inside
the Java agent — §6.1 through §6.4 — should turn "too slow to use" into "good enough to teach
with", which is what the project actually needs right now. The remaining distance to AnyDesk
is mostly capture architecture, and capture architecture is exactly what you cannot fix from
Java.

### Summary table

| # | Change | Payoff | Effort | Status |
|---|---|---|---|---|
| 6.1 | Hardware H.264 (`HardwareVideoEncoderFactory`) | High | Low | **Done** — measured 45–48 fps, 7 ms, half the CPU |
| 6.2 | Cap resolution | High | Trivial | **Done** — 1920×1200 |
| 6.3 | Playout delay / jitter buffer | High (latency) | Medium | **Done, sender-side** — 121 ms → ~1 ms, all viewers |
| 6.4 | Prefer H.264 over VP8 | Medium | Low | **Done** when the GPU encodes H.264 |
| — | Start bitrate | High (first seconds) | Trivial | **Done** — 1080p immediately |
| — | Capture at 2× display rate | Medium | Trivial | **Done** — 49 → 53–56 fps captured |
| 6.5 | GPU-resident capture | **Highest remaining** | High | Not done — custom native capturer or rewrite |
| 6.6 | Stats | Low | Low | **Done** — agent log + viewer status line |
| 6.7 | Rust agent | Decisive | Very high | Planned (`plan.md` §9) |

---

## 7. Measure before you change anything else

Four numbers tell you almost everything. All are available from `getStats()`.

**On the viewer**, from the inbound video track:

- `framesPerSecond`, `framesDecoded`, `framesDropped` — are you getting 60, or 25?
- `jitterBufferDelay / jitterBufferEmittedCount` → **mean jitter buffer delay in seconds**.
  If this is above ~0.05, §6.3 is your biggest win.
- `totalDecodeTime / framesDecoded` → mean decode time.
- Also log the negotiated `codecId` → `mimeType`. You should know whether you are on VP8 or
  H.264 rather than assuming.

**On the agent**, from the outbound video track:

- `totalEncodeTime / framesEncoded` → **mean encode time per frame**. Compare against 16.7 ms.
- `framesSent` vs `framesCaptured` → if frames are being captured and never sent, you are
  encoder-bound; if `framesCaptured` itself is below 60, you are **capture-bound**, which
  points straight at §6.5.
- `qualityLimitationReason` — `cpu`, `bandwidth` or `none`. This one field will probably
  settle the whole argument.
- `encoderImplementation` — tells you whether hardware encoding actually engaged after §6.1.

**All of the above is now automated.** `perf-probe.cmd` prints these numbers for a test stream,
`perf-probe.cmd --capturer` prints the capture backend, and during a real session the agent
logs a line like `1920x1080 H264 [MediaFoundation (AMDh264Encoder)] capture 52 fps, sent 52 fps,
encode 15 ms/frame, 6400 kbps, limited by none` and sends the same numbers to the viewer's
status line.

**For input-to-photon**, the cheap trick is the one the hobbyist testers use: put the viewer
and the controlled machine's own display side by side, open a millisecond-resolution clock or
a mouse-trail test on the controlled machine, and photograph both screens at once. With 60 Hz
displays you have ±16 ms of error, which is fine for telling 50 ms from 250 ms — and telling
those apart is the whole question.

---

## 8. What to do next

The three things this section used to recommend are done (§0). Next, in order:

1. **Measure input-to-photon on two real machines** with the photo test above. Until then,
   "as fast as AnyDesk" is a hope, not a result.
2. **Run `perf-probe.cmd` on an actual lab PC**, with `--hw=true` and `--hw=false`. Its GPU is
   what matters, not this laptop's.
3. **For a steady 60 fps**: GPU-resident capture (§6.5) — the Rust agent, or a custom native
   capturer as a stepping stone.

Every setting is a system property on the agent (`-Durdms.video.hardware=false`,
`-Durdms.video.playoutMaxMs=…`, `-Durdms.video.maxWidth=…`, `-Durdms.video.startBitrate=…`), so
a lab can be tuned without a rebuild. See `VideoTuning.java`.

---

## Sources

Capture:
- [libwebrtc `screen_capturer_win.cc` — GDI is the default](https://webrtc.googlesource.com/src/+/4ef980bc2c70834276c791e71e7834b8809f24ad/modules/desktop_capture/screen_capturer_win.cc)
- [libwebrtc `desktop_capture_options.h` — `allow_directx_capturer_ = false`](https://webrtc.googlesource.com/src/+/be1f852337ae12be27c3f60bf621849d3bbcc56f/modules/desktop_capture/desktop_capture_options.h)
- [Chromium `desktop_capture.cc` — opts DirectX in explicitly](https://chromium.googlesource.com/chromium/src/+/master/content/public/browser/desktop_capture.cc)
- [DXGI vs virtual display driver benchmarks](https://sudarsan.net.in/blog/directx-dxgi-screen-capture-vs-virtual-display-drivers-benchmarks)
- [Sunshine's Windows capture methods](https://deepwiki.com/qiin2333/foundation-sunshine/4.1.1-windows-capture-methods)
- [TeamViewer `DisableDuplicationAPI` / Desktop Duplication fallback](https://www.helpwire.app/blog/teamviewer-screen-cannot-be-captured-at-the-moment/)
- [TeamViewer's DXGI adapter enumeration failing on a broken WDDM stack](https://github.com/IGCIT/Intel-GPU-Community-Issue-Tracker-IGCIT/issues/1439)
- [DirectX Graphics Infrastructure / Desktop Duplication background](https://en.wikipedia.org/wiki/DirectX_Graphics_Infrastructure)

Codec and performance:
- [AnyDesk performance page — 60 fps, <16 ms, 100 kbit/s, system requirements](https://anydesk.com/en/performance)
- [AnyDesk blog — what DeskRT is optimised for](https://blog.anydesk.com/what-makes-anydesk-special/)
- [Third-party AnyDesk review — 60 fps LAN, 30–45 fps broadband](https://digi-tools.info/articles/anydesk-review)
- [libvpx VP8 realtime 1080p60 ≈ 8 ms CPU/frame, single thread](https://github.com/Toby-Faucher/vesper/pull/271)
- [libwebrtc VP8 encoder thread heuristic](https://webrtc.googlesource.com/src/+/08a923a9128bb78df5520651837cd00e56055662/modules/video_coding/codecs/vp8/libvpx_vp8_encoder.cc)
- [Hardware encoder quality trade-offs (NVENC/QSV/AMF)](https://www.forasoft.com/learn/video-encoding/articles/hardware-acceleration-nvenc-vpu-asic)
- [Moonlight/Parsec measured LAN and WAN latency, with method](https://tenvoai.com/blog/moonlight-vs-parsec)
- [AnyDesk performance test report (PassMark-style, vendor-promoted)](https://www.scnsoft.com/files/performance-testing/performance-testing-report-anydesk.pdf)

Our stack:
- [webrtc-java hardware video codecs — `HardwareVideoEncoderFactory`, NVENC, Media Foundation](https://jrtc.dev/guide/advanced/video-codecs)
- [webrtc-java desktop capture API — no capture-backend selector](https://jrtc.dev/guide/video/desktop-capture)
- [webrtc-java PR #310 — hardware encoder factory with Media Foundation H.264](https://github.com/devopvoid/webrtc-java/pull/310)
- [webrtc-java PR #303 — custom codec factories and the builder API](https://github.com/devopvoid/webrtc-java/pull/303)
- [webrtc-java PR #324 — odd first frame strands the session on OpenH264](https://github.com/devopvoid/webrtc-java/pull/324)
- [webrtc-java v1.0.2 release notes](https://github.com/devopvoid/webrtc-java/releases/tag/v1.0.2)
- [flutter_webrtc issue #2202 — `jitterBufferTarget` not exposed; 200 ms → 50 ms](https://github.com/flutter-webrtc/flutter-webrtc/issues/2202)
- [WebRTC jitter buffers and the playout-delay extension](https://lazyharu.com/en/webrtc-playout-delay/)
- [Selkies — notes on over-tuning the delay hints](https://github.com/selkies-project/selkies/issues/157)
