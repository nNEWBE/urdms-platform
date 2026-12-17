import 'dart:async';

import 'package:flutter/material.dart';

import '../core/agent_bridge.dart';
import '../core/api.dart';
import '../core/hotspot.dart';
import '../core/lan.dart';
import 'kit.dart';
import 'theme.dart';
import 'widgets.dart';

const deviceModeRoute = 'device-mode';

/// Opens Device mode as its own screen (from the sign-in page), replacing an already open one.
void openDeviceMode(NavigatorState nav) {
  nav.popUntil((r) => r.settings.name != deviceModeRoute);
  nav.push(MaterialPageRoute(
    settings: const RouteSettings(name: deviceModeRoute),
    builder: (_) => const DeviceModePage(standalone: true),
  ));
}

/// Lets this Windows PC be a managed device too, alongside the console, through the bundled Java agent.
/// Needs no console sign-in, so a lab PC can be enrolled from the sign-in screen.
class DeviceModePage extends StatefulWidget {
  final bool standalone;
  const DeviceModePage({super.key, this.standalone = false});

  @override
  State<DeviceModePage> createState() => _DeviceModePageState();
}

class _DeviceModePageState extends State<DeviceModePage> {
  AgentStatus _s = const AgentStatus();
  StreamSubscription<AgentStatus>? _sub;
  late final _server = TextEditingController(text: Api.I.baseUrl);
  final _code = TextEditingController();
  final _lab = TextEditingController(text: 'Lab 1');
  final _hsSsid = TextEditingController();
  final _hsPass = TextEditingController();
  bool _busy = false;
  bool _joining = false;
  bool _fwOk = true;
  List<LanServer> _found = const [];
  bool _scanning = false;

  Future<void> _scan() async {
    setState(() => _scanning = true);
    final r = await Lan.scan();
    if (!mounted) return;
    setState(() {
      _found = r;
      _scanning = false;
      if (_server.text.trim().isEmpty && r.isNotEmpty) _server.text = r.first.url;
    });
  }

  /// No code: ask the server on the LAN to enroll this PC and wait for an admin to approve it in the console.
  Future<void> _join() async {
    setState(() {
      _busy = true;
      _joining = true;
    });
    final r = await guard(context, () => AgentBridge.enroll(_server.text.trim().isEmpty ? null : _server.text.trim()),
        success: 'Approved. This PC is now a managed device.');
    if (!mounted) return;
    setState(() {
      _busy = false;
      _joining = false;
      if (r != null) _s = r;
    });
  }

  /// Connects this PC's Wi-Fi to the teacher's hotspot, then asks the server there to enroll it.
  Future<void> _joinHotspot() async {
    setState(() => _busy = true);
    final ok = await guard(context, () async {
      await Hotspot.joinWifi(_hsSsid.text, _hsPass.text);
      return true;
    }, success: 'Connected to the teacher\'s hotspot.');
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok != true) return;
    _server.text = Hotspot.serverUrl;
    await _join();
  }

  @override
  void initState() {
    super.initState();
    _scan();
    AgentBridge.firewallAllowed().then((ok) {
      if (mounted) setState(() => _fwOk = ok);
    });
    _sub = AgentBridge.status.listen((s) {
      if (!mounted) return;
      setState(() => _s = s);
      if (s.paired && _server.text.isEmpty && s.server != null) _server.text = s.server!;
    });
  }

  @override
  void dispose() {
    if (_joining) AgentBridge.cancelEnroll();
    _sub?.cancel();
    _server.dispose();
    _code.dispose();
    _lab.dispose();
    _hsSsid.dispose();
    _hsPass.dispose();
    super.dispose();
  }

  Future<void> _run(Future<AgentStatus> Function() fn, {String? success}) async {
    setState(() => _busy = true);
    final r = await guard(context, fn, success: success);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (r != null) _s = r;
    });
  }

  static const _pairedMsg = 'Paired. This PC is now a managed device.';

  Future<void> _pairWithCode() => _run(() => AgentBridge.pair(_server.text, _code.text.trim()), success: _pairedMsg);

  /// Admins: create a code on the signed-in server and pair with it in one step.
  Future<void> _pairHere() => _run(() async {
        final r = await Api.I.post('/api/pairing-codes', {'lab': _lab.text.trim().isEmpty ? 'Lab 1' : _lab.text.trim()});
        return AgentBridge.pair(Api.I.baseUrl, r['code'].toString());
      }, success: _pairedMsg);

  /// Everyone except a signed-in admin (clients, or nobody signed in) needs the admin-set password.
  bool get _strict => !Api.I.isAdmin;

  /// Prompts for the per-PC uninstall password. Admins are only asked when a password is set; clients must
  /// always have one (no password set = they cannot do it at all). Returns null if cancelled or refused.
  Future<String?> _askAdminPassword(String actionLabel) async {
    final prot = await AgentBridge.isTamperProtected();
    if (!prot) {
      if (!_strict) return '';
      if (mounted) {
        await showAppDialog<void>(
          context,
          title: 'Administrator password needed',
          description: 'No uninstall password has been set for this PC, so you cannot $actionLabel. '
              'Ask your administrator to set one on the PC\'s page in the admin panel (the PC must be online).',
          width: 420,
          body: const SizedBox.shrink(),
          actions: [Builder(builder: (c) => AppButton('OK', onPressed: () => Navigator.pop(c)))],
        );
      }
      return null;
    }
    if (!mounted) return null;
    final ctl = TextEditingController();
    try {
      return await showAppDialog<String>(
        context,
        title: 'Administrator password required',
        description: 'Enter the uninstall password set for this PC to $actionLabel.',
        width: 420,
        body: Builder(
          builder: (c) => AppField('Administrator password',
              controller: ctl, obscure: true, autofocus: true, onSubmitted: (v) => Navigator.pop(c, v)),
        ),
        actions: [
          Builder(builder: (c) => AppButton('Cancel', variant: BtnVariant.outline, onPressed: () => Navigator.pop(c))),
          Builder(builder: (c) => AppButton('Continue', onPressed: () => Navigator.pop(c, ctl.text))),
        ],
      );
    } finally {
      ctl.dispose();
    }
  }

  Future<void> _toggleRunning(bool v) async {
    if (v) {
      await _run(AgentBridge.start);
      return;
    }
    final pwd = await _askAdminPassword('stop the agent');
    if (pwd == null) return;
    await _run(() => AgentBridge.stop(password: pwd, strict: _strict), success: 'Agent stopped');
  }

  Future<void> _toggleAutoStart(bool v) async {
    if (v) {
      await _run(() => AgentBridge.setAutoStart(true));
      return;
    }
    final pwd = await _askAdminPassword('turn off start after restart');
    if (pwd == null) return;
    await _run(() => AgentBridge.setAutoStart(false, password: pwd, strict: _strict), success: 'Start after restart turned off');
  }

  Future<void> _unpair() async {
    final ok = await confirm(context, 'Unpair this PC?',
        'The agent stops and forgets its device token. An admin can then remove the device from the console.',
        ok: 'Unpair', danger: true);
    if (!ok) return;
    final pwd = await _askAdminPassword('unpair this PC');
    if (pwd == null) return;
    await _run(() => AgentBridge.unpair(password: pwd, strict: _strict), success: 'Unpaired');
  }

  @override
  Widget build(BuildContext context) {
    final s = _s;
    final list = ListView(padding: pagePadding(context), children: [
      if (!widget.standalone)
        const PageHeader('Device mode', subtitle: 'Let this PC be monitored and controlled too, alongside the console.'),
      if (!AgentBridge.agentInstalled) ...[
        AppCard(
          title: 'Agent not included in this build',
          description: 'This copy of the console was built without the agent. Run agent-windows\\build-dist.cmd '
              'and build the Windows app again to use Device mode on this PC.',
          child: const SizedBox.shrink(),
        ),
        const SizedBox(height: 12),
      ],
      RowGroup(children: [
        AppRow(
          leading: const IconTile(Icons.desktop_windows_rounded),
          title: s.paired ? 'Paired as device #${s.deviceId}' : 'Not paired',
          subtitle: s.paired ? '${s.server}' : 'Pair with a 6-digit code from Lab Monitor → Add device.',
          trailing: _StateBadge(s.paired ? s.state : 'unpaired'),
        ),
        if (s.paired)
          AppRow(
            leading: const IconTile(Icons.power_settings_new_rounded),
            title: 'Agent',
            subtitle: s.running
                ? 'Running. A tray icon is shown, and a red banner appears while someone is viewing.'
                : s.autoStart
                    ? 'Stopped. This PC shows as offline until it restarts or you turn the agent on.'
                    : 'Stopped. This PC shows as offline and does not restart on its own.',
            trailing: Switch(value: s.running, onChanged: _busy ? null : _toggleRunning),
          ),
        if (s.paired && s.tamperProtected)
          const AppRow(
            leading: IconTile(Icons.verified_user_rounded),
            title: 'Tamper protection',
            subtitle: 'On — administrator password required to stop, turn off auto-start, unpair, or uninstall.',
          ),
        if (s.paired && !_fwOk)
          const AppRow(
            leading: IconTile(Icons.shield_outlined),
            title: 'Windows Firewall needs one-time approval',
            subtitle: 'Remote sessions use direct connections. If Windows asks to allow URDMS (Java), choose Allow. '
                'An administrator can also run install-autostart.cmd as Administrator on this PC once, which adds the rule.',
          ),
        if (s.paired)
          AppRow(
            leading: const IconTile(Icons.restart_alt_rounded),
            title: 'Start after restart',
            subtitle: s.autoStart
                ? 'On. The agent starts when Windows signs in and reconnects once the internet is up, ready for remote control.'
                : 'Off. After a restart this PC stays offline until someone starts the agent here.',
            trailing: Switch(
              value: s.autoStart,
              onChanged: _busy ? null : _toggleAutoStart,
            ),
          ),
      ]),
      const SizedBox(height: 12),
      if (!s.paired) ...[
        AppCard(
          title: 'Join over the local network',
          description: 'No code needed. This PC finds the server on your network and asks to join; an admin approves it in the console.',
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (_scanning && _found.isEmpty)
              Text('Looking for servers on this network...', style: context.tt.bodySmall)
            else if (_found.isEmpty)
              Text('No server found yet. Check that this PC and the server are on the same network, or enter the address below.',
                  style: context.tt.bodySmall)
            else
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final f in _found)
                  ChoiceChip(
                    avatar: const Icon(Icons.lan_rounded, size: 16),
                    label: Text('${f.name} · ${f.url.replaceFirst('http://', '')}'),
                    selected: _server.text == f.url,
                    onSelected: _busy ? null : (_) => setState(() => _server.text = f.url),
                  ),
              ]),
            const SizedBox(height: 12),
            Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              if (_joining)
                Expanded(child: Text('Waiting for an admin to approve this PC...', style: context.tt.bodySmall))
              else
                AppButton('Search again', variant: BtnVariant.ghost, onPressed: _busy || _scanning ? null : _scan),
              const SizedBox(width: 8),
              if (_joining)
                AppButton('Cancel', variant: BtnVariant.outline, onPressed: AgentBridge.cancelEnroll)
              else
                AppButton('Ask to join', icon: Icons.login_rounded, busy: _busy, onPressed: _busy ? null : _join),
            ]),
          ]),
        ),
        const SizedBox(height: 12),
        if (Hotspot.supported) ...[
          AppCard(
            title: 'Join the teacher\'s hotspot',
            description: 'When this PC cannot reach the server over the cable. Enter the Wi-Fi name and password shown on the '
                'teacher\'s PC (Lab Monitor → Hotspot for lab PCs). This PC connects to that Wi-Fi and asks to join.',
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              AppField('Wi-Fi name', controller: _hsSsid),
              const SizedBox(height: 8),
              AppField('Password', controller: _hsPass, obscure: true),
              const SizedBox(height: 12),
              Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                AppButton('Connect and ask to join',
                    icon: Icons.wifi_rounded, busy: _busy && !_joining, onPressed: _busy ? null : _joinHotspot),
              ]),
            ]),
          ),
          const SizedBox(height: 12),
        ],
        if (Api.I.loggedIn && Api.I.isAdmin) ...[
          AppCard(
            title: 'Pair with this server',
            description: 'Creates a one-time code on ${Api.I.baseUrl} and pairs this PC with it.',
            child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Expanded(child: AppField('Lab / room', controller: _lab)),
              const SizedBox(width: 8),
              AppButton('Pair', icon: Icons.link_rounded, busy: _busy, onPressed: _busy ? null : _pairHere),
            ]),
          ),
          const SizedBox(height: 12),
        ],
        AppCard(
          title: 'Pair with a code',
          description: 'Get a code from an admin (Lab Monitor → Add device). It is valid for 10 minutes.',
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            AppField('Server', controller: _server, mono: true, keyboardType: TextInputType.url, hint: 'https://your-server.example.com'),
            const SizedBox(height: 12),
            AppField('Pairing code', controller: _code, mono: true, keyboardType: TextInputType.number, hint: '123456', onSubmitted: (_) => _pairWithCode()),
            const SizedBox(height: 16),
            Align(alignment: Alignment.centerRight, child: AppButton('Pair this PC', busy: _busy, onPressed: _busy ? null : _pairWithCode)),
          ]),
        ),
      ] else
        Align(
          alignment: Alignment.centerLeft,
          child: AppButton('Unpair this PC', icon: Icons.link_off_rounded, variant: BtnVariant.outline, onPressed: _busy ? null : _unpair),
        ),
      const SizedBox(height: 16),
      AppCard(
        muted: true,
        title: 'This is official IT equipment monitoring',
        child: Text(
          'While the agent runs it shows a URDMS tray icon, and a red "Screen viewed by ..." banner appears '
          'for as long as an administrator is watching. Administrators can also see which app is in '
          'the foreground and run the commands your role allows. Nothing here is hidden.',
          style: context.tt.bodySmall,
        ),
      ),
    ]);
    if (!widget.standalone) return list;
    return Scaffold(appBar: AppBar(title: const Text('Device mode')), body: SafeArea(top: false, child: list));
  }
}

class _StateBadge extends StatelessWidget {
  final String state;
  const _StateBadge(this.state);

  @override
  Widget build(BuildContext context) {
    final (label, tone) = switch (state) {
      'connected' => ('Online', BadgeTone.success),
      'connecting' => ('Connecting', BadgeTone.warning),
      'disconnected' => ('Reconnecting', BadgeTone.warning),
      'rejected' => ('Rejected', BadgeTone.danger),
      'stopped' => ('Stopped', BadgeTone.neutral),
      _ => ('Off', BadgeTone.neutral),
    };
    return AppBadge(label, tone: tone, dot: true);
  }
}
