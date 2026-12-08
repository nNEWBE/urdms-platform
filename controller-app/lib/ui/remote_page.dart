import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../core/live.dart';
import 'theme.dart';
import 'widgets.dart';

/// Live remote screen over WebRTC (peer-to-peer). In control mode, mouse/touch/keyboard
/// input is sent to the agent over data channels.
class RemotePage extends StatefulWidget {
  final int deviceId;
  final bool control;
  const RemotePage({super.key, required this.deviceId, required this.control});

  @override
  State<RemotePage> createState() => _RemotePageState();
}

class _RemotePageState extends State<RemotePage> {
  final _renderer = RTCVideoRenderer();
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
  final List<RTCIceCandidate> _pendingIce = [];
  late bool _control = widget.control;
  bool _showKeyboard = false;
  bool _rightClickNext = false;
  String _lastText = '';
  DateTime _lastMove = DateTime.fromMillisecondsSinceEpoch(0);
  final Map<int, Offset> _touches = {};
  double _scrollAcc = 0;
  Timer? _statsTimer;
  String _stats = '';

  @override
  void initState() {
    super.initState();
    if (kIsWeb) BrowserContextMenu.disableContextMenu();
    _start();
  }

  Future<void> _start() async {
    await _renderer.initialize();
    _renderer.onResize = () => mounted ? setState(() {}) : null;
    _sub = Live.I.signals.listen(_onSignal);
    Live.I.send({'type': 'open_session', 'deviceId': widget.deviceId, 'control': widget.control});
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
        _setState(_android ? 'Waiting for the device user to tap Allow on the phone...' : 'Connecting peer-to-peer...');
        await _createPeer(List<dynamic>.from(m['iceServers'] ?? []));
        break;
      case 'signal':
        if (m['sessionId'] != _sessionId || _pc == null) return;
        switch (m['kind']) {
          case 'offer':
            await _pc!.setRemoteDescription(RTCSessionDescription(m['sdp'], 'offer'));
            _remoteSet = true;
            for (final c in _pendingIce) {
              await _pc!.addCandidate(c);
            }
            _pendingIce.clear();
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

  Future<void> _createPeer(List<dynamic> iceServers) async {
    _pc = await createPeerConnection({
      'iceServers': iceServers,
      'sdpSemantics': 'unified-plan',
    });
    _pc!.onIceCandidate = (c) {
      if (c.candidate == null) return;
      _signal('ice', {
        'candidate': {'candidate': c.candidate, 'sdpMid': c.sdpMid, 'sdpMLineIndex': c.sdpMLineIndex}
      });
    };
    _pc!.onTrack = (e) {
      if (e.track.kind == 'video') {
        if (e.streams.isNotEmpty) {
          _renderer.srcObject = e.streams.first;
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
    _pc!.onConnectionState = (s) {
      switch (s) {
        case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
          _connected = true;
          _setState(_control ? 'Connected · remote control' : 'Connected · view only');
          _startStats();
          break;
        case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
          _setState('Connection failed (no network path; configure a TURN server for internet use)');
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
      }
    } catch (_) {}
  }

  void _startStats() {
    _statsTimer?.cancel();
    int lastBytes = 0;
    int lastFrames = 0;
    _statsTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      final pc = _pc;
      if (pc == null) return;
      try {
        final reports = await pc.getStats();
        for (final r in reports) {
          if (r.type == 'inbound-rtp' && r.values['kind'] == 'video') {
            final bytes = (r.values['bytesReceived'] ?? 0) as num;
            final frames = (r.values['framesDecoded'] ?? 0) as num;
            final kbps = ((bytes.toInt() - lastBytes) * 8 / 2000).round();
            final fps = ((frames.toInt() - lastFrames) / 2).round();
            lastBytes = bytes.toInt();
            lastFrames = frames.toInt();
            if (mounted) setState(() => _stats = '${_renderer.videoWidth}×${_renderer.videoHeight} · $fps fps · $kbps kbps');
          }
        }
      } catch (_) {}
    });
  }

  void _signal(String kind, Map<String, dynamic> extra) {
    Live.I.send({'type': 'signal', 'sessionId': _sessionId, 'kind': kind, ...extra});
  }

  void _setState(String s) {
    if (mounted) setState(() => _state = s);
  }

  // ---------------------------------------------------------------- input

  void _send(Map<String, dynamic> m, {bool lossy = false}) {
    if (!_control) return;
    final ch = lossy && _mouse?.state == RTCDataChannelState.RTCDataChannelOpen ? _mouse : _input;
    if (ch?.state == RTCDataChannelState.RTCDataChannelOpen) {
      ch!.send(RTCDataChannelMessage(jsonEncode(m)));
    }
  }

  /// Converts a local position inside the view to 0..1 coordinates of the remote screen
  /// (accounting for letterboxing of the "contain" fit). Returns null outside the picture.
  Offset? _norm(Offset local, Size box) {
    final vw = _renderer.videoWidth.toDouble(), vh = _renderer.videoHeight.toDouble();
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
    var b = e.kind == PointerDeviceKind.touch ? 0 : _button(e.buttons);
    if (_rightClickNext) {
      b = 2;
      setState(() => _rightClickNext = false);
    }
    _downButton[e.pointer] = b;
    _send({'t': 'down', 'b': b, 'x': p.dx, 'y': p.dy});
  }

  void _onMove(PointerEvent e, Size box) {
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
    final now = DateTime.now();
    if (now.difference(_lastMove).inMilliseconds < 12) return; // ~80 Hz max
    _lastMove = now;
    final p = _norm(e.localPosition, box);
    if (p != null) _send({'t': 'move', 'x': p.dx, 'y': p.dy}, lossy: true);
  }

  void _onUp(PointerEvent e, Size box) {
    _touches.remove(e.pointer);
    final b = _downButton.remove(e.pointer);
    if (b == null) return;
    final p = _norm(e.localPosition, box);
    _send({'t': 'up', 'b': b, if (p != null) 'x': p.dx, if (p != null) 'y': p.dy});
  }

  void _onSignalEvent(PointerSignalEvent e) {
    if (e is PointerScrollEvent) {
      _send({'t': 'wheel', 'dx': e.scrollDelta.dx, 'dy': e.scrollDelta.dy});
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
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

  // ---------------------------------------------------------------- lifecycle

  void _cleanup({bool notify = true}) {
    _statsTimer?.cancel();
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
    _renderer.srcObject = null;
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
      appBar: AppBar(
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
                  _stats.isNotEmpty && _connected ? '$_state · $_stats' : _state,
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
                    child: Stack(fit: StackFit.expand, children: [
                      RTCVideoView(_renderer, objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitContain),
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
          if (_control && mobile) _mobileDock(),
        ]),
      ]),
    );
  }

  bool get _android => isMobileDevice(Live.I.devices[widget.deviceId] ?? {});

  Widget _specialKeys() => PopupMenuButton<String>(
        tooltip: 'Special keys',
        icon: const Icon(Icons.keyboard_command_key_rounded),
        onSelected: (k) => _send({'t': 'special', 'k': k}),
        itemBuilder: (_) => _android
            ? const [
                PopupMenuItem(value: 'back', child: Text('Back')),
                PopupMenuItem(value: 'home', child: Text('Home')),
                PopupMenuItem(value: 'recents', child: Text('Recent apps')),
                PopupMenuItem(value: 'notifications', child: Text('Notifications')),
                PopupMenuItem(value: 'quick_settings', child: Text('Quick settings')),
                PopupMenuItem(value: 'power', child: Text('Power menu')),
                PopupMenuItem(value: 'lock', child: Text('Lock screen')),
              ]
            : const [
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
        decoration: InputDecoration(hintText: _android ? 'Type here to send text to the device' : 'Type here to send text to the PC'),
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
              btn(Icons.ads_click_rounded, _android ? 'Next tap is Back' : 'Next tap is a right-click', () => setState(() => _rightClickNext = !_rightClickNext), on: _rightClickNext),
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
