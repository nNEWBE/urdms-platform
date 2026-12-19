import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../core/fullscreen.dart';
import '../core/live.dart';
import 'theme.dart';
import 'widgets.dart';

/// Live remote screen over WebRTC (peer-to-peer). In control mode, mouse/touch/keyboard
/// input is sent to the agent over data channels.
class RemotePage extends StatefulWidget {
  final int deviceId;
  final bool control;
  final bool camera;
  const RemotePage({super.key, required this.deviceId, required this.control, this.camera = false});

  @override
  State<RemotePage> createState() => _RemotePageState();
}

class _RemotePageState extends State<RemotePage> {
  final _renderer = RTCVideoRenderer();
  // Picture size from the receiver's stats. The Windows renderer does not always report the size of the frames it
  // shows (videoWidth stays 0 in release builds), so this is the fallback for layout, input and "connected".
  int _statW = 0, _statH = 0;
  // The remote stream holding the screen track. flutter_webrtc on Windows looks the stream up by id when it is
  // attached, but registers remote streams a moment after onTrack: attached too early, the renderer silently gets
  // no track and stays black while frames decode. So it is attached again until the renderer reports frames.
  MediaStream? _videoStream;
  int get _vw => _renderer.videoWidth > 0 ? _renderer.videoWidth : _statW;
  int get _vh => _renderer.videoHeight > 0 ? _renderer.videoHeight : _statH;
  final _focus = FocusNode();
  final _textCtl = TextEditingController();
  StreamSubscription? _sub;
  RTCPeerConnection? _pc;
  RTCDataChannel? _input;
  RTCDataChannel? _mouse;
  String? _sessionId;
  String _state = 'Requesting session...';
  bool _connected = false;
  bool _ended = false;
  bool _remoteSet = false;
  bool _iceUp = false; // the network path is up; a picture has not necessarily arrived yet
  Timer? _connectHint;
  int _attempt = 0; // automatic retries used for this viewer
  static const _maxRetries = 3;
  Timer? _frameWatchdog;
  final List<RTCIceCandidate> _pendingIce = [];
  // Offer/candidates that arrive from the PC before our peer connection exists (it is created on session_created,
  // which takes a moment the first time). They used to be dropped, which left the session waiting for the retry timer.
  final List<Map<String, dynamic>> _early = [];
  Future<void>? _rendererInit;
  late bool _control = widget.control;
  bool _showKeyboard = false;
  bool _rightClickNext = false;
  String _lastText = '';
  DateTime _lastMove = DateTime.fromMillisecondsSinceEpoch(0);
  Offset? _pendingMove;
  Timer? _moveFlush;
  final Map<int, Offset> _touches = {};
  double _scrollAcc = 0;
  Timer? _statsTimer;
  Timer? _connectWatchdog;
  String _stats = '';
  Map<String, dynamic>? _agentStats;

  // Full screen: toolbars hidden, picture edge to edge, a floating bar that tucks itself away.
  bool _fullscreen = false;
  bool _barVisible = true;
  bool _barHover = false;
  Timer? _barTimer;
  VoidCallback? _unwatchFullscreen;

  // Voice call & device playback audio.
  RTCRtpSender? _audioSender;
  MediaStream? _micStream;
  bool _talking = false;
  bool _voiceBusy = false;
  String _remoteVoice = 'off'; // asking | mic_on | listen_only | unavailable | off
  bool _hasDeviceAudio = false;
  bool _hearSound = true;
  MediaStreamTrack? _soundTrack;

  // Camera stream metadata reported by the agent over the input channel when camera == true.
  List<Map<String, dynamic>> _cameras = [];
  String? _activeCameraId;

  @override
  void initState() {
    super.initState();
    if (kIsWeb) BrowserContextMenu.disableContextMenu();
    _unwatchFullscreen = watchOsFullscreenExit(() {
      if (mounted && _fullscreen) setState(() => _fullscreen = false);
    });
    _start();
  }

  Future<void> _start() async {
    // Ask for the session first: the PC starts building its offer while the renderer is still initialising.
    _sub = Live.I.signals.listen(_onSignal);
    Live.I.send({
      'type': 'open_session',
      'deviceId': widget.deviceId,
      'control': widget.control,
      'mode': widget.camera ? 'camera' : 'screen',
    });
    _rendererInit = () async {
      await _renderer.initialize();
      _renderer.onResize = () {
        // On Windows onFirstFrameRendered does not fire, but the renderer learns the picture size from the first
        // decoded frame: that is the moment the picture is on screen.
        if (_pc != null && _renderer.videoWidth > 0) _markConnected();
        if (mounted) setState(() {});
      };
      _renderer.onFirstFrameRendered = _markConnected;
    }();
    await _rendererInit;
  }

  Future<void> _onSignal(Map<String, dynamic> m) async {
    if (m['deviceId'] != widget.deviceId) return;
    switch (m['type']) {
      case 'session_error':
        _setState(m['message'] ?? 'Session failed');
        _ended = true;
        break;
      case 'session_created':
        if (_sessionId != null) return;
        _sessionId = m['sessionId'];
        _setState('Connecting peer-to-peer...');
        _startConnectWatchdog();
        await _rendererInit;
        await _createPeer(List<dynamic>.from(m['iceServers'] ?? []));
        // Replay what the PC sent while the peer connection was being created.
        final queued = List<Map<String, dynamic>>.of(_early);
        _early.clear();
        for (final e in queued) {
          await _onSignal(e);
        }
        break;
      case 'signal':
        if (m['sessionId'] != _sessionId) return;
        if (_pc == null) {
          _early.add(m);
          return;
        }
        switch (m['kind']) {
          case 'offer':
            _setState('Connecting peer-to-peer...');
            _startConnectWatchdog();
            await _pc!.setRemoteDescription(RTCSessionDescription(m['sdp'], 'offer'));
            _remoteSet = true;
            for (final c in _pendingIce) {
              await _pc!.addCandidate(c);
            }
            _pendingIce.clear();
            await _prepareVoice('${m['sdp']}');
            final answer = await _pc!.createAnswer({});
            await _pc!.setLocalDescription(answer);
            _signal('answer', {'sdp': answer.sdp});
            break;
          case 'ice':
            final c = m['candidate'];
            if (c == null || (c['candidate'] ?? '').toString().isEmpty) return;
            final cand = RTCIceCandidate(c['candidate'], c['sdpMid'], c['sdpMLineIndex']);
            if (_remoteSet) {
              await _pc!.addCandidate(cand);
            } else {
              _pendingIce.add(cand);
            }
            break;
          case 'end':
            _setState(m['error'] != null ? 'Agent error: ${m['error']}' : 'Session ended by the device');
            _ended = true;
            _cleanup(notify: false);
            break;
        }
        break;
    }
  }

  List<dynamic> _withFallbackStun(List<dynamic> serverIce) {
    final merged = List<dynamic>.from(serverIce);
    merged.add({
      'urls': ['stun:stun.l.google.com:19302', 'stun:stun1.l.google.com:19302', 'stun:stun.cloudflare.com:3478'],
    });
    return merged;
  }

  /// The network path is up. The "Connecting" card stays until a real frame has been drawn, otherwise the
  /// viewer would show an empty black video. If no picture shows up, the session is restarted.
  void _pathUp() {
    if (_iceUp || _connected) return;
    _iceUp = true;
    _connectWatchdog?.cancel();
    _connectHint?.cancel();
    _setState('Connected · waiting for the picture...');
    _attachVideo();
    _startStats();
    _frameWatchdog?.cancel();
    // The first full picture over the relay starts at a cautious bitrate and can take several seconds.
    _frameWatchdog = Timer(const Duration(seconds: 15), () {
      if (!mounted || _connected || _ended) return;
      _retry('No picture received');
    });
  }

  /// Starts the session again from scratch (a failed or black connection) a few times before giving up.
  Future<void> _retry(String why) async {
    if (!mounted || _connected || _retrying) return;
    if (_attempt >= _maxRetries) {
      _setState('$why. Could not get a picture from this PC after ${_attempt + 1} tries. Check that the PC is online and unlocked, then reconnect.');
      _ended = true;
      return;
    }
    _retrying = true;
    _attempt++;
    _setState('$why - retrying ($_attempt of $_maxRetries)...');
    _statsTimer?.cancel();
    _connectWatchdog?.cancel();
    _connectHint?.cancel();
    _frameWatchdog?.cancel();
    final old = _sessionId;
    try {
      if (old != null) Live.I.send({'type': 'signal', 'sessionId': old, 'kind': 'end'});
      _input?.close();
      _mouse?.close();
    } catch (_) {}
    await _pc?.close();
    _pc = null;
    _input = null;
    _mouse = null;
    _sessionId = null;
    _remoteSet = false;
    _iceUp = false;
    _pendingIce.clear();
    _early.clear();
    _renderer.srcObject = null;
    _statW = _statH = 0;
    _videoStream = null;
    await Future.delayed(const Duration(milliseconds: 800));
    _retrying = false;
    if (!mounted) return;
    Live.I.send({
      'type': 'open_session',
      'deviceId': widget.deviceId,
      'control': widget.control,
      'mode': widget.camera ? 'camera' : 'screen',
    });
  }

  bool _retrying = false;

  void _markConnected() {
    _connectWatchdog?.cancel();
    _connectHint?.cancel();
    _frameWatchdog?.cancel();
    if (_connected) return;
    _connected = true;
    _setState(widget.camera ? 'Connected · camera' : (_control ? 'Connected · remote control' : 'Connected · view only'));
    _startStats();
  }

  /// Gives a session time to connect before starting it again. Waiting for the PC's offer is quick (12 s), but
  /// once the offer is in, a path through the server's relay (TURN over TCP) can take 7-10 s to come up, more
  /// on a slow lab uplink. Restarting at 9 s used to throw away sessions just before they connected, so after
  /// the offer this waits 25 s; libwebrtc reports FAILED by itself (handled in _createPeer) when no path works.
  void _startConnectWatchdog() {
    _connectWatchdog?.cancel();
    _connectHint?.cancel();
    if (_remoteSet) {
      _connectHint = Timer(const Duration(seconds: 8), () {
        if (!mounted || _connected || _iceUp || _ended) return;
        _setState('Still connecting. No direct path between the PCs, trying the server relay...');
      });
    }
    _connectWatchdog = Timer(Duration(seconds: _remoteSet ? 25 : 12), () {
      if (!mounted || _connected || _iceUp || _ended) return;
      if (_attempt < _maxRetries) {
        _retry(_remoteSet ? 'Connection is taking too long' : 'The PC has not answered');
        return;
      }
      _setState(_remoteSet
          ? 'Still connecting. The PC and this viewer are on different networks and the server relay (TURN) is not reachable from one of them.'
          : 'The PC has not answered yet. Its agent may be starting up or outdated; try again in a moment.');
    });
  }

  Future<void> _createPeer(List<dynamic> iceServers) async {
    _pc = await createPeerConnection({
      'iceServers': _withFallbackStun(iceServers),
      'sdpSemantics': 'unified-plan',
      // Start gathering (TURN allocation over TCP takes a few round trips) now, in parallel with the PC building
      // its offer, instead of only after the offer has arrived.
      'iceCandidatePoolSize': 2,
    });
    _pc!.onIceCandidate = (c) {
      if (c.candidate == null || c.candidate!.isEmpty) return;
      _signal('ice', {
        'candidate': {'candidate': c.candidate, 'sdpMid': c.sdpMid, 'sdpMLineIndex': c.sdpMLineIndex}
      });
    };
    _pc!.onTrack = (e) {
      // The screen and the voice-call audio share one stream. Native platforms play remote
      // audio by themselves; the web renderer only plays the audio tracks present when the
      // stream is assigned, so assign again once the audio track has arrived.
      if (e.track.kind == 'video' || (kIsWeb && e.track.kind == 'audio')) {
        if (e.streams.isNotEmpty) {
          _renderer.srcObject = e.streams.first;
          if (e.track.kind == 'video') {
            _videoStream = e.streams.first;
            Future.delayed(const Duration(milliseconds: 300), _attachVideo);
          }
        }
        if (mounted) setState(() {});
      }
    };
    _pc!.onDataChannel = (ch) {
      if (ch.label == 'mouse') {
        _mouse = ch;
      } else {
        _input = ch;
        ch.onMessage = _onChannelMessage;
      }
    };
    _pc!.onIceConnectionState = (s) {
      switch (s) {
        case RTCIceConnectionState.RTCIceConnectionStateConnected:
        case RTCIceConnectionState.RTCIceConnectionStateCompleted:
          _pathUp();
          break;
        case RTCIceConnectionState.RTCIceConnectionStateFailed:
          _connectWatchdog?.cancel();
          _connectHint?.cancel();
          if (!_connected && _attempt < _maxRetries) {
            _retry('Connection failed');
            break;
          }
          _setState('Connection failed: no network path between this viewer and the PC, not even through the server relay.');
          _ended = true;
          break;
        default:
          break;
      }
    };
    _pc!.onConnectionState = (s) {
      switch (s) {
        case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
          _pathUp();
          break;
        case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
          _connectWatchdog?.cancel();
          if (!_connected && _attempt < _maxRetries) {
            _retry('Connection failed');
            break;
          }
          _setState('Connection failed: no network path between this viewer and the PC, not even through the server relay.');
          _ended = true;
          break;
        case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
          _setState('Connection interrupted... trying to recover');
          break;
        default:
          break;
      }
    };
  }

  void _onChannelMessage(RTCDataChannelMessage msg) {
    try {
      final m = jsonDecode(msg.text) as Map<String, dynamic>;
      if (m['t'] == 'clip' && _control) {
        Clipboard.setData(ClipboardData(text: m['s'] ?? ''));
      } else if (m['t'] == 'stats') {
        _agentStats = m; // shown in the status line on the next stats tick
      } else if (m['t'] == 'voice') {
        final state = '${m['state']}';
        if (mounted) setState(() => _remoteVoice = state);
        if (state == 'unavailable' && _talking) {
          _stopVoice(notify: false);
          if (mounted) toast(context, 'This PC has no speakers or microphone for a voice call');
        }
      } else if (m['t'] == 'cameras') {
        final list = (m['list'] as List? ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
        if (mounted) {
          setState(() {
            _cameras = list;
            _activeCameraId = m['active']?.toString();
          });
        }
      } else if (m['t'] == 'sound_status') {
        final avail = m['available'] == true;
        final on = m['on'] != false;
        if (mounted) {
          setState(() {
            _hasDeviceAudio = _hasDeviceAudio || avail;
            if (avail) _hearSound = on;
          });
        }
      }
    } catch (_) {}
  }

  void _startStats() {
    _statsTimer?.cancel();
    int lastBytes = 0;
    int lastFrames = 0;
    double lastBufferSec = 0;
    double lastEmitted = 0;
    // Until the picture is up, look every 250 ms so it shows the moment the first frame is decoded; after that
    // the status line only needs a refresh every 2 s.
    final connecting = !_connected;
    _statsTimer = Timer.periodic(Duration(milliseconds: connecting ? 250 : 2000), (_) async {
      final pc = _pc;
      if (pc == null) return;
      try {
        final reports = await pc.getStats();
        for (final r in reports) {
          if (r.type == 'inbound-rtp' && r.values['kind'] == 'video') {
            final bytes = (r.values['bytesReceived'] ?? 0) as num;
            final frames = (r.values['framesDecoded'] ?? 0) as num;
            final w = (r.values['frameWidth'] ?? 0) as num, h = (r.values['frameHeight'] ?? 0) as num;
            if (w > 0 && h > 0 && (w.toInt() != _statW || h.toInt() != _statH)) {
              _statW = w.toInt();
              _statH = h.toInt();
              if (mounted) setState(() {});
            }
            if (connecting) {
              if (!_connected && frames > 0) {
                // Frames decode but the renderer has not drawn one yet: (re)attach the stream.
                if (_renderer.videoWidth > 0) {
                  _markConnected();
                } else {
                  _attachVideo();
                }
              }
              continue;
            }
            final bufferSec = ((r.values['jitterBufferDelay'] ?? 0) as num).toDouble();
            final emitted = ((r.values['jitterBufferEmittedCount'] ?? 0) as num).toDouble();
            final kbps = ((bytes.toInt() - lastBytes) * 8 / 2000).round();
            final fps = ((frames.toInt() - lastFrames) / 2).round();
            // How long frames waited in this viewer's jitter buffer: the agent caps it via the
            // playout-delay header, so this should stay in single-digit to low-double-digit ms.
            final bufferMs = emitted > lastEmitted ? ((bufferSec - lastBufferSec) * 1000 / (emitted - lastEmitted)).round() : 0;
            if (!_connected && frames > 0 && _renderer.videoWidth > 0) _markConnected();
            lastBytes = bytes.toInt();
            lastFrames = frames.toInt();
            lastBufferSec = bufferSec;
            lastEmitted = emitted;
            if (mounted) setState(() => _stats = _statsLine(fps, kbps, bufferMs));
          }
        }
      } catch (_) {}
    });
  }

  /// e.g. "1920×1080 · 58 fps · H264 GPU · 6 ms buffer · 9400 kbps". The codec and the limit come
  /// from the Windows agent's own stats; other agents just leave them out.
  String _statsLine(int fps, int kbps, int bufferMs) {
    final a = _agentStats;
    final parts = <String>['$_vw×$_vh', '$fps fps'];
    if (a != null) {
      final enc = '${a['encoder'] ?? ''}'.toLowerCase();
      final gpu = ['mediafoundation', 'nvenc', 'videotoolbox', 'vaapi', 'hardware'].any(enc.contains);
      parts.add('${a['codec'] ?? '?'}${gpu ? ' GPU' : ''}');
    }
    parts.add('$bufferMs ms buffer');
    parts.add('$kbps kbps');
    final limit = a?['limit'];
    if (limit == 'cpu' || limit == 'bandwidth') parts.add('limited by $limit');
    return parts.join(' · ');
  }

  void _signal(String kind, Map<String, dynamic> extra) {
    Live.I.send({'type': 'signal', 'sessionId': _sessionId, 'kind': kind, ...extra});
  }

  /// The remote picture, letterboxed. On native platforms the texture is drawn directly at the stats-reported size,
  /// because RTCVideoView sizes itself from the renderer's own size report, which can stay 0x0 on Windows.
  Widget _video() {
    final id = _renderer.textureId;
    if (kIsWeb || id == null) {
      return RTCVideoView(_renderer, objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitContain);
    }
    if (_renderer.srcObject == null || _vw <= 0 || _vh <= 0) return const SizedBox.expand();
    return FittedBox(
      fit: BoxFit.contain,
      clipBehavior: Clip.hardEdge,
      child: SizedBox(width: _vw.toDouble(), height: _vh.toDouble(), child: Texture(textureId: id)),
    );
  }

  /// Points the renderer at the screen stream again (see [_videoStream]). Harmless once it is attached.
  void _attachVideo() {
    final s = _videoStream;
    if (s == null || !mounted || _connected || _renderer.textureId == null) return;
    _renderer.srcObject = s;
  }

  void _setState(String s) {
    if (mounted) setState(() => _state = s);
  }

  // ---------------------------------------------------------------- input

  /// [always] sends even in view-only mode (voice calls are not remote input).
  void _send(Map<String, dynamic> m, {bool lossy = false, bool always = false}) {
    if (!_control && !always) return;
    final ch = lossy && _mouse?.state == RTCDataChannelState.RTCDataChannelOpen ? _mouse : _input;
    if (ch?.state == RTCDataChannelState.RTCDataChannelOpen) {
      ch!.send(RTCDataChannelMessage(jsonEncode(m)));
    }
  }

  /// Converts a local position inside the view to 0..1 coordinates of the remote screen
  /// (accounting for letterboxing of the "contain" fit). Returns null outside the picture.
  Offset? _norm(Offset local, Size box) {
    final vw = _vw.toDouble(), vh = _vh.toDouble();
    if (vw <= 0 || vh <= 0) return null;
    final scale = (box.width / vw) < (box.height / vh) ? box.width / vw : box.height / vh;
    final w = vw * scale, h = vh * scale;
    final ox = (box.width - w) / 2, oy = (box.height - h) / 2;
    final x = (local.dx - ox) / w, y = (local.dy - oy) / h;
    if (x < 0 || y < 0 || x > 1 || y > 1) return null;
    return Offset(x, y);
  }

  int _button(int buttons) {
    if (buttons & kSecondaryMouseButton != 0) return 2;
    if (buttons & kMiddleMouseButton != 0) return 1;
    return 0;
  }

  final Map<int, int> _downButton = {};

  void _onDown(PointerDownEvent e, Size box) {
    _focus.requestFocus();
    final p = _norm(e.localPosition, box);
    if (p == null) return;
    if (e.kind == PointerDeviceKind.touch) {
      _touches[e.pointer] = e.localPosition;
      if (_touches.length >= 2) {
        // Second finger: switch to scrolling; release any held button.
        for (final b in _downButton.values) {
          _send({'t': 'up', 'b': b});
        }
        _downButton.clear();
        return;
      }
    }
    _dropPendingMove(); // the press carries its own position
    var b = e.kind == PointerDeviceKind.touch ? 0 : _button(e.buttons);
    if (_rightClickNext) {
      b = 2;
      setState(() => _rightClickNext = false);
    }
    _downButton[e.pointer] = b;
    _send({'t': 'down', 'b': b, 'x': p.dx, 'y': p.dy});
  }

  void _onMove(PointerEvent e, Size box) {
    if (_fullscreen && e.kind == PointerDeviceKind.mouse && e.localPosition.dy < 6) _showBar();
    if (e.kind == PointerDeviceKind.touch && _touches.length >= 2) {
      final prev = _touches[e.pointer];
      _touches[e.pointer] = e.localPosition;
      if (prev == null) return;
      _scrollAcc += prev.dy - e.localPosition.dy;
      if (_scrollAcc.abs() > 30) {
        _send({'t': 'wheel', 'dy': _scrollAcc * 3});
        _scrollAcc = 0;
      }
      return;
    }
    if (e.kind == PointerDeviceKind.touch) _touches[e.pointer] = e.localPosition;
    final p = _norm(e.localPosition, box);
    if (p != null) _queueMove(p);
  }

  /// Mouse moves are sent at most every 8 ms (~120 Hz), but the latest position is never
  /// dropped: if a move arrives inside the window it is sent when the window ends. Plain dropping
  /// left the remote cursor short of where a quick flick stopped.
  static const _moveIntervalMs = 8;

  void _queueMove(Offset p) {
    _pendingMove = p;
    if (_moveFlush != null) return; // already scheduled; it will send the newest position
    final since = DateTime.now().difference(_lastMove).inMilliseconds;
    if (since >= _moveIntervalMs) {
      _flushMove();
    } else {
      _moveFlush = Timer(Duration(milliseconds: _moveIntervalMs - since), _flushMove);
    }
  }

  void _flushMove() {
    _moveFlush = null;
    final p = _pendingMove;
    _pendingMove = null;
    if (p == null) return;
    _lastMove = DateTime.now();
    _send({'t': 'move', 'x': p.dx, 'y': p.dy}, lossy: true);
  }

  void _dropPendingMove() {
    _moveFlush?.cancel();
    _moveFlush = null;
    _pendingMove = null;
  }

  void _onUp(PointerEvent e, Size box) {
    _touches.remove(e.pointer);
    final b = _downButton.remove(e.pointer);
    if (b == null) return;
    final p = _norm(e.localPosition, box);
    if (p != null) _dropPendingMove(); // the release carries its own position
    _send({'t': 'up', 'b': b, if (p != null) 'x': p.dx, if (p != null) 'y': p.dy});
  }

  void _onSignalEvent(PointerSignalEvent e) {
    if (e is PointerScrollEvent) {
      _send({'t': 'wheel', 'dx': e.scrollDelta.dx, 'dy': e.scrollDelta.dy});
    }
  }

  /// Precision touchpads on Windows/macOS desktop builds report two-finger scrolling as a pan
  /// gesture, not as scroll events, so without this the touchpad could not scroll at all.
  /// Small steps; the agent turns them into smooth sub-notch wheel input.
  void _onPanZoom(PointerPanZoomUpdateEvent e) {
    final d = e.localPanDelta;
    if (d == Offset.zero) return;
    _send({'t': 'wheel', 'dx': -d.dx, 'dy': -d.dy});
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    // F11 is ours (full screen), never the remote PC's.
    if (e.logicalKey == LogicalKeyboardKey.f11) {
      if (e is KeyDownEvent) _setFullscreen(!_fullscreen);
      return KeyEventResult.handled;
    }
    // In view-only mode keys are not forwarded, so Esc can leave full screen. While
    // controlling, Esc belongs to the remote PC like any other key.
    if (_fullscreen && !_control && e.logicalKey == LogicalKeyboardKey.escape && e is KeyDownEvent) {
      _setFullscreen(false);
      return KeyEventResult.handled;
    }
    if (!_control || !_connected) return KeyEventResult.ignored;
    final hid = e.physicalKey.usbHidUsage;
    if (e is KeyDownEvent || e is KeyRepeatEvent) {
      _send({'t': 'key', 'code': hid, 'down': true});
    } else if (e is KeyUpEvent) {
      _send({'t': 'key', 'code': hid, 'down': false});
    }
    return KeyEventResult.handled;
  }

  /// Mobile soft keyboard: send the difference as text / backspaces.
  void _onTextChanged(String v) {
    if (v.length > _lastText.length && v.startsWith(_lastText)) {
      _send({'t': 'text', 's': v.substring(_lastText.length)});
    } else if (v.length < _lastText.length) {
      for (var i = 0; i < _lastText.length - v.length; i++) {
        _send({'t': 'special', 'k': 'backspace'});
      }
    } else if (v != _lastText) {
      _send({'t': 'text', 's': v});
    }
    _lastText = v;
    if (v.length > 200) {
      _textCtl.clear();
      _lastText = '';
    }
  }

  Future<void> _sendClipboard() async {
    final d = await Clipboard.getData('text/plain');
    if (d?.text != null) {
      _send({'t': 'clip', 's': d!.text});
      if (mounted) toast(context, 'Clipboard sent to remote PC');
    }
  }

  // ---------------------------------------------------------------- voice call

  /// Configures audio transceivers from the SDP offer:
  /// - `sendrecv` transceiver in control sessions powers the two-way voice call (`_audioSender`).
  /// - `sendonly` (or shared `sendrecv` on Android) audio carries device playback sound (`_soundTrack`).
  Future<void> _prepareVoice(String offerSdp) async {
    if (!offerSdp.contains('m=audio')) return;
    final sendRecvMids = <String>{};
    final sendOnlyMids = <String>{};
    for (final sec in offerSdp.split('\nm=')) {
      if (!sec.startsWith('audio ') && !sec.startsWith('m=audio ')) continue;
      final mid = RegExp(r'^a=mid:([^\r\n]+)', multiLine: true).firstMatch(sec)?.group(1)?.trim();
      if (mid == null || mid.isEmpty) continue;
      if (sec.contains('a=sendonly')) {
        sendOnlyMids.add(mid);
      } else if (sec.contains('a=sendrecv')) {
        sendRecvMids.add(mid);
      }
    }
    try {
      for (final t in await _pc!.getTransceivers()) {
        if (t.receiver.track?.kind != 'audio') continue;
        _hasDeviceAudio = true;
        final mid = t.mid;
        final isSendOnly = sendOnlyMids.contains(mid);
        final isVoice = widget.control && !isSendOnly && (sendRecvMids.isEmpty || sendRecvMids.contains(mid));
        if (isVoice) {
          await t.setDirection(TransceiverDirection.SendRecv);
          _audioSender ??= t.sender;
          _soundTrack ??= t.receiver.track;
        } else {
          await t.setDirection(TransceiverDirection.RecvOnly);
          _soundTrack = t.receiver.track;
        }
      }
      _soundTrack?.enabled = _hearSound;
    } catch (_) {
      _audioSender = null;
    }
    if (mounted) setState(() {});
  }

  void _toggleSound() {
    setState(() => _hearSound = !_hearSound);
    _soundTrack?.enabled = _hearSound;
    _send({'t': 'sound', 'on': _hearSound}, always: true);
  }

  Widget _soundButton({double size = 22}) {
    final p = context.pal;
    return IconButton(
      tooltip: _hearSound ? 'Mute device sound' : 'Hear device sound',
      isSelected: _hearSound,
      onPressed: _toggleSound,
      style: IconButton.styleFrom(
        foregroundColor: Colors.white,
        backgroundColor: _hearSound ? p.info.withValues(alpha: 0.3) : null,
      ),
      icon: Icon(_hearSound ? Icons.volume_up_rounded : Icons.volume_off_rounded, size: size),
    );
  }

  Future<void> _toggleVoice() async {
    if (_voiceBusy || _audioSender == null) return;
    _voiceBusy = true;
    try {
      if (_talking) {
        await _stopVoice();
      } else {
        try {
          _micStream = await navigator.mediaDevices.getUserMedia({'audio': true, 'video': false});
        } catch (e) {
          if (mounted) toast(context, 'Microphone unavailable or blocked: $e');
          return;
        }
        // Opening the mic switches Android to its in-call audio mode, which otherwise routes the
        // other side's voice to the earpiece instead of the loudspeaker - near-silent unless held
        // to your ear. Desktop/web have no such routing; the plugin call is a no-op there.
        if (!kIsWeb) {
          try {
            await Helper.setSpeakerphoneOn(true);
          } catch (_) {}
        }
        await _audioSender!.replaceTrack(_micStream!.getAudioTracks().first);
        _send({'t': 'voice', 'on': true}, always: true);
        if (mounted) setState(() => _talking = true);
      }
    } finally {
      _voiceBusy = false;
    }
  }

  /// Detaches and releases this device's microphone; [notify] ends the call on the PC too.
  Future<void> _stopVoice({bool notify = true}) async {
    final stream = _micStream;
    _micStream = null;
    _talking = false;
    try {
      await _audioSender?.replaceTrack(null);
    } catch (_) {}
    for (final t in stream?.getTracks() ?? const <MediaStreamTrack>[]) {
      await t.stop();
    }
    await stream?.dispose();
    if (!kIsWeb) {
      try {
        await Helper.setSpeakerphoneOn(false);
      } catch (_) {}
    }
    if (notify) _send({'t': 'voice', 'on': false}, always: true);
    if (mounted) setState(() => _remoteVoice = 'off');
  }

  /// What the person at the PC chose, in words.
  String get _voiceLabel => switch (_remoteVoice) {
        'asking' => 'Calling… waiting for the PC user',
        'mic_on' => 'Voice call · both ways',
        'listen_only' => 'Voice call · they hear you, their mic is off',
        'unavailable' => 'No audio on this PC',
        _ => 'Voice call · connecting',
      };

  Widget _talkButton({double size = 22}) {
    final p = context.pal;
    return IconButton(
      tooltip: _talking ? 'End voice call (${_voiceLabel.toLowerCase()})' : 'Start a voice call with the PC user',
      isSelected: _talking,
      onPressed: _toggleVoice,
      style: IconButton.styleFrom(
        foregroundColor: Colors.white,
        backgroundColor: _talking ? p.success.withValues(alpha: 0.35) : null,
      ),
      icon: Icon(_talking ? Icons.mic_rounded : Icons.mic_none_rounded, size: size),
    );
  }

  // ---------------------------------------------------------------- full screen

  Future<void> _setFullscreen(bool on) async {
    if (on == _fullscreen) return;
    setState(() {
      _fullscreen = on;
      _barVisible = true;
    });
    _scheduleBarHide();
    await setOsFullscreen(on);
    _focus.requestFocus();
  }

  void _showBar() {
    if (!_barVisible && mounted) setState(() => _barVisible = true);
    _scheduleBarHide();
  }

  void _scheduleBarHide() {
    _barTimer?.cancel();
    if (!_fullscreen) return;
    _barTimer = Timer(const Duration(milliseconds: 2500), () {
      if (mounted && _fullscreen && !_barHover) setState(() => _barVisible = false);
    });
  }

  Widget _cameraButton() {
    if (_cameras.length == 2) {
      final other = _cameras.firstWhere(
        (c) => c['id']?.toString() != _activeCameraId,
        orElse: () => _cameras.first,
      );
      return IconButton(
        tooltip: 'Switch to ${other['name'] ?? 'other camera'}',
        icon: const Icon(Icons.cameraswitch_rounded),
        onPressed: () => _send({'t': 'camera_switch', 'id': other['id']}, always: true),
      );
    }
    return PopupMenuButton<String>(
      tooltip: 'Switch camera',
      icon: const Icon(Icons.cameraswitch_rounded),
      onSelected: (id) => _send({'t': 'camera_switch', 'id': id}, always: true),
      itemBuilder: (_) => [
        for (final c in _cameras)
          PopupMenuItem<String>(
            value: c['id']?.toString() ?? '',
            child: Row(children: [
              Icon(
                c['id']?.toString() == _activeCameraId ? Icons.check_rounded : Icons.videocam_outlined,
                size: 18,
              ),
              const SizedBox(width: 8),
              Text('${c['name'] ?? c['id']}'),
            ]),
          ),
      ],
    );
  }

  /// The floating bar in full screen. It tucks away after a moment; moving the pointer to the
  /// top edge, or tapping the small handle there, brings it back.
  Widget _fullscreenBar({required bool mobile, required Color statusColor}) {
    final p = context.pal;
    Widget btn(IconData icon, String tip, VoidCallback onTap, {bool on = false, Color? bg}) => IconButton(
          tooltip: tip,
          isSelected: on,
          onPressed: onTap,
          style: IconButton.styleFrom(
            foregroundColor: Colors.white,
            backgroundColor: bg ?? (on ? p.info.withValues(alpha: 0.35) : null),
            minimumSize: const Size(40, 40),
          ),
          icon: Icon(icon, size: 20),
        );
    final status = _talking ? _voiceLabel : (_stats.isNotEmpty && _connected ? _stats : _state);
    return MouseRegion(
      onEnter: (_) {
        _barHover = true;
        _showBar();
      },
      onExit: (_) {
        _barHover = false;
        _scheduleBarHide();
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        decoration: BoxDecoration(
          color: const Color(0xE6111622),
          borderRadius: BorderRadius.circular(26),
          border: Border.all(color: const Color(0xFF2A3350)),
          boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 16, offset: Offset(0, 4))],
        ),
        child: Theme(
          data: Theme.of(context).copyWith(iconTheme: const IconThemeData(color: Colors.white)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Padding(padding: const EdgeInsets.symmetric(horizontal: 8), child: PulseDot(color: statusColor, size: 7, pulse: !_ended)),
            if (!mobile)
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 320),
                child: Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: Text(status, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: Colors.white.withValues(alpha: 0.75))),
                ),
              ),
            if (_hasDeviceAudio) _soundButton(size: 20),
            if (_audioSender != null) _talkButton(size: 20),
            if (widget.camera && _cameras.length > 1) _cameraButton(),
            if (_control && mobile) btn(_showKeyboard ? Icons.keyboard_hide_rounded : Icons.keyboard_rounded, 'Keyboard', () => setState(() => _showKeyboard = !_showKeyboard), on: _showKeyboard),
            if (_control) _specialKeys(),
            btn(Icons.fullscreen_exit_rounded, kIsWeb ? 'Exit full screen (F11 or Esc)' : 'Exit full screen (F11)', () => _setFullscreen(false)),
            btn(Icons.call_end_rounded, 'End session', () => Navigator.pop(context), bg: p.danger),
          ]),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------- lifecycle

  void _cleanup({bool notify = true}) {
    _statsTimer?.cancel();
    _connectWatchdog?.cancel();
    _connectHint?.cancel();
    _frameWatchdog?.cancel();
    _barTimer?.cancel();
    _dropPendingMove();
    if (_talking || _micStream != null) _stopVoice(notify: false);
    if (notify && _sessionId != null && !_ended) _signal('end', {});
    try {
      _input?.close();
      _mouse?.close();
    } catch (_) {}
    _pc?.close();
    _pc = null;
  }

  @override
  void dispose() {
    _sub?.cancel();
    _cleanup();
    _unwatchFullscreen?.call();
    if (_fullscreen) setOsFullscreen(false); // leaving the page must never strand the app in full screen
    _renderer.srcObject = null;
    _statW = _statH = 0;
    _videoStream = null;
    _renderer.dispose();
    _focus.dispose();
    _textCtl.dispose();
    if (kIsWeb) BrowserContextMenu.enableContextMenu();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final d = Live.I.devices[widget.deviceId];
    final title = d == null ? 'Device ${widget.deviceId}' : deviceLabel(d);
    final mobile = MediaQuery.sizeOf(context).width < 700;
    final p = context.pal;
    final statusColor = _ended ? p.danger : (_connected ? p.success : p.warning);
    const barBg = Color(0xFF0A0D14);
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: _fullscreen ? null : AppBar(
        backgroundColor: barBg,
        foregroundColor: Colors.white,
        iconTheme: const IconThemeData(color: Colors.white),
        titleSpacing: 0,
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w700)),
          Row(children: [
            AnimatedSwitcher(duration: kMed, child: PulseDot(key: ValueKey(statusColor), color: statusColor, size: 7, pulse: !_ended)),
            Flexible(
              child: AnimatedSwitcher(
                duration: kMed,
                child: Text(
                  [
                    _stats.isNotEmpty && _connected ? '$_state · $_stats' : _state,
                    if (_talking) _voiceLabel,
                  ].join(' · '),
                  key: ValueKey(_state),
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: Colors.white.withValues(alpha: 0.7), fontWeight: FontWeight.w500),
                ),
              ),
            ),
          ]),
        ]),
        actions: [
          if (widget.control)
            IconButton(
              tooltip: _control ? 'Switch to view only' : 'Enable control',
              isSelected: _control,
              style: IconButton.styleFrom(foregroundColor: Colors.white, backgroundColor: _control ? p.info.withValues(alpha: 0.3) : null),
              icon: Icon(_control ? Icons.mouse_rounded : Icons.visibility_rounded),
              onPressed: () => setState(() => _control = !_control),
            ),
          if (_control && !mobile) ...[
            IconButton(tooltip: 'Send my clipboard', icon: const Icon(Icons.content_paste_go_rounded), onPressed: _sendClipboard),
            IconButton(
              tooltip: 'Keyboard',
              icon: Icon(_showKeyboard ? Icons.keyboard_hide_rounded : Icons.keyboard_rounded),
              onPressed: () => setState(() => _showKeyboard = !_showKeyboard),
            ),
            _specialKeys(),
          ],
          if (widget.camera && _cameras.length > 1) _cameraButton(),
          if (_hasDeviceAudio) _soundButton(),
          if (_audioSender != null) _talkButton(),
          IconButton(
            tooltip: 'Full screen (F11)',
            icon: const Icon(Icons.fullscreen_rounded),
            onPressed: () => _setFullscreen(true),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 4, right: 10),
            child: FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: p.danger, foregroundColor: Colors.white, minimumSize: const Size(0, 38), padding: const EdgeInsets.symmetric(horizontal: 12)),
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.call_end_rounded, size: 18),
              label: Text(mobile ? 'End' : 'End session'),
            ),
          ),
        ],
      ),
      body: Stack(children: [
        Column(children: [
          Expanded(
            child: LayoutBuilder(builder: (context, c) {
              final box = Size(c.maxWidth, c.maxHeight);
              return Focus(
                focusNode: _focus,
                autofocus: true,
                onKeyEvent: _onKey,
                child: MouseRegion(
                  cursor: _control ? SystemMouseCursors.precise : SystemMouseCursors.basic,
                  child: Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerDown: (e) => _onDown(e, box),
                    onPointerMove: (e) => _onMove(e, box),
                    onPointerHover: (e) => _onMove(e, box),
                    onPointerUp: (e) => _onUp(e, box),
                    onPointerCancel: (e) => _onUp(e, box),
                    onPointerSignal: _onSignalEvent,
                    onPointerPanZoomUpdate: _onPanZoom,
                    child: Stack(fit: StackFit.expand, children: [
                      _video(),
                      IgnorePointer(
                        child: AnimatedSwitcher(
                          duration: kMed,
                          child: _connected ? const SizedBox.shrink() : _ConnectingCard(state: _state, ended: _ended),
                        ),
                      ),
                    ]),
                  ),
                ),
              );
            }),
          ),
          if (_control && _showKeyboard && !mobile) _keyboardBar(),
          // In full screen the phone dock only comes back while typing.
          if (_control && mobile && (!_fullscreen || _showKeyboard)) _mobileDock(),
        ]),
        if (_fullscreen)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              child: Center(
                child: IgnorePointer(
                  ignoring: !_barVisible,
                  child: AnimatedSlide(
                    offset: _barVisible ? Offset.zero : const Offset(0, -1.5),
                    duration: kMed,
                    curve: kEase,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: _fullscreenBar(mobile: mobile, statusColor: statusColor),
                    ),
                  ),
                ),
              ),
            ),
          ),
        if (_fullscreen && !_barVisible)
          // Small handle at the top edge: tap (touch) or hover (mouse) to bring the bar back.
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              child: Center(
                child: MouseRegion(
                  onEnter: (_) => _showBar(),
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _showBar,
                    child: SizedBox(
                      width: 88,
                      height: 22,
                      child: Align(
                        alignment: Alignment.topCenter,
                        child: Container(
                          margin: const EdgeInsets.only(top: 6),
                          width: 48,
                          height: 5,
                          decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.45), borderRadius: BorderRadius.circular(3)),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ]),
    );
  }

  Widget _specialKeys() => PopupMenuButton<String>(
        tooltip: 'Special keys',
        icon: const Icon(Icons.keyboard_command_key_rounded),
        onSelected: (k) => _send({'t': 'special', 'k': k}),
        itemBuilder: (_) => const [
          PopupMenuItem(value: 'win', child: Text('Windows key')),
          PopupMenuItem(value: 'alt_tab', child: Text('Alt + Tab')),
          PopupMenuItem(value: 'task_manager', child: Text('Task Manager (Ctrl+Shift+Esc)')),
          PopupMenuItem(value: 'show_desktop', child: Text('Show desktop (Win+D)')),
          PopupMenuItem(value: 'esc', child: Text('Esc')),
          PopupMenuItem(value: 'enter', child: Text('Enter')),
          PopupMenuItem(value: 'copy', child: Text('Ctrl + C')),
          PopupMenuItem(value: 'paste', child: Text('Ctrl + V')),
        ],
      );

  Widget _keyboardField() => TextField(
        controller: _textCtl,
        autofocus: true,
        decoration: InputDecoration(hintText: 'Type here to send text to the PC'),
        onChanged: _onTextChanged,
        onSubmitted: (_) {
          _send({'t': 'special', 'k': 'enter'});
          _textCtl.clear();
          _lastText = '';
        },
      );

  Widget _keyboardBar() => Container(
        color: const Color(0xFF0A0D14),
        padding: const EdgeInsets.all(10),
        child: SafeArea(top: false, child: _keyboardField()),
      );

  /// Touch-friendly floating control dock for phones.
  Widget _mobileDock() {
    final cs = context.cs;
    Widget btn(IconData icon, String tip, VoidCallback onTap, {bool on = false}) => IconButton(
          tooltip: tip,
          isSelected: on,
          style: IconButton.styleFrom(
            minimumSize: const Size(46, 46),
            backgroundColor: on ? cs.primary : Colors.transparent,
            foregroundColor: on ? cs.onPrimary : Colors.white,
          ),
          icon: Icon(icon),
          onPressed: onTap,
        );
    return Container(
      color: Colors.black,
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
      child: SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          AnimatedSize(
            duration: kMed,
            curve: kEase,
            child: _showKeyboard
                ? Padding(padding: const EdgeInsets.only(bottom: 8), child: _keyboardField())
                : const SizedBox(width: double.infinity),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            decoration: BoxDecoration(color: const Color(0xFF171D2D), borderRadius: BorderRadius.circular(28), border: Border.all(color: const Color(0xFF2A3350))),
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
              if (_hasDeviceAudio)
                btn(_hearSound ? Icons.volume_up_rounded : Icons.volume_off_rounded, _hearSound ? 'Mute device sound' : 'Hear device sound', _toggleSound, on: _hearSound),
              if (_audioSender != null)
                btn(_talking ? Icons.mic_rounded : Icons.mic_none_rounded, _talking ? 'End voice call (${_voiceLabel.toLowerCase()})' : 'Start a voice call with the PC user', _toggleVoice, on: _talking),
              btn(Icons.ads_click_rounded, 'Next tap is a right-click', () => setState(() => _rightClickNext = !_rightClickNext), on: _rightClickNext),
              btn(_showKeyboard ? Icons.keyboard_hide_rounded : Icons.keyboard_rounded, 'Keyboard', () => setState(() => _showKeyboard = !_showKeyboard), on: _showKeyboard),
              btn(Icons.backspace_outlined, 'Backspace', () => _send({'t': 'special', 'k': 'backspace'})),
              btn(Icons.keyboard_return_rounded, 'Enter', () => _send({'t': 'special', 'k': 'enter'})),
              btn(Icons.content_paste_go_rounded, 'Send my clipboard', _sendClipboard),
              Theme(
                data: Theme.of(context).copyWith(iconTheme: const IconThemeData(color: Colors.white)),
                child: _specialKeys(),
              ),
            ]),
          ),
          const SizedBox(height: 4),
          Text('Tap = click · two fingers = scroll', style: TextStyle(fontSize: 11, color: Colors.white.withValues(alpha: 0.45))),
        ]),
      ),
    );
  }
}

class _ConnectingCard extends StatelessWidget {
  final String state;
  final bool ended;
  const _ConnectingCard({required this.state, required this.ended});

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final c = ended ? p.danger : context.cs.primary;
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 360),
        margin: const EdgeInsets.all(24),
        padding: const EdgeInsets.fromLTRB(24, 28, 24, 24),
        decoration: BoxDecoration(
          color: const Color(0xFF111622).withValues(alpha: 0.92),
          borderRadius: BorderRadius.circular(Radii.xl),
          border: Border.all(color: const Color(0xFF2A3350)),
        ),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ended
              ? Icon(Icons.link_off_rounded, size: 44, color: c)
              : SizedBox(height: 60, child: PulseDot(color: c, size: 26)),
          const SizedBox(height: 14),
          Text(ended ? 'Session ended' : 'Connecting', style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          Text(state, textAlign: TextAlign.center, style: TextStyle(color: Colors.white.withValues(alpha: 0.65), height: 1.4)),
        ]),
      ),
    );
  }
}
