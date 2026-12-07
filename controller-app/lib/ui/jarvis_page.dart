import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_tts/flutter_tts.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../core/api.dart';
import '../core/live_voice.dart';
import 'theme.dart';
import 'widgets.dart';

enum _Mode { idle, listening, thinking, speaking }

class _Turn {
  final String role; // user | jarvis | system
  final String text;
  final List<dynamic> actions;
  final List<dynamic> pending;
  _Turn(this.role, this.text, {this.actions = const [], this.pending = const []});
}

/// Raised when the AI service cannot be reached at all (as opposed to answering with an error).
class _Offline implements Exception {
  final String detail;
  _Offline(this.detail);
}

const _voices = <(String id, String label, bool female)>[
  ('Aoede', 'Aria - female, breezy', true),
  ('Kore', 'Kora - female, firm', true),
  ('Zephyr', 'Zoe - female, bright', true),
  ('Leda', 'Lea - female, youthful', true),
  ('Charon', 'Chris - male, calm', false),
  ('Puck', 'Pax - male, upbeat', false),
  ('Fenrir', 'Finn - male, energetic', false),
  ('Orus', 'Owen - male, firm', false),
];

const _startCmd = r'ai-service\run-ai.cmd';

String _toolLabel(String tool) {
  final t = tool.toLowerCase();
  if (t.contains('list_devices') || t.contains('get_device') || t.contains('find_device')) return 'Checked devices';
  if (t.contains('lock')) return 'Lock screen';
  if (t.contains('restart')) return 'Restart';
  if (t.contains('shutdown')) return 'Shutdown';
  if (t.contains('request')) return 'Checked requests';
  if (t.contains('screenshot')) return 'Screenshot';
  return tool.replaceAll('_', ' ');
}

/// JARVIS: voice-first natural-language control through the AI service.
/// Destructive actions come back as "pending" and must be confirmed here by a human.
class JarvisPage extends StatefulWidget {
  const JarvisPage({super.key});

  @override
  State<JarvisPage> createState() => _JarvisPageState();
}

class _JarvisPageState extends State<JarvisPage> with SingleTickerProviderStateMixin {
  final _turns = <_Turn>[];
  final _ctl = TextEditingController();
  final _scroll = ScrollController();
  final _tts = FlutterTts();
  late final AnimationController _anim = AnimationController(vsync: this, duration: const Duration(seconds: 4))..repeat();
  late final LiveVoice _live;
  String _liveUser = '', _liveReply = '';
  final _liveActions = <Map<String, dynamic>>[];

  _Mode _mode = _Mode.idle;
  bool _speak = true;
  bool _offline = false; // AI service unreachable
  String _offlineDetail = '';
  bool _checking = true;
  bool? _gemini; // null = unknown
  String _toolHint = ''; // live "Checking devices..." chip while thinking
  final _levelN = ValueNotifier<double>(0); // 0..1 smoothed mic level (repaints the orb only)
  double get _level => _levelN.value;
  set _level(double v) => _levelN.value = v;
  final Set<String> _done = {};

  bool get _busy => _mode == _Mode.thinking;

  @override
  void initState() {
    super.initState();
    _tts.setStartHandler(() => _setMode(_Mode.speaking));
    _tts.setCompletionHandler(() => _setMode(_Mode.idle, only: _Mode.speaking));
    _tts.setCancelHandler(() => _setMode(_Mode.idle, only: _Mode.speaking));
    _tts.setErrorHandler((_) => _setMode(_Mode.idle, only: _Mode.speaking));
    _live = LiveVoice(
      onState: (s) {
        if (!mounted) return;
        setState(() {
          _mode = switch (s) {
            LiveState.listening => _Mode.listening,
            LiveState.thinking || LiveState.connecting => _Mode.thinking,
            LiveState.speaking => _Mode.speaking,
            LiveState.off => _Mode.idle,
          };
          if (s == LiveState.connecting) _toolHint = 'Connecting voice...';
          if (s != LiveState.listening) _level = 0;
        });
      },
      onUserText: (t, fin) {
        if (!mounted) return;
        setState(() {
          if (fin) {
            if (t.isNotEmpty) _turns.add(_Turn('user', t));
            _liveUser = '';
          } else {
            _liveUser = t;
          }
        });
        _toBottom();
      },
      onReply: (t, fin) {
        if (!mounted) return;
        setState(() {
          if (fin) {
            _turns.add(_Turn('jarvis', t, actions: List.of(_liveActions)));
            _liveActions.clear();
            _liveReply = '';
          } else {
            _liveReply = t;
          }
        });
        _toBottom();
      },
      onTool: (tool, status) {
        if (!mounted) return;
        setState(() {
          _toolHint = '${_toolLabel(tool)}...';
          _liveActions.add({'tool': tool, 'status': status});
        });
      },
      onPending: (p) {
        if (!mounted) return;
        setState(() => _turns.add(_Turn('jarvis', 'This needs your confirmation.', pending: p)));
        _toBottom();
      },
      onError: (m) {
        if (!mounted) return;
        setState(() {
          if (!(_turns.isNotEmpty && _turns.last.text == m)) _turns.add(_Turn('system', m));
        });
        _toBottom();
      },
      onLevel: (v) {
        if (mounted) _level = _level * 0.5 + v * 0.5;
      },
    );
    SharedPreferences.getInstance().then((p) {
      final v = p.getString('jarvisVoice');
      if (v != null && _voices.any((e) => e.$1 == v)) _live.voice = v;
      if (mounted) setState(() {});
    });
    _checkHealth();
  }

  Future<void> _pickVoice(String id) async {
    final wasOn = _live.active;
    setState(() => _live.voice = id);
    (await SharedPreferences.getInstance()).setString('jarvisVoice', id);
    if (wasOn) {
      await _live.stop(); // the voice is fixed per session: reconnect with the new one
      await _live.start();
    }
  }

  void _setMode(_Mode m, {_Mode? only}) {
    if (!mounted) return;
    if (only != null && _mode != only) return;
    setState(() => _mode = m);
  }

  // ------------------------------------------------------------------ service

  Future<void> _checkHealth() async {
    setState(() => _checking = true);
    try {
      final r = await http.get(Uri.parse('${Api.I.aiUrl}/health')).timeout(const Duration(seconds: 4));
      final d = jsonDecode(r.body);
      if (!mounted) return;
      setState(() {
        _offline = false;
        _gemini = d is Map ? d['gemini'] == true : null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _offline = true;
        _offlineDetail = e.toString();
      });
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<Map<String, dynamic>> _post(String path, Map<String, dynamic> body) async {
    final http.Response r;
    try {
      r = await http
          .post(Uri.parse('${Api.I.aiUrl}$path'), headers: Api.I.headers, body: jsonEncode(body))
          .timeout(const Duration(seconds: 120));
    } on TimeoutException {
      throw ApiException(0, 'JARVIS took too long to answer. Try again.');
    } catch (e) {
      throw _Offline(e.toString());
    }
    final data = r.body.isEmpty ? {} : jsonDecode(utf8.decode(r.bodyBytes));
    if (r.statusCode != 200) {
      throw ApiException(r.statusCode, data is Map ? (data['detail'] ?? data['message'] ?? 'AI error ${r.statusCode}').toString() : 'AI error');
    }
    return Map<String, dynamic>.from(data);
  }

  void _fail(Object e) {
    if (!mounted) return;
    if (e is _Offline) {
      setState(() {
        _offline = true;
        _offlineDetail = e.detail;
        _mode = _Mode.idle;
      });
      return;
    }
    final msg = e is ApiException ? e.message : e.toString();
    setState(() {
      _turns.add(_Turn('system', msg));
      _mode = _Mode.idle;
    });
    _toBottom();
  }

  // ------------------------------------------------------------------ conversation

  List<Map<String, String>> get _history =>
      _turns.where((m) => m.role != 'system').map((m) => {'role': m.role == 'user' ? 'user' : 'model', 'text': m.text}).toList();

  void _addReply(Map<String, dynamic> r) {
    final text = (r['reply'] ?? '').toString();
    setState(() {
      _turns.add(_Turn('jarvis', text, actions: r['actions'] ?? [], pending: r['pending'] ?? []));
      _toolHint = '';
      _mode = _Mode.idle;
    });
    _toBottom();
    if (_speak && text.isNotEmpty && !_live.active) {
      _tts.speak(text.length > 400 ? text.substring(0, 400) : text);
    }
  }

  void _toBottom() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) {
          _scroll.animateTo(_scroll.position.maxScrollExtent, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
        }
      });

  String _guessTool(String t) {
    t = t.toLowerCase();
    if (t.contains('lock')) return 'Locking...';
    if (t.contains('cpu') || t.contains('usage')) return 'Reading CPU usage...';
    if (t.contains('request')) return 'Checking requests...';
    if (t.contains('restart') || t.contains('shut')) return 'Preparing action...';
    return 'Checking devices...';
  }

  Future<void> _sendText([String? t]) async {
    final text = (t ?? _ctl.text).trim();
    if (text.isEmpty || _busy) return;
    final history = _history;
    _ctl.clear();
    await _tts.stop();
    setState(() {
      _turns.add(_Turn('user', text));
      _mode = _Mode.thinking;
      _toolHint = _guessTool(text);
    });
    _toBottom();
    try {
      _addReply(await _post('/chat', {'message': text, 'history': history}));
    } catch (e) {
      _fail(e);
    }
  }

  Future<void> _micPressed() async {
    if (_live.active) {
      await _live.stop();
      return;
    }
    if (_busy) return;
    await _tts.stop();
    if (_gemini != true || _offline) await _checkHealth(); // the service may have been restarted with a key
    if (!mounted) return;
    if (_offline) return;
    if (_gemini == false) {
      if (_turns.isNotEmpty && _turns.last.role == 'system' && _turns.last.text.startsWith('Voice needs')) return;
      setState(() => _turns.add(_Turn('system', 'Voice needs a Gemini key on the AI service (GEMINI_API_KEY) and internet. Type your command below instead - offline mode understands basic commands.')));
      _toBottom();
      return;
    }
    await _live.start();
  }

  void _orbTapped() {
    if (_mode == _Mode.speaking) {
      _live.interrupt();
    } else {
      _micPressed();
    }
  }

  Future<void> _confirmPending(Map p, bool yes) async {
    setState(() {
      _done.add(p['id']);
      _mode = _Mode.thinking;
      _toolHint = yes ? 'Running...' : 'Cancelling...';
    });
    try {
      if (yes) {
        _addReply(await _post('/confirm', {'id': p['id']}));
      } else {
        await _post('/cancel', {'id': p['id']});
        setState(() {
          _turns.add(_Turn('system', 'Cancelled: ${p['description']}'));
          _mode = _Mode.idle;
        });
        _toBottom();
      }
    } catch (e) {
      _fail(e);
    }
  }

  @override
  void dispose() {
    _live.dispose();
    _anim.dispose();
    _levelN.dispose();
    _tts.stop();
    _ctl.dispose();
    _scroll.dispose();
    super.dispose();
  }

  // ------------------------------------------------------------------ UI

  String get _statusText {
    switch (_mode) {
      case _Mode.listening:
        return 'Listening... just talk';
      case _Mode.thinking:
        return _toolHint.isEmpty ? 'Thinking...' : _toolHint;
      case _Mode.speaking:
        return 'Speaking...';
      case _Mode.idle:
        return _offline ? 'Offline' : 'Tap the mic and speak';
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = context.cs;
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 0),
        child: Row(children: [
          Icon(Icons.graphic_eq, color: cs.primary),
          const SizedBox(width: 8),
          Text('JARVIS', style: context.tt.titleLarge),
          const SizedBox(width: 10),
          if (!_checking) StatusDot(!_offline),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              _offline ? 'offline' : (_gemini == true ? 'Gemini' : 'offline mode (no Gemini key)'),
              style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const Spacer(),
          PopupMenuButton<String>(
            tooltip: 'JARVIS voice',
            icon: const Icon(Icons.record_voice_over_outlined),
            onSelected: _pickVoice,
            itemBuilder: (_) => [
              for (final v in _voices)
                CheckedPopupMenuItem(value: v.$1, checked: _live.voice == v.$1, child: Row(children: [
                  Icon(v.$3 ? Icons.female : Icons.male, size: 18),
                  const SizedBox(width: 8),
                  Text(v.$2),
                ])),
            ],
          ),
          IconButton(
            tooltip: _speak ? 'Mute voice replies' : 'Speak replies',
            icon: Icon(_speak ? Icons.volume_up : Icons.volume_off),
            onPressed: () {
              setState(() => _speak = !_speak);
              if (!_speak) _tts.stop();
            },
          ),
        ]),
      ),
      if (_offline) Expanded(child: _offlineView(context)) else ...[
        SizedBox(
          height: 230,
          child: Center(
            child: GestureDetector(
              onTap: _orbTapped,
              child: AnimatedBuilder(
                animation: Listenable.merge([_anim, _levelN]),
                builder: (_, _) => CustomPaint(
                  size: const Size(210, 210),
                  painter: _OrbPainter(
                    t: _anim.value,
                    mode: _mode,
                    level: _level,
                    base: cs.primary,
                    accent: context.pal.accent,
                    hot: context.pal.danger,
                  ),
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: AnimatedSwitcher(
            duration: kFast,
            child: Text(_statusText, key: ValueKey(_statusText), style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13)),
          ),
        ),
        if (_live.active && _mode == _Mode.listening)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 0),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: Text(
                _liveUser.isEmpty ? '...' : '"$_liveUser"',
                textAlign: TextAlign.center,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 18, fontStyle: FontStyle.italic, color: context.cs.primary),
              ),
            ),
          ),
        const SizedBox(height: 8),
        Expanded(child: _transcript(context)),
        _inputBar(context),
      ],
    ]);
  }

  Widget _offlineView(BuildContext context) {
    final cs = context.cs;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.power_off_outlined, size: 56, color: context.pal.warning),
            const SizedBox(height: 12),
            Text('JARVIS service is offline', style: context.tt.titleLarge),
            const SizedBox(height: 8),
            Text("The AI service isn't answering at ${Api.I.aiUrl}.", textAlign: TextAlign.center, style: TextStyle(color: cs.onSurfaceVariant)),
            if (_offlineDetail.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(_offlineDetail.length > 120 ? '${_offlineDetail.substring(0, 120)}...' : _offlineDetail,
                    textAlign: TextAlign.center, style: TextStyle(color: cs.onSurfaceVariant, fontSize: 11)),
              ),
            const SizedBox(height: 16),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: context.pal.subtle, borderRadius: BorderRadius.circular(Radii.sm)),
              child: Row(children: [
                const Expanded(child: SelectableText(_startCmd, style: TextStyle(fontFamily: 'monospace'))),
                IconButton(
                  tooltip: 'Copy',
                  icon: const Icon(Icons.copy, size: 18),
                  onPressed: () {
                    Clipboard.setData(const ClipboardData(text: _startCmd));
                    toast(context, 'Copied');
                  },
                ),
              ]),
            ),
            const SizedBox(height: 6),
            Text('Run it on the machine hosting the AI service (it needs Python). Set GEMINI_API_KEY first only if you want voice and smart answers.',
                textAlign: TextAlign.center, style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12)),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _checking ? null : _checkHealth,
              icon: _checking ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.refresh),
              label: const Text('Retry'),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _transcript(BuildContext context) {
    final cs = context.cs;
    if (_turns.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: [
            for (final s in const ['Which PCs are online?', 'Is anyone playing games?', 'Check CPU usage of all computers'])
              ActionChip(label: Text(s), onPressed: () => _sendText(s)),
          ]),
        ),
      );
    }
    return ListView.builder(
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      itemCount: _turns.length + ((_liveUser.isNotEmpty ? 1 : 0) + (_liveReply.isNotEmpty ? 1 : 0)),
      itemBuilder: (_, i) {
        _Turn m;
        if (i < _turns.length) {
          m = _turns[i];
        } else if (_liveUser.isNotEmpty && i == _turns.length) {
          m = _Turn('user', _liveUser);
        } else {
          m = _Turn('jarvis', _liveReply);
        }
        final mine = m.role == 'user';
        final sys = m.role == 'system';
        return Align(
          alignment: Alignment.center,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start, children: [
                Text(mine ? 'YOU' : (sys ? 'NOTICE' : 'JARVIS'),
                    style: TextStyle(fontSize: 10, letterSpacing: 1.2, color: sys ? context.pal.warning : cs.onSurfaceVariant)),
                const SizedBox(height: 2),
                SelectableText(
                  m.text,
                  textAlign: mine ? TextAlign.right : TextAlign.left,
                  style: TextStyle(
                    fontSize: mine ? 15 : 17,
                    color: mine ? cs.onSurfaceVariant : (sys ? context.pal.warning : cs.onSurface),
                  ),
                ),
                if (m.actions.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Wrap(spacing: 6, runSpacing: 4, children: [
                      for (final a in m.actions)
                        Chip(
                          visualDensity: VisualDensity.compact,
                          avatar: Icon(a['status'] == 'error' ? Icons.error_outline : Icons.check_circle_outline,
                              size: 16, color: a['status'] == 'error' ? context.pal.danger : context.pal.success),
                          label: Text(_toolLabel('${a['tool']}'), style: const TextStyle(fontSize: 12)),
                        ),
                    ]),
                  ),
                for (final p in m.pending) _pendingCard(context, p),
              ]),
            ),
          ),
        );
      },
    );
  }

  Widget _pendingCard(BuildContext context, Map p) {
    final handled = _done.contains(p['id']);
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: context.pal.warning.withValues(alpha: 0.08),
        border: Border.all(color: context.pal.warning.withValues(alpha: 0.7)),
        borderRadius: BorderRadius.circular(Radii.md),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.shield_outlined, color: context.pal.warning, size: 18),
          const SizedBox(width: 8),
          Expanded(child: Text('Confirm: ${p['description']}', style: const TextStyle(fontWeight: FontWeight.w600))),
        ]),
        const SizedBox(height: 8),
        if (handled)
          const Text('Handled.', style: TextStyle(fontStyle: FontStyle.italic))
        else
          Row(children: [
            FilledButton.icon(onPressed: _busy ? null : () => _confirmPending(p, true), icon: const Icon(Icons.check, size: 18), label: const Text('Confirm')),
            const SizedBox(width: 8),
            OutlinedButton(onPressed: _busy ? null : () => _confirmPending(p, false), child: const Text('Cancel')),
          ]),
      ]),
    );
  }

  Widget _inputBar(BuildContext context) {
    final listening = _live.active;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
        child: Row(children: [
          Expanded(
            child: TextField(
              controller: _ctl,
              enabled: !listening,
              decoration: InputDecoration(hintText: listening ? 'Voice is on - tap the mic to end' : 'Or type a command...'),
              onSubmitted: (_) => _sendText(),
            ),
          ),
          const SizedBox(width: 8),
          IconButton.filledTonal(tooltip: 'Send', icon: const Icon(Icons.send), onPressed: _busy || listening ? null : () => _sendText()),
          const SizedBox(width: 8),
          IconButton.filled(
            iconSize: 28,
            style: IconButton.styleFrom(backgroundColor: listening ? context.pal.danger : null, minimumSize: const Size(52, 52)),
            tooltip: listening ? 'End voice' : 'Talk to JARVIS',
            icon: Icon(listening ? Icons.stop : Icons.mic),
            onPressed: _micPressed,
          ),
        ]),
      ),
    );
  }
}

/// Animated orb: breathing when idle, reacts to input level while listening, spins while
/// thinking, pulses ripples while speaking.
class _OrbPainter extends CustomPainter {
  final double t; // 0..1 looping
  final _Mode mode;
  final double level;
  final Color base, accent, hot;
  _OrbPainter({required this.t, required this.mode, required this.level, required this.base, required this.accent, required this.hot});

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final tau = 2 * math.pi;
    final color = mode == _Mode.listening ? hot : (mode == _Mode.speaking ? accent : base);
    double r = size.width * 0.27;
    switch (mode) {
      case _Mode.idle:
        r += math.sin(t * tau) * 3;
      case _Mode.listening:
        r += level * 26 + math.sin(t * tau * 4) * 2;
      case _Mode.thinking:
        r += math.sin(t * tau * 2) * 4;
      case _Mode.speaking:
        r += math.sin(t * tau * 6).abs() * 10;
    }
    // glow
    canvas.drawCircle(
      c,
      r * 1.9,
      Paint()
        ..shader = RadialGradient(colors: [color.withValues(alpha: 0.35), color.withValues(alpha: 0)]).createShader(Rect.fromCircle(center: c, radius: r * 1.9)),
    );
    // ripples
    if (mode == _Mode.speaking || mode == _Mode.listening) {
      for (var i = 0; i < 3; i++) {
        final p = (t * (mode == _Mode.speaking ? 3 : 2) + i / 3) % 1.0;
        canvas.drawCircle(c, r + p * size.width * 0.2, Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = color.withValues(alpha: (1 - p) * 0.5));
      }
    }
    // thinking: orbiting arc
    if (mode == _Mode.thinking) {
      canvas.drawArc(
        Rect.fromCircle(center: c, radius: r + 16),
        t * tau * 2,
        math.pi * 1.2,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4
          ..strokeCap = StrokeCap.round
          ..color = accent,
      );
    }
    // core
    canvas.drawCircle(
      c,
      r,
      Paint()..shader = RadialGradient(center: const Alignment(-0.3, -0.3), colors: [Color.lerp(color, Colors.white, 0.45)!, color, Color.lerp(color, Colors.black, 0.4)!]).createShader(Rect.fromCircle(center: c, radius: r)),
    );
    // waveform bars across the core
    final bars = 9;
    for (var i = 0; i < bars; i++) {
      final k = i / (bars - 1);
      final env = math.sin(k * math.pi);
      double amp;
      switch (mode) {
        case _Mode.idle:
          amp = 0.08;
        case _Mode.listening:
          amp = 0.1 + level * 0.9 * (0.5 + 0.5 * math.sin(t * tau * 5 + i));
        case _Mode.thinking:
          amp = 0.15 + 0.2 * (0.5 + 0.5 * math.sin(t * tau * 3 - i * 0.7));
        case _Mode.speaking:
          amp = 0.2 + 0.7 * (0.5 + 0.5 * math.sin(t * tau * 6 + i * 1.3));
      }
      final h = r * 0.9 * env * amp + 3;
      final x = c.dx + (k - 0.5) * r * 1.3;
      canvas.drawLine(Offset(x, c.dy - h / 2), Offset(x, c.dy + h / 2), Paint()
        ..strokeWidth = 4
        ..strokeCap = StrokeCap.round
        ..color = Colors.white.withValues(alpha: 0.9));
    }
  }

  @override
  bool shouldRepaint(_OrbPainter o) => true;
}
