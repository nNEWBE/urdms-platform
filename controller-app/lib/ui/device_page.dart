import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/live.dart';
import 'files_tab.dart';
import 'software_tab.dart';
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

  // The heavy body (tabs, file listing, process list) is built only after the screen has finished sliding in,
  // so the transition itself only has to draw a light page and stays smooth.
  bool _ready = false;
  Animation<double>? _routeAnim;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_ready || _routeAnim != null) return;
    final a = ModalRoute.of(context)?.animation;
    if (a == null || a.status == AnimationStatus.completed) {
      _ready = true;
      return;
    }
    _routeAnim = a..addStatusListener(_onRouteStatus);
    Future.delayed(const Duration(milliseconds: 500), _markReady); // never leave it blank
  }

  void _onRouteStatus(AnimationStatus s) {
    if (s == AnimationStatus.completed) _markReady();
  }

  void _markReady() {
    if (_ready || !mounted) return;
    setState(() => _ready = true);
  }

  @override
  void dispose() {
    _routeAnim?.removeStatusListener(_onRouteStatus);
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
    final row = TextEditingController(text: d['seatRow']?.toString() ?? '');
    final col = TextEditingController(text: d['seatCol']?.toString() ?? '');
    String? lab = d['lab'] as String?;
    String? owner = d['ownerUsername'] as String?;
    List<String> clients = [];
    try {
      final us = await Api.I.get('/api/users') as List;
      clients = [for (final u in us) if (u['role'] == 'USER') u['username'].toString()];
    } catch (_) {}
    if (!mounted) return;
    final labNames = [for (final l in Live.I.labs) l['name'].toString()];
    if (lab != null && !labNames.contains(lab)) labNames.add(lab);
    final ok = await showAppDialog<bool>(
      context,
      title: 'Edit PC',
      description: 'Name, lab and seat. To move PCs around visually use Labs.',
      body: StatefulBuilder(
        builder: (c, set) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          AppField('Display name', controller: name),
          const SizedBox(height: 12),
          Text('Lab', style: c.tt.labelMedium?.copyWith(color: c.cs.onSurface)),
          const SizedBox(height: 6),
          DropdownButtonFormField<String?>(
            initialValue: lab,
            isExpanded: true,
            items: [
              const DropdownMenuItem<String?>(value: null, child: Text('No lab')),
              for (final n in labNames) DropdownMenuItem<String?>(value: n, child: Text(n)),
            ],
            onChanged: (v) => set(() => lab = v),
          ),
          const SizedBox(height: 12),
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: AppField('Row', controller: row, keyboardType: TextInputType.number)),
            const SizedBox(width: 12),
            Expanded(child: AppField('Seat', controller: col, keyboardType: TextInputType.number)),
          ]),
          const SizedBox(height: 12),
          Text('Assigned to', style: c.tt.labelMedium?.copyWith(color: c.cs.onSurface)),
          const SizedBox(height: 6),
          DropdownButtonFormField<String?>(
            initialValue: clients.contains(owner) ? owner : null,
            isExpanded: true,
            items: [
              const DropdownMenuItem<String?>(value: null, child: Text('Nobody (staff only)')),
              for (final u in clients) DropdownMenuItem<String?>(value: u, child: Text(u)),
            ],
            onChanged: (v) => set(() => owner = v),
          ),
        ]),
      ),
      actions: [
        Builder(builder: (c) => AppButton('Cancel', variant: BtnVariant.outline, onPressed: () => Navigator.pop(c, false))),
        Builder(builder: (c) => AppButton('Save', onPressed: () => Navigator.pop(c, true))),
      ],
    );
    if (ok == true && mounted) {
      await guard(context, () => Api.I.put('/api/devices/$id', {
            'name': name.text,
            'lab': lab ?? '',
            'seatRow': int.tryParse(row.text) ?? 0,
            'seatCol': int.tryParse(col.text) ?? 0,
            'owner': owner ?? '',
          }), success: 'Saved');
    }
  }

  Future<void> _tamperPassword(Map<String, dynamic> d) async {
    if (d['online'] != true) {
      toast(context, '${deviceLabel(d)} is offline. The uninstall password can only be set or changed while the PC is connected, so it reaches the PC immediately.', error: true);
      return;
    }
    final currentlyOn = d['tamperProtected'] == true;
    final p1 = TextEditingController();
    final p2 = TextEditingController();
    try {
      final result = await showAppDialog<String>(
        context,
        title: currentlyOn ? 'Uninstall password' : 'Set uninstall password',
        description: 'Clients will need this password to uninstall URDMS, stop the agent, turn off start-after-restart, or unpair ${deviceLabel(d)}.',
        width: 440,
        body: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          AppField(currentlyOn ? 'New uninstall password' : 'Uninstall password',
              controller: p1, obscure: true, autofocus: true, hint: '4–128 characters'),
          const SizedBox(height: 12),
          AppField('Confirm password', controller: p2, obscure: true),
        ]),
        actions: [
          if (currentlyOn)
            Builder(builder: (c) => AppButton('Remove', variant: BtnVariant.destructive, onPressed: () => Navigator.pop(c, ''))),
          Builder(builder: (c) => AppButton('Cancel', variant: BtnVariant.outline, onPressed: () => Navigator.pop(c))),
          Builder(builder: (c) => AppButton('Save', onPressed: () {
            if (p1.text.length < 4 || p1.text.length > 128) {
              toast(c, 'Password must be 4–128 characters', error: true);
              return;
            }
            if (p1.text != p2.text) {
              toast(c, 'Passwords do not match', error: true);
              return;
            }
            Navigator.pop(c, p1.text);
          })),
        ],
      );
      if (result == null || !mounted) return;
      final label = result.isEmpty ? 'Uninstall password removed' : 'Uninstall password saved';
      await guard(context, () => Api.I.put('/api/devices/$id/tamper-protection', {'password': result}), success: label);
    } finally {
      p1.dispose();
      p2.dispose();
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
    if (!_ready) {
      final d0 = Live.I.devices[id];
      return Scaffold(appBar: AppBar(title: Text(d0 == null ? 'Device $id' : deviceLabel(d0))), body: const SizedBox.shrink());
    }
    return ListenableBuilder(
      listenable: Live.I,
      builder: (context, _) {
        final d = Live.I.devices[id];
        if (d == null) {
          return Scaffold(appBar: AppBar(), body: const EmptyState(Icons.device_unknown, 'Device not found (it may have been revoked).'));
        }
        final online = d['online'] == true;
        final isAdmin = Api.I.isAdmin;
        final isOp = Api.I.isOperator;
        final wide = MediaQuery.sizeOf(context).width >= 960;

        void openRemote({required bool control, bool camera = false}) {
          Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => RemotePage(deviceId: id, control: control, camera: camera)),
          );
        }

        final remoteCard = AppCard(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Expanded(
                child: AppButton(
                  'View screen',
                  icon: Icons.visibility_rounded,
                  compact: true,
                  expand: true,
                  onPressed: online ? () => openRemote(control: false) : null,
                ),
              ),
              if (isOp || Api.I.isClient) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: AppButton(
                    'Remote control',
                    icon: Icons.mouse_rounded,
                    variant: BtnVariant.secondary,
                    compact: true,
                    expand: true,
                    onPressed: online ? () => openRemote(control: true) : null,
                  ),
                ),
              ],
            ]),
            if (isOp) ...[
              const SizedBox(height: 8),
              Row(children: [
                Expanded(
                  child: AppButton(
                    'Camera',
                    icon: Icons.videocam_outlined,
                    variant: BtnVariant.outline,
                    compact: true,
                    expand: true,
                    onPressed: online ? () => openRemote(control: false, camera: true) : null,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: AppButton(
                    'Lock',
                    icon: Icons.lock_outline_rounded,
                    variant: BtnVariant.outline,
                    compact: true,
                    expand: true,
                    onPressed: online ? () => _cmd('lock') : null,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: AppButton(
                    'Message',
                    icon: Icons.chat_bubble_outline_rounded,
                    variant: BtnVariant.outline,
                    compact: true,
                    expand: true,
                    onPressed: online ? _message : null,
                  ),
                ),
              ]),
            ],
          ]),
        );

        final hasAdminOrPower = isAdmin || isOp;
        final adminPowerCard = !hasAdminOrPower
            ? null
            : AppCard(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (isAdmin) ...[
                      Text('Security', style: context.tt.labelMedium?.copyWith(color: context.cs.onSurfaceVariant)),
                      AppButton(
                        d['tamperProtected'] == true ? 'Uninstall password' : 'Set uninstall password',
                        icon: d['tamperProtected'] == true ? Icons.verified_user_outlined : Icons.security_outlined,
                        variant: BtnVariant.outline,
                        compact: true,
                        onPressed: () => _tamperPassword(d),
                      ),
                      if (isOp)
                        Container(width: 1, height: 22, margin: const EdgeInsets.symmetric(horizontal: 4), color: context.line),
                    ],
                    Text('Power', style: context.tt.labelMedium?.copyWith(color: context.cs.onSurfaceVariant)),
                    if (isAdmin) ...[
                      AppButton(
                        'Restart',
                        icon: Icons.restart_alt_rounded,
                        variant: BtnVariant.outline,
                        compact: true,
                        onPressed: online
                            ? () => _cmd('restart',
                                args: {'delaySeconds': 0},
                                confirmText: 'Restart ${deviceLabel(d)} immediately? Unsaved work will be lost.',
                                danger: true)
                            : null,
                      ),
                      AppButton(
                        'Shut down',
                        icon: Icons.power_settings_new_rounded,
                        variant: BtnVariant.destructive,
                        compact: true,
                        onPressed: online
                            ? () => _cmd('shutdown',
                                args: {'delaySeconds': 0},
                                confirmText: 'Shut down ${deviceLabel(d)} immediately? Unsaved work will be lost.',
                                danger: true)
                            : null,
                      ),
                    ],
                    if (isOp)
                      AppButton(
                        'Cancel shutdown',
                        icon: Icons.cancel_schedule_send_outlined,
                        variant: BtnVariant.ghost,
                        compact: true,
                        onPressed: online ? () => _cmd('cancel_shutdown') : null,
                      ),
                  ],
                ),
              );

        final info = _InfoPanel(d: d);
        final thumb = _Thumb(
          id: id,
          online: online,
          onTap: online ? () => openRemote(control: false) : null,
        );

        // Files, apps, processes and command history are operator tools; viewers and clients get the live view only.
        final tabs = isOp
            ? const [
                (label: 'Files', icon: Icons.folder_outlined),
                (label: 'Installed apps', icon: Icons.apps_rounded),
                (label: 'Processes', icon: Icons.memory_rounded),
                (label: 'Commands', icon: Icons.history_rounded),
              ]
            : const <({String label, IconData icon})>[];

        return DefaultTabController(
          key: ValueKey(tabs.length),
          length: tabs.isEmpty ? 1 : tabs.length,
          child: Scaffold(
            appBar: AppBar(
              title: Row(children: [
                Flexible(child: Text(deviceLabel(d), overflow: TextOverflow.ellipsis)),
                const SizedBox(width: 10),
                AppBadge(
                  online ? 'Online' : 'Offline',
                  tone: online ? BadgeTone.success : BadgeTone.neutral,
                  dot: true,
                ),
                if ('${d['lab'] ?? ''}'.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  AppBadge('${d['lab']}', tone: BadgeTone.neutral),
                ],
              ]),
              actions: [
                if (isAdmin) IconButton(tooltip: 'Edit device details', icon: const Icon(Icons.edit_outlined), onPressed: () => _edit(d)),
                if (isAdmin) IconButton(tooltip: 'Revoke device', icon: Icon(Icons.delete_outline_rounded, color: context.pal.danger), onPressed: () => _revoke(d)),
                const SizedBox(width: 4),
              ],
            ),
            body: NestedScrollView(
              headerSliverBuilder: (_, _) => [
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 10),
                    child: FadeSlideIn(
                      child: wide
                          ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              SizedBox(
                                width: 390,
                                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                                  thumb,
                                  const SizedBox(height: 10),
                                  remoteCard,
                                ]),
                              ),
                              const SizedBox(width: 16),
                              Expanded(
                                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                                  info,
                                  if (adminPowerCard != null) ...[
                                    const SizedBox(height: 10),
                                    adminPowerCard,
                                  ],
                                ]),
                              ),
                            ])
                          : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                              thumb,
                              const SizedBox(height: 10),
                              remoteCard,
                              const SizedBox(height: 10),
                              info,
                              if (adminPowerCard != null) ...[
                                const SizedBox(height: 10),
                                adminPowerCard,
                              ],
                            ]),
                    ),
                  ),
                ),
                if (tabs.isNotEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(20, 2, 20, 10),
                      child: Container(
                        padding: const EdgeInsets.all(4),
                        decoration: BoxDecoration(
                          color: context.cs.surface,
                          borderRadius: BorderRadius.circular(Radii.lg),
                          border: Border.all(color: context.line),
                        ),
                        child: TabBar(
                          isScrollable: true,
                          tabAlignment: TabAlignment.start,
                          dividerHeight: 0,
                          indicatorSize: TabBarIndicatorSize.tab,
                          indicator: BoxDecoration(
                            color: context.cs.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(Radii.md),
                            border: Border.all(color: context.line),
                          ),
                          labelColor: context.cs.onSurface,
                          unselectedLabelColor: context.cs.onSurfaceVariant,
                          labelStyle: context.tt.labelLarge,
                          unselectedLabelStyle: context.tt.labelMedium,
                          labelPadding: const EdgeInsets.symmetric(horizontal: 14),
                          tabs: [
                            for (final t in tabs)
                              Tab(
                                height: 36,
                                child: Row(mainAxisSize: MainAxisSize.min, children: [
                                  Icon(t.icon, size: 16),
                                  const SizedBox(width: 7),
                                  Text(t.label),
                                ]),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
              body: tabs.isEmpty
                  ? const SizedBox.shrink()
                  : TabBarView(children: [
                      FilesTab(deviceId: id, online: online),
                      SoftwareTab(deviceId: id, online: online),
                      _ProcessesTab(deviceId: id, online: online),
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
  final VoidCallback? onTap;
  const _Thumb({required this.id, required this.online, this.onTap});

  @override
  Widget build(BuildContext context) => Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(Radii.lg),
          border: Border.all(color: context.line),
        ),
        clipBehavior: Clip.antiAlias,
        child: Material(
          color: const Color(0xFF05070C),
          child: InkWell(
            onTap: onTap,
            child: AspectRatio(
              aspectRatio: 16 / 9,
              child: Stack(fit: StackFit.expand, children: [
                if (online)
                  ThumbBuilder(
                    id: id,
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
                      Icon(Icons.power_settings_new_rounded, color: Colors.white.withValues(alpha: 0.3), size: 32),
                      const SizedBox(height: 6),
                      Text('Offline', style: TextStyle(color: Colors.white.withValues(alpha: 0.45), fontSize: 12.5)),
                    ]),
                  ),
                Positioned(
                  left: 10,
                  bottom: 10,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.65),
                      borderRadius: BorderRadius.circular(Radii.sm),
                      border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
                    ),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: online ? context.pal.success : Colors.white.withValues(alpha: 0.4),
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        online ? 'Live screen · tap to open' : 'Screen unavailable',
                        style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w500),
                      ),
                    ]),
                  ),
                ),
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
    final online = d['online'] == true;
    final cpuNum = ((d['cpu'] ?? 0) as num).toDouble();
    final ramTotal = (d['ramTotal'] ?? 0) as num;
    final ramUsed = (d['ramUsed'] ?? 0) as num;
    final ramPct = (ramTotal > 0) ? (ramUsed / ramTotal).clamp(0.0, 1.0) : 0.0;
    final seatStr = d['seatRow'] != null ? 'Row ${d['seatRow']}, Seat ${d['seatCol']}' : 'not set';
    final leftFacts = <(String, String)>[
      ('Hostname', '${d['hostname'] ?? '-'}'),
      ('IP address', '${d['ip'] ?? '-'}'),
      ('OS', '${d['os'] ?? '-'}'),
      ('Agent', '${d['platform'] ?? '-'} · ${d['agentVersion'] ?? '-'}'),
      ('Lab / seat', '${d['lab'] ?? '-'} · $seatStr'),
      ('Device ID', '#${d['id']}'),
    ];
    final rightFacts = <(String, String)>[
      ('Foreground', '${d['foregroundApp'] ?? '-'}'),
      ('Window', '${d['foregroundTitle'] ?? '-'}'),
      ('Uptime', fmtUptime(d['uptime'])),
      ('Last seen', fmtTime(d['lastSeen'])),
    ];
    final tamperOn = d['tamperProtected'] == true;

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (d['alert'] != null)
        Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: context.pal.danger.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(Radii.md),
            border: Border.all(color: context.pal.danger.withValues(alpha: 0.4)),
          ),
          child: Row(children: [
            Icon(Icons.warning_amber_rounded, size: 18, color: context.pal.danger),
            const SizedBox(width: 8),
            Expanded(child: Text('${d['alert']}', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13))),
          ]),
        ),
      AppCard(
        padding: const EdgeInsets.all(14),
        child: LayoutBuilder(builder: (context, box) {
          final twoCol = box.maxWidth >= 520;
          final cpuBar = _metricTile(context, 'CPU', cpuNum / 100, '${cpuNum.toStringAsFixed(0)}%');
          final ramBar = _metricTile(context, 'RAM', ramPct, '${fmtBytes(d['ramUsed'])} / ${fmtBytes(d['ramTotal'])}');

          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (online) ...[
              if (twoCol)
                Row(children: [Expanded(child: cpuBar), const SizedBox(width: 14), Expanded(child: ramBar)])
              else ...[
                cpuBar,
                const SizedBox(height: 8),
                ramBar,
              ],
              Padding(padding: const EdgeInsets.symmetric(vertical: 12), child: Divider(height: 1, color: context.line)),
            ],
            if (twoCol)
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: _factColumn(context, leftFacts)),
                const SizedBox(width: 20),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    _factColumn(context, rightFacts),
                    _tamperRow(context, tamperOn),
                  ]),
                ),
              ])
            else ...[
              _factColumn(context, [...leftFacts, ...rightFacts]),
              _tamperRow(context, tamperOn),
            ],
          ]);
        }),
      ),
    ]);
  }

  Widget _metricTile(BuildContext context, String label, double v, String text) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: context.cs.surfaceContainer,
          borderRadius: BorderRadius.circular(Radii.md),
          border: Border.all(color: context.line),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Text(label, style: context.tt.labelSmall?.copyWith(color: context.cs.onSurfaceVariant, fontWeight: FontWeight.w700)),
            Text(text, style: context.tt.labelMedium?.copyWith(fontWeight: FontWeight.w600)),
          ]),
          const SizedBox(height: 6),
          MiniBar(v, height: 6),
        ]),
      );

  Widget _factColumn(BuildContext context, List<(String, String)> items) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final item in items)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3.5),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(
                  width: 82,
                  child: Text(item.$1, style: context.tt.bodySmall?.copyWith(color: context.cs.onSurfaceVariant)),
                ),
                Expanded(
                  child: SelectableText(
                    item.$2,
                    maxLines: 1,
                    style: context.tt.bodySmall?.copyWith(color: context.cs.onSurface, fontWeight: FontWeight.w500),
                  ),
                ),
              ]),
            ),
        ],
      );

  Widget _tamperRow(BuildContext context, bool tamperOn) => Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Row(children: [
          SizedBox(
            width: 82,
            child: Text('Tamper lock', style: context.tt.bodySmall?.copyWith(color: context.cs.onSurfaceVariant)),
          ),
          AppBadge(
            tamperOn ? 'Protected' : 'Off',
            tone: tamperOn ? BadgeTone.success : BadgeTone.neutral,
            icon: tamperOn ? Icons.verified_user_outlined : Icons.lock_open_outlined,
          ),
        ]),
      );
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
  String _q = '';
  String _sort = 'mem';

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    if (widget.online) _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final r = await guard(context, () => Api.I.command(widget.deviceId, 'list_processes', {'limit': 150}));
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
    final filtered = (_procs ?? const [])
        .where((p) => _q.isEmpty || '${p['name']} ${p['pid']} ${p['user'] ?? ''}'.toLowerCase().contains(_q))
        .toList();
    filtered.sort((a, b) {
      switch (_sort) {
        case 'name':
          return '${a['name']}'.toLowerCase().compareTo('${b['name']}'.toLowerCase());
        case 'pid':
          return ((a['pid'] ?? 0) as num).compareTo((b['pid'] ?? 0) as num);
        default:
          return ((b['memoryMb'] ?? 0) as num).compareTo((a['memoryMb'] ?? 0) as num);
      }
    });

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
        child: AppCard(
          padding: const EdgeInsets.all(12),
          child: Wrap(spacing: 10, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            AppButton(
              _procs == null ? 'Load processes' : 'Refresh',
              icon: Icons.refresh_rounded,
              variant: BtnVariant.secondary,
              compact: true,
              busy: _loading,
              onPressed: widget.online && !_loading ? _load : null,
            ),
            SizedBox(
              width: 220,
              child: TextField(
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search_rounded, size: 18),
                  hintText: 'Filter by name, PID or user',
                  isDense: true,
                ),
                onChanged: (v) => setState(() => _q = v.trim().toLowerCase()),
              ),
            ),
            DropdownButton<String>(
              value: _sort,
              underline: const SizedBox.shrink(),
              items: const [
                DropdownMenuItem(value: 'mem', child: Text('Sort: memory')),
                DropdownMenuItem(value: 'name', child: Text('Sort: name')),
                DropdownMenuItem(value: 'pid', child: Text('Sort: PID')),
              ],
              onChanged: (v) => setState(() => _sort = v ?? 'mem'),
            ),
            if (_procs != null) AppBadge('${filtered.length} of ${_procs!.length}'),
          ]),
        ),
      ),
      Expanded(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Container(
            decoration: BoxDecoration(
              color: context.cs.surface,
              borderRadius: BorderRadius.circular(Radii.lg),
              border: Border.all(color: context.line),
            ),
            clipBehavior: Clip.antiAlias,
            child: _procs == null
                ? (_loading
                    ? const Center(child: CircularProgressIndicator())
                    : EmptyState(
                        Icons.memory_rounded,
                        widget.online ? 'Tap Load processes to inspect running tasks.' : 'Device is offline.',
                      ))
                : filtered.isEmpty
                    ? const EmptyState(Icons.search_off_rounded, 'No process matches this filter.')
                    : ListView.separated(
                        padding: EdgeInsets.zero,
                        itemCount: filtered.length,
                        separatorBuilder: (_, _) => Divider(height: 1, color: context.line),
                        itemBuilder: (_, i) {
                          final p = filtered[i];
                          final mem = (p['memoryMb'] as num?)?.toInt() ?? 0;
                          final user = '${p['user'] ?? ''}'.trim();
                          return ListTile(
                            dense: true,
                            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
                            leading: const IconTile(Icons.memory_rounded, size: 32),
                            title: Text('${p['name']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: context.tt.titleSmall),
                            subtitle: Text(
                              'PID ${p['pid']}${user.isNotEmpty ? ' · $user' : ''}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: context.tt.bodySmall,
                            ),
                            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                              AppBadge('$mem MB', tone: mem >= 500 ? BadgeTone.warning : BadgeTone.neutral),
                              if (Api.I.isOperator) ...[
                                const SizedBox(width: 4),
                                IconButton(
                                  icon: Icon(Icons.close_rounded, color: context.pal.danger, size: 20),
                                  tooltip: 'End process',
                                  onPressed: widget.online ? () => _kill(p) : null,
                                ),
                              ],
                            ]),
                          );
                        },
                      ),
          ),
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

class _HistoryTabState extends State<_HistoryTab> with AutomaticKeepAliveClientMixin {
  late Future<dynamic> _f = Api.I.get('/api/devices/${widget.deviceId}/commands');
  String _filter = 'ALL';

  @override
  bool get wantKeepAlive => true;

  Future<void> _reload() async {
    final next = Api.I.get('/api/devices/${widget.deviceId}/commands');
    setState(() => _f = next);
    await next;
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return FutureBuilder(
      future: _f,
      builder: (_, s) {
        final raw = s.data is List ? (s.data as List) : const [];
        final filtered = _filter == 'ALL'
            ? raw
            : raw.where((c) => '${c['status']}'.toUpperCase() == _filter).toList();

        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
            child: AppCard(
              padding: const EdgeInsets.all(12),
              child: Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                AppButton('Refresh', icon: Icons.refresh_rounded, variant: BtnVariant.secondary, compact: true, onPressed: _reload),
                for (final f in [('ALL', 'All'), ('OK', 'OK'), ('FAILED', 'Failed')])
                  ChoiceChip(
                    label: Text(f.$2),
                    selected: _filter == f.$1,
                    onSelected: (_) => setState(() => _filter = f.$1),
                  ),
                if (s.hasData) AppBadge('${filtered.length} of ${raw.length}'),
              ]),
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
              child: Container(
                decoration: BoxDecoration(
                  color: context.cs.surface,
                  borderRadius: BorderRadius.circular(Radii.lg),
                  border: Border.all(color: context.line),
                ),
                clipBehavior: Clip.antiAlias,
                child: s.hasError
                    ? EmptyState(Icons.error_outline, '${s.error}')
                    : !s.hasData
                        ? const Center(child: CircularProgressIndicator())
                        : raw.isEmpty
                            ? const EmptyState(Icons.history_rounded, 'No commands sent yet.')
                            : filtered.isEmpty
                                ? const EmptyState(Icons.filter_list_off_rounded, 'No commands match this status.')
                                : RefreshIndicator(
                                    onRefresh: _reload,
                                    child: ListView.separated(
                                      padding: EdgeInsets.zero,
                                      itemCount: filtered.length,
                                      separatorBuilder: (_, _) => Divider(height: 1, color: context.line),
                                      itemBuilder: (_, i) {
                                        final c = filtered[i];
                                        final out = (c['output'] ?? '').toString();
                                        final args = (c['argsJson'] ?? '').toString();
                                        final hasArgs = args.isNotEmpty && args != '{}';
                                        return ExpansionTile(
                                          shape: const Border(),
                                          collapsedShape: const Border(),
                                          tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
                                          leading: StatusChip(c['status']),
                                          title: Row(children: [
                                            Text('${c['action']}', style: context.tt.titleSmall),
                                            if (hasArgs) ...[
                                              const SizedBox(width: 8),
                                              Expanded(
                                                child: Text(
                                                  args,
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: context.mono(size: 11.5).copyWith(color: context.cs.onSurfaceVariant),
                                                ),
                                              ),
                                            ],
                                          ]),
                                          subtitle: Text('${c['requestedBy']} · ${fmtTime(c['createdAt'])}', style: context.tt.bodySmall),
                                          children: [
                                            if (out.isNotEmpty)
                                              Container(
                                                width: double.infinity,
                                                margin: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                                                padding: const EdgeInsets.all(10),
                                                decoration: BoxDecoration(
                                                  color: context.cs.surfaceContainer,
                                                  borderRadius: BorderRadius.circular(Radii.md),
                                                  border: Border.all(color: context.line),
                                                ),
                                                child: SelectableText(
                                                  out.length > 4000 ? '${out.substring(0, 4000)}…' : out,
                                                  style: context.mono(size: 12),
                                                ),
                                              ),
                                          ],
                                        );
                                      },
                                    ),
                                  ),
              ),
            ),
          ),
        ]);
      },
    );
  }
}
