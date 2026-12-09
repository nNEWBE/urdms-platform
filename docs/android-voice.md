# Voice calls on Android devices (Device mode)

The Android device agent (`controller-app/android/app/src/main/kotlin/com/urdms/agent/`) speaks the same
voice protocol as the Windows agent ("Full screen and voice calls" in `remote-performance.md`), so the
viewer's talk button works with phones and tablets unchanged.

## Protocol (same as Windows)

- Control sessions only: the agent's offer carries a SEND_RECV audio transceiver on stream `desktop`
  (the screen's stream). The viewer shows its talk button only when the offer has `m=audio`.
- Viewer → agent on the reliable `input` data channel: `{t:"voice", on:true|false}`.
- Agent → viewer on the same channel: `{t:"voice", state:"asking"|"mic_on"|"listen_only"|"off"|"unavailable"}`.
- The device mic is attached with `sender.setTrack(micTrack)` (Android's `replaceTrack`) and detached with
  `setTrack(null)`. With no track on the sender, libwebrtc never opens the microphone.

## What happens on the phone

1. The viewer starts a call. Their voice plays from the phone's loudspeaker straight away (communication
   audio mode, so echo cancellation works). The agent replies `asking`.
2. A heads-up notification says "*viewer* started a voice call. You can hear them now. Let them hear you?"
   with **Allow mic** and **Keep my mic off**. Tapping the notification body opens the same choice as a dialog.
3. **Allow mic** opens `VoiceActivity`, which asks for the RECORD_AUDIO permission the first time. It then
   attaches the mic while it is on screen, because Android 11+ only lets a foreground service start using the
   microphone while the app is visible. The service adds the `microphone` foreground-service type, and the
   agent replies `mic_on`.
4. **Keep my mic off**, dismissing the dialog or denying the permission keeps the call one-way (`listen_only`).
5. The notification stays while the call lasts and toggles: **Turn my mic off** / **Turn my mic on**.
   The persistent "Your screen is being shared" notification also shows whether the mic is on.
6. When the viewer ends the call, or the session ends for any reason, the mic track is detached and disposed,
   the microphone foreground-service type is dropped, and the audio mode is restored.

## Audio processing

- `JavaAudioDeviceModule` with the hardware acoustic echo canceller and noise suppressor (used where the
  phone has them; otherwise libwebrtc's software processing runs).
- The mic source asks for echo cancellation, noise suppression, auto gain and high-pass filtering.

## Manifest

`FOREGROUND_SERVICE_MICROPHONE` permission, `microphone` added to `AgentService`'s `foregroundServiceType`,
and the `VoiceActivity` declaration. `RECORD_AUDIO` and `MODIFY_AUDIO_SETTINGS` were already there for JARVIS.
