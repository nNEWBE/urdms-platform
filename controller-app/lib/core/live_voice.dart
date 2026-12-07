import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:http/http.dart' as http;
import 'package:record/record.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'api.dart';

enum LiveState { off, connecting, listening, thinking, speaking }

/// Hands-free voice conversation over Gemini Live (speech-to-speech).
///
/// The JARVIS service mints a one-use token (POST /live/session) so the real API key never reaches the
/// app; the mic then streams 16 kHz PCM straight to Google over a WebSocket and Google streams 24 kHz
/// PCM answers back. Whatever tools the model calls are executed by the JARVIS service (POST /live/tool)
/// with the user's own login, so permissions, auditing and the confirm-before-risky gate still apply.
///
/// Works on web, Android and Windows (no dart:io). The mic is held back while JARVIS speaks (no echo
/// loop); tap the orb to cut it off.
class LiveVoice {
  LiveVoice({
    required this.onState,
    required this.onUserText,
    required this.onReply,
    required this.onTool,
    required this.onPending,
    required this.onError,
    required this.onLevel,
  });

  final void Function(LiveState s) onState;
  final void Function(String text, bool finalized) onUserText; // live transcript of the user
  final void Function(String text, bool finalized) onReply; // live transcript of JARVIS
  final void Function(String tool, String status) onTool; // tool activity
  final void Function(List<dynamic> pending) onPending; // risky actions that need Confirm
  final void Function(String message) onError;
  final void Function(double level) onLevel;
  /// Gemini prebuilt voice name used for the next session.
  String voice = 'Charon';

  static const _micRate = 16000;
  static const _outRate = 24000;

  final _rec = AudioRecorder();
  // Two players alternate: while one speaks, the next segment is already loaded on the other,
  // so there is no load gap between segments.
  final _players = [AudioPlayer(), AudioPlayer()];
  int _cur = 0;
  bool _nextReady = false;
  final _subs = <StreamSubscription>[];
  WebSocketChannel? _ws;
  StreamSubscription? _wsSub, _micSub;
  LiveState state = LiveState.off;
  bool _ready = false, _closed = true;

  // transcripts of the turn in progress
  String _user = '', _reply = '';

  // playback
  final _segments = <Uint8List>[];
  final _chunk = BytesBuilder();
  bool _playing = false;
  bool _turnDone = true;

  bool get active => !_closed;

  void _set(LiveState s) {
    if (state == s) return;
    state = s;
    onState(s);
  }

  Future<Map<String, dynamic>> _post(String path, Map<String, dynamic> body) async {
    final r = await http.post(Uri.parse('${Api.I.aiUrl}$path'), headers: Api.I.headers, body: jsonEncode(body)).timeout(const Duration(seconds: 60));
    final data = r.body.isEmpty ? {} : jsonDecode(utf8.decode(r.bodyBytes));
    if (r.statusCode != 200) {
      throw ApiException(r.statusCode, data is Map ? (data['detail'] ?? data['message'] ?? 'AI error ${r.statusCode}').toString() : 'AI error');
    }
    return Map<String, dynamic>.from(data);
  }

  /// Starts the conversation. Errors are reported through [onError] and leave the object stopped.
  Future<void> start() async {
    if (!_closed) return;
    _closed = false;
    _ready = false;
    _set(LiveState.connecting);
    try {
      if (!await _rec.hasPermission()) throw 'Microphone permission denied';
      final cfg = await _post('/live/session', {'voice': voice, 'language': 'en', 'localTime': DateTime.now().toString()});
      if (_closed) return;
      final ws = WebSocketChannel.connect(Uri.parse(cfg['url'] as String));
      await ws.ready.timeout(const Duration(seconds: 12));
      _ws = ws;
      _wsSub = ws.stream.listen(_onSocket, onDone: () => _onClosed(), onError: (_) => _onClosed(), cancelOnError: true);
      ws.sink.add(jsonEncode({'setup': cfg['setup']}));
      Timer(const Duration(seconds: 12), () {
        if (!_closed && !_ready) {
          onError('Voice connection timed out.');
          stop();
        }
      });
    } catch (e) {
      final m = e is ApiException ? e.message : (e is String ? e : 'Could not start voice: $e');
      onError(m);
      await stop();
    }
  }

  Future<void> _startMic() async {
    final stream = await _rec.startStream(const RecordConfig(encoder: AudioEncoder.pcm16bits, sampleRate: _micRate, numChannels: 1, echoCancel: true, noiseSuppress: true));
    _micSub = stream.listen((chunk) {
      // RMS level for the orb (works even while muted so the orb stays alive)
      if (chunk.length >= 2) {
        final bd = ByteData.sublistView(chunk);
        double sum = 0;
        final n = chunk.length ~/ 2;
        for (var i = 0; i < n; i++) {
          final v = bd.getInt16(i * 2, Endian.little) / 32768.0;
          sum += v * v;
        }
        final rms = math.sqrt(sum / n);
        if (state == LiveState.listening) onLevel((rms * 6).clamp(0.0, 1.0));
      }
      // Held back while JARVIS talks or thinks: no echo loop.
      if (state != LiveState.listening) return;
      _ws?.sink.add(jsonEncode({
        'realtimeInput': {'audio': {'data': base64Encode(chunk), 'mimeType': 'audio/pcm;rate=$_micRate'}}
      }));
    }, onError: (_) {});
  }

  void _onClosed() {
    if (_closed) return;
    onError('Voice connection closed.');
    stop();
  }

  void _onSocket(dynamic raw) {
    Map<String, dynamic> m;
    try {
      m = jsonDecode(raw is String ? raw : utf8.decode(raw as List<int>, allowMalformed: true)) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    if (m['setupComplete'] != null && !_ready) {
      _ready = true;
      _set(LiveState.listening);
      _startMic().catchError((e) {
        onError('Could not start the microphone.');
        stop();
      });
      return;
    }
    if (m['error'] is Map) {
      onError(((m['error'] as Map)['message'] ?? 'Voice connection error').toString());
      return;
    }
    final call = m['toolCall'];
    if (call is Map && call['functionCalls'] is List) {
      _set(LiveState.thinking);
      _answerTools((call['functionCalls'] as List).whereType<Map>().toList());
      return;
    }
    final sc = m['serverContent'];
    if (sc is! Map) return;

    if (sc['interrupted'] == true) {
      _flushOutput();
      _set(LiveState.listening);
      return;
    }
    final inT = sc['inputTranscription'];
    if (inT is Map && inT['text'] is String && state == LiveState.listening) {
      _user += inT['text'] as String;
      onUserText(_user.trim(), false);
    }
    final outT = sc['outputTranscription'];
    if (outT is Map && outT['text'] is String) {
      if (_turnDone) _beginTurn();
      _reply += outT['text'] as String;
      onReply(_reply.trim(), false);
    }
    final parts = (sc['modelTurn'] is Map ? (sc['modelTurn'] as Map)['parts'] : null) as List?;
    for (final p in parts ?? const []) {
      final data = p is Map && p['inlineData'] is Map ? (p['inlineData'] as Map)['data'] : null;
      if (data is! String || data.isEmpty) continue;
      if (_turnDone) _beginTurn();
      _set(LiveState.speaking);
      _enqueue(base64Decode(data));
    }
    if (sc['turnComplete'] == true) {
      _turnDone = true;
      if (_user.trim().isNotEmpty) onUserText(_user.trim(), true);
      if (_reply.trim().isNotEmpty) onReply(_reply.trim(), true);
      _user = '';
      _reply = '';
      _drain(force: true);
      if (!_playing && _segments.isEmpty) _set(LiveState.listening);
    }
  }

  void _beginTurn() {
    _turnDone = false;
    if (_user.trim().isNotEmpty) onUserText(_user.trim(), true);
    _user = '';
    _reply = '';
  }

  Future<void> _answerTools(List<Map> calls) async {
    final responses = <Map<String, dynamic>>[];
    for (final c in calls) {
      final name = '${c['name']}';
      final args = Map<String, dynamic>.from((c['args'] as Map?) ?? {});
      Map<String, dynamic> result;
      try {
        final r = await _post('/live/tool', {'name': name, 'args': args});
        result = {'result': r['result']};
        for (final a in (r['actions'] as List? ?? const [])) {
          onTool('${a['tool']}', '${a['status']}');
        }
        final pend = r['pending'] as List? ?? const [];
        if (pend.isNotEmpty) {
          onTool(name, 'needs confirmation');
          onPending(pend);
        }
      } catch (e) {
        result = {'error': e is ApiException ? e.message : e.toString()};
        onTool(name, 'error');
      }
      responses.add({'id': c['id'], 'name': name, 'response': result});
    }
    if (_closed) return;
    _ws?.sink.add(jsonEncode({'toolResponse': {'functionResponses': responses}}));
  }

  // ------------------------------------------------------------------ playback

  /// PCM16 24 kHz chunks are batched into short WAV segments and played back to back.
  void _enqueue(List<int> pcm) {
    _chunk.add(pcm);
    // first segment goes out early for low latency; later ones are bigger to avoid gaps
    final target = _playing || _segments.isNotEmpty ? (_outRate * 2 * 1.2).round() : (_outRate * 2 * 0.35).round();
    if (_chunk.length >= target) _drain();
  }

  void _drain({bool force = false}) {
    if (_chunk.length == 0) {
      if (force && !_playing && _segments.isNotEmpty) _playNext();
      return;
    }
    _segments.add(_wav(_chunk.takeBytes()));
    if (!_playing) _playNext();
  }

  Future<void> _playNext() async {
    if (_closed) return;
    if (_segments.isEmpty) {
      _playing = false;
      _nextReady = false;
      if (_turnDone && _chunk.length == 0) _set(LiveState.listening);
      return;
    }
    if (_subs.isEmpty) {
      for (final p in _players) {
        p.setReleaseMode(ReleaseMode.stop);
        _subs.add(p.onPlayerComplete.listen((_) => _segmentDone(p)));
      }
    }
    _playing = true;
    final p = _players[_cur];
    try {
      if (_nextReady) {
        _nextReady = false;
        await p.resume(); // already loaded
      } else {
        await p.play(BytesSource(_segments.removeAt(0), mimeType: 'audio/wav'));
      }
    } catch (_) {
      return _segmentDone(p);
    }
    _preloadNext();
  }

  Future<void> _preloadNext() async {
    if (_segments.isEmpty || _nextReady || _closed) return;
    final other = _players[1 - _cur];
    try {
      await other.setSource(BytesSource(_segments.removeAt(0), mimeType: 'audio/wav'));
      _nextReady = true;
    } catch (_) {}
  }

  void _segmentDone(AudioPlayer p) {
    if (_closed || !identical(p, _players[_cur])) return;
    _cur = 1 - _cur;
    if (!_nextReady && _segments.isEmpty && _chunk.length > 0) _drain(); // flush the tail
    _playNext();
  }

  void _flushOutput() {
    _segments.clear();
    _chunk.clear();
    _playing = false;
    _turnDone = true;
    _nextReady = false;
    for (final p in _players) {
      p.stop();
    }
  }

  /// Cut JARVIS off and listen again.
  void interrupt() {
    if (state == LiveState.speaking) {
      _flushOutput();
      _set(LiveState.listening);
    }
  }

  Uint8List _wav(Uint8List pcm) {
    final h = ByteData(44);
    void s(int o, String t) {
      for (var i = 0; i < 4; i++) {
        h.setUint8(o + i, t.codeUnitAt(i));
      }
    }

    s(0, 'RIFF');
    h.setUint32(4, 36 + pcm.length, Endian.little);
    s(8, 'WAVE');
    s(12, 'fmt ');
    h.setUint32(16, 16, Endian.little);
    h.setUint16(20, 1, Endian.little);
    h.setUint16(22, 1, Endian.little);
    h.setUint32(24, _outRate, Endian.little);
    h.setUint32(28, _outRate * 2, Endian.little);
    h.setUint16(32, 2, Endian.little);
    h.setUint16(34, 16, Endian.little);
    s(36, 'data');
    h.setUint32(40, pcm.length, Endian.little);
    return (BytesBuilder()..add(h.buffer.asUint8List())..add(pcm)).toBytes();
  }

  Future<void> stop() async {
    _closed = true;
    _ready = false;
    _micSub?.cancel();
    _wsSub?.cancel();
    try {
      _ws?.sink.close();
    } catch (_) {}
    _ws = null;
    _flushOutput();
    try {
      if (await _rec.isRecording()) await _rec.stop();
    } catch (_) {}
    onLevel(0);
    _set(LiveState.off);
  }

  Future<void> dispose() async {
    await stop();
    for (final x in _subs) {
      x.cancel();
    }
    for (final p in _players) {
      p.dispose();
    }
    _rec.dispose();
  }
}
