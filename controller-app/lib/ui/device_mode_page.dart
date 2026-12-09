import 'dart:async';

import 'package:flutter/material.dart';

import '../core/agent_bridge.dart';
import '../core/api.dart';
import 'kit.dart';
import 'theme.dart';
import 'widgets.dart';

const deviceModeRoute = 'device-mode';

/// Opens Device mode as its own screen (from the sign-in page or a urdms://pair link), replacing an
/// already open one so links do not stack.
void openDeviceMode(NavigatorState nav, {PairLink? link}) {
  nav.popUntil((r) => r.settings.name != deviceModeRoute);
  nav.push(MaterialPageRoute(
    settings: const RouteSettings(name: deviceModeRoute),
    builder: (_) => DeviceModePage(standalone: true, link: link),
  ));
}

/// Lets this device be a managed device too, alongside the console: the Kotlin agent inside the APK
/// on Android, the bundled Java agent on Windows. Needs no console sign-in, so a student phone or a
/// lab PC can be enrolled from the sign-in screen or a QR link.
class DeviceModePage extends StatefulWidget {
  final bool standalone;
  final PairLink? link;
  const DeviceModePage({super.key, this.standalone = false, this.link});

  @override
  State<DeviceModePage> createState() => _DeviceModePageState();
}

class _DeviceModePageState extends State<DeviceModePage> {
  AgentStatus _s = const AgentStatus();
  StreamSubscription<AgentStatus>? _sub;
  late final _server = TextEditingController(text: widget.link?.server ?? Api.I.baseUrl);
  late final _code = TextEditingController(text: widget.link?.code ?? '');
  late final _lab = TextEditingController(text: _win ? 'Lab 1' : 'Mobile devices');
  bool _busy = false;

  static final _win = AgentBridge.onWindows;
  String get _thing => _win ? 'PC' : 'phone';

  @override
  void initState() {
    super.initState();
    _sub = AgentBridge.status.listen((s) {
      if (!mounted) return;
      setState(() => _s = s);
      if (s.paired && _server.text.isEmpty && s.server != null) _server.text = s.server!;
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _server.dispose();
    _code.dispose();
    _lab.dispose();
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

  String get _pairedMsg => 'Paired. This $_thing is now a managed device.';

  Future<void> _pairWithCode() => _run(() => AgentBridge.pair(_server.text, _code.text.trim()), success: _pairedMsg);

  /// Admins: create a code on the signed-in server and pair with it in one step.
  Future<void> _pairHere() => _run(() async {
        final r = await Api.I.post('/api/pairing-codes', {'lab': _lab.text.trim().isEmpty ? 'Mobile devices' : _lab.text.trim()});
        return AgentBridge.pair(Api.I.baseUrl, r['code'].toString());
      }, success: _pairedMsg);

  Future<void> _unpair() async {
    final ok = await confirm(context, 'Unpair this $_thing?',
        'The agent stops and forgets its device token. An admin can then remove the device from the console.',
        ok: 'Unpair', danger: true);
    if (ok) await _run(AgentBridge.unpair, success: 'Unpaired');
  }

  @override
  Widget build(BuildContext context) {
    final s = _s;
    final list = ListView(padding: pagePadding(context), children: [
      if (!widget.standalone)
        PageHeader('Device mode', subtitle: 'Let this $_thing be monitored and controlled too, alongside the console.'),
      if (_win && !AgentBridge.agentInstalled) ...[
        AppCard(
          title: 'Agent not included in this build',
          description: 'This copy of the console was built without the agent. Run agent-windows\\build-dist.cmd '
              'and build the Windows app again to use Device mode on this PC.',
          child: const SizedBox.shrink(),
        ),
        const SizedBox(height: 12),
      ],
      if (s.sharingWith != null) ...[
        _SharingBanner(viewer: s.sharingWith!, onStop: () => _run(AgentBridge.revokeAccess, success: 'Screen sharing stopped')),
        const SizedBox(height: 12),
      ],
      RowGroup(children: [
        AppRow(
          leading: IconTile(_win ? Icons.desktop_windows_rounded : Icons.phone_android_rounded),
          title: s.paired ? 'Paired as device #${s.deviceId}' : 'Not paired',
          subtitle: s.paired
              ? (_win ? '${s.server}' : '${s.lab ?? 'Room not set'} · ${s.server}')
              : _win
                  ? 'Pair with a 6-digit code from Lab Monitor → Add device.'
                  : 'Pair with a 6-digit code from Mobile devices → Add mobile device.',
          trailing: _StateBadge(s.paired ? s.state : 'unpaired'),
        ),
        if (s.paired)
          AppRow(
            leading: const IconTile(Icons.power_settings_new_rounded),
            title: 'Agent',
            subtitle: s.running
                ? (_win
                    ? 'Running. A tray icon is shown, and a red banner appears while someone is viewing.'
                    : 'Running. The "Lab monitoring active" notification stays visible.')
                : 'Stopped. This $_thing shows as offline and does not restart on its own.',
            trailing: Switch(value: s.running, onChanged: _busy ? null : (v) => _run(v ? AgentBridge.start : AgentBridge.stop)),
          ),
        if (!_win) ...[
          AppRow(
            leading: const IconTile(Icons.touch_app_outlined),
            title: 'Remote touch control',
            subtitle: s.touchControl
                ? 'On. Needed for touch, lock and showing the app in use.'
                : 'Off. Turn on "URDMS remote control" in Accessibility to allow touch, lock and app monitoring.',
            trailing: AppButton(s.touchControl ? 'Settings' : 'Enable', variant: BtnVariant.outline, compact: true, onPressed: AgentBridge.openAccessibility),
          ),
          AppRow(
            leading: const IconTile(Icons.admin_panel_settings_outlined),
            title: 'Enterprise device admin',
            subtitle: s.managementMode == 'STANDARD'
                ? 'Off. Turn on to let an administrator lock this device and see its security posture. No screen capture.'
                : 'On (${s.managementMode}). Remote lock and security posture reporting are allowed.',
            trailing: AppButton(s.managementMode == 'STANDARD' ? 'Activate' : 'Settings', variant: BtnVariant.outline, compact: true, onPressed: AgentBridge.activateAdmin),
          ),
          AppRow(
            leading: const IconTile(Icons.timeline_rounded),
            title: 'App usage access',
            subtitle: s.usageAccess
                ? 'On. App open/close and screen on/off events are logged for the administrator, per the monitoring policy.'
                : 'Off. Allow it to log which apps are used and when. The administrator sees events, never your screen.',
            trailing: AppButton(s.usageAccess ? 'Settings' : 'Allow', variant: BtnVariant.outline, compact: true, onPressed: AgentBridge.openUsageAccess),
          ),
          AppRow(
            leading: const IconTile(Icons.battery_charging_full_rounded),
            title: 'Keep connected 24/7 (Battery)',
            subtitle: s.batteryUnrestricted
                ? 'Unrestricted. Keeps the agent online and auto-reconnecting when internet turns on.'
                : 'Optimized. Tap Allow so Android does not put the background connection to sleep.',
            trailing: AppButton(
              s.batteryUnrestricted ? 'On' : 'Allow',
              variant: BtnVariant.outline,
              compact: true,
              onPressed: s.batteryUnrestricted ? null : AgentBridge.requestBatteryUnrestricted,
            ),
          ),
          AppRow(
            leading: const IconTile(Icons.folder_open_rounded),
            title: 'Remote file access',
            subtitle: s.storageAccess
                ? 'Allowed. Administrators can browse, download, and upload files.'
                : 'Limited to app folder. Tap Allow to grant all-files access for remote file management.',
            trailing: AppButton(s.storageAccess ? 'Settings' : 'Allow', variant: BtnVariant.outline, compact: true, onPressed: AgentBridge.openStorageAccess),
          ),
          AppRow(
            leading: const IconTile(Icons.videocam_outlined),
            title: 'Camera permission',
            subtitle: s.cameraPermission
                ? 'Granted. Only streams when you allow an administrator camera request.'
                : 'Not granted. Required if an administrator requests live camera viewing.',
            trailing: AppButton(
              s.cameraPermission ? 'On' : 'Allow',
              variant: BtnVariant.outline,
              compact: true,
              onPressed: s.cameraPermission ? null : AgentBridge.requestCameraPermission,
            ),
          ),
        ],
      ]),
      if (s.paired && !_win) ...[
        const SizedBox(height: 12),
        RowGroup(children: [
          AppRow(
            leading: const IconTile(Icons.screen_share_outlined),
            title: 'Remember screen-share approval',
            subtitle: 'Ask once, not for every viewer, until you stop it. Android shows its capture indicator the whole time.',
            trailing: Switch(value: s.keepAccess, onChanged: _busy ? null : (v) => _run(() => AgentBridge.setKeepAccess(v))),
          ),
          AppRow(
            leading: const IconTile(Icons.stop_screen_share_outlined),
            title: 'Screen access',
            subtitle: s.sharingWith != null
                ? 'Shared with ${s.sharingWith} now.'
                : s.accessApproved
                    ? 'Approved, waiting for a viewer. Nothing is sent until one connects.'
                    : 'Not approved. A viewer must ask, and you tap Allow.',
            trailing: AppButton('Stop now',
                variant: BtnVariant.outline,
                compact: true,
                onPressed: s.accessApproved || s.sharingWith != null ? () => _run(AgentBridge.revokeAccess, success: 'Screen access stopped') : null),
          ),
        ]),
      ],
      const SizedBox(height: 12),
      if (!s.paired) ...[
        if (Api.I.loggedIn && Api.I.isAdmin) ...[
          AppCard(
            title: 'Pair with this server',
            description: 'Creates a one-time code on ${Api.I.baseUrl} and pairs this phone with it.',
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
          description: _win
              ? 'Get a code from an admin (Lab Monitor → Add device). It is valid for 10 minutes.'
              : 'Get a code from an admin (Mobile devices → Add mobile device). It is valid for 10 minutes.',
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            AppField('Server', controller: _server, mono: true, keyboardType: TextInputType.url, hint: 'https://your-server.example.com'),
            const SizedBox(height: 12),
            AppField('Pairing code', controller: _code, mono: true, keyboardType: TextInputType.number, hint: '123456', onSubmitted: (_) => _pairWithCode()),
            const SizedBox(height: 16),
            Align(alignment: Alignment.centerRight, child: AppButton('Pair this $_thing', busy: _busy, onPressed: _busy ? null : _pairWithCode)),
          ]),
        ),
      ] else
        Align(
          alignment: Alignment.centerLeft,
          child: AppButton('Unpair this $_thing', icon: Icons.link_off_rounded, variant: BtnVariant.outline, onPressed: _busy ? null : _unpair),
        ),
      const SizedBox(height: 16),
      AppCard(
        muted: true,
        title: 'This is official IT equipment monitoring',
        child: Text(
          _win
              ? 'While the agent runs it shows a URDMS tray icon, and a red "Screen viewed by ..." banner appears '
                  'for as long as an administrator is watching. Administrators can also see which app is in '
                  'the foreground and run the commands your role allows. Nothing here is hidden.'
              : 'While the agent runs, a "Lab monitoring active" notification with this device\'s room is always shown. '
                  'An administrator sees the screen only after you tap Allow on Android\'s screen-capture prompt, and Android '
                  'shows its own capture indicator for as long as access lasts. Touch control works only if you turn it on in '
                  'Accessibility. Nothing here is hidden, and you can stop screen access at any time.',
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

class _SharingBanner extends StatelessWidget {
  final String viewer;
  final VoidCallback onStop;
  const _SharingBanner({required this.viewer, required this.onStop});

  @override
  Widget build(BuildContext context) {
    final c = context.pal.danger;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(Radii.lg),
        border: Border.all(color: c.withValues(alpha: 0.35)),
      ),
      child: Row(children: [
        Icon(Icons.screen_share_outlined, color: c),
        const SizedBox(width: 12),
        Expanded(child: Text('Your screen is shared with $viewer', style: context.tt.titleSmall)),
        AppButton('Stop', variant: BtnVariant.destructive, compact: true, onPressed: onStop),
      ]),
    );
  }
}
