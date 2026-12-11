import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/api.dart';
import '../../core/share/file_io.dart';
import '../../core/share/relay.dart';
import '../../core/share/share_service.dart';
import '../../core/share/transfer.dart';
import '../kit.dart';
import '../theme.dart';
import '../widgets.dart';

class ActivityTab extends StatefulWidget {
  const ActivityTab({super.key});
  @override
  State<ActivityTab> createState() => _ActivityTabState();
}

class _ActivityTabState extends State<ActivityTab> {
  final _svc = ShareService.I;
  @override
  void initState() {
    super.initState();
    _svc.addListener(_r);
  }

  void _r() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _svc.removeListener(_r);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final list = _svc.transfers;
    if (list.isEmpty) return const Padding(padding: EdgeInsets.only(top: 40), child: EmptyState(Icons.swap_vert_rounded, 'Nothing yet. Files you send and receive show up here with live speed and time left.'));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Align(alignment: Alignment.centerRight, child: AppButton('Clear finished', variant: BtnVariant.ghost, compact: true, onPressed: _svc.clearFinished)),
      const SizedBox(height: 8),
      for (final x in list) Padding(padding: const EdgeInsets.only(bottom: 10), child: _XferCard(x)),
    ]);
  }
}

class _XferCard extends StatelessWidget {
  final Xfer x;
  const _XferCard(this.x);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: x,
      builder: (context, _) {
        final tone = switch (x.state) {
          XState.done => BadgeTone.success,
          XState.failed || XState.declined || XState.cancelled => BadgeTone.danger,
          XState.verifying => BadgeTone.info,
          _ => BadgeTone.accent,
        };
        final label = switch (x.state) {
          XState.asking => 'Waiting for answer',
          XState.connecting => 'Connecting',
          XState.active => x.outgoing ? 'Sending' : 'Receiving',
          XState.verifying => 'Verifying',
          XState.done => 'Done',
          XState.failed => 'Failed',
          XState.declined => 'Declined',
          XState.cancelled => 'Cancelled',
        };
        final pct = '${(x.fraction * 100).toStringAsFixed(0)}%';
        final line = x.state == XState.active
            ? '${humanSize(x.bytes)} of ${humanSize(x.size)} · $pct · ${humanSize(x.speed)}/s${x.eta != null ? ' · ${humanDuration(x.eta!)} left' : ''}'
            : x.state == XState.done
                ? '${humanSize(x.size)} · avg ${humanSize(x.avgSpeed)}/s · ${x.mode}'
                : '${humanSize(x.size)}${x.error != null ? ' · ${x.error}' : (x.note != null ? ' · ${x.note}' : '')}';
        return AppCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              IconTile(x.outgoing ? Icons.north_east_rounded : Icons.south_west_rounded),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(x.name, style: context.tt.titleSmall, overflow: TextOverflow.ellipsis),
                  Text('${x.outgoing ? 'To' : 'From'} ${x.peer} · ${x.mode}', style: context.tt.bodySmall),
                ]),
              ),
              AppBadge(label, tone: tone, dot: x.running),
            ]),
            if (x.running || x.state == XState.verifying) ...[
              const SizedBox(height: 12),
              ClipRRect(borderRadius: BorderRadius.circular(4), child: LinearProgressIndicator(value: x.state == XState.active || x.state == XState.verifying ? x.fraction : null, minHeight: 6)),
            ],
            const SizedBox(height: 8),
            Text(line, style: context.tt.bodySmall),
            if (x.risky && !x.outgoing && x.state == XState.done)
              Padding(padding: const EdgeInsets.only(top: 6), child: Text('This file can run programs. Only open it if you trust ${x.peer}.', style: context.tt.bodySmall?.copyWith(color: context.pal.warning))),
            const SizedBox(height: 8),
            Wrap(spacing: 8, children: [
              if (x.running) AppButton('Cancel', variant: BtnVariant.outline, compact: true, onPressed: () => ShareService.I.cancel(x)),
              if (x.location != null && x.state == XState.done)
                AppButton(isAndroidApp ? 'Open' : 'Show in folder', icon: Icons.folder_open_rounded, variant: BtnVariant.outline, compact: true, onPressed: () => openLocation(x.location!)),
              if (x.link != null) ...[
                AppButton('Copy link', icon: Icons.copy_rounded, variant: BtnVariant.outline, compact: true, onPressed: () {
                  Clipboard.setData(ClipboardData(text: x.link!));
                  toast(context, 'Link copied');
                }),
              ],
            ]),
          ]),
        );
      },
    );
  }
}

// ========================================================================= inbox

class InboxTab extends StatefulWidget {
  const InboxTab({super.key});
  @override
  State<InboxTab> createState() => _InboxTabState();
}

class _InboxTabState extends State<InboxTab> {
  final _svc = ShareService.I;
  List<dynamic> _sent = [];

  @override
  void initState() {
    super.initState();
    _svc.addListener(_r);
    _svc.refreshInbox();
    _loadSent();
  }

  Future<void> _loadSent() async {
    try {
      final r = await Api.I.get('/api/share/relay/sent');
      if (mounted) setState(() => _sent = r as List);
    } catch (_) {}
  }

  void _r() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _svc.removeListener(_r);
    super.dispose();
  }

  String _left(String? iso) {
    if (iso == null) return '';
    final d = DateTime.parse(iso).difference(DateTime.now());
    if (d.isNegative) return 'expired';
    return d.inHours >= 1 ? 'expires in ${d.inHours} h' : 'expires in ${d.inMinutes} min';
  }

  Future<void> _download(Map<String, dynamic> f) async {
    // A browser streams big files to disk itself; holding them in memory would be fragile.
    if (kIsWeb && (f['size'] as num) > 300 * 1024 * 1024) {
      final u = await RelayClient.browserTicketUrl(f['id']);
      await launchUrl(Uri.parse(u));
      return;
    }
    _svc.receiveFromInbox(f);
    toast(context, 'Downloading ${f['name']}. See the Activity tab.');
  }

  @override
  Widget build(BuildContext context) {
    final inbox = _svc.relayInbox;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const SectionTitle('Waiting for you'),
      if (inbox.isEmpty)
        const AppCard(child: Text('No files waiting. When a classmate sends you something while you are offline, it appears here.'))
      else
        RowGroup(children: [
          for (final f in inbox)
            AppRow(
              leading: Icon(f['risky'] == true ? Icons.warning_amber_rounded : Icons.insert_drive_file_outlined, color: f['risky'] == true ? context.pal.warning : null),
              title: f['name'],
              subtitle: 'From ${f['owner']} · ${humanSize(f['size'])} · ${_left(f['expiresAt'])}${f['risky'] == true ? ' · program file' : ''}',
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                AppButton('Download', icon: Icons.download_rounded, compact: true, onPressed: () => _download(Map<String, dynamic>.from(f))),
                IconButton(
                    icon: const Icon(Icons.delete_outline_rounded, size: 18),
                    onPressed: () async {
                      await guard(context, () => Api.I.delete('/api/share/relay/${f['id']}'));
                      _svc.refreshInbox();
                    }),
              ]),
            ),
        ]),
      const SizedBox(height: 22),
      SectionTitle('Files you put on the server', trailing: AppButton('Refresh', variant: BtnVariant.ghost, compact: true, onPressed: _loadSent)),
      if (_sent.isEmpty)
        const AppCard(child: Text('Nothing stored. Server copies are deleted automatically when they expire.'))
      else
        RowGroup(children: [
          for (final f in _sent)
            AppRow(
              leading: Icon(f['linkToken'] != null ? Icons.link_rounded : Icons.cloud_outlined),
              title: f['name'],
              subtitle: '${f['linkToken'] != null ? 'Public link' : 'To ${f['toUser']}'} · ${humanSize(f['size'])} · ${f['status'] == 'READY' ? _left(f['expiresAt']) : 'uploading'} · ${f['downloads']} downloads',
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                if (f['linkToken'] != null)
                  IconButton(
                      icon: const Icon(Icons.copy_rounded, size: 18),
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: '${Api.I.baseUrl}/s/${f['linkToken']}'));
                        toast(context, 'Link copied');
                      }),
                IconButton(
                    icon: const Icon(Icons.delete_outline_rounded, size: 18),
                    onPressed: () async {
                      await guard(context, () => Api.I.delete('/api/share/relay/${f['id']}'));
                      _loadSent();
                    }),
              ]),
            ),
        ]),
      const SizedBox(height: 12),
      Text('Server copies count against your quota (${humanSize(((_svc.config['quotaMb'] ?? 0) as num) * 1048576)}; used ${humanSize((_svc.config['usedBytes'] ?? 0) as num)}).', style: context.tt.bodySmall),
    ]);
  }
}

// ========================================================================= admin / teacher

class ShareAdminTab extends StatefulWidget {
  const ShareAdminTab({super.key});
  @override
  State<ShareAdminTab> createState() => _ShareAdminTabState();
}

class _ShareAdminTabState extends State<ShareAdminTab> {
  Map<String, dynamic>? _s, _stats;
  List<dynamic> _log = [], _files = [];
  final _max = TextEditingController(), _quota = TextEditingController(), _exp = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final s = Map<String, dynamic>.from(await Api.I.get('/api/share/admin/settings'));
      final st = Map<String, dynamic>.from(await Api.I.get('/api/share/admin/stats'));
      final l = await Api.I.get('/api/share/admin/log') as List;
      final f = await Api.I.get('/api/share/admin/relay') as List;
      if (!mounted) return;
      setState(() {
        _s = s;
        _stats = st;
        _log = l;
        _files = f;
        _max.text = '${s['maxFileMb']}';
        _quota.text = '${s['quotaMb']}';
        _exp.text = '${s['defaultExpiryHours']}';
      });
    } catch (e) {
      if (mounted) toast(context, '$e', error: true);
    }
  }

  Future<void> _save() async {
    final s = Map<String, dynamic>.from(_s!)
      ..['maxFileMb'] = int.tryParse(_max.text) ?? 500
      ..['quotaMb'] = int.tryParse(_quota.text) ?? 1024
      ..['defaultExpiryHours'] = int.tryParse(_exp.text) ?? 24;
    final r = await guard(context, () => Api.I.put('/api/share/admin/settings', s), success: 'Saved');
    if (r != null) {
      ShareService.I.refreshConfig();
      _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = _s;
    if (s == null) return const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator()));
    final admin = Api.I.isAdmin;
    Widget sw(String label, String key) => SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(label),
          value: s[key] == true,
          onChanged: admin ? (v) => setState(() => s[key] = v) : null,
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      AppCard(
        title: 'Sharing controls',
        description: admin ? 'Changes apply to every student straight away.' : 'Only an administrator can change these.',
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          sw('File sharing enabled', 'enabled'),
          sw('Server relay enabled (fallback when peer-to-peer fails)', 'relayEnabled'),
          sw('Share links enabled', 'linksEnabled'),
          const SizedBox(height: 8),
          Wrap(spacing: 12, runSpacing: 12, children: [
            SizedBox(width: 200, child: AppField('Max file size (MB)', controller: _max, keyboardType: TextInputType.number)),
            SizedBox(width: 200, child: AppField('Per-student quota (MB)', controller: _quota, keyboardType: TextInputType.number)),
            SizedBox(width: 200, child: AppField('Default expiry (hours)', controller: _exp, keyboardType: TextInputType.number)),
          ]),
          if (admin) ...[const SizedBox(height: 14), Align(alignment: Alignment.centerLeft, child: AppButton('Save', onPressed: _save))],
          const SizedBox(height: 10),
          Text('Server storage now: ${humanSize((_stats?['relayBytes'] ?? 0) as num)} in ${_stats?['relayFiles'] ?? 0} files · ${_stats?['online'] ?? 0} people connected. Files are deleted automatically when they expire. URDMS does not scan files for viruses; executable types are flagged to the receiver.', style: context.tt.bodySmall),
        ]),
      ),
      const SizedBox(height: 18),
      SectionTitle('Files on the server', trailing: AppButton('Refresh', variant: BtnVariant.ghost, compact: true, onPressed: _load)),
      if (_files.isEmpty)
        const AppCard(child: Text('None.'))
      else
        RowGroup(children: [
          for (final f in _files)
            AppRow(
              title: f['name'],
              subtitle: '${f['owner']} → ${f['toUser'] ?? 'link'} · ${humanSize(f['size'])} · ${f['status']}',
              trailing: Api.I.isOperator
                  ? IconButton(
                      icon: const Icon(Icons.delete_outline_rounded, size: 18),
                      onPressed: () async {
                        await guard(context, () => Api.I.delete('/api/share/admin/relay/${f['id']}'));
                        _load();
                      })
                  : null,
            ),
        ]),
      const SizedBox(height: 18),
      const SectionTitle('Recent sharing activity'),
      if (_log.isEmpty)
        const AppCard(child: Text('Nothing shared yet.'))
      else
        RowGroup(children: [
          for (final l in _log.take(100))
            AppRow(
              leading: Icon(l['risky'] == true ? Icons.warning_amber_rounded : Icons.insert_drive_file_outlined, size: 20),
              title: '${l['sender']} → ${l['receiver']}',
              subtitle: '${l['name']} · ${humanSize(l['size'])} · ${l['mode']} · ${l['at'].toString().replaceFirst('T', ' ').substring(0, 16)} UTC',
            ),
        ]),
    ]);
  }
}
