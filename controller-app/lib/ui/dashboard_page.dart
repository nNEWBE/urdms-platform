import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/live.dart';
import 'device_page.dart';
import 'remote_page.dart';
import 'widgets.dart';

/// Lab monitor: stats, live seat map (row x seat) with thumbnails, foreground apps and alerts.
class DashboardPage extends StatefulWidget {
  const DashboardPage({super.key});

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  String? _lab;
  String? _platform;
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

        return CustomScrollView(slivers: [
          SliverPadding(
            padding: const EdgeInsets.all(16),
            sliver: SliverToBoxAdapter(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Wrap(spacing: 12, runSpacing: 12, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  if (!narrow) Text('Lab Monitor', style: Theme.of(context).textTheme.headlineSmall),
                  SizedBox(
                    width: 220,
                    child: TextField(
                      decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search PC, IP, app'),
                      onChanged: (v) => setState(() => _query = v.toLowerCase().trim()),
                    ),
                  ),
                  DropdownButton<String?>(
                    value: _lab,
                    hint: const Text('All labs'),
                    items: [
                      const DropdownMenuItem(value: null, child: Text('All labs')),
                      for (final l in labs) DropdownMenuItem(value: l, child: Text(l)),
                    ],
                    onChanged: (v) => setState(() => _lab = v),
                  ),
                  DropdownButton<String?>(
                    value: _platform,
                    hint: const Text('All devices'),
                    items: const [
                      DropdownMenuItem(value: null, child: Text('All platforms')),
                      DropdownMenuItem(value: 'windows', child: Text('Windows PCs')),
                      DropdownMenuItem(value: 'android', child: Text('Mobile (Android)')),
                    ],
                    onChanged: (v) => setState(() => _platform = v),
                  ),
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(value: true, icon: Icon(Icons.event_seat), label: Text('Seats')),
                      ButtonSegment(value: false, icon: Icon(Icons.view_list), label: Text('List')),
                    ],
                    selected: {_seatView},
                    onSelectionChanged: (s) => setState(() => _seatView = s.first),
                  ),
                  if (Api.I.isAdmin) ...[
                    OutlinedButton.icon(
                      onPressed: () => showMobilePolicyDialog(context),
                      icon: const Icon(Icons.shield_outlined),
                      label: const Text('Mobile policy'),
                    ),
                    FilledButton.icon(
                      onPressed: () => showPairingDialog(context, _lab),
                      icon: const Icon(Icons.add),
                      label: const Text('Add device'),
                    ),
                  ],
                ]),
                const SizedBox(height: 16),
                LayoutBuilder(builder: (context, c) {
                  final cols = c.maxWidth > 1000 ? 4 : (c.maxWidth > 520 ? 2 : 2);
                  final w = (c.maxWidth - (cols - 1) * 12) / cols;
                  return Wrap(spacing: 12, runSpacing: 12, children: [
                    for (final s in [
                      StatCard(label: 'Devices', value: '${list.length}', icon: Icons.computer),
                      StatCard(label: 'Online', value: '$online', icon: Icons.wifi, color: Colors.green),
                      StatCard(label: 'Alerts', value: '$alerts', icon: Icons.warning_amber, color: Colors.red),
                      StatCard(label: 'Live sessions', value: '$sessions', icon: Icons.cast_connected, color: Colors.purple),
                    ])
                      SizedBox(width: w, child: s),
                  ]);
                }),
                if (Live.I.alerts.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  _AlertsPanel(),
                ],
                const SizedBox(height: 16),
              ]),
            ),
          ),
          if (list.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: EmptyState(Icons.devices_other,
                  Live.I.status != 'connected' ? 'Connecting to server...' : 'No devices yet.\nUse "Add device" to pair a lab PC.'),
            )
          else if (_seatView)
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              sliver: SliverToBoxAdapter(child: _SeatMap(devices: list)),
            )
          else
            SliverList.builder(
              itemCount: list.length,
              itemBuilder: (_, i) => _DeviceRow(d: list[i]),
            ),
        ]);
      },
    );
  }
}

class _AlertsPanel extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final items = Live.I.alerts.take(5).toList();
    return Card(
      color: Colors.red.withValues(alpha: 0.08),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.notifications_active, color: Colors.red),
            const SizedBox(width: 8),
            Text('Recent alerts', style: Theme.of(context).textTheme.titleMedium),
            const Spacer(),
            TextButton(onPressed: Live.I.clearAlerts, child: const Text('Clear')),
          ]),
          for (final a in items)
            ListTile(
              dense: true,
              leading: const Icon(Icons.sports_esports, color: Colors.red),
              title: Text('${a.device} — ${a.message}'),
              subtitle: Text(TimeOfDay.fromDateTime(a.at).format(context)),
              trailing: IconButton(
                icon: const Icon(Icons.visibility),
                tooltip: 'View screen',
                onPressed: () => Navigator.push(context,
                    MaterialPageRoute(builder: (_) => RemotePage(deviceId: a.deviceId, control: false))),
              ),
            ),
        ]),
      ),
    );
  }
}

/// Physical seat layout: rows × seats. Devices without a seat are listed after the grid.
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
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(children: [
            const Icon(Icons.meeting_room_outlined, size: 18),
            const SizedBox(width: 6),
            Text(e.key, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(width: 8),
            Text('(front of the room is at the top)', style: Theme.of(context).textTheme.bodySmall),
          ]),
        ),
        _labGrid(context, e.value),
        const SizedBox(height: 16),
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
      final tileW = 220.0;
      final rows = <Widget>[];
      for (var r = 1; r <= maxRow; r++) {
        rows.add(Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: 44, child: Padding(
              padding: const EdgeInsets.only(top: 50),
              child: Text('Row $r', style: Theme.of(context).textTheme.labelMedium),
            )),
            for (var s = 1; s <= maxCol; s++)
              Padding(
                padding: const EdgeInsets.only(right: 10),
                child: SizedBox(
                  width: tileW,
                  child: at['$r-$s'] != null ? DeviceTile(d: at['$r-$s']!) : _EmptySeat(r, s),
                ),
              ),
          ]),
        ));
      }
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (rows.isNotEmpty)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: rows),
          ),
        if (unseated.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(conflicts ? 'No seat assigned / seat conflicts (edit the device to fix its seat)' : 'No seat assigned',
                style: Theme.of(context).textTheme.labelLarge),
          ),
          Wrap(spacing: 10, runSpacing: 10, children: [
            for (final d in unseated) SizedBox(width: c.maxWidth < 480 ? (c.maxWidth - 10) / 2 : tileW, child: DeviceTile(d: d)),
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
        height: 190,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.4)),
        ),
        alignment: Alignment.center,
        child: Text('R$r-S$s\nempty', textAlign: TextAlign.center, style: TextStyle(color: Theme.of(context).colorScheme.outline)),
      );
}

class DeviceTile extends StatelessWidget {
  final Map<String, dynamic> d;
  const DeviceTile({super.key, required this.d});

  @override
  Widget build(BuildContext context) {
    final id = d['id'] as int;
    final online = d['online'] == true;
    final isAndroid = (d['platform'] ?? '').toString().toLowerCase() == 'android';
    final alert = d['alert'] as String?;
    final cs = Theme.of(context).colorScheme;
    return Card(
      clipBehavior: Clip.antiAlias,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: alert != null ? Colors.red : cs.outlineVariant.withValues(alpha: 0.5), width: alert != null ? 2.5 : 1),
      ),
      child: InkWell(
        onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => DevicePage(deviceId: id))),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          AspectRatio(
            aspectRatio: 16 / 9,
            child: Stack(fit: StackFit.expand, children: [
              Container(color: isAndroid ? cs.surfaceContainerHighest : Colors.black),
              if (online)
                ValueListenableBuilder<Uint8List?>(
                  valueListenable: Live.I.thumb(id),
                  builder: (_, img, __) {
                    if (img != null) return Image.memory(img, fit: BoxFit.contain, gaplessPlayback: true);
                    if (isAndroid) return _MobileTelemetryPreview(d: d);
                    return const Center(child: CircularProgressIndicator(strokeWidth: 2));
                  },
                )
              else
                Center(child: Icon(isAndroid ? Icons.smartphone : Icons.power_settings_new, color: isAndroid ? cs.outline : Colors.white38, size: 32)),
              if ((d['activeSessions'] ?? 0) > 0)
                const Positioned(left: 6, top: 6, child: Icon(Icons.cast_connected, color: Colors.purpleAccent, size: 18)),
              if (alert != null)
                Positioned(
                  left: 0, right: 0, bottom: 0,
                  child: Container(
                    color: Colors.red.withValues(alpha: 0.85),
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    child: Text(alert, style: const TextStyle(color: Colors.white, fontSize: 11), overflow: TextOverflow.ellipsis),
                  ),
                ),
              if (online)
                Positioned(
                  right: 2, top: 2,
                  child: IconButton.filledTonal(
                    visualDensity: VisualDensity.compact,
                    iconSize: 18,
                    tooltip: 'View screen',
                    icon: const Icon(Icons.visibility),
                    onPressed: () => Navigator.push(context,
                        MaterialPageRoute(builder: (_) => RemotePage(deviceId: id, control: false))),
                  ),
                ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                StatusDot(online),
                const SizedBox(width: 6),
                if (isAndroid) ...[
                  Icon(Icons.smartphone, size: 14, color: cs.primary),
                  const SizedBox(width: 4),
                ],
                Expanded(child: Text(deviceLabel(d), style: const TextStyle(fontWeight: FontWeight.w600), overflow: TextOverflow.ellipsis)),
              ]),
              const SizedBox(height: 2),
              Text(
                online ? (d['foregroundApp'] ?? 'idle').toString() : 'offline',
                style: TextStyle(fontSize: 12, color: alert != null ? Colors.red : cs.onSurfaceVariant),
                overflow: TextOverflow.ellipsis,
              ),
              if (online)
                Text(
                  isAndroid
                      ? 'Bat ${d['batteryLevel'] ?? '-'}% · ${d['networkType'] ?? '-'} · RAM ${_ramPct(d)}%'
                      : 'CPU ${(d['cpu'] ?? 0).toStringAsFixed(0)}% · RAM ${_ramPct(d)}%',
                  style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                  overflow: TextOverflow.ellipsis,
                ),
            ]),
          ),
        ]),
      ),
    );
  }

  static String _ramPct(Map<String, dynamic> d) {
    final u = d['ramUsed'], t = d['ramTotal'];
    if (u == null || t == null || t == 0) return '-';
    return (u / t * 100).toStringAsFixed(0);
  }
}

class _DeviceRow extends StatelessWidget {
  final Map<String, dynamic> d;
  const _DeviceRow({required this.d});

  @override
  Widget build(BuildContext context) {
    final online = d['online'] == true;
    final isAndroid = (d['platform'] ?? '').toString().toLowerCase() == 'android';
    return ListTile(
      leading: Row(mainAxisSize: MainAxisSize.min, children: [
        StatusDot(online, size: 10),
        const SizedBox(width: 6),
        Icon(isAndroid ? Icons.smartphone : Icons.computer, size: 18),
      ]),
      title: Text(deviceLabel(d)),
      subtitle: Text('${d['lab'] ?? ''} · ${d['ip'] ?? '-'} · ${online ? (d['foregroundApp'] ?? 'idle') : 'offline'}'
          '${d['managementMode'] != null ? ' · ${d['managementMode']}' : ''}'
          '${d['alert'] != null ? ' · ${d['alert']}' : ''}'),
      trailing: online
          ? Text(isAndroid ? 'Bat ${d['batteryLevel'] ?? '-'}% · ${d['networkType'] ?? '-'}' : 'CPU ${(d['cpu'] ?? 0).toStringAsFixed(0)}%')
          : null,
      textColor: d['alert'] != null ? Colors.red : null,
      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => DevicePage(deviceId: d['id'] as int))),
    );
  }
}

/// Non-screen-sharing live operational telemetry preview for managed mobile devices.
class _MobileTelemetryPreview extends StatelessWidget {
  final Map<String, dynamic> d;
  const _MobileTelemetryPreview({required this.d});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final mode = (d['managementMode'] ?? 'STANDARD').toString();
    final bat = d['batteryLevel'];
    final charging = d['charging'] == true;
    final net = (d['networkType'] ?? '-').toString();
    final screenOn = d['screenInteractive'] == true;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(Icons.shield_outlined, size: 14, color: cs.primary),
            const SizedBox(width: 4),
            Expanded(
              child: Text(mode, style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: cs.primary),
                  overflow: TextOverflow.ellipsis),
            ),
            const SizedBox(width: 28),
          ]),
          Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
            Column(children: [
              Icon(charging ? Icons.battery_charging_full : Icons.battery_std, size: 20, color: cs.onSurface),
              Text(bat != null ? '$bat%' : '-', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
            ]),
            Column(children: [
              Icon(net == 'WIFI' ? Icons.wifi : (net == 'CELLULAR' ? Icons.signal_cellular_alt : Icons.lan), size: 20, color: cs.onSurface),
              Text(net, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
            ]),
            Column(children: [
              Icon(screenOn ? Icons.smartphone : Icons.screen_lock_portrait, size: 20, color: cs.onSurface),
              Text(screenOn ? 'Active' : 'Idle', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
            ]),
          ]),
          Text('Official telemetry · No screen capture', style: TextStyle(fontSize: 9.5, color: cs.onSurfaceVariant),
              overflow: TextOverflow.ellipsis),
        ],
      ),
    );
  }
}

/// Admin dialog to configure enterprise mobile monitoring scope & OS privacy mode.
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
  await showDialog(
    context: context,
    builder: (c) {
      Map<String, dynamic>? code;
      return StatefulBuilder(builder: (c, setState) {
        return AlertDialog(
          title: const Text('Add a device'),
          content: SizedBox(
            width: 420,
            child: code == null
                ? Column(mainAxisSize: MainAxisSize.min, children: [
                    TextField(controller: labCtl, decoration: const InputDecoration(labelText: 'Lab / room')),
                    const SizedBox(height: 10),
                    Row(children: [
                      Expanded(child: TextField(controller: rowCtl, keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: 'Row (optional)'))),
                      const SizedBox(width: 10),
                      Expanded(child: TextField(controller: colCtl, keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: 'Seat (optional)'))),
                    ]),
                  ])
                : Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Text('Enter this code in the URDMS agent on the PC (valid 10 minutes, single use):'),
                    const SizedBox(height: 16),
                    Center(
                      child: SelectableText(code!['code'],
                          style: Theme.of(c).textTheme.displaySmall?.copyWith(letterSpacing: 8, fontWeight: FontWeight.bold)),
                    ),
                    const SizedBox(height: 16),
                    Text('Server address for the agent: ${Api.I.baseUrl}'),
                    const SizedBox(height: 8),
                    const Text('Or deploy silently:  urdms-agent --pair <server> <code>', style: TextStyle(fontFamily: 'monospace', fontSize: 12)),
                  ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: Text(code == null ? 'Cancel' : 'Done')),
            if (code == null)
              FilledButton(
                onPressed: () async {
                  final r = await guard(c, () => Api.I.post('/api/pairing-codes', {
                        'lab': labCtl.text.trim(),
                        'seatRow': int.tryParse(rowCtl.text),
                        'seatCol': int.tryParse(colCtl.text),
                      }));
                  if (r != null) setState(() => code = Map<String, dynamic>.from(r));
                },
                child: const Text('Generate code'),
              ),
          ],
        );
      });
    },
  );
}
