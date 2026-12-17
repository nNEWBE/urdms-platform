
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/api.dart';
import '../core/hotspot.dart';
import '../core/live.dart';
import '../core/local_server.dart';
import 'device_page.dart';
import 'remote_page.dart';
import 'kit.dart';
import 'theme.dart';
import 'widgets.dart';

/// Lab monitor: stats, live seat map (row x seat) with thumbnails, foreground apps and alerts.
class DashboardPage extends StatefulWidget {
  const DashboardPage({super.key});

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  String? _lab;
  String _query = '';
  bool _seatView = true;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Live.I,
      builder: (context, _) {
        final all = Live.I.sortedDevices;
        final labs = all.map((d) => (d['lab'] ?? 'No lab').toString()).toSet().toList()..sort();
        if (_lab != null && !labs.contains(_lab)) _lab = null;
        final list = all.where((d) {
          if (_lab != null && (d['lab'] ?? 'No lab') != _lab) return false;
          if (_query.isEmpty) return true;
          final hay = '${d['name']} ${d['hostname']} ${d['ip']} ${d['foregroundApp']} ${d['id']}'.toLowerCase();
          return hay.contains(_query);
        }).toList();
        final online = list.where((d) => d['online'] == true).length;
        final alerts = list.where((d) => d['alert'] != null).length;
        final sessions = list.fold<int>(0, (s, d) => s + ((d['activeSessions'] ?? 0) as int));
        final narrow = MediaQuery.sizeOf(context).width < 700;
        final pad = narrow ? 16.0 : 28.0;
        final p = context.pal;

        return CustomScrollView(slivers: [
          SliverPadding(
            padding: EdgeInsets.fromLTRB(pad, narrow ? 4 : 28, pad, 0),
            sliver: SliverToBoxAdapter(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                PageHeader(
                  'Lab Monitor',
                  subtitle: list.isEmpty ? 'Waiting for devices' : '$online of ${list.length} devices online',
                  actions: [
                    if (Api.I.isAdmin)
                      AppButton('Add device', icon: Icons.add_rounded, compact: narrow, onPressed: () => showPairingDialog(context, _lab)),
                  ],
                ),
                if (Api.I.isAdmin && !kIsWeb && Hotspot.supported && Api.I.baseUrl == LocalServer.url) ...[
                  const _HotspotCard(),
                  const SizedBox(height: 12),
                ],
                if (Api.I.isAdmin && Live.I.enrollments.isNotEmpty) ...[
                  _JoinRequests(defaultLab: _lab),
                  const SizedBox(height: 12),
                ],
                LayoutBuilder(builder: (context, c) {
                  final cols = c.maxWidth > 1000 ? 4 : 2;
                  final w = (c.maxWidth - (cols - 1) * 12) / cols;
                  final stats = [
                    StatCard(label: 'Devices', value: '${list.length}', icon: Icons.computer_rounded),
                    StatCard(label: 'Online', value: '$online', icon: Icons.wifi_rounded, color: p.success),
                    StatCard(label: 'Alerts', value: '$alerts', icon: Icons.warning_amber_rounded, color: p.danger),
                    StatCard(label: 'Live sessions', value: '$sessions', icon: Icons.cast_connected_rounded, color: p.accent),
                  ];
                  return Wrap(spacing: 12, runSpacing: 12, children: [
                    for (var i = 0; i < stats.length; i++)
                      SizedBox(width: w, child: FadeSlideIn(delay: FadeSlideIn.stagger(i, stepMs: 60), child: stats[i])),
                  ]);
                }),
                if (Live.I.alerts.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  const _AlertsPanel(),
                ],
                const SizedBox(height: 20),
                _FilterBar(
                  labs: labs,
                  lab: _lab,
                  seatView: _seatView,
                  onQuery: (v) => setState(() => _query = v.toLowerCase().trim()),
                  onLab: (v) => setState(() => _lab = v),
                  onView: (v) => setState(() => _seatView = v),
                ),
                const SizedBox(height: 16),
              ]),
            ),
          ),
          if (list.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Live.I.status != 'connected' && all.isEmpty
                  ? const _LoadingGrid()
                  : EmptyState(Icons.devices_other_rounded,
                      all.isEmpty ? 'No devices yet.\nUse "Add device" to pair a lab PC.' : 'No devices match your filters.'),
            )
          else if (_seatView)
            SliverPadding(
              padding: EdgeInsets.fromLTRB(pad, 0, pad, 32),
              sliver: SliverToBoxAdapter(child: _SeatMap(devices: list)),
            )
          else
            SliverPadding(
              padding: EdgeInsets.fromLTRB(pad, 0, pad, 32),
              sliver: SliverList.builder(
                itemCount: list.length,
                itemBuilder: (_, i) => FadeSlideIn(delay: FadeSlideIn.stagger(i, stepMs: 30), child: _DeviceRow(d: list[i])),
              ),
            ),
        ]);
      },
    );
  }
}

class _FilterBar extends StatelessWidget {
  final List<String> labs;
  final String? lab;
  final bool seatView;
  final ValueChanged<String> onQuery;
  final ValueChanged<String?> onLab;
  final ValueChanged<bool> onView;
  const _FilterBar({required this.labs, required this.lab, required this.seatView, required this.onQuery, required this.onLab, required this.onView});

  @override
  Widget build(BuildContext context) {
    final narrow = MediaQuery.sizeOf(context).width < 700;
    final search = SizedBox(
      width: narrow ? double.infinity : 280,
      child: TextField(
        decoration: const InputDecoration(prefixIcon: Icon(Icons.search_rounded), hintText: 'Search PC, IP or app'),
        onChanged: onQuery,
      ),
    );
    final toggle = AppTabs(labels: const ['Seats', 'List'], index: seatView ? 0 : 1, onChanged: (i) => onView(i == 0));
    final chips = labs.length < 2
        ? null
        : SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              ChoiceChip(label: const Text('All labs'), selected: lab == null, onSelected: (_) => onLab(null)),
              for (final l in labs) ...[
                const SizedBox(width: 8),
                ChoiceChip(label: Text(l), selected: lab == l, onSelected: (_) => onLab(l)),
              ],
            ]),
          );
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(spacing: 12, runSpacing: 12, crossAxisAlignment: WrapCrossAlignment.center, children: [search, toggle]),
      if (chips != null) ...[const SizedBox(height: 12), chips],
    ]);
  }
}

class _LoadingGrid extends StatelessWidget {
  const _LoadingGrid();

  @override
  Widget build(BuildContext context) {
    final narrow = MediaQuery.sizeOf(context).width < 700;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: narrow ? 16 : 28),
      child: Wrap(spacing: 12, runSpacing: 12, children: [
        for (var i = 0; i < 6; i++)
          SizedBox(
            width: 220,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const AspectRatio(aspectRatio: 16 / 9, child: Skeleton(radius: BorderRadius.all(Radius.circular(Radii.md)), width: double.infinity)),
              const SizedBox(height: 10),
              const Skeleton(width: 130, height: 14),
              const SizedBox(height: 6),
              const Skeleton(width: 90, height: 12),
            ]),
          ),
      ]),
    );
  }
}

class _AlertsPanel extends StatelessWidget {
  const _AlertsPanel();

  @override
  Widget build(BuildContext context) {
    final items = Live.I.alerts.take(5).toList();
    final danger = context.pal.danger;
    return FadeSlideIn(
      child: Container(
        decoration: BoxDecoration(
          color: danger.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(Radii.lg),
          border: Border.all(color: danger.withValues(alpha: 0.3)),
        ),
        padding: const EdgeInsets.fromLTRB(16, 10, 8, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            PulseDot(color: danger, size: 8),
            const SizedBox(width: 6),
            Text('Recent alerts', style: context.tt.titleMedium),
            const Spacer(),
            TextButton(onPressed: Live.I.clearAlerts, child: const Text('Clear')),
          ]),
          for (final a in items)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.sports_esports_rounded, color: danger, size: 20),
              title: Text('${a.device} — ${a.message}'),
              subtitle: Text(TimeOfDay.fromDateTime(a.at).format(context)),
              trailing: IconButton(
                icon: const Icon(Icons.visibility_rounded),
                tooltip: 'View screen',
                onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => RemotePage(deviceId: a.deviceId, control: false))),
              ),
            ),
        ]),
      ),
    );
  }
}

/// Physical seat layout: rows x seats. Devices without a seat are listed after the grid.
class _SeatMap extends StatelessWidget {
  final List<Map<String, dynamic>> devices;
  const _SeatMap({required this.devices});

  @override
  Widget build(BuildContext context) {
    final byLab = <String, List<Map<String, dynamic>>>{};
    for (final d in devices) {
      byLab.putIfAbsent((d['lab'] ?? 'No lab').toString(), () => []).add(d);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (final e in byLab.entries) ...[
        Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 12),
          child: Row(children: [
            Text(e.key, style: context.tt.titleMedium),
            const SizedBox(width: 10),
            AppBadge('${e.value.where((d) => d['online'] == true).length}/${e.value.length} online', tone: BadgeTone.neutral),
          ]),
        ),
        _labGrid(context, e.value),
        const SizedBox(height: 20),
      ],
    ]);
  }

  Widget _labGrid(BuildContext context, List<Map<String, dynamic>> list) {
    final seated = list.where((d) => d['seatRow'] != null && d['seatCol'] != null).toList();
    final unseated = list.where((d) => d['seatRow'] == null || d['seatCol'] == null).toList();
    // The lab's own layout (Labs page) sets the grid; PCs placed outside it (old data) still extend it.
    final layout = Live.I.labNamed(list.isEmpty ? null : list.first['lab']?.toString());
    final maxRow = seated.fold<int>((layout?['rows'] as int?) ?? 0, (m, d) => (d['seatRow'] as int) > m ? d['seatRow'] as int : m);
    final maxCol = seated.fold<int>((layout?['seats'] as int?) ?? 0, (m, d) => (d['seatCol'] as int) > m ? d['seatCol'] as int : m);
    // One device per seat; prefer the online one. Others with the same seat are shown as conflicts.
    final at = <String, Map<String, dynamic>>{};
    for (final d in seated) {
      final k = '${d['seatRow']}-${d['seatCol']}';
      final cur = at[k];
      if (cur == null) {
        at[k] = d;
      } else if (cur['online'] != true && d['online'] == true) {
        unseated.add(cur);
        at[k] = d;
      } else {
        unseated.add(d);
      }
    }
    final conflicts = unseated.any((d) => d['seatRow'] != null);

    return LayoutBuilder(builder: (context, c) {
      // On phones one seat fills the width (row label + gap = 52 px); wider screens keep fixed tiles.
      final tileW = c.maxWidth < 560 ? (c.maxWidth - 52).clamp(180.0, 400.0) : 232.0;
      var n = 0;
      final rows = <Widget>[];
      for (var r = 1; r <= maxRow; r++) {
        rows.add(Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(
              width: 40,
              child: Padding(
                padding: const EdgeInsets.only(top: 62),
                child: Text('R$r', style: context.mono(size: 12, color: context.cs.outline)),
              ),
            ),
            for (var s = 1; s <= maxCol; s++)
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: SizedBox(
                  width: tileW,
                  child: Builder(builder: (_) {
                    final d = at['$r-$s'];
                    final i = n++;
                    return FadeSlideIn(
                      delay: FadeSlideIn.stagger(i, stepMs: 35),
                      child: d != null ? DeviceTile(d: d) : _EmptySeat(r, s),
                    );
                  }),
                ),
              ),
          ]),
        ));
      }
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (rows.isNotEmpty)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Container(
                margin: const EdgeInsets.only(left: 40, bottom: 12),
                width: maxCol * (tileW + 12) - 12,
                height: 24,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  border: Border(bottom: BorderSide(color: context.line, width: 2)),
                ),
                child: Text('Front of room', style: context.tt.bodySmall),
              ),
              ...rows,
            ]),
          ),
        if (unseated.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 10),
            child: Text(conflicts ? 'No seat assigned / seat conflicts (edit the device to fix its seat)' : 'No seat assigned',
                style: context.tt.labelLarge?.copyWith(color: context.cs.onSurfaceVariant)),
          ),
          Wrap(spacing: 12, runSpacing: 12, children: [
            for (final d in unseated) SizedBox(width: c.maxWidth < 480 ? (c.maxWidth - 12) / 2 : tileW, child: DeviceTile(d: d)),
          ]),
        ],
      ]);
    });
  }
}

class _EmptySeat extends StatelessWidget {
  final int r, s;
  const _EmptySeat(this.r, this.s);

  @override
  Widget build(BuildContext context) => Container(
        height: 188,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(Radii.lg),
          color: Colors.transparent,
          border: Border.all(color: context.line),
        ),
        alignment: Alignment.center,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.chair_outlined, size: 20, color: context.cs.outline.withValues(alpha: 0.5)),
          const SizedBox(height: 6),
          Text('R$r-S$s', style: context.mono(size: 11.5, color: context.cs.outline.withValues(alpha: 0.7))),
        ]),
      );
}

class DeviceTile extends StatefulWidget {
  final Map<String, dynamic> d;
  const DeviceTile({super.key, required this.d});

  @override
  State<DeviceTile> createState() => _DeviceTileState();
}

class _DeviceTileState extends State<DeviceTile> with SingleTickerProviderStateMixin {
  // Gentle red glow while a blocked-app alert is active; the controller only runs in that case.
  late final AnimationController _glow = AnimationController(vsync: this, duration: const Duration(milliseconds: 1200));

  Map<String, dynamic> get d => widget.d;

  @override
  void initState() {
    super.initState();
    _syncGlow();
  }

  @override
  void didUpdateWidget(DeviceTile old) {
    super.didUpdateWidget(old);
    _syncGlow();
  }

  void _syncGlow() {
    if (d['alert'] != null) {
      if (!_glow.isAnimating) _glow.repeat(reverse: true);
    } else if (_glow.isAnimating) {
      _glow.stop();
    }
  }

  @override
  void dispose() {
    _glow.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final id = d['id'] as int;
    final online = d['online'] == true;
    final alert = d['alert'] as String?;
    final cs = context.cs;
    final p = context.pal;
    final live = (d['activeSessions'] ?? 0) > 0;

    return Lift(
      child: AnimatedBuilder(
        animation: _glow,
        builder: (_, child) => Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(Radii.lg),
            border: Border.all(
              color: alert != null ? Color.lerp(p.danger.withValues(alpha: 0.5), p.danger, _glow.value)! : cs.outlineVariant,
              width: alert != null ? 2 : 1,
            ),
            color: cs.surface,
          ),
          child: child,
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(Radii.lg - 1),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => DevicePage(deviceId: id))),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                AspectRatio(
                  aspectRatio: 16 / 9,
                  child: Stack(fit: StackFit.expand, children: [
                    Container(color: const Color(0xFF05070C)),
                    if (online)
                      ThumbBuilder(
                        id: id,
                        builder: (_, img, _) => AnimatedSwitcher(
                          duration: kMed,
                          child: img == null
                              ? const Skeleton(key: ValueKey('sk'), radius: BorderRadius.zero, onDark: true)
                              : Image.memory(img, key: const ValueKey('img'), fit: BoxFit.contain, gaplessPlayback: true, cacheWidth: 640, filterQuality: FilterQuality.low),
                        ),
                      )
                    else
                      Center(
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          Icon(Icons.power_settings_new_rounded, color: Colors.white.withValues(alpha: 0.28), size: 30),
                          const SizedBox(height: 4),
                          Text('Offline', style: TextStyle(color: Colors.white.withValues(alpha: 0.35), fontSize: 12)),
                        ]),
                      ),
                    // Bottom scrim so overlays stay legible on any screen content.
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      height: 44,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                              begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Colors.transparent, Colors.black.withValues(alpha: 0.55)]),
                        ),
                      ),
                    ),
                    if (live)
                      Positioned(
                        left: 8,
                        top: 8,
                        child: Container(
                          padding: const EdgeInsets.fromLTRB(2, 1, 8, 1),
                          decoration: BoxDecoration(color: const Color(0xFF111113).withValues(alpha: 0.85), borderRadius: BorderRadius.circular(Radii.sm)),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            PulseDot(color: AppPalette.dark.accent, size: 6),
                            const Text('Live', style: TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600)),
                          ]),
                        ),
                      ),
                    if (alert != null)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: Container(
                          color: p.danger.withValues(alpha: 0.92),
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          child: Row(children: [
                            const Icon(Icons.warning_amber_rounded, color: Colors.white, size: 13),
                            const SizedBox(width: 4),
                            Expanded(
                                child: Text(alert,
                                    style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600), overflow: TextOverflow.ellipsis)),
                          ]),
                        ),
                      ),
                    if (online)
                      Positioned(
                        right: 6,
                        top: 6,
                        child: IconButton.filledTonal(
                          visualDensity: VisualDensity.compact,
                          iconSize: 18,
                          tooltip: 'View screen',
                          style: IconButton.styleFrom(backgroundColor: Colors.black.withValues(alpha: 0.5), foregroundColor: Colors.white),
                          icon: const Icon(Icons.visibility_rounded),
                          onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => RemotePage(deviceId: id, control: false))),
                        ),
                      ),
                  ]),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Expanded(child: Text(deviceLabel(d), style: context.tt.titleSmall, overflow: TextOverflow.ellipsis)),
                      StatusDot(online, size: 9),
                    ]),
                    Text(
                      online ? (d['foregroundApp'] ?? 'idle').toString() : 'Last seen ${fmtTime(d['lastSeen'])}',
                      style: context.tt.bodySmall?.copyWith(color: alert != null ? p.danger : cs.onSurfaceVariant),
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (online) ...[
                      const SizedBox(height: 8),
                      Row(children: [
                        Text('CPU', style: context.tt.labelSmall?.copyWith(color: cs.outline)),
                        const SizedBox(width: 6),
                        Expanded(child: MiniBar(((d['cpu'] ?? 0) as num).toDouble() / 100, height: 5)),
                        const SizedBox(width: 12),
                        Text('RAM', style: context.tt.labelSmall?.copyWith(color: cs.outline)),
                        const SizedBox(width: 6),
                        Expanded(child: MiniBar(_ram(d), height: 5)),
                      ]),
                    ],
                  ]),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  static double _ram(Map<String, dynamic> d) {
    final u = d['ramUsed'], t = d['ramTotal'];
    if (u == null || t == null || t == 0) return 0;
    return (u / t).toDouble();
  }
}

class _DeviceRow extends StatelessWidget {
  final Map<String, dynamic> d;
  const _DeviceRow({required this.d});

  @override
  Widget build(BuildContext context) {
    final online = d['online'] == true;
    final alert = d['alert'] as String?;
    final cs = context.cs;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => DevicePage(deviceId: d['id'] as int))),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(children: [
            StatusDot(online, size: 12),
            const SizedBox(width: 8),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(deviceLabel(d), style: context.tt.titleSmall),
                const SizedBox(height: 2),
                Text('${d['lab'] ?? 'No lab'} · ${d['ip'] ?? '-'} · ${online ? (d['foregroundApp'] ?? 'idle') : 'offline'}',
                    style: context.tt.bodySmall, overflow: TextOverflow.ellipsis),
                if (alert != null) Text(alert, style: TextStyle(fontSize: 12.5, color: context.pal.danger, fontWeight: FontWeight.w600)),
              ]),
            ),
            if (online)
              SizedBox(
                width: 84,
                child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  Text('CPU ${(d['cpu'] ?? 0).toStringAsFixed(0)}%', style: context.mono(size: 12)),
                  const SizedBox(height: 4),
                  MiniBar(((d['cpu'] ?? 0) as num).toDouble() / 100, height: 5),
                ]),
              ),
            const SizedBox(width: 4),
            Icon(Icons.chevron_right_rounded, color: cs.outline),
          ]),
        ),
      ),
    );
  }
}

/// Generates a one-time pairing code for a new PC (optionally pre-assigned to a lab and seat).
Future<void> showPairingDialog(BuildContext context, String? lab) async {
  await Live.I.loadLabs();
  final labs = [for (final l in Live.I.labs) l['name'].toString()];
  final newLab = TextEditingController();
  String? picked = labs.contains(lab) ? lab : (labs.isNotEmpty ? labs.first : null);
  final rowCtl = TextEditingController();
  final colCtl = TextEditingController();
  Map<String, dynamic>? code;
  if (!context.mounted) return;
  await showAppDialog<void>(
    context,
    title: 'Add a device',
    description: 'Generate a one-time code, then enter it in the URDMS agent on the PC.',
    body: StatefulBuilder(builder: (c, setState) {
      if (code == null) {
        const newOpt = '\u0000new';
        return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Lab / room', style: c.tt.labelMedium?.copyWith(color: c.cs.onSurface)),
          const SizedBox(height: 6),
          DropdownButtonFormField<String>(
            initialValue: picked ?? newOpt,
            isExpanded: true,
            items: [
              for (final n in labs) DropdownMenuItem(value: n, child: Text(n)),
              const DropdownMenuItem(value: newOpt, child: Text('New lab…')),
            ],
            onChanged: (v) => setState(() => picked = v == newOpt ? null : v),
          ),
          if (picked == null) ...[
            const SizedBox(height: 12),
            AppField('New lab name', controller: newLab, autofocus: true),
          ],
          const SizedBox(height: 12),
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: AppField('Row (optional)', controller: rowCtl, keyboardType: TextInputType.number)),
            const SizedBox(width: 12),
            Expanded(child: AppField('Seat (optional)', controller: colCtl, keyboardType: TextInputType.number)),
          ]),
          const SizedBox(height: 20),
          Align(
            alignment: Alignment.centerRight,
            child: AppButton('Generate code', onPressed: () async {
              final name = (picked ?? newLab.text).trim();
              if (name.isEmpty) {
                toast(c, 'Choose or name a lab first', error: true);
                return;
              }
              final r = await guard(c, () => Api.I.post('/api/pairing-codes', {
                    'lab': name,
                    'seatRow': int.tryParse(rowCtl.text),
                    'seatCol': int.tryParse(colCtl.text),
                  }));
              if (r != null) {
                Live.I.loadLabs();
                setState(() => code = Map<String, dynamic>.from(r));
              }
            }),
          ),
        ]);
      }
      return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Valid for 10 minutes, single use.', style: c.tt.bodySmall),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
          decoration: BoxDecoration(color: c.cs.surfaceContainer, borderRadius: BorderRadius.circular(Radii.lg), border: Border.all(color: c.line)),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            SelectableText(code!['code'].toString(), style: c.mono(size: 30, weight: FontWeight.w500).copyWith(letterSpacing: 6)),
            IconButton(
              tooltip: 'Copy',
              icon: const Icon(Icons.copy_rounded, size: 18),
              onPressed: () {
                Clipboard.setData(ClipboardData(text: code!['code'].toString()));
                toast(c, 'Code copied');
              },
            ),
          ]),
        ),
        const SizedBox(height: 16),
        Text('Server address for the agent', style: c.tt.labelMedium),
        const SizedBox(height: 4),
        SelectableText(Api.I.baseUrl, style: c.mono()),
        const SizedBox(height: 12),
        Text('Silent install', style: c.tt.labelMedium),
        const SizedBox(height: 4),
        SelectableText('urdms-agent --pair <server> <code>', style: c.mono(size: 12)),
        const SizedBox(height: 20),
        Align(alignment: Alignment.centerRight, child: AppButton('Done', variant: BtnVariant.outline, onPressed: () => Navigator.pop(c))),
      ]);
    }),
  );
}


/// Teacher's PC running the built-in server: share it over this PC's Wi-Fi hotspot, for a switch that keeps
/// PCs apart or a lab with no switch. Lab PCs join that Wi-Fi in Device mode and reach the server directly.
class _HotspotCard extends StatefulWidget {
  const _HotspotCard();

  @override
  State<_HotspotCard> createState() => _HotspotCardState();
}

class _HotspotCardState extends State<_HotspotCard> {
  HotspotInfo? _info;
  String? _error;
  bool _busy = false;
  bool _showPass = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _refresh();
    _timer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (!_busy) _refresh();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final i = await Hotspot.status();
      if (!mounted) return;
      setState(() {
        _info = i;
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e is ApiException ? e.message : e.toString());
    }
  }

  Future<void> _toggle() async {
    final turnOn = !(_info?.on ?? false);
    setState(() => _busy = true);
    final i = await guard(context, () => turnOn ? Hotspot.start() : Hotspot.stop(),
        success: turnOn ? 'Hotspot on. Lab PCs can join it now.' : 'Hotspot off.');
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (i != null) {
        _info = i;
        _error = null;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final i = _info;
    final on = i?.on ?? false;
    final small = context.tt.bodySmall?.copyWith(color: context.cs.onSurfaceVariant);
    Widget line(String label, String value, {Widget? extra}) => Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Row(children: [
            SizedBox(width: 110, child: Text(label, style: small)),
            Expanded(child: SelectableText(value, style: context.tt.bodyMedium?.copyWith(fontFamily: 'monospace'))),
            ?extra,
            IconButton(
              tooltip: 'Copy',
              iconSize: 16,
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.copy_rounded),
              onPressed: () => Clipboard.setData(ClipboardData(text: value)),
            ),
          ]),
        );
    return AppCard(
      title: 'Hotspot for lab PCs',
      description: on
          ? 'On. On each lab PC: Device mode → Join the teacher\'s hotspot, with the Wi-Fi name and password below.'
          : 'Use when the switch keeps PCs apart or there is no switch. Lab PCs join this PC\'s Wi-Fi and connect '
              'straight to this server, remote control included. Up to ${i?.maxClients ?? 8} PCs.',
      trailing: AppButton(on ? 'Turn off' : 'Turn on hotspot',
          icon: on ? Icons.wifi_tethering_off_rounded : Icons.wifi_tethering_rounded,
          variant: on ? BtnVariant.outline : BtnVariant.primary,
          compact: true,
          busy: _busy,
          onPressed: _busy || (i == null && _error == null) ? null : _toggle),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (_error != null)
          Text(_error!, style: small?.copyWith(color: context.pal.danger))
        else if (i == null)
          Text('Checking the hotspot...', style: small)
        else if (on) ...[
          line('Wi-Fi name', i.ssid),
          line('Password', _showPass ? i.passphrase : '•' * i.passphrase.length.clamp(8, 16),
              extra: IconButton(
                tooltip: _showPass ? 'Hide' : 'Show',
                iconSize: 16,
                visualDensity: VisualDensity.compact,
                icon: Icon(_showPass ? Icons.visibility_off_rounded : Icons.visibility_rounded),
                onPressed: () => setState(() => _showPass = !_showPass),
              )),
          line('Server address', Hotspot.serverUrl),
          const SizedBox(height: 8),
          Text('${i.clients} of ${i.maxClients} devices connected to the hotspot. Keep this PC awake while teaching.', style: small),
        ] else
          Text('Off. Wi-Fi name: ${i.ssid}', style: small),
      ]),
    );
  }
}

/// PCs on the local network that found this server and ask to join. One click approves them into a lab.
class _JoinRequests extends StatelessWidget {
  final String? defaultLab;
  const _JoinRequests({this.defaultLab});

  Future<void> _approve(BuildContext context, Map<String, dynamic> e) async {
    final lab = await prompt(context, 'Add ${e['hostname']} to a lab', label: 'Lab / room', initial: defaultLab ?? 'Lab 1');
    if (lab == null || !context.mounted) return;
    await guard(context, () => Live.I.approveEnrollment(e['id'].toString(), lab.trim().isEmpty ? 'Lab 1' : lab.trim()),
        success: '${e['hostname']} added');
  }

  @override
  Widget build(BuildContext context) {
    final list = Live.I.enrollments;
    return AppCard(
      title: list.length == 1 ? '1 PC wants to join' : '${list.length} PCs want to join',
      description: 'Found on the local network. Approve only PCs you recognise.',
      child: Column(children: [
        for (final e in list)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(children: [
              const IconTile(Icons.desktop_windows_rounded),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${e['hostname']}', style: context.tt.titleSmall, overflow: TextOverflow.ellipsis),
                  Text('${e['ip']}', style: context.tt.bodySmall),
                ]),
              ),
              AppButton('Decline', compact: true, variant: BtnVariant.outline, onPressed: () => guard(context, () => Live.I.rejectEnrollment(e['id'].toString()))),
              const SizedBox(width: 8),
              AppButton('Approve', compact: true, icon: Icons.check_rounded, onPressed: () => _approve(context, e)),
            ]),
          ),
      ]),
    );
  }
}
