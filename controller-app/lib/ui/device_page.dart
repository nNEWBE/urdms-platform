import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/file_save.dart';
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
    final currentlyOn = d['tamperProtected'] == true;
    final p1 = TextEditingController();
    final p2 = TextEditingController();
    try {
      final result = await showAppDialog<String>(
        context,
        title: currentlyOn ? 'Uninstall password' : 'Set uninstall password',
        description: 'Students will need this password to uninstall URDMS, turn off device protection, or unpair ${deviceLabel(d)}.',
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
    return ListenableBuilder(
      listenable: Live.I,
      builder: (context, _) {
        final d = Live.I.devices[id];
        if (d == null) {
          return Scaffold(appBar: AppBar(), body: const EmptyState(Icons.device_unknown, 'Device not found (it may have been revoked).'));
        }
        final online = d['online'] == true;
        final wide = MediaQuery.sizeOf(context).width >= 900;
        final info = _InfoPanel(d: d);
        final actions = Wrap(spacing: 8, runSpacing: 8, children: [
          AppButton('View screen',
              icon: Icons.visibility_rounded,
              onPressed: online ? () => Navigator.push(context, MaterialPageRoute(builder: (_) => RemotePage(deviceId: id, control: false))) : null),
          if (Api.I.isOperator || Api.I.isClient)
            AppButton('Remote control',
                icon: Icons.mouse,
                variant: BtnVariant.secondary,
                onPressed: online ? () => Navigator.push(context, MaterialPageRoute(builder: (_) => RemotePage(deviceId: id, control: true))) : null),
          if (Api.I.isOperator)
            AppButton('Camera',
                icon: Icons.videocam_outlined,
                variant: BtnVariant.outline,
                onPressed: online ? () => Navigator.push(context, MaterialPageRoute(builder: (_) => RemotePage(deviceId: id, control: false, camera: true))) : null),
          if (Api.I.isOperator) ...[
            AppButton('Lock', icon: Icons.lock_outline, variant: BtnVariant.outline, onPressed: online ? () => _cmd('lock') : null),
            AppButton('Message', icon: Icons.chat_bubble_outline, variant: BtnVariant.outline, onPressed: online ? _message : null),
          ],
          if (Api.I.isAdmin) ...[
            AppButton(
                d['tamperProtected'] == true ? 'Uninstall password' : 'Set uninstall password',
                icon: d['tamperProtected'] == true ? Icons.verified_user_outlined : Icons.security_outlined,
                variant: BtnVariant.outline,
                onPressed: () => _tamperPassword(d)),
            AppButton('Restart',
                icon: Icons.restart_alt_rounded,
                variant: BtnVariant.outline,
                onPressed: online ? () => _cmd('restart', args: {'delaySeconds': 30}, confirmText: 'Restart ${deviceLabel(d)}? Unsaved work will be lost.', danger: true) : null),
            AppButton('Shut down',
                icon: Icons.power_settings_new_rounded,
                variant: BtnVariant.destructive,
                onPressed: online ? () => _cmd('shutdown', args: {'delaySeconds': 30}, confirmText: 'Shut down ${deviceLabel(d)} in 30 seconds?', danger: true) : null),
          ],
          if (Api.I.isOperator)
            AppButton('Cancel shutdown', icon: Icons.cancel_schedule_send, variant: BtnVariant.ghost, onPressed: online ? () => _cmd('cancel_shutdown') : null),
        ]);

        // Files, apps, processes and command history are operator tools; viewers and clients get the live view only.
        final tabs = Api.I.isOperator ? const ['Files', 'Installed apps', 'Processes', 'Commands'] : const <String>[];
        return DefaultTabController(
          key: ValueKey(tabs.length),
          length: tabs.isEmpty ? 1 : tabs.length,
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
                          SizedBox(width: 420, child: _Thumb(id: id, online: online)),
                          const SizedBox(width: 16),
                          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [info, const SizedBox(height: 12), actions])),
                        ])
                      : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          _Thumb(id: id, online: online), const SizedBox(height: 12), info, const SizedBox(height: 12), actions,
                        ])),
                ),
              ),
              if (tabs.isNotEmpty)
                SliverToBoxAdapter(
                  child: TabBar(isScrollable: true, tabAlignment: TabAlignment.start, tabs: [for (final t in tabs) Tab(text: t)]),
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
  const _Thumb({required this.id, required this.online});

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
                ? ThumbBuilder(
                    id: id,
                    builder: (_, img, _) => AnimatedSwitcher(
                      duration: kMed,
                      child: img == null
                          ? const Skeleton(key: ValueKey('sk'), radius: BorderRadius.zero, onDark: true)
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
    final rows = <List<String>>[
      ['Hostname', '${d['hostname'] ?? '-'}'],
      ['IP address', '${d['ip'] ?? '-'}'],
      ['Operating system', '${d['os'] ?? '-'}'],
      ['Platform / agent', '${d['platform'] ?? '-'} / ${d['agentVersion'] ?? '-'}'],
      ['Lab / seat', '${d['lab'] ?? '-'} / ${d['seatRow'] != null ? 'Row ${d['seatRow']}, Seat ${d['seatCol']}' : 'not set'}'],
      ['Foreground app', '${d['foregroundApp'] ?? '-'}'],
      ['Window title', '${d['foregroundTitle'] ?? '-'}'],
      ['Uptime', fmtUptime(d['uptime'])],
      ['Last seen', fmtTime(d['lastSeen'])],
      ['Tamper protection', d['tamperProtected'] == true ? 'On (uninstall password set)' : 'Off'],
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
              _bar(context, 'CPU', ((d['cpu'] ?? 0) as num).toDouble() / 100, '${((d['cpu'] ?? 0) as num).toStringAsFixed(0)}%'),
              _bar(context, 'RAM', (ramPct as num).toDouble(), '${fmtBytes(d['ramUsed'])} / ${fmtBytes(d['ramTotal'])}'),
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

// ------------------------------------------------------------------ files

class _FilesTab extends StatefulWidget {
  final int deviceId;
  final bool online;
  const _FilesTab({required this.deviceId, required this.online});

  @override
  State<_FilesTab> createState() => _FilesTabState();
}

class _FilesTabState extends State<_FilesTab> with AutomaticKeepAliveClientMixin {
  String _path = '';
  String? _parent;
  bool _loading = false;
  bool _busy = false;
  bool _truncated = false;
  String? _error;
  List<Map<String, dynamic>>? _entries;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    if (widget.online) _load('');
  }

  Future<void> _load(String path) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final r = await guard(context, () => Api.I.command(widget.deviceId, 'list_files', {'path': path}, 30));
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (r == null) return;
      if (r['status'] != 'OK') {
        _error = '${r['output'] ?? 'Failed to list files'}';
        return;
      }
      final data = jsonDecode(r['output'] ?? '{}') as Map<String, dynamic>;
      _path = (data['path'] ?? '').toString();
      _parent = data['parent']?.toString();
      _truncated = data['truncated'] == true;
      _entries = (data['entries'] as List? ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    });
  }

  Future<void> _upload() async {
    if (_path.isEmpty) {
      toast(context, 'Open a folder first before uploading', error: true);
      return;
    }
    final picked = await FilePicker.pickFile(dialogTitle: 'Select file to upload');
    if (picked == null || !mounted) return;
    final len = await picked.length();
    if (len != null && len > 100 * 1024 * 1024) {
      if (mounted) toast(context, 'File exceeds 100 MB upload limit', error: true);
      return;
    }
    setState(() => _busy = true);
    try {
      final bytes = await picked.readAsBytes();
      if (!mounted) return;
      if (bytes.length > 100 * 1024 * 1024) {
        toast(context, 'File exceeds 100 MB upload limit', error: true);
        return;
      }
      toast(context, 'Uploading ${picked.name}...');
      final r = await guard(
        context,
        () => Api.I.upload('/api/devices/${widget.deviceId}/files/upload', picked.name, bytes, {'dir': _path}),
      );
      if (r != null && mounted) {
        final ok = r['status'] == 'OK';
        toast(context, ok ? 'Uploaded ${picked.name} to $_path' : '${r['output'] ?? 'Upload failed'}', error: !ok);
        if (ok) _load(_path);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _mkdir() async {
    if (_path.isEmpty) {
      toast(context, 'Open a folder first before creating a subfolder', error: true);
      return;
    }
    final name = await prompt(context, 'Create folder', label: 'Folder name');
    if (name == null || name.trim().isEmpty || !mounted) return;
    final clean = name.trim();
    if (clean.contains('/') || clean.contains('\\') || clean == '..' || clean == '.') {
      toast(context, 'Invalid folder name', error: true);
      return;
    }
    final sep = _path.contains('\\') ? '\\' : '/';
    final target = _path.endsWith(sep) ? '$_path$clean' : '$_path$sep$clean';
    final r = await guard(context, () => Api.I.command(widget.deviceId, 'mkdir', {'path': target}));
    if (r != null && mounted) {
      final ok = r['status'] == 'OK';
      toast(context, ok ? 'Created folder $clean' : '${r['output'] ?? 'Failed'}', error: !ok);
      if (ok) _load(_path);
    }
  }

  Future<void> _download(Map<String, dynamic> entry) async {
    final path = entry['path']?.toString() ?? '';
    final name = entry['name']?.toString() ?? 'download.bin';
    if (path.isEmpty) return;
    setState(() => _busy = true);
    try {
      toast(context, 'Fetching $name from device...');
      final transfer = await guard(context, () => Api.I.post('/api/devices/${widget.deviceId}/files/download', {'path': path}));
      if (transfer == null || !mounted) return;
      final tid = transfer['transferId']?.toString() ?? '';
      final dlName = transfer['name']?.toString() ?? name;
      final bytes = await guard(context, () => Api.I.downloadBytes('/api/files/transfers/$tid'));
      if (bytes == null || !mounted) return;
      final saved = await saveDownloadedFile(dlName, bytes);
      if (!mounted) return;
      if (saved != null) {
        toast(context, 'Saved $dlName');
      } else {
        toast(context, 'Download cancelled');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete(Map<String, dynamic> entry) async {
    final name = entry['name']?.toString() ?? '';
    final path = entry['path']?.toString() ?? '';
    final isDir = entry['isDir'] == true;
    final ok = await confirm(
      context,
      'Delete ${isDir ? 'folder' : 'file'}',
      'Permanently delete "$name" from this device?${isDir ? ' All files inside will be removed.' : ''}',
      danger: true,
      ok: 'Delete',
    );
    if (!ok || !mounted) return;
    final r = await guard(context, () => Api.I.command(widget.deviceId, 'delete_file', {'path': path}));
    if (r != null && mounted) {
      final success = r['status'] == 'OK';
      toast(context, success ? 'Deleted $name' : '${r['output'] ?? 'Delete failed'}', error: !success);
      if (success) _load(_path);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final canOp = Api.I.isOperator;
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
        child: Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          FilledButton.tonalIcon(
            onPressed: widget.online && !_loading && !_busy ? () => _load('') : null,
            icon: const Icon(Icons.home_outlined, size: 18),
            label: const Text('Roots'),
          ),
          OutlinedButton.icon(
            onPressed: widget.online && !_loading && !_busy && _parent != null ? () => _load(_parent!) : null,
            icon: const Icon(Icons.arrow_upward_rounded, size: 18),
            label: const Text('Up'),
          ),
          OutlinedButton.icon(
            onPressed: widget.online && !_loading && !_busy ? () => _load(_path) : null,
            icon: _loading
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh, size: 18),
            label: const Text('Refresh'),
          ),
          if (canOp)
            FilledButton.icon(
              onPressed: widget.online && !_busy && _path.isNotEmpty ? _upload : null,
              icon: _busy
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.upload_file_rounded, size: 18),
              label: const Text('Upload file'),
            ),
          if (canOp)
            OutlinedButton.icon(
              onPressed: widget.online && !_busy && _path.isNotEmpty ? _mkdir : null,
              icon: const Icon(Icons.create_new_folder_outlined, size: 18),
              label: const Text('New folder'),
            ),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
        child: Row(children: [
          Icon(Icons.folder_open_rounded, size: 16, color: context.cs.onSurfaceVariant),
          const SizedBox(width: 6),
          Expanded(
            child: SelectableText(
              _path.isEmpty ? 'Roots / Quick folders' : _path,
              style: context.mono(size: 12),
            ),
          ),
          if (_truncated)
            Text('Showing first 500', style: TextStyle(fontSize: 11, color: context.cs.onSurfaceVariant)),
        ]),
      ),
      Expanded(
        child: _error != null
            ? EmptyState(Icons.error_outline, _error!)
            : _entries == null
                ? EmptyState(Icons.folder_outlined, widget.online ? 'Tap Roots or Refresh to browse device files.' : 'Device is offline.')
                : _entries!.isEmpty
                    ? const EmptyState(Icons.folder_open_outlined, 'This folder is empty.')
                    : ListView.builder(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                        itemCount: _entries!.length,
                        itemBuilder: (_, i) {
                          final e = _entries![i];
                          final isDir = e['isDir'] == true;
                          final size = (e['size'] as num?)?.toInt() ?? 0;
                          final mod = (e['modifiedAt'] as num?)?.toInt() ?? 0;
                          final subtitleParts = <String>[
                            if (!isDir) fmtBytes(size),
                            if (mod > 0) fmtTime(DateTime.fromMillisecondsSinceEpoch(mod).toIso8601String()),
                          ];
                          return Card(
                            margin: const EdgeInsets.only(bottom: 6),
                            child: ListTile(
                              dense: true,
                              leading: Icon(
                                isDir ? Icons.folder_rounded : Icons.insert_drive_file_outlined,
                                color: isDir ? context.pal.warning : context.cs.onSurfaceVariant,
                              ),
                              title: Text('${e['name']}', maxLines: 1, overflow: TextOverflow.ellipsis),
                              subtitle: subtitleParts.isEmpty ? null : Text(subtitleParts.join(' · ')),
                              onTap: isDir && widget.online && !_busy ? () => _load('${e['path']}') : null,
                              trailing: canOp
                                  ? Row(mainAxisSize: MainAxisSize.min, children: [
                                      if (!isDir)
                                        IconButton(
                                          tooltip: 'Download',
                                          icon: const Icon(Icons.download_rounded),
                                          onPressed: widget.online && !_busy ? () => _download(e) : null,
                                        ),
                                      if (_path.isNotEmpty)
                                        IconButton(
                                          tooltip: 'Delete',
                                          icon: Icon(Icons.delete_outline_rounded, color: context.pal.danger),
                                          onPressed: widget.online && !_busy ? () => _delete(e) : null,
                                        ),
                                    ])
                                  : null,
                            ),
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
  bool _selecting = false;
  final Set<String> _selected = {};
  String _q = '';

  @override
  bool get wantKeepAlive => true;

  final Map<String, Uint8List> _icons = {};

  Widget _appIcon(Map a) {
    final b64 = a['icon'];
    if (b64 is String && b64.isNotEmpty) {
      final bytes = _icons.putIfAbsent('${a['appKey']}', () => base64Decode(b64));
      return ClipRRect(borderRadius: BorderRadius.circular(8), child: Image.memory(bytes, width: 36, height: 36, gaplessPlayback: true));
    }
    return const Icon(Icons.inventory_2_outlined);
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final r = await guard(context, () => Api.I.command(widget.deviceId, 'list_apps', {}, 60));
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (r != null && r['status'] == 'OK') {
        _apps = jsonDecode(r['output']) as List;
        _selected.removeWhere((k) => !_apps!.any((a) => a['appKey'] == k));
      } else if (r != null) {
        toast(context, 'Failed: ${r['output']}', error: true);
      }
    });
  }

  Future<void> _install() async {
    final raw = await guard(context, () => Api.I.get('/api/catalog'));
    if (raw == null || !mounted) return;
    final catalog = (raw as List).where((i) => (i['platform'] ?? 'windows').toString().toLowerCase() == 'windows').toList();
    if (catalog.isEmpty) {
      toast(context, 'No approved packages in Software Catalog yet.', error: true);
      return;
    }
    final item = await showDialog<Map>(
      context: context,
      builder: (c) => SimpleDialog(
        title: const Text('Install app from catalog'),
        children: [
          for (final i in catalog)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, i),
              child: ListTile(
                title: Text(i['name']),
                subtitle: Text('${i['wingetId'] ?? ''} · ${i['category'] ?? ''}'),
              ),
            ),
        ],
      ),
    );
    if (item == null || !mounted) return;
    final how = 'Install ${item['name']} silently via winget on this PC? This can take several minutes.';
    if (!await confirm(context, 'Install ${item['name']}', how)) return;
    if (!mounted) return;
    toast(context, 'Installing ${item['name']}... (you can leave this page)');
    final r = await guard(context, () => Api.I.command(widget.deviceId, 'install_app', {'catalogId': item['id']}, 120));
    if (r != null && mounted) {
      toast(context, r['status'] == 'SENT' ? 'Still installing — check the Commands tab later.' : '${r['status']}: ${r['output']}',
          error: r['status'] == 'FAILED');
      if (r['status'] == 'OK') _load();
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

  Future<void> _batchUninstall() async {
    if (_selected.isEmpty) return;
    final count = _selected.length;
    const note = 'Apps without quiet uninstallers may show prompts.';
    if (!await confirm(
      context,
      'Batch uninstall ($count apps)',
      'Uninstall $count selected application(s) from this PC?\n\n$note',
      danger: true,
      ok: 'Uninstall $count',
    )) {
      return;
    }
    if (!mounted) return;
    toast(context, 'Running batch uninstall for $count app(s)...');
    final r = await guard(context, () => Api.I.command(widget.deviceId, 'batch_uninstall', {'appKeys': _selected.toList()}, 120));
    if (r != null && mounted) {
      String msg = '${r['status']}: ${r['output'] ?? ''}';
      try {
        final summary = jsonDecode(r['output'] ?? '{}');
        if (summary is Map && summary.containsKey('succeeded')) {
          msg = 'Batch uninstall: ${summary['succeeded']} succeeded, ${summary['failed']} failed';
        }
      } catch (_) {}
      toast(context, msg, error: r['status'] == 'FAILED');
      setState(() {
        _selecting = false;
        _selected.clear();
      });
      _load();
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
          if (Api.I.isAdmin && _apps != null && _apps!.isNotEmpty)
            OutlinedButton.icon(
              onPressed: widget.online ? () => setState(() { _selecting = !_selecting; if (!_selecting) _selected.clear(); }) : null,
              icon: Icon(_selecting ? Icons.close : Icons.checklist_rounded),
              label: Text(_selecting ? 'Cancel select' : 'Batch delete'),
            ),
          if (_selecting && apps.isNotEmpty) ...[
            TextButton(
              onPressed: () => setState(() => _selected.addAll(apps.map((a) => a['appKey'].toString()))),
              child: const Text('Select all'),
            ),
            if (_selected.isNotEmpty)
              AppButton(
                'Uninstall (${_selected.length})',
                icon: Icons.delete_sweep_rounded,
                variant: BtnVariant.destructive,
                onPressed: widget.online ? _batchUninstall : null,
              ),
          ],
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
            ? EmptyState(Icons.apps, 'Scan the PC to list installed applications\n(from the Windows registry).')
            : ListView.builder(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                itemCount: apps.length,
                itemBuilder: (_, i) {
                  final a = apps[i];
                  final key = a['appKey'].toString();
                  final checked = _selected.contains(key);
                  return Card(margin: const EdgeInsets.only(bottom: 6), child: ListTile(
                    dense: true,
                    onTap: _selecting
                        ? () => setState(() {
                              if (checked) {
                                _selected.remove(key);
                              } else {
                                _selected.add(key);
                              }
                            })
                        : null,
                    leading: _selecting
                        ? Checkbox(
                            value: checked,
                            onChanged: (v) => setState(() {
                              if (v == true) {
                                _selected.add(key);
                              } else {
                                _selected.remove(key);
                              }
                            }),
                          )
                        : _appIcon(a),
                    title: Text('${a['name']}'),
                    subtitle: Text([a['version'], a['publisher'], a['scope']].where((e) => e != null).join(' · ')),
                    trailing: _selecting
                        ? null
                        : Row(mainAxisSize: MainAxisSize.min, children: [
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
