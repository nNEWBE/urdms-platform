import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import '../core/api.dart';
import '../core/read_bytes.dart';
import 'theme.dart';
import 'widgets.dart';

class _Msg {
  final String role; // user | assistant | system
  final String text;
  final List<dynamic> actions;
  final List<dynamic> pending;
  _Msg(this.role, this.text, {this.actions = const [], this.pending = const []});
}

/// JARVIS: natural-language (text or voice) control through the Gemini-powered AI service.
/// Destructive actions come back as "pending" and must be confirmed here by a human.
class JarvisPage extends StatefulWidget {
  const JarvisPage({super.key});

  @override
  State<JarvisPage> createState() => _JarvisPageState();
}

class _JarvisPageState extends State<JarvisPage> {
  final _msgs = <_Msg>[
    _Msg('assistant', 'Hi, I am JARVIS. Try: "Which PCs are online?", "Is anyone playing games?", '
        '"Lock the PC in row 3 seat 2", or "Check CPU usage of all computers".'),
  ];
  final _ctl = TextEditingController();
  final _scroll = ScrollController();
  final _rec = AudioRecorder();
  final _tts = FlutterTts();
  bool _busy = false;
  bool _recording = false;
  bool _speak = true;
  final Set<String> _done = {};

  List<Map<String, String>> get _history => _msgs
      .where((m) => m.role != 'system')
      .skip(1)
      .map((m) => {'role': m.role == 'user' ? 'user' : 'model', 'text': m.text})
      .toList();

  Future<Map<String, dynamic>> _post(String path, Map<String, dynamic> body) async {
    final r = await http
        .post(Uri.parse('${Api.I.aiUrl}$path'), headers: Api.I.headers, body: jsonEncode(body))
        .timeout(const Duration(seconds: 120));
    final data = r.body.isEmpty ? {} : jsonDecode(utf8.decode(r.bodyBytes));
    if (r.statusCode != 200) {
      throw ApiException(r.statusCode, data is Map ? (data['detail'] ?? data['message'] ?? 'AI error ${r.statusCode}').toString() : 'AI error');
    }
    return Map<String, dynamic>.from(data);
  }

  void _addReply(Map<String, dynamic> r) {
    final text = (r['reply'] ?? '').toString();
    setState(() => _msgs.add(_Msg('assistant', text, actions: r['actions'] ?? [], pending: r['pending'] ?? [])));
    _toBottom();
    if (_speak && text.isNotEmpty) _tts.speak(text.length > 600 ? text.substring(0, 600) : text);
  }

  void _toBottom() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) _scroll.animateTo(_scroll.position.maxScrollExtent, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
      });

  Future<void> _sendText([String? t]) async {
    final text = (t ?? _ctl.text).trim();
    if (text.isEmpty || _busy) return;
    final history = _history;
    _ctl.clear();
    setState(() {
      _msgs.add(_Msg('user', text));
      _busy = true;
    });
    _toBottom();
    try {
      _addReply(await _post('/chat', {'message': text, 'history': history}));
    } catch (e) {
      setState(() => _msgs.add(_Msg('system', 'Error: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _toggleRecord() async {
    if (_recording) {
      final path = await _rec.stop();
      setState(() => _recording = false);
      if (path == null) return;
      setState(() => _busy = true);
      try {
        final bytes = await readRecording(path);
        final history = _history;
        final r = await _post('/voice', {'audio': base64Encode(bytes), 'mimeType': 'audio/wav', 'history': history});
        if ((r['transcript'] ?? '').toString().isNotEmpty) {
          setState(() => _msgs.add(_Msg('user', '🎤 ${r['transcript']}')));
        }
        _addReply(r);
      } catch (e) {
        setState(() => _msgs.add(_Msg('system', 'Voice error: $e')));
      } finally {
        if (mounted) setState(() => _busy = false);
      }
      return;
    }
    if (!await _rec.hasPermission()) {
      if (mounted) toast(context, 'Microphone permission denied', error: true);
      return;
    }
    if (!await _rec.isEncoderSupported(AudioEncoder.wav)) {
      if (mounted) toast(context, 'WAV recording not supported on this platform', error: true);
      return;
    }
    await _tts.stop();
    final path = kIsWeb ? '' : '${(await getTemporaryDirectory()).path}/jarvis_${DateTime.now().millisecondsSinceEpoch}.wav';
    await _rec.start(const RecordConfig(encoder: AudioEncoder.wav, sampleRate: 16000, numChannels: 1), path: path);
    setState(() => _recording = true);
  }

  Future<void> _confirm(Map p, bool yes) async {
    setState(() {
      _done.add(p['id']);
      _busy = true;
    });
    try {
      if (yes) {
        _addReply(await _post('/confirm', {'id': p['id']}));
      } else {
        await _post('/cancel', {'id': p['id']});
        setState(() => _msgs.add(_Msg('system', 'Cancelled: ${p['description']}')));
      }
    } catch (e) {
      setState(() => _msgs.add(_Msg('system', 'Error: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _rec.dispose();
    _tts.stop();
    _ctl.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 0),
        child: Row(children: [
          Icon(Icons.graphic_eq, color: cs.primary),
          const SizedBox(width: 8),
          Text('JARVIS', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(width: 8),
          Flexible(child: Text('Gemini · ${Api.I.aiUrl}', style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12), overflow: TextOverflow.ellipsis)),
          const Spacer(),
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
      Expanded(
        child: ListView.builder(
          controller: _scroll,
          padding: const EdgeInsets.all(16),
          itemCount: _msgs.length,
          itemBuilder: (_, i) {
            final m = _msgs[i];
            final mine = m.role == 'user';
            final sys = m.role == 'system';
            return Align(
              alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: Card(
                  color: mine ? cs.primaryContainer : (sys ? cs.errorContainer : null),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      SelectableText(m.text),
                      for (final a in m.actions)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text('⚙ ${a['tool']} ${a['args'] ?? ''} → ${a['status'] ?? 'done'}',
                              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                        ),
                      for (final p in m.pending)
                        Container(
                          margin: const EdgeInsets.only(top: 8),
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            border: Border.all(color: context.pal.warning),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Row(children: [
                              Icon(Icons.shield_outlined, color: context.pal.warning, size: 18),
                              const SizedBox(width: 6),
                              Expanded(child: Text('Needs your confirmation: ${p['description']}')),
                            ]),
                            const SizedBox(height: 6),
                            if (_done.contains(p['id']))
                              const Text('Handled.', style: TextStyle(fontStyle: FontStyle.italic))
                            else
                              Row(children: [
                                FilledButton(onPressed: _busy ? null : () => _confirm(p, true), child: const Text('Confirm')),
                                const SizedBox(width: 8),
                                OutlinedButton(onPressed: _busy ? null : () => _confirm(p, false), child: const Text('Cancel')),
                              ]),
                          ]),
                        ),
                    ]),
                  ),
                ),
              ),
            );
          },
        ),
      ),
      if (_busy) const LinearProgressIndicator(),
      SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(children: [
            IconButton.filled(
              style: IconButton.styleFrom(backgroundColor: _recording ? context.pal.danger : null),
              tooltip: _recording ? 'Stop and send' : 'Talk to JARVIS',
              icon: Icon(_recording ? Icons.stop : Icons.mic),
              onPressed: _busy && !_recording ? null : _toggleRecord,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: _ctl,
                enabled: !_recording,
                decoration: InputDecoration(hintText: _recording ? 'Listening... tap stop when done' : 'Ask JARVIS...'),
                onSubmitted: (_) => _sendText(),
              ),
            ),
            const SizedBox(width: 8),
            IconButton.filledTonal(icon: const Icon(Icons.send), onPressed: _busy ? null : () => _sendText()),
          ]),
        ),
      ),
    ]);
  }
}
