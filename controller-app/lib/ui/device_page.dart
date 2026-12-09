import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/live.dart';
import 'remote_page.dart';
import 'widgets.dart';

/// Device details: live stats, remote actions, installed apps (install/uninstall),
/// processes (kill) and command history.
class DevicePage extends StatefulWidget {
  final int deviceId;
  const DevicePage({super.key, required this.deviceId});

  @override
  State<DevicePage> createState() => _DevicePageState();
}

class _DevicePageState extends State<DevicePage> with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 4, vsync: this);

  int get id => widget.deviceId;

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _cmd(String action, {Map<String, dynamic>? args, String? confirmText, bool danger = false}) async {
    if (confirmText != null && !await confirm(context, 'Confirm', confirmText, danger: danger)) return;
    if (!mounted) return;
    toast(context, 'Sending $action...');
    final r = await guard(context, () => Api.I.command(id, action, args));
    if (r != null && mounted) {
      final ok = r['status'] == 'OK' || r['status'] == 'SENT';
      toast(context, '${r['action']}: ${r['status']}${r['output'] != null ? ' — ${r['output']}' : ''}', error: !ok);
    }
  }

  Future<void> _message() async {
    final t = await prompt(context, 'Send message to PC', label: 'Message', maxLines: 3);
    if (t != null && t.trim().isNotEmpty) _cmd('message', args: {'text': t.trim(), 'from': Api.I.username});
  }

  Future<void> _edit(Map<String, dynamic> d) async {
    final name = TextEditingController(text: d['name'] ?? '');
    final lab = TextEditingController(text: d['lab'] ?? '');
    final row = TextEditingController(text: d['seatRow']?.toString() ?? '');
    final col = TextEditingController(text: d['seatCol']?.toString() ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Edit device'),
        content: SizedBox(
          width: 380,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: name, decoration: const InputDecoration(labelText: 'Display name')),
            const SizedBox(height: 10),
            TextField(controller: lab, decoration: const InputDecoration(labelText: 'Lab / room')),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(child: TextField(controller: row, decoration: const InputDecoration(labelText: 'Row'), keyboardType: TextInputType.number)),
              const SizedBox(width: 10),
              Expanded(child: TextField(controller: col, decoration: const InputDecoration(labelText: 'Seat'), keyboardType: TextInputType.number)),
            ]),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save')),
        ],
      ),
    );
    if (ok == true && mounted) {
      await guard(context, () => Api.I.put('/api/devices/$id', {
            'name': name.text,
            'lab': lab.text,
            'seatRow': int.tryParse(row.text) ?? 0,
            'seatCol': int.tryParse(col.text) ?? 0,
          }), success: 'Saved');
    }
  }

  Future<void> _revoke(Map<String, dynamic> d) async {
    if (!await confirm(context, 'Revoke device',
        'Remove ${deviceLabel(d)}? Its agent will be disconnected and must be paired again.', danger: true, ok: 'Revoke')) {
      return;
    }
    if (!mounted) return;
    final r = await guard(context, () => Api.I.delete('/api/devices/$id'));
    if (r != null && mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Live.I,
      builder: (context, _) {
        final d = Live.I.devices[id];
        if (d == null) {
          return Scaffold(appBar: AppBar(), body: const EmptyState(Icons.device_unknown, 'Device not found (it may have been revoked).'));
        }
        final online = d['online'] == true;
        final isAndroid = (d['platform'] ?? '').toString().toLowerCase() == 'android';
        final wide = MediaQuery.sizeOf(context).width >= 900;
        final info = _InfoPanel(d: d);
        final actions = Wrap(spacing: 8, runSpacing: 8, children: [
          FilledButton.icon(
            onPressed: online ? () => Navigator.push(context, MaterialPageRoute(builder: (_) => RemotePage(deviceId: id, control: false))) : null,
            icon: const Icon(Icons.visibility),
            label: const Text('View screen'),
          ),
          if (Api.I.isOperator)
            FilledButton.icon(
              onPressed: online ? () => Navigator.push(context, MaterialPageRoute(builder: (_) => RemotePage(deviceId: id, control: true))) : null,
              icon: const Icon(Icons.mouse),
              label: const Text('Remote control'),
            ),
          if (Api.I.isOperator) ...[
            if (isAndroid)
              OutlinedButton.icon(onPressed: online ? () => _cmd('sync_telemetry') : null, icon: const Icon(Icons.sync), label: const Text('Sync telemetry')),
            OutlinedButton.icon(onPressed: online ? () => _cmd('lock') : null, icon: const Icon(Icons.lock), label: const Text('Lock')),
            OutlinedButton.icon(onPressed: online ? _message : null, icon: const Icon(Icons.message), label: const Text('Message')),
          ],
          if (Api.I.isAdmin) ...[
            OutlinedButton.icon(
              onPressed: online ? () => _cmd('restart', args: {'delaySeconds': 30}, confirmText: 'Restart ${deviceLabel(d)} in 30 seconds? Unsaved work will be lost.', danger: true) : null,
              icon: const Icon(Icons.restart_alt), label: const Text('Restart')),
            OutlinedButton.icon(
              onPressed: online ? () => _cmd('shutdown', args: {'delaySeconds': 30}, confirmText: 'Shut down ${deviceLabel(d)} in 30 seconds?', danger: true) : null,
              icon: const Icon(Icons.power_settings_new), label: const Text('Shut down')),
          ],
          if (Api.I.isOperator)
            OutlinedButton.icon(onPressed: online ? () => _cmd('cancel_shutdown') : null, icon: const Icon(Icons.cancel_schedule_send), label: const Text('Cancel shutdown')),
        ]);

        return Scaffold(
          appBar: AppBar(
            title: Row(children: [StatusDot(online), const SizedBox(width: 8), Flexible(child: Text(deviceLabel(d)))]),
            actions: [
              if (Api.I.isAdmin) IconButton(tooltip: 'Edit', icon: const Icon(Icons.edit), onPressed: () => _edit(d)),
              if (Api.I.isAdmin) IconButton(tooltip: 'Revoke', icon: const Icon(Icons.delete_outline), onPressed: () => _revoke(d)),
            ],
          ),
          body: NestedScrollView(
            headerSliverBuilder: (_, __) => [
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: wide
                      ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          SizedBox(width: 420, child: _Thumb(id: id, online: online, d: d)),
                          const SizedBox(width: 16),
                          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [info, const SizedBox(height: 12), actions])),
                        ])
                      : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          _Thumb(id: id, online: online, d: d), const SizedBox(height: 12), info, const SizedBox(height: 12), actions,
                        ]),
                ),
              ),
              SliverToBoxAdapter(
                child: TabBar(controller: _tabs, isScrollable: true, tabs: const [
                  Tab(icon: Icon(Icons.timeline), text: 'Activity & telemetry'),
                  Tab(icon: Icon(Icons.apps), text: 'Installed apps'),
                  Tab(icon: Icon(Icons.memory), text: 'Processes'),
                  Tab(icon: Icon(Icons.history), text: 'Commands'),
                ]),
              ),
            ],
            body: TabBarView(controller: _tabs, children: [
              _ActivityLogsTab(deviceId: id, online: online, isAndroid: isAndroid),
              _AppsTab(deviceId: id, online: online),
              _ProcessesTab(deviceId: id, online: online),
              _HistoryTab(deviceId: id),
            ]),
          ),
        );
      },
    );
  }
}

class _Thumb extends StatelessWidget {
  final int id;
  final bool online;
  final Map<String, dynamic> d;
  const _Thumb({required this.id, required this.online, required this.d});

  @override
  Widget build(BuildContext context) {
    final isAndroid = (d['platform'] ?? '').toString().toLowerCase() == 'android';
    final cs = Theme.of(context).colorScheme;
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: AspectRatio(
        aspectRatio: 16 / 9,
        child: Container(
          color: isAndroid ? cs.surfaceContainerHighest : Colors.black,
          child: online
              ? ValueListenableBuilder<Uint8List?>(
                  valueListenable: Live.I.thumb(id),
                  builder: (_, img, __) {
                    if (img != null) return Image.memory(img, fit: BoxFit.contain, gaplessPlayback: true);
                    if (isAndroid) {
                      return Padding(
                        padding: const EdgeInsets.all(20),
                        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                          Icon(Icons.verified_user_outlined, size: 42, color: cs.primary),
                          const SizedBox(height: 10),
                          Text('Background Monitoring Active (${d['managementMode'] ?? 'STANDARD'})',
                              style: const TextStyle(fontWeight: FontWeight.w600), textAlign: TextAlign.center),
                          const SizedBox(height: 4),
                          Text('Collecting telemetry & activity logs via official admin APIs.\nNo screen-sharing notification initialized.',
                              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant), textAlign: TextAlign.center),
                        ]),
                      );
                    }
                    return const Center(child: CircularProgressIndicator());
                  },
                )
              : Center(child: Text('Offline', style: TextStyle(color: isAndroid ? cs.outline : Colors.white54))),
        ),
      ),
    );
  }
}

class _InfoPanel extends StatelessWidget {
  final Map<String, dynamic> d;
  const _InfoPanel({required this.d});

  @override
  Widget build(BuildContext context) {
    final isAndroid = (d['platform'] ?? '').toString().toLowerCase() == 'android';
    final ramPct = (d['ramUsed'] != null && (d['ramTotal'] ?? 0) > 0) ? d['ramUsed'] / d['ramTotal'] : 0.0;
    final storagePct = (d['storageUsed'] != null && (d['storageTotal'] ?? 0) > 0) ? d['storageUsed'] / d['storageTotal'] : 0.0;
    final bat = d['batteryLevel'];
    final rows = <List<String>>[
      ['Hostname', '${d['hostname'] ?? '-'}'],
      ['IP address', '${d['ip'] ?? '-'}'],
      ['Operating system', '${d['os'] ?? '-'}'],
      ['Platform / agent', '${d['platform'] ?? '-'} / ${d['agentVersion'] ?? '-'}'],
      if (isAndroid) ['Management mode', '${d['managementMode'] ?? 'STANDARD'} · ${d['telemetryMode'] ?? 'OFFICIAL_ADMIN_NO_CAPTURE'}'],
      if (isAndroid && d['securityPatch'] != null) ['Security patch', '${d['securityPatch']}'],
      if (isAndroid) ['Network / thermal', '${d['networkType'] ?? '-'}${d['vpnActive'] == true ? ' (VPN)' : ''}${d['networkMetered'] == true ? ' · Metered' : ''} · Thermal ${d['thermalStatus'] ?? '-'}'],
      ['Lab / seat', '${d['lab'] ?? '-'} / ${d['seatRow'] != null ? 'Row ${d['seatRow']}, Seat ${d['seatCol']}' : 'not set'}'],
      ['Foreground app', '${d['foregroundApp'] ?? '-'}'],
      ['Window title', '${d['foregroundTitle'] ?? '-'}'],
      ['Uptime', fmtUptime(d['uptime'])],
      ['Last seen', fmtTime(d['lastSeen'])],
      ['Device ID', '${d['id']}'],
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (d['alert'] != null)
        Card(
          color: Colors.red.withValues(alpha: 0.12),
          child: ListTile(leading: const Icon(Icons.warning, color: Colors.red), title: Text(d['alert'])),
        ),
      if (d['online'] == true) ...[
        if (!isAndroid)
          _bar(context, 'CPU', ((d['cpu'] ?? 0) as num).toDouble() / 100, '${((d['cpu'] ?? 0) as num).toStringAsFixed(0)}%')
        else if (bat != null)
          _bar(context, 'Bat', (bat as num).toDouble() / 100, '$bat%${d['charging'] == true ? ' (${d['chargeSource'] ?? 'Charging'})' : ''}${d['batteryTempC'] != null ? ' · ${d['batteryTempC']}°C' : ''}'),
        _bar(context, 'RAM', (ramPct as num).toDouble(), '${fmtBytes(d['ramUsed'])} / ${fmtBytes(d['ramTotal'])}'),
        if (isAndroid && (d['storageTotal'] ?? 0) > 0)
          _bar(context, 'Disk', (storagePct as num).toDouble(), '${fmtBytes(d['storageUsed'])} / ${fmtBytes(d['storageTotal'])}'),
        const SizedBox(height: 8),
      ],
      if (isAndroid) ...[
        Wrap(spacing: 6, runSpacing: 6, children: [
          _postureChip('Encrypted', d['deviceEncrypted'] == true),
          _postureChip('Screen Lock', d['screenLockEnforced'] == true),
          _postureChip('UsageStats', d['usageAccessGranted'] == true),
          _postureChip('Security Logs', d['securityLoggingActive'] == true),
          _postureChip('Network Logs', d['networkLoggingActive'] == true),
        ]),
        const SizedBox(height: 8),
      ],
      Table(
        columnWidths: const {0: IntrinsicColumnWidth()},
        children: [
          for (final r in rows)
            TableRow(children: [
              Padding(padding: const EdgeInsets.fromLTRB(0, 3, 16, 3), child: Text(r[0], style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant))),
              Padding(padding: const EdgeInsets.symmetric(vertical: 3), child: SelectableText(r[1])),
            ]),
        ],
      ),
    ]);
  }

  Widget _postureChip(String label, bool active) => Chip(
        visualDensity: VisualDensity.compact,
        avatar: Icon(active ? Icons.check_circle : Icons.remove_circle_outline,
            size: 16, color: active ? Colors.green : Colors.grey),
        label: Text(label, style: const TextStyle(fontSize: 11)),
      );

  Widget _bar(BuildContext context, String label, double v, String text) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(children: [
          SizedBox(width: 40, child: Text(label)),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: v.clamp(0, 1),
                minHeight: 10,
                color: v > 0.9 ? Colors.red : (v > 0.7 ? Colors.orange : Colors.green),
              ),
            ),
          ),
          const SizedBox(width: 10),
          SizedBox(width: 140, child: Text(text, style: const TextStyle(fontSize: 12))),
        ]),
      );
}

// ------------------------------------------------------------------ activity logs

class _ActivityLogsTab extends StatefulWidget {
  final int deviceId;
  final bool online;
  final bool isAndroid;
  const _ActivityLogsTab({required this.deviceId, required this.online, required this.isAndroid});

  @override
  State<_ActivityLogsTab> createState() => _ActivityLogsTabState();
}

class _ActivityLogsTabState extends State<_ActivityLogsTab> with AutomaticKeepAliveClientMixin {
  List<dynamic>? _logs;
  bool _loading = false;
  String? _category;
  StreamSubscription? _sub;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
    _sub = Live.I.events.listen((m) {
      if (!mounted) return;
      if (m['type'] == 'activity_log_batch' && m['deviceId'] == widget.deviceId) {
        final incoming = (m['events'] as List?) ?? const [];
        setState(() {
          final current = List<dynamic>.from(_logs ?? []);
          for (final e in incoming.reversed) {
            if (_category == null || e['category'] == _category) {
              current.insert(0, e);
            }
          }
          if (current.length > 200) current.removeRange(200, current.length);
          _logs = current;
        });
      }
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final r = await guard(context, () => Api.I.activityLogs(widget.deviceId, category: _category));
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (r != null) _logs = r;
    });
  }

  Future<void> _syncNow() async {
    toast(context, 'Syncing official telemetry...');
    final r = await guard(context, () => Api.I.command(widget.deviceId, 'sync_telemetry', {}, 30));
    if (r != null && mounted) {
      toast(context, '${r['status']}: ${r['output'] ?? 'Synced'}', error: r['status'] != 'OK');
      _load();
    }
  }

  Future<void> _purge() async {
    if (!await confirm(context, 'Purge activity logs', 'Delete all stored activity logs for this device?', danger: true, ok: 'Purge')) return;
    if (!mounted) return;
    await guard(context, () => Api.I.purgeActivityLogs(widget.deviceId), success: 'Logs purged');
    _load();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final categories = <String?>[null, 'APP_USAGE', 'SCREEN_STATE', 'SECURITY', 'NETWORK', 'POLICY'];
    return Column(children: [
      Padding(
        padding: const EdgeInsets.all(12),
        child: Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          DropdownButton<String?>(
            value: _category,
            hint: const Text('All categories'),
            items: [
              for (final c in categories)
                DropdownMenuItem(value: c, child: Text(c ?? 'All categories')),
            ],
            onChanged: (v) {
              setState(() => _category = v);
              _load();
            },
          ),
          FilledButton.tonalIcon(
            onPressed: !_loading ? _load : null,
            icon: _loading ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.refresh),
            label: const Text('Refresh'),
          ),
          if (widget.isAndroid && Api.I.isOperator)
            FilledButton.icon(
              onPressed: widget.online ? _syncNow : null,
              icon: const Icon(Icons.sync),
              label: const Text('Sync telemetry'),
            ),
          if (Api.I.isAdmin)
            OutlinedButton.icon(
              onPressed: _purge,
              icon: const Icon(Icons.delete_sweep_outlined),
              label: const Text('Purge'),
            ),
        ]),
      ),
      Expanded(
        child: _logs == null
            ? const Center(child: CircularProgressIndicator())
            : _logs!.isEmpty
                ? EmptyState(
                    Icons.timeline,
                    widget.isAndroid
                        ? 'No activity logs yet.\nEvents from UsageStatsManager & DevicePolicyManager appear here automatically without screen capture.'
                        : 'No mobile activity logs recorded for this device.',
                  )
                : ListView.separated(
                    itemCount: _logs!.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (_, i) {
                      final e = _logs![i];
                      final cat = (e['category'] ?? '').toString();
                      final icon = switch (cat) {
                        'SECURITY' => Icons.security,
                        'NETWORK' => Icons.lan_outlined,
                        'SCREEN_STATE' => Icons.screen_lock_portrait,
                        'POLICY' => Icons.policy_outlined,
                        _ => Icons.apps,
                      };
                      final pkg = e['appLabel'] ?? e['packageName'];
                      return ListTile(
                        dense: true,
                        leading: Icon(icon),
                        title: Text('${e['eventType']}${pkg != null ? ' · $pkg' : ''}'),
                        subtitle: Text('${e['sourceFramework'] ?? ''} · ${fmtTime(e['timestamp'])}${e['details'] != null ? '\n${e['details']}' : ''}'),
                        isThreeLine: e['details'] != null,
                        trailing: StatusChip(cat),
                      );
                    },
                  ),
      ),
    ]);
  }
}

// ------------------------------------------------------------------ apps

class _AppsTab extends StatefulWidget {
  final int deviceId;
  final bool online;
  const _AppsTab({required this.deviceId, required this.online});

  @override
  State<_AppsTab> createState() => _AppsTabState();
}

class _AppsTabState extends State<_AppsTab> with AutomaticKeepAliveClientMixin {
  List<dynamic>? _apps;
  bool _loading = false;
  String _q = '';

  @override
  bool get wantKeepAlive => true;

  Future<void> _load() async {
    setState(() => _loading = true);
    final r = await guard(context, () => Api.I.command(widget.deviceId, 'list_apps', {}, 60));
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (r != null && r['status'] == 'OK') {
        _apps = jsonDecode(r['output']) as List;
      } else if (r != null) {
        toast(context, 'Failed: ${r['output']}', error: true);
      }
    });
  }

  Future<void> _install() async {
    final catalog = await guard(context, () => Api.I.get('/api/catalog'));
    if (catalog == null || !mounted) return;
    final item = await showDialog<Map>(
      context: context,
      builder: (c) => SimpleDialog(
        title: const Text('Install from approved catalog'),
        children: [
          for (final i in catalog as List)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, i),
              child: ListTile(title: Text(i['name']), subtitle: Text('${i['wingetId']} · ${i['category']}')),
            ),
        ],
      ),
    );
    if (item == null || !mounted) return;
    if (!await confirm(context, 'Install ${item['name']}', 'Install ${item['name']} silently via winget on this PC? This can take several minutes.')) return;
    if (!mounted) return;
    toast(context, 'Installing ${item['name']}... (you can leave this page)');
    final r = await guard(context, () => Api.I.command(widget.deviceId, 'install_app', {'catalogId': item['id']}, 120));
    if (r != null && mounted) {
      toast(context, r['status'] == 'SENT' ? 'Still installing — check the Commands tab later.' : '${r['status']}: ${r['output']}',
          error: r['status'] == 'FAILED');
    }
  }

  Future<void> _uninstall(Map app) async {
    final warn = app['silentUninstall'] == true ? '' : '\n\nThis app has no silent uninstaller; a window may appear on the PC.';
    if (!await confirm(context, 'Uninstall', 'Uninstall ${app['name']} ${app['version'] ?? ''} from this PC?$warn',
        danger: true, ok: 'Uninstall')) {
      return;
    }
    if (!mounted) return;
    toast(context, 'Uninstalling ${app['name']}...');
    final r = await guard(context, () => Api.I.command(widget.deviceId, 'uninstall_app', {'appKey': app['appKey']}, 120));
    if (r != null && mounted) {
      toast(context, '${r['status']}: ${r['output'] ?? ''}', error: r['status'] == 'FAILED');
      if (r['status'] == 'OK') _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final apps = (_apps ?? []).where((a) => _q.isEmpty || '${a['name']} ${a['publisher']}'.toLowerCase().contains(_q)).toList();
    return Column(children: [
      Padding(
        padding: const EdgeInsets.all(12),
        child: Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          FilledButton.tonalIcon(
            onPressed: widget.online && !_loading ? _load : null,
            icon: _loading ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.refresh),
            label: Text(_apps == null ? 'Scan installed apps' : 'Rescan'),
          ),
          if (Api.I.isAdmin)
            FilledButton.icon(onPressed: widget.online ? _install : null, icon: const Icon(Icons.download), label: const Text('Install software')),
          if (_apps != null)
            SizedBox(
              width: 240,
              child: TextField(
                decoration: InputDecoration(prefixIcon: const Icon(Icons.search), hintText: 'Filter ${_apps!.length} apps'),
                onChanged: (v) => setState(() => _q = v.toLowerCase()),
              ),
            ),
        ]),
      ),
      Expanded(
        child: _apps == null
            ? const EmptyState(Icons.apps, 'Scan the PC to list installed applications\n(from the Windows registry).')
            : ListView.builder(
                itemCount: apps.length,
                itemBuilder: (_, i) {
                  final a = apps[i];
                  return ListTile(
                    dense: true,
                    leading: const Icon(Icons.inventory_2_outlined),
                    title: Text('${a['name']}'),
                    subtitle: Text([a['version'], a['publisher'], a['scope']].where((e) => e != null).join(' · ')),
                    trailing: Api.I.isAdmin
                        ? IconButton(
                            tooltip: 'Uninstall',
                            icon: const Icon(Icons.delete_forever, color: Colors.red),
                            onPressed: widget.online ? () => _uninstall(a) : null,
                          )
                        : null,
                  );
                },
              ),
      ),
    ]);
  }
}

// ------------------------------------------------------------------ processes

class _ProcessesTab extends StatefulWidget {
  final int deviceId;
  final bool online;
  const _ProcessesTab({required this.deviceId, required this.online});

  @override
  State<_ProcessesTab> createState() => _ProcessesTabState();
}

class _ProcessesTabState extends State<_ProcessesTab> with AutomaticKeepAliveClientMixin {
  List<dynamic>? _procs;
  bool _loading = false;

  @override
  bool get wantKeepAlive => true;

  Future<void> _load() async {
    setState(() => _loading = true);
    final r = await guard(context, () => Api.I.command(widget.deviceId, 'list_processes', {'limit': 100}));
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (r != null && r['status'] == 'OK') _procs = jsonDecode(r['output']) as List;
    });
  }

  Future<void> _kill(Map p) async {
    if (!await confirm(context, 'End process', 'Force-close ${p['name']} (PID ${p['pid']})? Unsaved work in it will be lost.',
        danger: true, ok: 'End process')) {
      return;
    }
    if (!mounted) return;
    final r = await guard(context, () => Api.I.command(widget.deviceId, 'kill_process', {'pid': p['pid']}));
    if (r != null && mounted) {
      toast(context, '${r['status']}: ${r['output'] ?? ''}', error: r['status'] != 'OK');
      _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Column(children: [
      Padding(
        padding: const EdgeInsets.all(12),
        child: Row(children: [
          FilledButton.tonalIcon(
            onPressed: widget.online && !_loading ? _load : null,
            icon: _loading ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.refresh),
            label: const Text('Load processes'),
          ),
        ]),
      ),
      Expanded(
        child: _procs == null
            ? const EmptyState(Icons.memory, 'Load the running processes (top 100 by memory).')
            : ListView.builder(
                itemCount: _procs!.length,
                itemBuilder: (_, i) {
                  final p = _procs![i];
                  return ListTile(
                    dense: true,
                    title: Text('${p['name']}'),
                    subtitle: Text('PID ${p['pid']} · ${p['memoryMb']} MB · ${p['user'] ?? ''}'),
                    trailing: Api.I.isOperator
                        ? IconButton(icon: const Icon(Icons.close, color: Colors.red), tooltip: 'End process', onPressed: () => _kill(p))
                        : null,
                  );
                },
              ),
      ),
    ]);
  }
}

// ------------------------------------------------------------------ history

class _HistoryTab extends StatefulWidget {
  final int deviceId;
  const _HistoryTab({required this.deviceId});

  @override
  State<_HistoryTab> createState() => _HistoryTabState();
}

class _HistoryTabState extends State<_HistoryTab> {
  late Future<dynamic> _f = Api.I.get('/api/devices/${widget.deviceId}/commands');

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: () async {
        setState(() => _f = Api.I.get('/api/devices/${widget.deviceId}/commands'));
        await _f;
      },
      child: FutureBuilder(
        future: _f,
        builder: (_, s) {
          if (s.hasError) return ListView(children: [EmptyState(Icons.error_outline, '${s.error}')]);
          if (!s.hasData) return const Center(child: CircularProgressIndicator());
          final l = s.data as List;
          if (l.isEmpty) return ListView(children: const [EmptyState(Icons.history, 'No commands yet.')]);
          return ListView.builder(
            itemCount: l.length,
            itemBuilder: (_, i) {
              final c = l[i];
              final out = (c['output'] ?? '').toString();
              return ExpansionTile(
                leading: StatusChip(c['status']),
                title: Text('${c['action']}  ${c['argsJson'] == '{}' ? '' : c['argsJson']}'),
                subtitle: Text('${c['requestedBy']} · ${fmtTime(c['createdAt'])}'),
                children: [
                  if (out.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: SelectableText(out.length > 4000 ? '${out.substring(0, 4000)}…' : out,
                          style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
                    ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}
