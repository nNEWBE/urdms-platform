import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/live.dart';
import 'remote_page.dart';
import 'kit.dart';
import 'theme.dart';
import 'widgets.dart';

/// Device details: live stats, remote actions, installed apps (install/uninstall),
/// processes (kill) and command history.
class DevicePage extends StatefulWidget {
  final int deviceId;
  const DevicePage({super.key, required this.deviceId});

  @override
  State<DevicePage> createState() => _DevicePageState();
}

class _DevicePageState extends State<DevicePage> {

  int get id => widget.deviceId;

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
    final mobile = isMobileDevice(Live.I.devices[id] ?? {});
    final t = await prompt(context, mobile ? 'Send message to device' : 'Send message to PC', label: 'Message', maxLines: 3);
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
        final wide = MediaQuery.sizeOf(context).width >= 900;
        final mobile = isMobileDevice(d);
        final info = _InfoPanel(d: d);
        final actions = Wrap(spacing: 8, runSpacing: 8, children: [
          AppButton('View screen',
              icon: Icons.visibility_rounded,
              onPressed: online ? () => Navigator.push(context, MaterialPageRoute(builder: (_) => RemotePage(deviceId: id, control: false))) : null),
          if (Api.I.isOperator)
            AppButton('Remote control',
                icon: Icons.mouse,
                variant: BtnVariant.secondary,
                onPressed: online ? () => Navigator.push(context, MaterialPageRoute(builder: (_) => RemotePage(deviceId: id, control: true))) : null),
          if (Api.I.isOperator) ...[
            if (mobile)
              AppButton('Sync telemetry', icon: Icons.sync_rounded, variant: BtnVariant.outline, onPressed: online ? () => _cmd('sync_telemetry') : null),
            AppButton('Lock', icon: Icons.lock_outline, variant: BtnVariant.outline, onPressed: online ? () => _cmd('lock') : null),
            AppButton('Message', icon: Icons.chat_bubble_outline, variant: BtnVariant.outline, onPressed: online ? _message : null),
          ],
          if (Api.I.isAdmin && !mobile) ...[
            AppButton('Restart',
                icon: Icons.restart_alt_rounded,
                variant: BtnVariant.outline,
                onPressed: online ? () => _cmd('restart', args: {'delaySeconds': 30}, confirmText: 'Restart ${deviceLabel(d)} in 30 seconds? Unsaved work will be lost.', danger: true) : null),
            AppButton('Shut down',
                icon: Icons.power_settings_new_rounded,
                variant: BtnVariant.destructive,
                onPressed: online ? () => _cmd('shutdown', args: {'delaySeconds': 30}, confirmText: 'Shut down ${deviceLabel(d)} in 30 seconds?', danger: true) : null),
          ],
          if (Api.I.isOperator && !mobile)
            AppButton('Cancel shutdown', icon: Icons.cancel_schedule_send, variant: BtnVariant.ghost, onPressed: online ? () => _cmd('cancel_shutdown') : null),
        ]);

        final tabs = mobile ? const ['Activity & telemetry', 'Apps', 'Commands'] : const ['Installed apps', 'Processes', 'Commands'];
        return DefaultTabController(
          key: ValueKey(tabs.length),
          length: tabs.length,
          child: Scaffold(
          appBar: AppBar(
            title: Row(children: [Flexible(child: Text(deviceLabel(d), overflow: TextOverflow.ellipsis)), const SizedBox(width: 6), StatusDot(online)]),
            actions: [
              if (Api.I.isAdmin) IconButton(tooltip: 'Edit', icon: const Icon(Icons.edit), onPressed: () => _edit(d)),
              if (Api.I.isAdmin) IconButton(tooltip: 'Revoke', icon: const Icon(Icons.delete_outline), onPressed: () => _revoke(d)),
            ],
          ),
          body: NestedScrollView(
            headerSliverBuilder: (_, _) => [
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                  child: FadeSlideIn(child: wide
                      ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          SizedBox(width: 420, child: _Thumb(id: id, online: online, mobile: mobile, managementMode: d['managementMode']?.toString())),
                          const SizedBox(width: 16),
                          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [info, const SizedBox(height: 12), actions])),
                        ])
                      : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          _Thumb(id: id, online: online, mobile: mobile, managementMode: d['managementMode']?.toString()), const SizedBox(height: 12), info, const SizedBox(height: 12), actions,
                        ])),
                ),
              ),
              SliverToBoxAdapter(
                child: TabBar(isScrollable: true, tabAlignment: TabAlignment.start, tabs: [for (final t in tabs) Tab(text: t)]),
              ),
            ],
            body: TabBarView(children: [
              if (mobile) _ActivityLogsTab(deviceId: id, online: online),
              _AppsTab(deviceId: id, online: online, mobile: mobile),
              if (!mobile) _ProcessesTab(deviceId: id, online: online),
              _HistoryTab(deviceId: id),
            ]),
          ),
          ),
        );
      },
    );
  }
}

class _Thumb extends StatelessWidget {
  final int id;
  final bool online;
  final bool mobile;
  final String? managementMode;
  const _Thumb({required this.id, required this.online, this.mobile = false, this.managementMode});

  @override
  Widget build(BuildContext context) => Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(Radii.lg),
          border: Border.all(color: context.cs.outlineVariant),
        ),
        clipBehavior: Clip.antiAlias,
        child: AspectRatio(
          aspectRatio: 16 / 9,
          child: Container(
            color: const Color(0xFF05070C),
            child: online
                ? ValueListenableBuilder<Uint8List?>(
                    valueListenable: Live.I.thumb(id),
                    builder: (_, img, _) => AnimatedSwitcher(
                      duration: kMed,
                      child: img == null
                          ? (mobile
                              ? Center(
                                  key: const ValueKey('phone'),
                                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                                    Icon(Icons.smartphone_rounded, color: Colors.white.withValues(alpha: 0.5), size: 36),
                                    const SizedBox(height: 6),
                                    if (managementMode != null) ...[
                                      Text('Managed device · $managementMode', style: TextStyle(color: Colors.white.withValues(alpha: 0.7), fontSize: 12.5, fontWeight: FontWeight.w600)),
                                      const SizedBox(height: 2),
                                      Text('Telemetry and activity logs via official admin APIs, no screen capture', textAlign: TextAlign.center, style: TextStyle(color: Colors.white.withValues(alpha: 0.5), fontSize: 11.5)),
                                      const SizedBox(height: 4),
                                    ],
                                    Text('Tap "View screen" for a live view', style: TextStyle(color: Colors.white.withValues(alpha: 0.5), fontSize: 12.5)),
                                  ]),
                                )
                              : const Skeleton(key: ValueKey('sk'), radius: BorderRadius.zero, onDark: true))
                          : Image.memory(img, key: const ValueKey('img'), fit: BoxFit.contain, gaplessPlayback: true),
                    ),
                  )
                : Center(
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.power_settings_new_rounded, color: Colors.white.withValues(alpha: 0.3), size: 34),
                      const SizedBox(height: 6),
                      Text('Offline', style: TextStyle(color: Colors.white.withValues(alpha: 0.4))),
                    ]),
                  ),
          ),
        ),
      );
}

class _InfoPanel extends StatelessWidget {
  final Map<String, dynamic> d;
  const _InfoPanel({required this.d});

  @override
  Widget build(BuildContext context) {
    final ramPct = (d['ramUsed'] != null && (d['ramTotal'] ?? 0) > 0) ? d['ramUsed'] / d['ramTotal'] : 0.0;
    final mobile = isMobileDevice(d);
    final storagePct = (d['storageUsed'] != null && (d['storageTotal'] ?? 0) > 0) ? d['storageUsed'] / d['storageTotal'] : 0.0;
    final rows = <List<String>>[
      if (mobile) ...[
        ['Type', mobileKind(d)],
        ['Model', '${d['hostname'] ?? '-'}'],
        ['Network', '${networkOf(d) ?? '-'}${d['vpnActive'] == true ? ' (VPN)' : ''}${d['networkMetered'] == true ? ' · metered' : ''}'],
        if (d['managementMode'] != null) ['Management mode', '${d['managementMode']} · ${d['telemetryMode'] ?? 'OFFICIAL_ADMIN_NO_CAPTURE'}'],
        if (d['securityPatch'] != null) ['Security patch', '${d['securityPatch']}'],
        if (d['thermalStatus'] != null) ['Thermal', '${d['thermalStatus']}'],
        ['Touch control', d['controlEnabled'] == null ? '-' : (d['controlEnabled'] == true ? 'Enabled' : 'Off (Accessibility service not enabled)')],
      ] else
        ['Hostname', '${d['hostname'] ?? '-'}'],
      ['IP address', '${d['ip'] ?? '-'}'],
      ['Operating system', '${d['os'] ?? '-'}'],
      ['Platform / agent', '${d['platform'] ?? '-'} / ${d['agentVersion'] ?? '-'}'],
      if (mobile)
        ['Group', '${d['lab'] ?? '-'}']
      else
        ['Lab / seat', '${d['lab'] ?? '-'} / ${d['seatRow'] != null ? 'Row ${d['seatRow']}, Seat ${d['seatCol']}' : 'not set'}'],
      ['Foreground app', '${(mobile ? (d['foregroundTitle'] ?? d['foregroundApp']) : d['foregroundApp']) ?? '-'}'],
      if (!mobile) ['Window title', '${d['foregroundTitle'] ?? '-'}'],
      ['Uptime', fmtUptime(d['uptime'])],
      ['Last seen', fmtTime(d['lastSeen'])],
      ['Device ID', '${d['id']}'],
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (d['alert'] != null)
        Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: context.pal.danger.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(Radii.md),
            border: Border.all(color: context.pal.danger.withValues(alpha: 0.4)),
          ),
          child: Row(children: [
            Icon(Icons.warning_amber_rounded, color: context.pal.danger),
            const SizedBox(width: 10),
            Expanded(child: Text('${d['alert']}', style: const TextStyle(fontWeight: FontWeight.w600))),
          ]),
        ),
      Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (d['online'] == true) ...[
              if (mobile && batteryOf(d) != null)
                _bar(context, 'Battery', batteryOf(d)! / 100, '${batteryOf(d)}%${d['charging'] == true ? ' · ${d['chargeSource'] ?? 'charging'}' : ''}${d['batteryTempC'] != null ? ' · ${d['batteryTempC']}°C' : ''}')
              else if (!mobile)
                _bar(context, 'CPU', ((d['cpu'] ?? 0) as num).toDouble() / 100, '${((d['cpu'] ?? 0) as num).toStringAsFixed(0)}%'),
              _bar(context, 'RAM', (ramPct as num).toDouble(), '${fmtBytes(d['ramUsed'])} / ${fmtBytes(d['ramTotal'])}'),
              if (mobile && (d['storageTotal'] ?? 0) > 0)
                _bar(context, 'Disk', (storagePct as num).toDouble(), '${fmtBytes(d['storageUsed'])} / ${fmtBytes(d['storageTotal'])}'),
              if (mobile && d['managementMode'] != null) ...[
                const SizedBox(height: 6),
                Wrap(spacing: 6, runSpacing: 6, children: [
                  _postureChip('Encrypted', d['deviceEncrypted'] == true),
                  _postureChip('Screen lock', d['screenLockEnforced'] == true),
                  _postureChip('Usage access', d['usageAccessGranted'] == true),
                  _postureChip('Security logs', d['securityLoggingActive'] == true),
                  _postureChip('Network logs', d['networkLoggingActive'] == true),
                ]),
              ],
              const SizedBox(height: 10),
              const Divider(),
              const SizedBox(height: 8),
            ],
            Table(
              columnWidths: const {0: IntrinsicColumnWidth()},
              children: [
                for (final r in rows)
                  TableRow(children: [
                    Padding(padding: const EdgeInsets.fromLTRB(0, 4, 20, 4), child: Text(r[0], style: TextStyle(color: context.cs.onSurfaceVariant))),
                    Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: SelectableText(r[1], style: const TextStyle(fontWeight: FontWeight.w500))),
                  ]),
              ],
            ),
          ]),
        ),
      ),
    ]);
  }

  Widget _postureChip(String label, bool active) => Chip(
        visualDensity: VisualDensity.compact,
        avatar: Icon(active ? Icons.check_circle : Icons.remove_circle_outline, size: 16, color: active ? Colors.green : Colors.grey),
        label: Text(label, style: const TextStyle(fontSize: 11)),
      );

  Widget _bar(BuildContext context, String label, double v, String text) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(children: [
          SizedBox(width: 56, child: Text(label, style: TextStyle(fontWeight: FontWeight.w700, color: context.cs.onSurfaceVariant))),
          Expanded(child: MiniBar(v, height: 9)),
          const SizedBox(width: 12),
          SizedBox(width: 128, child: Text(text, textAlign: TextAlign.end, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600))),
        ]),
      );
}

// ------------------------------------------------------------------ activity logs

class _ActivityLogsTab extends StatefulWidget {
  final int deviceId;
  final bool online;
  const _ActivityLogsTab({required this.deviceId, required this.online});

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
              for (final c in categories) DropdownMenuItem(value: c, child: Text(c ?? 'All categories')),
            ],
            onChanged: (v) {
              setState(() => _category = v);
              _load();
            },
          ),
          AppButton('Refresh', icon: Icons.refresh_rounded, variant: BtnVariant.outline, onPressed: !_loading ? _load : null),
          if (Api.I.isOperator)
            AppButton('Sync telemetry', icon: Icons.sync_rounded, onPressed: widget.online ? _syncNow : null),
          if (Api.I.isAdmin)
            AppButton('Purge', icon: Icons.delete_sweep_outlined, variant: BtnVariant.outline, onPressed: _purge),
        ]),
      ),
      Expanded(
        child: _logs == null
            ? const Center(child: CircularProgressIndicator())
            : _logs!.isEmpty
                ? const EmptyState(
                    Icons.timeline,
                    'No activity logs yet.\nEvents from UsageStatsManager & DevicePolicyManager appear here automatically without screen capture.',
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
  final bool mobile;
  const _AppsTab({required this.deviceId, required this.online, this.mobile = false});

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

  Future<void> _launch(Map app) async {
    final r = await guard(context, () => Api.I.command(widget.deviceId, 'launch_app', {'appKey': app['appKey']}));
    if (r != null && mounted) toast(context, '${r['status']}: ${r['output'] ?? ''}', error: r['status'] == 'FAILED');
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
    final warn = widget.mobile
        ? '\n\nAndroid shows a confirmation prompt on the device; the user must tap OK.'
        : (app['silentUninstall'] == true ? '' : '\n\nThis app has no silent uninstaller; a window may appear on the PC.');
    if (!await confirm(context, 'Uninstall', 'Uninstall ${app['name']} ${app['version'] ?? ''} from this ${widget.mobile ? 'device' : 'PC'}?$warn',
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
          if (Api.I.isAdmin && !widget.mobile)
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
            ? EmptyState(Icons.apps, widget.mobile ? 'Scan the device to list the apps you can open or remove.\nSystem apps are not listed.' : 'Scan the PC to list installed applications\n(from the Windows registry).')
            : ListView.builder(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                itemCount: apps.length,
                itemBuilder: (_, i) {
                  final a = apps[i];
                  return Card(margin: const EdgeInsets.only(bottom: 6), child: ListTile(
                    dense: true,
                    leading: const Icon(Icons.inventory_2_outlined),
                    title: Text('${a['name']}'),
                    subtitle: Text([a['version'], a['publisher'], a['scope']].where((e) => e != null).join(' · ')),
                    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                      if (widget.mobile && Api.I.isAdmin)
                        IconButton(tooltip: 'Open on device', icon: const Icon(Icons.open_in_new_rounded), onPressed: widget.online ? () => _launch(a) : null),
                      if (Api.I.isAdmin)
                        IconButton(
                          tooltip: 'Uninstall',
                          icon: Icon(Icons.delete_outline_rounded, color: context.pal.danger),
                          onPressed: widget.online ? () => _uninstall(a) : null,
                        ),
                    ]),
                  ));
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
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                itemCount: _procs!.length,
                itemBuilder: (_, i) {
                  final p = _procs![i];
                  return Card(margin: const EdgeInsets.only(bottom: 6), child: ListTile(
                    dense: true,
                    title: Text('${p['name']}'),
                    subtitle: Text('PID ${p['pid']} · ${p['memoryMb']} MB · ${p['user'] ?? ''}'),
                    trailing: Api.I.isOperator
                        ? IconButton(icon: Icon(Icons.close_rounded, color: context.pal.danger), tooltip: 'End process', onPressed: () => _kill(p))
                        : null,
                  ));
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
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
            itemCount: l.length,
            itemBuilder: (_, i) {
              final c = l[i];
              final out = (c['output'] ?? '').toString();
              return Card(clipBehavior: Clip.antiAlias, margin: const EdgeInsets.only(bottom: 6), child: ExpansionTile(
                shape: const Border(),
                collapsedShape: const Border(),
                leading: StatusChip(c['status']),
                title: Text('${c['action']}  ${c['argsJson'] == '{}' ? '' : c['argsJson']}'),
                subtitle: Text('${c['requestedBy']} · ${fmtTime(c['createdAt'])}'),
                children: [
                  if (out.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: SelectableText(out.length > 4000 ? '${out.substring(0, 4000)}…' : out,
                          style: context.mono(size: 12)),
                    ),
                ],
              ));
            },
          );
        },
      ),
    );
  }
}
