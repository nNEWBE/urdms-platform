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

/// Share this screen (or one window) with lab PCs, follow each PC's state, and watch it.
class BroadcastPage extends StatefulWidget {
  const BroadcastPage({super.key});

  @override
  State<BroadcastPage> createState() => _BroadcastPageState();
}

/// Rough download per PC while the screen changes, in kbit/s, for each smoothness (measured 1366 px JPEGs).
int _kbpsPerPc(double fps) => fps <= 1 ? 350 : (fps <= 3 ? 1200 : 2600);

class _BroadcastPageState extends State<BroadcastPage> {
  // setup
  int _scope = 0; // 0 all PCs, 1 one lab, 2 picked PCs
  int? _labId;
  final Set<int> _picked = {};
  String _search = '';
  bool _lock = true;
  double _fps = 3;
  String _source = 'monitor:-1';
  Map<String, dynamic>? _sources;
  bool _loadingSources = false;
  bool _busy = false;
  final Set<int> _retrying = {};
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    ScreenShare.I.refresh();
    // Per-PC states and rates change all the time; the live socket only says start/stop.
    _poll = Timer.periodic(const Duration(seconds: 2), (_) {
      if (ScreenShare.I.active) ScreenShare.I.refresh();
    });
    if (ScreenShare.I.canSend) _loadSources();
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _loadSources() async {
    setState(() => _loadingSources = true);
    try {
      final s = await ScreenShare.I.listSources();
      if (!mounted) return;
      setState(() {
        _sources = s;
        if (!_sourceKeys(s).contains(_source)) _source = 'monitor:-1';
      });
    } catch (_) {
      if (mounted) setState(() => _sources = const {'monitors': [], 'windows': []});
    } finally {
      if (mounted) setState(() => _loadingSources = false);
    }
  }

  // ------------------------------------------------------------------ data

  int? get _own => ScreenShare.I.ownDeviceId;

  /// Windows PCs (the only ones with a viewer), not this PC.
  List<Map<String, dynamic>> get _pcs {
    final own = _own;
    final list = [
      for (final d in Live.I.devices.values)
        if ((d['platform'] ?? 'windows').toString().toLowerCase() == 'windows' && d['id'] != own) d,
    ];
    list.sort((a, b) => '${a['lab']} ${a['name']}'.toLowerCase().compareTo('${b['lab']} ${b['name']}'.toLowerCase()));
    return list;
  }

  String? _labName(int? id) {
    for (final l in Live.I.labs) {
      if ((l['id'] as num).toInt() == id) return l['name']?.toString();
    }
    return null;
  }

  /// The PCs the current setup would reach.
  List<Map<String, dynamic>> get _chosen {
    final pcs = _pcs;
    return switch (_scope) {
      1 =>
        _labId == null
            ? const []
            : [
                for (final d in pcs)
                  if (_sameLab(d['lab'], _labName(_labId))) d,
              ],
      2 => [
        for (final d in pcs)
          if (_picked.contains(d['id'])) d,
      ],
      _ => pcs,
    };
  }

  static bool _sameLab(Object? a, Object? b) =>
      a != null && b != null && a.toString().trim().toLowerCase() == b.toString().trim().toLowerCase();

  static bool _online(Map d) => d['online'] == true;

  /// A server in a private address range is a lab-network server: no internet line in between.
  bool get _lanServer {
    final h = Uri.tryParse(Api.I.baseUrl)?.host ?? '';
    return h == 'localhost' || h.endsWith('.local') || RegExp(r'^(10\.|192\.168\.|127\.|172\.(1[6-9]|2\d|3[01])\.)').hasMatch(h);
  }

  // ------------------------------------------------------------------ actions

  Future<void> _start() async {
    setState(() => _busy = true);
    await guard(
      context,
      () => ScreenShare.I.start(
        labId: _scope == 1 ? _labId : null,
        deviceIds: _scope == 2 ? _picked.toList() : null,
        lock: _lock,
        fps: _fps,
        source: _source,
      ),
      success: 'Sharing your screen',
    );
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _stop() async {
    setState(() => _busy = true);
    await guard(context, () => ScreenShare.I.stop(), success: 'Stopped sharing');
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _retry(Iterable<int> ids) async {
    setState(() => _retrying.addAll(ids));
    for (final id in ids.toList()) {
      await guard(context, () => ScreenShare.I.retry(id));
    }
    if (mounted) setState(() => _retrying.removeAll(ids));
  }

  // ------------------------------------------------------------------ build

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([ScreenShare.I, Live.I]),
      builder: (context, _) {
        final s = ScreenShare.I;
        return Scaffold(
          body: ListView(
            padding: pagePadding(context),
            children: [
              const PageHeader('Share screen', subtitle: 'Show your screen on lab PCs so students can follow along'),
              if (s.active) ...[
                _liveCard(context, s),
                if (Api.I.isAdmin) ...[const SizedBox(height: 16), _pcsCard(context, s)],
              ] else if (!Api.I.isAdmin)
                const AppCard(child: EmptyState(Icons.cast_outlined, 'Nobody is sharing their screen right now.'))
              else if (!s.canSend)
                const AppCard(
                  child: EmptyState(
                    Icons.desktop_windows_outlined,
                    'Sharing your screen needs the URDMS Windows app. You can watch or stop a share from here.',
                  ),
                )
              else
                _setupCard(context),
            ],
          ),
        );
      },
    );
  }

  // ------------------------------------------------------------------ setup

  Widget _setupCard(BuildContext context) {
    final chosen = _chosen;
    final online = chosen.where(_online).length;
    final canStart = !_busy && online > 0;
    return AppCard(
      title: 'Share my screen',
      description: 'Pick who sees it and what to show, then start.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _label(context, '1. Show it on'),
          Align(
            alignment: Alignment.centerLeft,
            child: AppTabs(labels: const ['All PCs', 'One lab', 'Pick PCs'], index: _scope, onChanged: (i) => setState(() => _scope = i)),
          ),
          const SizedBox(height: 10),
          if (_scope == 1) _labChips(context),
          if (_scope == 2) _pcPicker(context),
          const SizedBox(height: 18),
          _label(context, '2. What to share'),
          _sourcePicker(context, _source, (v) => setState(() => _source = v)),
          const SizedBox(height: 18),
          _label(context, '3. How'),
          SegmentedButton<double>(
            segments: const [
              ButtonSegment(value: 1, label: Text('Light (1/s)')),
              ButtonSegment(value: 3, label: Text('Standard (3/s)')),
              ButtonSegment(value: 6, label: Text('Smooth (6/s)')),
            ],
            selected: {_fps},
            showSelectedIcon: false,
            onSelectionChanged: (v) => setState(() => _fps = v.first),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _lock,
            onChanged: (v) => setState(() => _lock = v),
            title: const Text('Full screen on lab PCs'),
            subtitle: Text(
              _lock
                  ? 'Covers the screen and stays on top; students cannot close it until you stop.'
                  : 'Opens in a window students can move or close (you can reopen it from here).',
            ),
          ),
          const SizedBox(height: 6),
          _networkNote(context, online),
          const SizedBox(height: 14),
          Row(
            children: [
              AppButton('Start sharing', icon: Icons.cast_rounded, busy: _busy, onPressed: canStart ? _start : null),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  online == 0
                      ? (chosen.isEmpty ? 'Choose at least one PC.' : 'None of the chosen PCs is online.')
                      : '$online PC${online == 1 ? '' : 's'} online will show it'
                            '${chosen.length > online ? '; ${chosen.length - online} offline join when they come online' : ''}.',
                  style: context.tt.bodySmall,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _label(BuildContext context, String t) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(t, style: context.tt.labelLarge),
  );

  Widget _labChips(BuildContext context) {
    final labs = Live.I.labs;
    if (labs.isEmpty) return Text('No labs yet. Create one on the Labs page, or pick PCs.', style: context.tt.bodySmall);
    final pcs = _pcs;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final l in labs)
          Builder(
            builder: (context) {
              final id = (l['id'] as num).toInt();
              final inLab = pcs.where((d) => _sameLab(d['lab'], l['name']));
              final on = inLab.where(_online).length;
              return ChoiceChip(
                label: Text('${l['name']}  ·  $on/${inLab.length} online'),
                selected: _labId == id,
                onSelected: (_) => setState(() => _labId = id),
              );
            },
          ),
      ],
    );
  }

  Widget _pcPicker(BuildContext context) {
    final needle = _search.trim().toLowerCase();
    final pcs = [
      for (final d in _pcs)
        if (needle.isEmpty || '${d['name']} ${d['hostname']} ${d['lab']}'.toLowerCase().contains(needle)) d,
    ];
    final byLab = <String, List<Map<String, dynamic>>>{};
    for (final d in pcs) {
      byLab.putIfAbsent(d['lab']?.toString() ?? 'No lab', () => []).add(d);
    }
    final rows = <Widget>[];
    byLab.forEach((lab, list) {
      final ids = [for (final d in list) (d['id'] as num).toInt()];
      final n = ids.where(_picked.contains).length;
      rows.add(
        CheckboxListTile(
          dense: true,
          tristate: true,
          controlAffinity: ListTileControlAffinity.leading,
          value: n == 0 ? false : (n == ids.length ? true : null),
          onChanged: (_) => setState(() => n == ids.length ? _picked.removeAll(ids) : _picked.addAll(ids)),
          title: Text(lab, style: context.tt.titleSmall),
          subtitle: Text('${list.where(_online).length} of ${list.length} online'),
        ),
      );
      for (final d in list) {
        final id = (d['id'] as num).toInt();
        rows.add(
          CheckboxListTile(
            dense: true,
            controlAffinity: ListTileControlAffinity.leading,
            contentPadding: const EdgeInsets.only(left: 36, right: 8),
            value: _picked.contains(id),
            onChanged: (v) => setState(() => v == true ? _picked.add(id) : _picked.remove(id)),
            title: Row(
              children: [
                StatusDot(_online(d), size: 9),
                const SizedBox(width: 8),
                Expanded(child: Text('${d['name'] ?? d['hostname'] ?? 'PC $id'}', overflow: TextOverflow.ellipsis)),
              ],
            ),
          ),
        );
      }
    });
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: TextField(
                decoration: const InputDecoration(hintText: 'Search PCs', prefixIcon: Icon(Icons.search, size: 18), isDense: true),
                onChanged: (v) => setState(() => _search = v),
              ),
            ),
            const SizedBox(width: 8),
            AppButton(
              'Online',
              variant: BtnVariant.ghost,
              compact: true,
              onPressed: () => setState(
                () => _picked.addAll([
                  for (final d in pcs)
                    if (_online(d)) (d['id'] as num).toInt(),
                ]),
              ),
            ),
            AppButton('Clear', variant: BtnVariant.ghost, compact: true, onPressed: _picked.isEmpty ? null : () => setState(_picked.clear)),
          ],
        ),
        const SizedBox(height: 8),
        Container(
          height: 280,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(Radii.md),
            border: Border.all(color: context.line),
          ),
          clipBehavior: Clip.antiAlias,
          child: rows.isEmpty
              ? Center(child: Text('No PCs match.', style: context.tt.bodySmall))
              : ListView(padding: EdgeInsets.zero, children: rows),
        ),
        const SizedBox(height: 6),
        Text('${_picked.length} picked', style: context.tt.bodySmall),
      ],
    );
  }

  static Set<String> _sourceKeys(Map<String, dynamic>? s) => {
    'monitor:-1',
    for (final m in (s?['monitors'] as List? ?? const [])) 'monitor:${m['index']}',
    for (final w in (s?['windows'] as List? ?? const [])) 'window:${w['hwnd']}',
  };

  /// "Entire screen", each monitor when there are several, and each open window.
  Widget _sourcePicker(BuildContext context, String value, ValueChanged<String> onChanged) {
    final s = _sources;
    final mons = (s?['monitors'] as List? ?? const []).cast<Map>();
    final wins = (s?['windows'] as List? ?? const []).cast<Map>();
    final items = <DropdownMenuItem<String>>[
      DropdownMenuItem(
        value: 'monitor:-1',
        child: Text(mons.length > 1 ? 'Main screen' : 'Entire screen', overflow: TextOverflow.ellipsis),
      ),
      if (mons.length > 1)
        for (final m in mons)
          DropdownMenuItem(
            value: 'monitor:${m['index']}',
            child: Text(
              'Screen ${(m['index'] as num) + 1}  ·  ${m['width']}×${m['height']}${m['primary'] == true ? '  (main)' : ''}',
              overflow: TextOverflow.ellipsis,
            ),
          ),
      for (final w in wins)
        DropdownMenuItem(
          value: 'window:${w['hwnd']}',
          child: Text('Window: ${w['title']}${w['minimized'] == true ? '  (minimized)' : ''}', overflow: TextOverflow.ellipsis),
        ),
    ];
    // A window that closed since the list was read still shows as itself until the list is refreshed.
    if (!items.any((i) => i.value == value)) {
      items.add(DropdownMenuItem(value: value, child: Text(value.startsWith('window:') ? 'Window (closed?)' : 'Screen')));
    }
    return Row(
      children: [
        Expanded(
          child: DropdownButtonFormField<String>(
            key: ValueKey('src-${items.length}-$value'),
            initialValue: value,
            isExpanded: true,
            items: items,
            onChanged: (v) {
              if (v != null) onChanged(v);
            },
          ),
        ),
        const SizedBox(width: 6),
        IconButton(
          tooltip: 'Refresh the list of windows',
          onPressed: _loadingSources ? null : _loadSources,
          icon: _loadingSources
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.refresh, size: 20),
        ),
      ],
    );
  }

  /// Sharing goes through the server, so the 3-4 remote-session limit does not apply, but every PC downloads its
  /// own copy: through the hosted server that all comes in over the lab's internet line.
  Widget _networkNote(BuildContext context, int pcs) {
    final per = _kbpsPerPc(_fps);
    final totalMbps = per * pcs / 1000;
    final heavy = !_lanServer && totalMbps > 20;
    final text = _lanServer
        ? 'Lab-network server: about ${_mbps(per)} per PC while your screen changes, nothing while it is still.'
        : 'Hosted server: each PC downloads its own copy over the lab\'s internet line: about ${_mbps(per)} per PC, '
              '${totalMbps.toStringAsFixed(totalMbps < 10 ? 1 : 0)} Mbit/s for $pcs PC${pcs == 1 ? '' : 's'} while your screen changes. '
              'This is not a remote-control session, so the 3-4 session limit does not apply.'
              '${heavy ? ' For this many PCs choose Light, or use a lab-network server.' : ''}';
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: (heavy ? context.pal.warning : context.cs.onSurfaceVariant).withValues(alpha: heavy ? 0.08 : 0.04),
        borderRadius: BorderRadius.circular(Radii.md),
        border: Border.all(color: heavy ? context.pal.warning.withValues(alpha: 0.3) : context.line),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            heavy ? Icons.warning_amber_rounded : Icons.network_check,
            size: 16,
            color: heavy ? context.pal.warning : context.cs.onSurfaceVariant,
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: context.tt.bodySmall)),
        ],
      ),
    );
  }

  static String _mbps(num kbps) => kbps < 1000 ? '$kbps kbit/s' : '${(kbps / 1000).toStringAsFixed(1)} Mbit/s';

  // ------------------------------------------------------------------ live

  String _scopeText(Map<String, dynamic> st) {
    if (st['picked'] != null) return '${st['picked']} picked PC${st['picked'] == 1 ? '' : 's'}';
    return st['lab'] == null ? 'All PCs' : '${st['lab']}';
  }

  String _elapsed(Object? startedAt) {
    final t = DateTime.tryParse('${startedAt ?? ''}');
    if (t == null) return '';
    final d = DateTime.now().difference(t);
    return d.inMinutes < 1
        ? 'just now'
        : d.inHours < 1
        ? '${d.inMinutes} min'
        : '${d.inHours} h ${d.inMinutes % 60} min';
  }

  Widget _liveCard(BuildContext context, ScreenShare s) {
    final st = s.status;
    final mine = s.sending;
    final stats = s.senderStats;
    final wide = MediaQuery.sizeOf(context).width > 900;
    final preview = ClipRRect(
      borderRadius: BorderRadius.circular(Radii.md),
      child: AspectRatio(
        aspectRatio: 16 / 9,
        child: Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: Colors.black),
            const BroadcastFrames(),
            Positioned(
              right: 6,
              bottom: 6,
              child: IconButton.filledTonal(
                tooltip: 'Watch full size',
                icon: const Icon(Icons.open_in_full, size: 18),
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const BroadcastViewerPage())),
              ),
            ),
          ],
        ),
      ),
    );
    final fps = mine ? stats['fps'] : st['fpsIn'];
    final kbps = mine ? stats['kbps'] : st['kbpsIn'];
    final side = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          spacing: 24,
          runSpacing: 8,
          children: [
            _stat(context, 'PCs watching', '${st['agents'] ?? 0}'),
            _stat(context, 'Pictures / s', fps == null ? '-' : '$fps'),
            _stat(context, 'Upload', kbps == null ? '-' : _mbps(kbps as num)),
            _stat(context, 'Running', _elapsed(st['startedAt'])),
          ],
        ),
        if (mine) ...[
          const SizedBox(height: 14),
          _label(context, 'Showing'),
          _sourcePicker(context, s.source, (v) => ScreenShare.I.setSource(v)),
        ],
        if (s.error != null) _notice(context, s.error!, danger: true),
        if (mine && s.warning != null) _notice(context, s.warning!),
        if (!mine && st['senderConnected'] == false)
          _notice(context, 'The sharing console is not connected. The share ends by itself after 30 seconds.'),
        if (!mine && Api.I.isAdmin && st['by'] == Api.I.username)
          _notice(context, 'This share was started from another window or PC of yours. Stop it here, or start a new one.'),
        const SizedBox(height: 16),
        if (Api.I.isAdmin)
          AppButton(
            mine ? 'Stop sharing' : 'Stop this share',
            icon: Icons.stop_circle_outlined,
            variant: BtnVariant.destructive,
            busy: _busy,
            expand: true,
            onPressed: _busy ? null : _stop,
          ),
      ],
    );
    return AppCard(
      title: mine ? 'You are sharing your screen' : '${st['by']} is sharing their screen',
      description: '${_scopeText(st)}  ·  ${st['lock'] == true ? 'full screen on PCs' : 'in a window on PCs'}',
      trailing: const AppBadge('Live', tone: BadgeTone.danger, dot: true),
      child: wide
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 5, child: preview),
                const SizedBox(width: 20),
                Expanded(flex: 4, child: side),
              ],
            )
          : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [preview, const SizedBox(height: 14), side]),
    );
  }

  Widget _notice(BuildContext context, String text, {bool danger = false}) => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(danger ? Icons.error_outline : Icons.info_outline, size: 16, color: danger ? context.pal.danger : context.pal.warning),
        const SizedBox(width: 6),
        Expanded(
          child: Text(text, style: context.tt.bodySmall?.copyWith(color: danger ? context.pal.danger : null)),
        ),
      ],
    ),
  );

  Widget _stat(BuildContext context, String label, String value) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(value, style: context.tt.titleMedium),
      Text(label, style: context.tt.bodySmall),
    ],
  );

  static const _order = {'failed': 0, 'closed': 1, 'connecting': 2, 'offline': 3, 'watching': 4};

  static (String, BadgeTone) _stateLook(String s) => switch (s) {
    'watching' => ('Watching', BadgeTone.success),
    'connecting' => ('Connecting', BadgeTone.info),
    'failed' => ('Not opened', BadgeTone.danger),
    'closed' => ('Closed by student', BadgeTone.warning),
    _ => ('Offline', BadgeTone.neutral),
  };

  Widget _pcsCard(BuildContext context, ScreenShare s) {
    final ts = s.targets..sort((a, b) => (_order[a['state']] ?? 9).compareTo(_order[b['state']] ?? 9));
    final count = <String, int>{};
    for (final t in ts) {
      count.update(t['state'].toString(), (v) => v + 1, ifAbsent: () => 1);
    }
    final retryable = [
      for (final t in ts)
        if (t['state'] == 'failed' || t['state'] == 'closed') (t['deviceId'] as num).toInt(),
    ];
    return AppCard(
      title: 'Lab PCs',
      description: ts.isEmpty
          ? 'Waiting for the list...'
          : [
              for (final k in ['watching', 'connecting', 'failed', 'closed', 'offline'])
                if ((count[k] ?? 0) > 0) '${count[k]} ${_stateLook(k).$1.toLowerCase()}',
            ].join('  ·  '),
      trailing: retryable.length > 1
          ? AppButton(
              'Retry ${retryable.length}',
              icon: Icons.refresh,
              variant: BtnVariant.outline,
              compact: true,
              onPressed: () => _retry(retryable),
            )
          : null,
      child: ts.isEmpty
          ? const Padding(
              padding: EdgeInsets.all(12),
              child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
            )
          : LayoutBuilder(
              builder: (context, box) {
                final cols = (box.maxWidth / 260).floor().clamp(1, 6);
                final w = (box.maxWidth - (cols - 1) * 8) / cols;
                return Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [for (final t in ts) SizedBox(width: w, child: _pcTile(context, t))],
                );
              },
            ),
    );
  }

  Widget _pcTile(BuildContext context, Map<String, dynamic> t) {
    final id = (t['deviceId'] as num).toInt();
    final state = t['state']?.toString() ?? 'offline';
    final (label, tone) = _stateLook(state);
    final detail = switch (state) {
      'watching' => [if (t['fps'] != null) '${t['fps']} /s', if (t['latencyMs'] != null) '${t['latencyMs']} ms behind'].join('  ·  '),
      'connecting' => t['note']?.toString() ?? 'opening the viewer',
      'failed' => 'No viewer after 20 s',
      'closed' => 'The window was closed',
      _ => 'Joins when it comes online',
    };
    final canRetry = state == 'failed' || state == 'closed';
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(Radii.md),
        border: Border.all(color: context.line),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${t['name']}', style: context.tt.titleSmall, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 4),
                Row(
                  children: [
                    AppBadge(label, tone: tone, dot: true),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(detail, style: context.tt.bodySmall, overflow: TextOverflow.ellipsis),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (canRetry)
            _retrying.contains(id)
                ? const Padding(
                    padding: EdgeInsets.all(12),
                    child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                  )
                : IconButton(
                    tooltip: 'Open the viewer on this PC again',
                    icon: const Icon(Icons.refresh, size: 20),
                    onPressed: () => _retry([id]),
                  ),
        ],
      ),
    );
  }
}

/// Live pictures of the running share, as the lab PCs get them (any signed-in account). Reconnects while the
/// share runs.
class BroadcastFrames extends StatefulWidget {
  final ValueChanged<String>? onInfo;
  const BroadcastFrames({super.key, this.onInfo});

  @override
  State<BroadcastFrames> createState() => _BroadcastFramesState();
}

class _BroadcastFramesState extends State<BroadcastFrames> {
  WebSocketChannel? _ch;
  StreamSubscription? _sub;
  Timer? _again;
  Uint8List? _jpeg;
  String _state = 'Connecting...';
  final _window = <int>[];
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    _connect();
  }

  void _connect() {
    if (_disposed) return;
    final ch = WebSocketChannel.connect(Uri.parse(Api.I.wsUrl('/ws/broadcast')));
    _ch = ch;
    _sub = ch.stream.listen(
      _onData,
      onDone: () {
        if (_disposed || !mounted) return;
        final code = ch.closeCode;
        final over = code == 4000 || code == 4004 || code == 1008;
        setState(() {
          _state = code == 4000
              ? 'The share ended.'
              : code == 4004
              ? 'Nobody is sharing right now.'
              : code == 1008
              ? 'Not allowed to watch.'
              : 'Reconnecting...';
          if (over) _jpeg = null;
        });
        // A dropped connection during a running share comes back by itself.
        if (!over) _again = Timer(const Duration(seconds: 2), _connect);
      },
      onError: (_) {},
    );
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
    final fps = _window.length < 2 ? 0.0 : (_window.length - 1) * 1000 / (now - _window.first);
    final lat = now - ts;
    widget.onInfo?.call('${fps.toStringAsFixed(1)} /s${lat >= 0 && lat < 60000 ? '  ·  $lat ms' : ''}');
    setState(() {
      _jpeg = Uint8List.sublistView(b!, 16);
      _state = '';
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _again?.cancel();
    _sub?.cancel();
    _ch?.sink.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Center(
    child: _jpeg == null
        ? Text(_state.isEmpty ? 'Waiting for the first picture...' : _state, style: const TextStyle(color: Colors.white70))
        : Image.memory(_jpeg!, gaplessPlayback: true, fit: BoxFit.contain, filterQuality: FilterQuality.medium),
  );
}

/// Watches the share full size in the console (any signed-in account).
class BroadcastViewerPage extends StatefulWidget {
  const BroadcastViewerPage({super.key});

  @override
  State<BroadcastViewerPage> createState() => _BroadcastViewerPageState();
}

class _BroadcastViewerPageState extends State<BroadcastViewerPage> {
  final _info = ValueNotifier('');

  @override
  void dispose() {
    _info.dispose();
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
              child: ValueListenableBuilder(
                valueListenable: _info,
                builder: (context, v, _) => Text(v, style: context.tt.bodySmall),
              ),
            ),
          ),
        ],
      ),
      body: BroadcastFrames(onInfo: (v) => _info.value = v),
    );
  }
}
