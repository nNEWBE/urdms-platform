import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/api.dart';
import '../../core/share/file_io.dart';
import '../../core/share/share_service.dart';
import '../../core/share/transfer.dart';
import '../kit.dart';
import '../theme.dart';
import '../widgets.dart';
import 'share_activity.dart';

/// Student file sharing: send, receive, activity, server inbox, and (staff) administration.
class ShareHubPage extends StatefulWidget {
  const ShareHubPage({super.key});

  @override
  State<ShareHubPage> createState() => _ShareHubPageState();
}

class _ShareHubPageState extends State<ShareHubPage> {
  final _svc = ShareService.I;
  int _tab = 0;
  final List<SrcFile> _picked = [];
  StreamSubscription? _shared;

  @override
  void initState() {
    super.initState();
    _svc.addListener(_r);
    _svc.attach();
    _svc.refreshConfig();
    _svc.refreshInbox();
    // Files shared into URDMS from another Android app land here.
    _shared = sharedIntoApp.listen((files) {
      if (!mounted) return;
      setState(() {
        _picked.addAll(files);
        _tab = 0;
      });
      toast(context, '${files.length} file${files.length == 1 ? '' : 's'} ready to send');
    });
  }

  void _r() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _svc.removeListener(_r);
    _shared?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final active = _svc.transfers.where((t) => t.running).length;
    final tabs = ['Send', 'Receive', active > 0 ? 'Activity ($active)' : 'Activity', _svc.relayInbox.isEmpty ? 'Inbox' : 'Inbox (${_svc.relayInbox.length})', if (Api.I.isStaff) 'Admin'];
    if (_tab >= tabs.length) _tab = 0;
    final body = switch (_tab) {
      0 => _SendTab(picked: _picked, onChanged: () => setState(() {})),
      1 => const _ReceiveTab(),
      2 => const ActivityTab(),
      3 => const InboxTab(),
      _ => const ShareAdminTab(),
    };
    return ListView(
      padding: EdgeInsets.all(MediaQuery.sizeOf(context).width < 700 ? 16 : 28),
      children: [
        PageHeader('Share', subtitle: 'Send files straight to classmates. Fast, private, no cables.', actions: [
          _StatusPill(_svc),
        ]),
        if (!_svc.enabled) _Banner(Icons.block_rounded, 'File sharing is switched off by the administrator.', context.pal.danger),
        SingleChildScrollView(scrollDirection: Axis.horizontal, child: AppTabs(labels: tabs, index: _tab, onChanged: (i) => setState(() => _tab = i))),
        const SizedBox(height: 18),
        ConstrainedBox(constraints: const BoxConstraints(maxWidth: 980), child: body),
      ],
    );
  }
}

class _StatusPill extends StatelessWidget {
  final ShareService s;
  const _StatusPill(this.s);
  @override
  Widget build(BuildContext context) {
    final online = s.status == 'online';
    return AppBadge(online ? 'Ready · ${s.peers.length} online' : (s.status == 'connecting' ? 'Connecting…' : 'Offline'),
        tone: online ? BadgeTone.success : BadgeTone.warning, dot: true);
  }
}

class _Banner extends StatelessWidget {
  final IconData icon;
  final String text;
  final Color color;
  const _Banner(this.icon, this.text, this.color);
  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(bottom: 14),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(Radii.md), border: Border.all(color: color.withValues(alpha: 0.4))),
        child: Row(children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: context.tt.bodyMedium)),
        ]),
      );
}

// ========================================================================= send

class _SendTab extends StatefulWidget {
  final List<SrcFile> picked;
  final VoidCallback onChanged;
  const _SendTab({required this.picked, required this.onChanged});
  @override
  State<_SendTab> createState() => _SendTabState();
}

class _SendTabState extends State<_SendTab> {
  final _svc = ShareService.I;
  final _search = TextEditingController();
  final _code = TextEditingController();
  final _offline = TextEditingController();
  bool _busy = false;
  int _linkHours = 24;
  StreamSubscription? _ev;

  @override
  void initState() {
    super.initState();
    _ev = _svc.events.listen((e) {
      if (!mounted) return;
      if (e['type'] == 'key_ok' && _svc.keyPeer != null) {
        _sendTo(_svc.keyPeer!);
      } else if (e['type'] == 'key_error') {
        toast(context, _svc.keyError ?? 'Wrong key', error: true);
      }
    });
  }

  @override
  void dispose() {
    _ev?.cancel();
    _search.dispose();
    _code.dispose();
    _offline.dispose();
    super.dispose();
  }

  int get _total => widget.picked.fold(0, (a, f) => a + f.size);

  Future<void> _pick() async {
    final f = await pickFiles();
    if (f.isEmpty) return;
    setState(() => widget.picked.addAll(f));
    widget.onChanged();
  }

  Future<void> _pickFolder() async {
    setState(() => _busy = true);
    try {
      final z = await pickFolderZipped();
      if (z != null) {
        widget.picked.add(z);
        widget.onChanged();
      }
    } catch (e) {
      if (mounted) toast(context, 'Could not zip that folder: $e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  bool _need() {
    if (widget.picked.isEmpty) {
      toast(context, 'Choose the files to send first', error: true);
      return false;
    }
    if (!_svc.enabled) {
      toast(context, 'File sharing is switched off', error: true);
      return false;
    }
    return true;
  }

  void _sendTo(Peer p) {
    if (!_need()) return;
    _svc.sendDirect(p, List.of(widget.picked));
    widget.picked.clear();
    widget.onChanged();
    toast(context, 'Waiting for ${p.user} to accept. See the Activity tab.');
  }

  Future<void> _viaServer() async {
    final who = _offline.text.trim();
    if (who.isEmpty || !_need()) return;
    final files = List<SrcFile>.of(widget.picked);
    widget.picked.clear();
    widget.onChanged();
    toast(context, 'Uploading for $who. See the Activity tab.');
    _svc.sendViaServer(who, files);
  }

  Future<void> _link() async {
    if (!_need()) return;
    final files = List<SrcFile>.of(widget.picked);
    widget.picked.clear();
    widget.onChanged();
    var url = '';
    for (final f in files) {
      final u = await _svc.makeLink(f, _linkHours);
      if (u != null) url = u;
    }
    if (url.isNotEmpty && mounted) _showLink(url, files.length);
  }

  void _showLink(String url, int n) {
    showAppDialog<void>(context,
        title: 'Link ready',
        description: n > 1 ? 'One link per file is in the Activity tab. This is the last one.' : 'Anyone with this link can download it from any browser until it expires.',
        body: Builder(builder: (c) => Column(children: [
              Center(child: Container(padding: const EdgeInsets.all(10), color: Colors.white, child: QrImageView(data: url, size: 170))),
              const SizedBox(height: 12),
              SelectableText(url, style: c.mono(size: 12)),
            ])),
        actions: [
          Builder(builder: (c) => AppButton('Copy link', icon: Icons.copy_rounded, onPressed: () {
                Clipboard.setData(ClipboardData(text: url));
                toast(c, 'Copied');
              })),
          Builder(builder: (c) => AppButton('Done', variant: BtnVariant.outline, onPressed: () => Navigator.pop(c))),
        ]);
  }

  Future<void> _scan() async {
    final raw = await Navigator.push<String>(context, MaterialPageRoute(builder: (_) => const _ScanPage()));
    if (raw == null) return;
    final parts = raw.split('|');
    if (parts.length == 3 && parts[0] == 'urdms-share') {
      _svc.joinKey(parts[2]);
    } else if (RegExp(r'^\d{6}$').hasMatch(raw)) {
      _svc.joinKey(raw);
    } else if (mounted) {
      toast(context, 'That QR code is not a URDMS key', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final q = _search.text.toLowerCase();
    final nearby = _svc.peers.where((p) => p.nearby).toList();
    final others = _svc.peers.where((p) => !p.nearby && (q.isEmpty || p.user.toLowerCase().contains(q))).toList();
    final wide = MediaQuery.sizeOf(context).width > 820;
    final pick = AppCard(
      title: '1. Choose what to send',
      description: 'Any file type, as many as you like.',
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Wrap(spacing: 8, runSpacing: 8, children: [
          AppButton('Choose files', icon: Icons.upload_file_rounded, onPressed: _pick),
          if (canPickFolder) AppButton('Choose a folder (zipped)', icon: Icons.folder_zip_outlined, variant: BtnVariant.outline, busy: _busy, onPressed: _pickFolder),
          if (isAndroidApp && widget.picked.isNotEmpty)
            AppButton('Android share sheet', icon: Icons.ios_share_rounded, variant: BtnVariant.outline, onPressed: () => shareOut([for (final f in widget.picked) if (f.path != null) f.path!])),
        ]),
        if (widget.picked.isNotEmpty) ...[
          const SizedBox(height: 14),
          RowGroup(children: [
            for (final f in widget.picked)
              AppRow(
                leading: Icon(isRisky(f.name) ? Icons.warning_amber_rounded : Icons.insert_drive_file_outlined, color: isRisky(f.name) ? context.pal.warning : null),
                title: f.name,
                subtitle: isRisky(f.name) ? '${humanSize(f.size)} · program file, the receiver is warned' : humanSize(f.size),
                trailing: IconButton(icon: const Icon(Icons.close_rounded, size: 18), onPressed: () {
                  setState(() => widget.picked.remove(f));
                  f.close();
                  widget.onChanged();
                }),
              ),
          ]),
          const SizedBox(height: 8),
          Text('${widget.picked.length} file${widget.picked.length == 1 ? '' : 's'} · ${humanSize(_total)}', style: context.tt.bodySmall),
          if (kIsWeb && _total > 1024 * 1024 * 1024)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text('Browsers keep the whole file in memory. For files over 1 GB use the Windows or Android app.', style: context.tt.bodySmall?.copyWith(color: context.pal.warning)),
            ),
        ],
      ]),
    );

    final to = AppCard(
      title: '2. Choose who gets it',
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (nearby.isNotEmpty) ...[
          Text('Nearby · same Wi-Fi or lab network', style: context.tt.labelMedium),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: [for (final p in nearby) _PeerChip(p, () => _sendTo(p))]),
          const SizedBox(height: 16),
        ],
        Text('Classmates online', style: context.tt.labelMedium),
        const SizedBox(height: 8),
        AppField('Find a classmate', controller: _search, icon: Icons.search_rounded, hint: 'Type a name', onChanged: (_) => setState(() {})),
        const SizedBox(height: 10),
        if (others.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(_svc.peers.isEmpty ? 'Nobody else is online yet. Use a key or a link, or send through the server.' : 'No one matches.', style: context.tt.bodySmall),
          )
        else
          Wrap(spacing: 8, runSpacing: 8, children: [for (final p in others.take(40)) _PeerChip(p, () => _sendTo(p))]),
        const Divider(height: 28),
        Text('Pairing key', style: context.tt.labelMedium),
        const SizedBox(height: 8),
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Expanded(child: AppField('6-digit key from the other device', controller: _code, mono: true, keyboardType: TextInputType.number, hint: '123456', onSubmitted: (v) => _svc.joinKey(v))),
          const SizedBox(width: 8),
          AppButton('Connect', onPressed: () => _svc.joinKey(_code.text)),
          if (isAndroidApp || kIsWeb) ...[
            const SizedBox(width: 8),
            AppButton('Scan QR', icon: Icons.qr_code_scanner_rounded, variant: BtnVariant.outline, onPressed: _scan),
          ],
        ]),
        const Divider(height: 28),
        Text('Someone who is offline, or on another network', style: context.tt.labelMedium),
        const SizedBox(height: 8),
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Expanded(child: AppField('Classmate username', controller: _offline, hint: 'username', helper: 'Uploads to the server. They download it when they sign in; it is deleted after it expires.')),
          const SizedBox(width: 8),
          Padding(padding: const EdgeInsets.only(bottom: 22), child: AppButton('Send via server', icon: Icons.cloud_upload_outlined, variant: BtnVariant.outline, onPressed: _viaServer)),
        ]),
        const Divider(height: 28),
        Text('Share link for anyone', style: context.tt.labelMedium),
        const SizedBox(height: 8),
        Row(children: [
          DropdownButton<int>(
            value: _linkHours,
            underline: const SizedBox(),
            items: const [
              DropdownMenuItem(value: 1, child: Text('Expires in 1 hour')),
              DropdownMenuItem(value: 24, child: Text('Expires in 1 day')),
              DropdownMenuItem(value: 168, child: Text('Expires in 7 days')),
            ],
            onChanged: (v) => setState(() => _linkHours = v ?? 24),
          ),
          const SizedBox(width: 12),
          AppButton('Create link', icon: Icons.link_rounded, variant: BtnVariant.outline, onPressed: _link),
        ]),
      ]),
    );
    return wide ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Expanded(child: pick), const SizedBox(width: 16), Expanded(child: to)]) : Column(children: [pick, const SizedBox(height: 14), to]);
  }
}


class _PeerChip extends StatelessWidget {
  final Peer p;
  final VoidCallback onTap;
  const _PeerChip(this.p, this.onTap);
  @override
  Widget build(BuildContext context) => ActionChip(
        avatar: CircleAvatar(
          backgroundColor: p.nearby ? context.pal.accent : context.cs.surfaceContainerHigh,
          child: Text(p.user.isEmpty ? '?' : p.user[0].toUpperCase(), style: TextStyle(fontSize: 12, color: p.nearby ? Colors.white : context.cs.onSurface)),
        ),
        label: Text('${p.user}${p.isStaff ? ' (teacher)' : ''} · ${p.device}'),
        onPressed: onTap,
      );
}

class _ScanPage extends StatefulWidget {
  const _ScanPage();
  @override
  State<_ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends State<_ScanPage> {
  bool _got = false;
  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Scan a URDMS QR code')),
        body: Stack(children: [
          MobileScanner(onDetect: (cap) {
            if (_got) return;
            final v = cap.barcodes.map((b) => b.rawValue).whereType<String>().firstOrNull;
            if (v != null) {
              _got = true;
              Navigator.pop(context, v);
            }
          }),
          Center(child: Container(width: 240, height: 240, decoration: BoxDecoration(border: Border.all(color: Colors.white, width: 3), borderRadius: BorderRadius.circular(18)))),
          const Align(alignment: Alignment.bottomCenter, child: Padding(padding: EdgeInsets.all(28), child: Text('Point at the QR code on the other device', style: TextStyle(color: Colors.white)))),
        ]),
      );
}

// ========================================================================= receive

class _ReceiveTab extends StatefulWidget {
  const _ReceiveTab();
  @override
  State<_ReceiveTab> createState() => _ReceiveTabState();
}

class _ReceiveTabState extends State<_ReceiveTab> {
  final _svc = ShareService.I;
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _svc.addListener(_r);
    if (_svc.myKey == null || (_svc.myKeyExpires?.isBefore(DateTime.now()) ?? true)) _svc.createKey();
    _t = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (_svc.myKeyExpires != null && _svc.myKeyExpires!.isBefore(DateTime.now()) && _svc.status == 'online') _svc.createKey();
      setState(() {});
    });
  }

  void _r() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _svc.removeListener(_r);
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final key = _svc.myKey;
    final left = _svc.myKeyExpires?.difference(DateTime.now()).inSeconds ?? 0;
    final payload = 'urdms-share|${Api.I.baseUrl}|${key ?? ''}';
    final wide = MediaQuery.sizeOf(context).width > 820;
    final code = AppCard(
      title: 'Receive from a friend',
      description: 'Show this to the sender. They scan the QR code or type the key.',
      child: Column(children: [
        if (key == null)
          const Padding(padding: EdgeInsets.all(30), child: CircularProgressIndicator())
        else ...[
          Container(padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(Radii.lg)), child: QrImageView(data: payload, size: 190)),
          const SizedBox(height: 16),
          Text('${key.substring(0, 3)} ${key.substring(3)}', style: context.mono(size: 38).copyWith(letterSpacing: 4, fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          Text(left > 0 ? 'Valid for ${left ~/ 60}:${(left % 60).toString().padLeft(2, '0')}' : 'Expired', style: context.tt.bodySmall),
        ],
        const SizedBox(height: 14),
        Wrap(spacing: 8, children: [
          AppButton('New key', icon: Icons.refresh_rounded, variant: BtnVariant.outline, compact: true, onPressed: _svc.createKey),
          if (key != null) AppButton('Copy key', icon: Icons.copy_rounded, variant: BtnVariant.outline, compact: true, onPressed: () {
                Clipboard.setData(ClipboardData(text: key));
                toast(context, 'Copied');
              }),
        ]),
        const SizedBox(height: 14),
        Text('You are visible to classmates on this server while the app is open. Every incoming file asks you first.', style: context.tt.bodySmall, textAlign: TextAlign.center),
      ]),
    );
    final info = Column(children: [
      AppCard(
        title: 'Where files are saved',
        child: Text(
          isAndroidApp
              ? 'Received files go to your Downloads folder. Tap Open in the Activity tab to view them.'
              : (kIsWeb ? 'Your browser downloads each file when it has arrived and been checked.' : 'Received files go to Downloads\\URDMS.'),
          style: context.tt.bodyMedium,
        ),
      ),
      const SizedBox(height: 14),
      AppCard(
        title: 'How the speed works',
        child: Text(
          'On the same Wi-Fi or lab network files go directly between the two devices at full network speed and never touch the server. Across the internet it still tries a direct route first, then a relay. If neither works the file is sent through the server and the receiver is told.',
          style: context.tt.bodyMedium,
        ),
      ),
      const SizedBox(height: 14),
      AppCard(
        title: 'What about Bluetooth?',
        child: Text(
          'Web browsers cannot send files over Bluetooth, and Bluetooth is far slower than Wi-Fi anyway (about 0.1 to 0.3 MB/s). '
          '${isAndroidApp ? 'On this phone, "Android share sheet" on the Send tab hands the files to Android, where you can pick Quick Share, Nearby Share or Bluetooth.' : 'On an Android phone the app has an "Android share sheet" button that opens Quick Share, Nearby Share and Bluetooth.'} Wi-Fi is the fast path here.',
          style: context.tt.bodyMedium,
        ),
      ),
    ]);
    return wide ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Expanded(child: code), const SizedBox(width: 16), Expanded(child: info)]) : Column(children: [code, const SizedBox(height: 14), info]);
  }
}
