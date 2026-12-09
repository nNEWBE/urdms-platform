
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/api.dart';
import '../core/live.dart';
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
  String? _platform; // null = all, 'windows' or 'android'
  String _query = '';
  bool _seatView = true;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Live.I,
      builder: (context, _) {
        final all = Live.I.sortedDevices;
        final labs = all.map((d) => (d['lab'] ?? 'Lab 1').toString()).toSet().toList()..sort();
        if (_lab != null && !labs.contains(_lab)) _lab = null;
        final list = all.where((d) {
          if (_lab != null && (d['lab'] ?? 'Lab 1') != _lab) return false;
          if (_platform != null && (d['platform'] ?? 'windows').toString().toLowerCase() != _platform) return false;
          if (_query.isEmpty) return true;
          final hay = '${d['name']} ${d['hostname']} ${d['ip']} ${d['foregroundApp']} ${d['platform']} ${d['managementMode']} ${d['id']}'.toLowerCase();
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
                      AppButton('Mobile policy', icon: Icons.shield_outlined, variant: BtnVariant.outline, compact: narrow, onPressed: () => showMobilePolicyDialog(context)),
                    if (Api.I.isAdmin)
                      AppButton('Add device', icon: Icons.add_rounded, compact: narrow, onPressed: () => showPairingDialog(context, _lab)),
                  ],
                ),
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
                  platform: _platform,
                  seatView: _seatView,
                  onQuery: (v) => setState(() => _query = v.toLowerCase().trim()),
                  onLab: (v) => setState(() => _lab = v),
                  onPlatform: (v) => setState(() => _platform = v),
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
  final String? platform;
  final bool seatView;
  final ValueChanged<String> onQuery;
  final ValueChanged<String?> onLab;
  final ValueChanged<String?> onPlatform;
  final ValueChanged<bool> onView;
  const _FilterBar({required this.labs, required this.lab, required this.platform, required this.seatView, required this.onQuery, required this.onLab, required this.onPlatform, required this.onView});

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
    final platforms = Row(mainAxisSize: MainAxisSize.min, children: [
      for (final p in const [(null, 'All devices'), ('windows', 'PCs'), ('android', 'Mobile')]) ...[
        ChoiceChip(label: Text(p.$2), selected: platform == p.$1, onSelected: (_) => onPlatform(p.$1)),
        const SizedBox(width: 8),
      ],
    ]);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(spacing: 12, runSpacing: 12, crossAxisAlignment: WrapCrossAlignment.center, children: [search, toggle, platforms]),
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
      byLab.putIfAbsent((d['lab'] ?? 'Lab 1').toString(), () => []).add(d);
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
    final maxRow = seated.fold<int>(0, (m, d) => (d['seatRow'] as int) > m ? d['seatRow'] as int : m);
    final maxCol = seated.fold<int>(0, (m, d) => (d['seatCol'] as int) > m ? d['seatCol'] as int : m);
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
                      ValueListenableBuilder<Uint8List?>(
                        valueListenable: Live.I.thumb(id),
                        builder: (_, img, _) => AnimatedSwitcher(
                          duration: kMed,
                          child: img == null
                              ? const Skeleton(key: ValueKey('sk'), radius: BorderRadius.zero, onDark: true)
                              : Image.memory(img, key: const ValueKey('img'), fit: BoxFit.contain, gaplessPlayback: true),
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
                    if (online && isMobileDevice(d)) ...[
                      const SizedBox(height: 8),
                      Row(children: [
                        Icon(Icons.smartphone_rounded, size: 14, color: cs.outline),
                        const SizedBox(width: 6),
                        Text(batteryOf(d) != null ? '${batteryOf(d)}%' : '-', style: context.tt.labelSmall?.copyWith(color: cs.outline)),
                        const SizedBox(width: 6),
                        Expanded(child: MiniBar((batteryOf(d) ?? 0) / 100, height: 5)),
                        if (networkOf(d) != null) ...[const SizedBox(width: 12), Text(networkOf(d)!, style: context.tt.labelSmall?.copyWith(color: cs.outline))],
                        if (d['managementMode'] != null) ...[const SizedBox(width: 12), Icon(Icons.shield_outlined, size: 12, color: cs.outline), const SizedBox(width: 3), Text('${d['managementMode']}', style: context.tt.labelSmall?.copyWith(color: cs.outline))],
                      ]),
                    ] else if (online) ...[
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
                Text('${d['lab'] ?? ''} · ${d['ip'] ?? '-'} · ${online ? (d['foregroundApp'] ?? 'idle') : 'offline'}',
                    style: context.tt.bodySmall, overflow: TextOverflow.ellipsis),
                if (alert != null) Text(alert, style: TextStyle(fontSize: 12.5, color: context.pal.danger, fontWeight: FontWeight.w600)),
              ]),
            ),
            if (online && isMobileDevice(d))
              SizedBox(
                width: 84,
                child: Text('${batteryOf(d) ?? '-'}%', textAlign: TextAlign.end, style: context.mono(size: 12)),
              )
            else if (online)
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

/// Admin dialog to configure enterprise mobile monitoring scope and the OS privacy mode.
Future<void> showMobilePolicyDialog(BuildContext context) async {
  final current = await guard(context, () => Api.I.monitoringPolicy());
  if (current == null || !context.mounted) return;
  bool telemetry = current['telemetryEnabled'] ?? true;
  bool activity = current['activityLoggingEnabled'] ?? true;
  bool security = current['securityLogsEnabled'] ?? true;
  bool network = current['networkMetadataEnabled'] ?? false;
  String privacyMode = (current['privacyMode'] ?? 'STANDARD').toString();
  final hbCtl = TextEditingController(text: '${current['heartbeatIntervalSec'] ?? 10}');
  final batchCtl = TextEditingController(text: '${current['activityBatchIntervalSec'] ?? 30}');
  final retCtl = TextEditingController(text: '${current['retentionHours'] ?? 168}');

  await showDialog(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, setState) => AlertDialog(
        title: const Text('Enterprise Mobile Monitoring Policy'),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text(
                'Uses official Android Enterprise & UsageStats frameworks without initializing screen-sharing notifications.',
                style: TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                dense: true,
                title: const Text('Operational telemetry'),
                subtitle: const Text('Battery, RAM, storage, thermal, connectivity'),
                value: telemetry,
                onChanged: (v) => setState(() => telemetry = v),
              ),
              SwitchListTile(
                dense: true,
                title: const Text('Activity logs (UsageStatsManager)'),
                subtitle: const Text('App foreground/background & screen state transitions'),
                value: activity,
                onChanged: (v) => setState(() => activity = v),
              ),
              SwitchListTile(
                dense: true,
                title: const Text('Security audit logs (Device Owner)'),
                subtitle: const Text('OS keyguard, ADB & cert events via DevicePolicyManager'),
                value: security,
                onChanged: (v) => setState(() => security = v),
              ),
              SwitchListTile(
                dense: true,
                title: const Text('Network metadata (Device Owner)'),
                subtitle: const Text('DNS/connection metadata only (zero packet payload)'),
                value: network,
                onChanged: (v) => setState(() => network = v),
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                initialValue: privacyMode,
                decoration: const InputDecoration(labelText: 'OS Privacy Minimization Mode'),
                items: const [
                  DropdownMenuItem(value: 'STANDARD', child: Text('STANDARD — Package names & app labels')),
                  DropdownMenuItem(value: 'HASH_PACKAGES', child: Text('HASH_PACKAGES — SHA-256 anonymized packages')),
                  DropdownMenuItem(value: 'MINIMAL', child: Text('MINIMAL — Operational health & posture only')),
                ],
                onChanged: (v) => setState(() => privacyMode = v ?? 'STANDARD'),
              ),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(child: TextField(controller: hbCtl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Telemetry (s)'))),
                const SizedBox(width: 8),
                Expanded(child: TextField(controller: batchCtl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Batch (s)'))),
                const SizedBox(width: 8),
                Expanded(child: TextField(controller: retCtl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Retention (h)'))),
              ]),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              final r = await guard(c, () => Api.I.updateMonitoringPolicy({
                    'telemetryEnabled': telemetry,
                    'activityLoggingEnabled': activity,
                    'securityLogsEnabled': security,
                    'networkMetadataEnabled': network,
                    'privacyMode': privacyMode,
                    'heartbeatIntervalSec': int.tryParse(hbCtl.text) ?? 10,
                    'activityBatchIntervalSec': int.tryParse(batchCtl.text) ?? 30,
                    'retentionHours': int.tryParse(retCtl.text) ?? 168,
                  }), success: 'Policy saved & pushed to managed devices');
              if (r != null && c.mounted) Navigator.pop(c);
            },
            child: const Text('Save & apply'),
          ),
        ],
      ),
    ),
  );
}

/// Generates a one-time pairing code for a new PC (optionally pre-assigned to a seat).
Future<void> showPairingDialog(BuildContext context, String? lab) async {
  final labCtl = TextEditingController(text: lab ?? 'Lab 1');
  final rowCtl = TextEditingController();
  final colCtl = TextEditingController();
  Map<String, dynamic>? code;
  await showAppDialog<void>(
    context,
    title: 'Add a device',
    description: 'Generate a one-time code, then enter it in the URDMS agent on the PC.',
    body: StatefulBuilder(builder: (c, setState) {
      if (code == null) {
        return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          AppField('Lab / room', controller: labCtl),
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
              final r = await guard(c, () => Api.I.post('/api/pairing-codes', {
                    'lab': labCtl.text.trim(),
                    'seatRow': int.tryParse(rowCtl.text),
                    'seatCol': int.tryParse(colCtl.text),
                  }));
              if (r != null) setState(() => code = Map<String, dynamic>.from(r));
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
