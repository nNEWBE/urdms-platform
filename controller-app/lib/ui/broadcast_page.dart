import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../core/api.dart';
import '../core/live.dart';
import '../core/screen_share.dart';
import 'kit.dart';
import 'theme.dart';
import 'widgets.dart';

/// Share this screen with the lab PCs (admins, Windows app), see who is sharing, and watch it.
class BroadcastPage extends StatefulWidget {
  const BroadcastPage({super.key});

  @override
  State<BroadcastPage> createState() => _BroadcastPageState();
}

class _BroadcastPageState extends State<BroadcastPage> {
  int? _labId; // null = all PCs
  bool _lock = true;
  double _fps = 3;
  bool _busy = false;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    ScreenShare.I.refresh();
    // Viewer counts and frame rate change all the time; the live socket only says start/stop.
    _poll = Timer.periodic(const Duration(seconds: 3), (_) {
      if (ScreenShare.I.active) ScreenShare.I.refresh();
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _start() async {
    setState(() => _busy = true);
    await guard(context, () => ScreenShare.I.start(labId: _labId, lock: _lock, fps: _fps), success: 'Sharing your screen');
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _stop() async {
    setState(() => _busy = true);
    await guard(context, () => ScreenShare.I.stop(), success: 'Stopped sharing');
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([ScreenShare.I, Live.I]),
      builder: (context, _) {
        final s = ScreenShare.I;
        final st = s.status;
        return Scaffold(
          body: ListView(padding: pagePadding(context), children: [
            const PageHeader('Share screen', subtitle: 'Show your screen on every lab PC, or on one lab'),
            if (s.active) _activeCard(context, s, st) else _startCard(context, s),
            const SizedBox(height: 16),
            AppCard(
              title: 'How it works',
              child: Text(
                'Your screen is sent to the server a few times a second as pictures; unchanged screens are not re-sent. '
                'The server copies each picture to every PC, so it works the same on a lab network with no internet and '
                'through the hosted server, and a slow PC only skips pictures. Each lab PC shows it in a window opened by '
                'the URDMS agent. In full-screen mode students cannot close it until you stop sharing.',
                style: context.tt.bodySmall,
              ),
            ),
          ]),
        );
      },
    );
  }

  Widget _activeCard(BuildContext context, ScreenShare s, Map<String, dynamic> st) {
    final mine = s.sending;
    final stats = s.senderStats;
    String line(Object? v, String unit) => v == null ? '-' : '$v $unit';
    return AppCard(
      title: mine ? 'You are sharing your screen' : '${st['by']} is sharing their screen',
      description: '${st['lab'] == null ? 'All PCs' : 'Lab ${st['lab']}'} - ${st['lock'] == true ? 'full screen, students cannot close it' : 'in a window'}',
      trailing: const AppBadge('Live', tone: BadgeTone.danger, dot: true),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(spacing: 24, runSpacing: 8, children: [
          _stat(context, 'Lab PCs watching', '${st['agents'] ?? 0}'),
          _stat(context, 'Consoles watching', '${((st['viewers'] ?? 0) as num) - ((st['agents'] ?? 0) as num)}'),
          _stat(context, 'Frames / s', line(mine ? stats['fps'] : st['fpsIn'], '')),
          _stat(context, 'Upload', line(mine ? stats['kbps'] : st['kbpsIn'], 'kbit/s')),
          if (mine) _stat(context, 'Picture size', line(stats['avgKB'], 'KB')),
        ]),
        if (mine && s.error != null) ...[
          const SizedBox(height: 10),
          Text(s.error!, style: context.tt.bodySmall?.copyWith(color: context.pal.danger)),
        ],
        if (!mine && st['senderConnected'] == false) ...[
          const SizedBox(height: 10),
          Text('The sharing console is not connected. The broadcast ends by itself after 30 seconds.', style: context.tt.bodySmall),
        ],
        const SizedBox(height: 16),
        Wrap(spacing: 10, runSpacing: 10, children: [
          AppButton('Watch', icon: Icons.visibility_outlined, variant: BtnVariant.outline,
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const BroadcastViewerPage()))),
          if (Api.I.isAdmin)
            AppButton(mine ? 'Stop sharing' : 'Stop this broadcast',
                icon: Icons.stop_circle_outlined, variant: BtnVariant.destructive, busy: _busy, onPressed: _busy ? null : _stop),
        ]),
      ]),
    );
  }

  Widget _stat(BuildContext context, String label, String value) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(value, style: context.tt.titleMedium),
        Text(label, style: context.tt.bodySmall),
      ]);

  Widget _startCard(BuildContext context, ScreenShare s) {
    if (!Api.I.isAdmin) {
      return const AppCard(child: EmptyState(Icons.cast_outlined, 'Nobody is sharing their screen right now.'));
    }
    if (!s.canSend) {
      return const AppCard(
          child: EmptyState(Icons.desktop_windows_outlined, 'Sharing your screen needs the URDMS Windows app. You can still stop a broadcast or watch one here.'));
    }
    final labs = Live.I.labs;
    final online = Live.I.devices.values.where((d) => d['online'] == true && (_labId == null || d['lab'] == _labName(labs))).length;
    return AppCard(
      title: 'Share my screen',
      description: '$online PC${online == 1 ? '' : 's'} online will show it',
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Show it on', style: context.tt.labelMedium),
        const SizedBox(height: 6),
        DropdownButtonFormField<int?>(
          initialValue: _labId,
          items: [
            const DropdownMenuItem(value: null, child: Text('All PCs')),
            for (final l in labs) DropdownMenuItem(value: (l['id'] as num).toInt(), child: Text('Lab ${l['name']}')),
          ],
          onChanged: (v) => setState(() => _labId = v),
        ),
        const SizedBox(height: 14),
        Text('Smoothness', style: context.tt.labelMedium),
        const SizedBox(height: 6),
        SegmentedButton<double>(
          segments: const [
            ButtonSegment(value: 1, label: Text('Slow network (1/s)')),
            ButtonSegment(value: 3, label: Text('Standard (3/s)')),
            ButtonSegment(value: 6, label: Text('Smooth (6/s)')),
          ],
          selected: {_fps},
          onSelectionChanged: (v) => setState(() => _fps = v.first),
        ),
        const SizedBox(height: 8),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _lock,
          onChanged: (v) => setState(() => _lock = v),
          title: const Text('Full screen on lab PCs'),
          subtitle: const Text('Covers the screen and stays on top; students cannot close it until you stop.'),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: AppButton('Start sharing', icon: Icons.cast_rounded, busy: _busy, onPressed: _busy ? null : _start),
        ),
      ]),
    );
  }

  String? _labName(List<Map<String, dynamic>> labs) {
    for (final l in labs) {
      if ((l['id'] as num).toInt() == _labId) return l['name']?.toString();
    }
    return null;
  }
}

/// Watches the broadcast in the console (any signed-in account).
class BroadcastViewerPage extends StatefulWidget {
  const BroadcastViewerPage({super.key});

  @override
  State<BroadcastViewerPage> createState() => _BroadcastViewerPageState();
}

class _BroadcastViewerPageState extends State<BroadcastViewerPage> {
  WebSocketChannel? _ch;
  StreamSubscription? _sub;
  Uint8List? _jpeg;
  String _state = 'Connecting...';
  int _frames = 0;
  double _fps = 0;
  int _latency = -1;
  final _window = <int>[];

  @override
  void initState() {
    super.initState();
    _connect();
  }

  void _connect() {
    _ch = WebSocketChannel.connect(Uri.parse(Api.I.wsUrl('/ws/broadcast')));
    _sub = _ch!.stream.listen(_onData, onDone: () {
      if (!mounted) return;
      final code = _ch?.closeCode;
      setState(() => _state = code == 4000 ? 'The broadcast ended.' : code == 4004 ? 'Nobody is sharing right now.' : 'Disconnected.');
    }, onError: (_) {});
  }

  void _onData(dynamic data) {
    Uint8List? b;
    if (data is Uint8List) {
      b = data;
    } else if (data is ByteBuffer) {
      b = data.asUint8List();
    } else if (data is List<int>) {
      b = Uint8List.fromList(data);
    }
    if (b == null || b.length < 20 || b[0] != 0x55 || b[1] != 0x42) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final ts = ByteData.sublistView(b, 8, 16).getInt64(0);
    _window.add(now);
    _window.removeWhere((t) => now - t > 5000);
    setState(() {
      _jpeg = Uint8List.sublistView(b!, 16);
      _frames++;
      _fps = _window.length < 2 ? 0 : (_window.length - 1) * 1000 / (now - _window.first);
      _latency = now - ts;
      _state = '';
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _ch?.sink.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final st = ScreenShare.I.status;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: Text(st['by'] == null ? 'Shared screen' : "${st['by']}'s screen"),
        actions: [
          Center(
            child: Padding(
              padding: const EdgeInsets.only(right: 16),
              child: Text(_frames == 0 ? '' : '${_fps.toStringAsFixed(1)} fps${_latency >= 0 && _latency < 60000 ? ' - $_latency ms' : ''}',
                  style: context.tt.bodySmall),
            ),
          ),
        ],
      ),
      body: Center(
        child: _jpeg == null
            ? Text(_state, style: const TextStyle(color: Colors.white70))
            : Image.memory(_jpeg!, gaplessPlayback: true, fit: BoxFit.contain, filterQuality: FilterQuality.medium),
      ),
    );
  }
}
