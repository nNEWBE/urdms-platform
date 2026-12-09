# Mobile devices (Android phones and tablets)

Phones and tablets are managed devices like lab PCs: they pair with a one-time code, appear in the console and are controlled with the same pages. The console has a **Mobile devices** page (sidebar; on phones: More sheet) that lists them. They also still appear in the Lab Monitor (grouped under the lab name chosen at pairing, default "Mobile devices").

## Tell people before you enrol their device

Before pairing a phone or tablet, post or hand out a notice saying the device is managed and monitored, and what that means in practice. In most places this is also a legal expectation for monitoring a device someone uses, not just good manners. [student-monitoring-notice.md](student-monitoring-notice.md) is a ready-to-edit template; the group/room name you put on it should match the **group name** you use when generating the pairing code below, since the agent shows that same name on the device.

## One app: console and managed device

There is a single Android app, **URDMS** (`com.urdms.urdms_controller`, built from `controller-app/`). It is the console, and its
**Device mode** screen makes the same phone a managed device. The agent runs natively inside that app
(`controller-app/android/app/src/main/kotlin/com/urdms/agent/`: foreground service, Accessibility service, screen-capture
consent activity, boot receiver); the Flutter screen talks to it over the `urdms/agent` method channel and the
`urdms/agent/status` event channel. Device mode needs no console sign-in, so a student phone only ever uses that screen.
The separate `agent-android/` project (package `com.urdms.agent`) was merged into it and removed.

The device pairing (server, device token, room) is stored natively in the `urdms_agent` SharedPreferences file. The console's
own operator login is in Flutter's `FlutterSharedPreferences`; the two are independent, so signing out of the console does not
unpair the phone and unpairing does not sign you out.

## Enrol a phone or tablet

1. Console: **Mobile devices -> Add mobile device** (admin). Pick a group name and tap *Generate code*. The code is valid 10 minutes and single use.
2. On the device install the URDMS app: `cd controller-app; flutter build apk`, then `build/app/outputs/flutter-apk/app-release.apk` (allow "install unknown apps" for the file manager or use `adb install -r`).
3. Open **URDMS**. On the sign-in screen tap **Use this phone as a managed device** (admins who are signed in: **Device mode** in the menu). Either scan the QR code from the console with the camera and open the link (`urdms://pair?server=...&code=...`, which opens Device mode with the two fields filled in) or type the server address and the 6-digit code. A signed-in admin can also tap **Pair with this server**, which creates the code and pairs in one step.
4. Tap **Pair this phone** and allow notifications. The agent starts and the device shows as online within seconds.
5. Tap **Enable** next to *Remote touch control* and switch on **URDMS remote control**. Needed for touch/swipe/keys, *Lock* and the "app in use" display.
6. Settings -> Apps -> URDMS -> Battery: **Unrestricted**, otherwise vendors such as Xiaomi/Samsung may stop the agent in the background.

Device mode also has the *Agent* on/off switch (a stopped agent is not restarted after a reboot), *Remember screen-share
approval*, *Stop now* for screen access, and *Unpair*.

The server address must be reachable from the phone (LAN IP, Tailscale address or the public HTTPS name). `localhost` does not work. The console warns about it in the dialog.

## What works on Android

| Action | Android | Notes |
|---|---|---|
| Online status, last seen, model, OS | yes | `hello` + heartbeat |
| Visible monitoring notice | always on | the agent shows **"Lab monitoring active — &lt;room&gt;"** in a permanent notification the whole time it's connected (the room name is whatever you entered as the group/lab when pairing); it is never hidden |
| Battery, charging, network (Wi-Fi/Mobile/...), phone vs tablet | yes | heartbeat fields `battery`, `charging`, `network`, `formFactor`; server passes them through to the console |
| App in use / blocklist alerts | yes, with Accessibility on | package name is matched against the blocklist like a process name |
| Live thumbnail in the grid | **no** | Android needs the user's consent for every screen capture, so there is no silent screenshot; cards show a device glyph |
| View screen (WebRTC) | yes | the device user taps **Allow** on Android's capture prompt. With *Remember screen-share approval* on in Device mode (default), the approval is kept while the agent runs, so later viewer sessions start without a prompt. Android's own capture indicator and a notification stay visible; *Stop now* in Device mode, or stopping it from Android's status bar, ends it and the next session asks again. Without the switch it asks every session |
| Remote control | yes, with Accessibility on | tap, swipe, scroll, typing into the focused field, Back / Home / Recents / Notifications / Quick settings / Power menu / Lock in the key menu. Right-click = Back |
| Lock | yes, with Accessibility on, Android 9+ | does not unlock; the user's PIN is still needed |
| Message | yes | shown as a notification |
| Installed apps, open app, uninstall | yes | system apps are not listed; uninstall shows Android's confirm dialog to the device user; opening an app may be refused by Android while the screen is locked |
| Requests, audit log, reports | yes | same server features |
| Restart, shut down, cancel shutdown | no, hidden | needs Android Enterprise Device Owner |
| Process list / kill | no, hidden | Android does not allow it for normal apps |
| Silent install from catalog | no, hidden | needs Device Owner |

## Server and protocol notes

- Pairing is unchanged (`POST /api/pairing-codes`, `POST /api/agents/pair` with `platform: "android"`). Platform values are stored lower-case.
- The heartbeat accepts optional `battery`, `charging`, `network`, `formFactor`, `controlEnabled`; PC agents do not send them and are unaffected.
- New Android commands: `lock`, `launch_app` (`args.appKey` = package name). Other actions return `FAILED` with an explanation.

## Manual test checklist (needs a real device)

Not verified on hardware in the session that wrote this; run these before relying on it:

1. Pair a phone with a fresh code; the card shows online with battery and network within ~10 s. Unplug the charger: the percentage and the "charging" badge update.
2. Without Accessibility: card says *Touch control off*; *View screen* works after tapping Allow; *Remote control* does not react to taps.
3. Enable Accessibility: open another app on the phone; within ~5 s the card shows `In app: <name>`. Add that app's package/label to the Blocklist: the card shows the alert.
4. *Remote control*: tap, swipe, type in a text field, Back/Home/Recents from the key menu.
5. *Lock*: screen turns off (Android 9+). *Message*: notification appears.
6. *Apps -> Scan*: list loads; *Open on device* launches the app; *Uninstall* shows Android's confirmation.
7. Switch Wi-Fi to mobile data: network badge changes, and the agent reconnects if the link drops.
8. Phone and tablet: tablet shows the tablet glyph (smallest width >= 600dp).
9. Open the QR link on the phone: the URDMS app opens Device mode with server and code prefilled.
