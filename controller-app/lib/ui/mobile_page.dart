
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../core/api.dart';
import '../core/live.dart';
import 'device_page.dart';
import 'kit.dart';
import 'remote_page.dart';
import 'theme.dart';
import 'widgets.dart';

/// Mobile devices: phones and tablets enrolled through the Android agent.
/// Same data as the Lab Monitor (they are ordinary managed devices), filtered and laid out for phones.
class MobilePage extends StatefulWidget {
  const MobilePage({super.key});

  @override
  State<MobilePage> createState() => _MobilePageState();
}

class _MobilePageState extends State<MobilePage> {
  String _query = '';
  bool _onlineOnly = false;

  @override
  void initState() {
    super.initState();
    if (Api.I.isAdmin) claimShellAction(this, ShellAction(Icons.add_rounded, 'Add mobile device', () => showAddMobileDialog(context)));
  }

  @override
  void dispose() {
    releaseShellAction(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Live.I,
      builder: (context, _) {
        final all = Live.I.sortedDevices.where(isMobileDevice).toList();
        final list = all.where((d) {
          if (_onlineOnly && d['online'] != true) return false;
          if (_query.isEmpty) return true;
          final hay = '${d['name']} ${d['hostname']} ${d['ip']} ${d['foregroundTitle']} ${d['foregroundApp']} ${d['id']}'.toLowerCase();
          return hay.contains(_query);
        }).toList();
        final online = all.where((d) => d['online'] == true).length;
        final low = all.where((d) => d['online'] == true && (batteryOf(d) ?? 100) <= 20 && d['charging'] != true).length;
        final sessions = all.fold<int>(0, (s, d) => s + ((d['activeSessions'] ?? 0) as int));
        final narrow = MediaQuery.sizeOf(context).width < 700;
        final pad = narrow ? 16.0 : 28.0;
        final p = context.pal;

        return CustomScrollView(slivers: [
          SliverPadding(
            padding: EdgeInsets.fromLTRB(pad, narrow ? 4 : 28, pad, 0),
            sliver: SliverToBoxAdapter(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                PageHeader(
                  'Mobile devices',
                  subtitle: all.isEmpty ? 'No phones or tablets enrolled' : '$online of ${all.length} online',
                  actions: [
                    if (Api.I.isAdmin) AppButton('Add mobile device', icon: Icons.add_rounded, compact: narrow, onPressed: () => showAddMobileDialog(context)),
                  ],
                ),
                LayoutBuilder(builder: (context, c) {
                  final cols = c.maxWidth > 1000 ? 4 : 2;
                  final w = (c.maxWidth - (cols - 1) * 12) / cols;
                  final stats = [
                    StatCard(label: 'Devices', value: '${all.length}', icon: Icons.smartphone_rounded),
                    StatCard(label: 'Online', value: '$online', icon: Icons.wifi_rounded, color: p.success),
                    StatCard(label: 'Low battery', value: '$low', icon: Icons.battery_alert_rounded, color: p.warning),
                    StatCard(label: 'Live sessions', value: '$sessions', icon: Icons.cast_connected_rounded, color: p.accent),
                  ];
                  return Wrap(spacing: 12, runSpacing: 12, children: [for (final s in stats) SizedBox(width: w, child: s)]);
                }),
                const SizedBox(height: 20),
                Wrap(spacing: 12, runSpacing: 12, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  SizedBox(
                    width: narrow ? double.infinity : 280,
                    child: TextField(
                      decoration: const InputDecoration(prefixIcon: Icon(Icons.search_rounded), hintText: 'Search name, IP or app'),
                      onChanged: (v) => setState(() => _query = v.toLowerCase().trim()),
                    ),
                  ),
                  AppTabs(labels: const ['All', 'Online'], index: _onlineOnly ? 1 : 0, onChanged: (i) => setState(() => _onlineOnly = i == 1)),
                ]),
                const SizedBox(height: 16),
              ]),
            ),
          ),
          if (list.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: EmptyState(
                Icons.smartphone_rounded,
                all.isEmpty
                    ? 'No mobile devices yet.\nInstall the URDMS app on an Android phone or tablet, open Device mode and pair it with a one-time code.'
                    : 'No mobile devices match your filters.',
                actionLabel: all.isEmpty && Api.I.isAdmin ? 'Add mobile device' : null,
                onAction: () => showAddMobileDialog(context),
              ),
            )
          else
            SliverPadding(
              padding: EdgeInsets.fromLTRB(pad, 0, pad, 16),
              sliver: SliverToBoxAdapter(
                child: LayoutBuilder(builder: (context, c) {
                  final cols = c.maxWidth >= 1000 ? 3 : (c.maxWidth >= 620 ? 2 : 1);
                  final w = (c.maxWidth - (cols - 1) * 12) / cols;
                  return Wrap(spacing: 12, runSpacing: 12, children: [
                    for (final d in list) SizedBox(width: w, child: MobileCard(d: d)),
                  ]);
                }),
              ),
            ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(pad, 8, pad, 32),
            sliver: const SliverToBoxAdapter(child: _CapabilityCard()),
          ),
        ]);
      },
    );
  }
}

/// One enrolled phone or tablet: portrait thumbnail, live status and the quick actions.
class MobileCard extends StatelessWidget {
  final Map<String, dynamic> d;
  const MobileCard({super.key, required this.d});

  void _open(BuildContext context, {required bool control}) =>
      Navigator.push(context, MaterialPageRoute(builder: (_) => RemotePage(deviceId: d['id'] as int, control: control)));

  @override
  Widget build(BuildContext context) {
    final id = d['id'] as int;
    final online = d['online'] == true;
    final alert = d['alert'] as String?;
    final live = (d['activeSessions'] ?? 0) > 0;
    final app = (d['foregroundTitle'] ?? d['foregroundApp'])?.toString();
    final tablet = d['formFactor'] == 'tablet';

    return AppCard(
      padding: EdgeInsets.zero,
      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => DevicePage(deviceId: id))),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _PhoneThumb(id: id, online: online, tablet: tablet, live: live),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: Text(deviceLabel(d), style: context.tt.titleSmall, overflow: TextOverflow.ellipsis)),
                  StatusDot(online, size: 9),
                ]),
                const SizedBox(height: 2),
                Text('${mobileKind(d)} · ${d['os'] ?? d['hostname'] ?? 'Android'}', style: context.tt.bodySmall, overflow: TextOverflow.ellipsis, maxLines: 2),
                const SizedBox(height: 8),
                if (online)
                  Wrap(spacing: 6, runSpacing: 6, children: [
                    if (batteryOf(d) != null) _BatteryBadge(d),
                    if (d['network'] != null) AppBadge('${d['network']}', icon: d['network'] == 'Wi-Fi' ? Icons.wifi_rounded : Icons.signal_cellular_alt_rounded),
                    if (d['controlEnabled'] == false) const AppBadge('Touch control off', tone: BadgeTone.warning),
                  ])
                else
                  const AppBadge('Offline', dot: true),
                const SizedBox(height: 8),
                Text(
                  online ? (app != null ? 'In app: $app' : 'Foreground app unknown') : 'Last seen ${fmtTime(d['lastSeen'])}',
                  style: context.tt.bodySmall?.copyWith(color: alert != null ? context.pal.danger : context.cs.onSurfaceVariant),
                  overflow: TextOverflow.ellipsis,
                  maxLines: 2,
                ),
                if (alert != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text(alert, style: TextStyle(fontSize: 12.5, color: context.pal.danger, fontWeight: FontWeight.w600))),
              ]),
            ),
          ]),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: AppButton('View', icon: Icons.visibility_rounded, variant: BtnVariant.secondary, expand: true, onPressed: online ? () => _open(context, control: false) : null)),
            if (Api.I.isOperator) ...[
              const SizedBox(width: 8),
              Expanded(child: AppButton('Control', icon: Icons.touch_app_rounded, variant: BtnVariant.outline, expand: true, onPressed: online ? () => _open(context, control: true) : null)),
            ],
          ]),
        ]),
      ),
    );
  }
}

class _BatteryBadge extends StatelessWidget {
  final Map<String, dynamic> d;
  const _BatteryBadge(this.d);

  @override
  Widget build(BuildContext context) {
    final pct = batteryOf(d)!;
    final charging = d['charging'] == true;
    final tone = charging ? BadgeTone.success : (pct <= 15 ? BadgeTone.danger : (pct <= 30 ? BadgeTone.warning : BadgeTone.neutral));
    return AppBadge('$pct%${charging ? ' · charging' : ''}', tone: tone, icon: charging ? Icons.battery_charging_full_rounded : Icons.battery_std_rounded);
  }
}

/// Portrait frame. Android cannot take a silent screenshot (screen capture needs the user's consent for each session),
/// so there is normally no live thumbnail: show the device glyph, and the image only if an agent ever sends one.
class _PhoneThumb extends StatelessWidget {
  final int id;
  final bool online, tablet, live;
  const _PhoneThumb({required this.id, required this.online, required this.tablet, required this.live});

  @override
  Widget build(BuildContext context) {
    final w = tablet ? 104.0 : 72.0;
    final h = tablet ? 78.0 : 128.0;
    return Container(
      width: w,
      height: h,
      decoration: BoxDecoration(
        color: const Color(0xFF05070C),
        borderRadius: BorderRadius.circular(Radii.lg),
        border: Border.all(color: context.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(fit: StackFit.expand, children: [
        ValueListenableBuilder<Uint8List?>(
          valueListenable: Live.I.thumb(id),
          builder: (_, img, _) => online && img != null
              ? Image.memory(img, fit: BoxFit.cover, gaplessPlayback: true)
              : Center(child: Icon(tablet ? Icons.tablet_android_rounded : Icons.smartphone_rounded, size: 30, color: Colors.white.withValues(alpha: online ? 0.55 : 0.25))),
        ),
        if (live)
          Positioned(
            left: 6,
            top: 6,
            child: Container(
              padding: const EdgeInsets.fromLTRB(2, 1, 6, 1),
              decoration: BoxDecoration(color: const Color(0xFF111113).withValues(alpha: 0.85), borderRadius: BorderRadius.circular(Radii.sm)),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                PulseDot(color: AppPalette.dark.accent, size: 6),
                const Text('Live', style: TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w600)),
              ]),
            ),
          ),
      ]),
    );
  }
}

class _CapabilityCard extends StatelessWidget {
  const _CapabilityCard();

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    Widget row(bool ok, String text) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(ok ? Icons.check_rounded : Icons.remove_rounded, size: 18, color: ok ? p.success : context.cs.outline),
            const SizedBox(width: 10),
            Expanded(child: Text(text, style: context.tt.bodyMedium)),
          ]),
        );
    return AppCard(
      title: 'What you can do on a phone or tablet',
      description: 'Android is stricter than Windows, so a few PC actions are hidden for mobile devices.',
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        row(true, 'Live screen: the device user taps Allow on Android\'s screen-capture prompt for every session.'),
        row(true, 'Remote touch, swipe, Back / Home / Recents and typing: needs the "URDMS remote control" Accessibility service switched on.'),
        row(true, 'Lock screen, message (shown as a notification), installed apps, open and uninstall apps (the user confirms uninstall).'),
        row(true, 'Battery, network and the app in use (the app in use needs the Accessibility service). Requests and the audit log work as on PCs.'),
        row(false, 'Restart, shut down, process list and silent install need Android Enterprise Device Owner provisioning, so they are not offered.'),
      ]),
    );
  }
}

// ------------------------------------------------------------------ enrolment

/// Generates a one-time pairing code and walks the admin through enrolling an Android device.
Future<void> showAddMobileDialog(BuildContext context) async {
  final labCtl = TextEditingController(text: 'Mobile devices');
  Map<String, dynamic>? code;
  await showAppDialog<void>(
    context,
    title: 'Add a mobile device',
    description: 'Phones and tablets pair with a one-time code, the same way lab PCs do.',
    width: 460,
    body: StatefulBuilder(builder: (c, setState) {
      if (code == null) {
        return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          AppField('Group name', controller: labCtl, hint: 'Shown as the lab in the Lab Monitor'),
          const SizedBox(height: 20),
          Align(
            alignment: Alignment.centerRight,
            child: AppButton('Generate code', onPressed: () async {
              final r = await guard(c, () => Api.I.post('/api/pairing-codes', {'lab': labCtl.text.trim().isEmpty ? 'Mobile devices' : labCtl.text.trim()}));
              if (r != null) setState(() => code = Map<String, dynamic>.from(r));
            }),
          ),
        ]);
      }
      final server = Api.I.baseUrl;
      final host = Uri.tryParse(server)?.host ?? '';
      final local = host == 'localhost' || host == '127.0.0.1' || host == '::1';
      final link = Uri(scheme: 'urdms', host: 'pair', queryParameters: {'server': server, 'code': code!['code'].toString()}).toString();
      Widget step(int n, String text) => Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Container(
                width: 22,
                height: 22,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: c.cs.surfaceContainer, borderRadius: BorderRadius.circular(Radii.sm), border: Border.all(color: c.line)),
                child: Text('$n', style: c.tt.labelSmall),
              ),
              const SizedBox(width: 10),
              Expanded(child: Text(text, style: c.tt.bodyMedium)),
            ]),
          );
      return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Container(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
          decoration: BoxDecoration(color: c.cs.surfaceContainer, borderRadius: BorderRadius.circular(Radii.lg), border: Border.all(color: c.line)),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            SelectableText(code!['code'].toString(), style: c.mono(size: 28, weight: FontWeight.w500).copyWith(letterSpacing: 6)),
            IconButton(
              tooltip: 'Copy code',
              icon: const Icon(Icons.copy_rounded, size: 18),
              onPressed: () {
                Clipboard.setData(ClipboardData(text: code!['code'].toString()));
                toast(c, 'Code copied');
              },
            ),
          ]),
        ),
        const SizedBox(height: 4),
        Center(child: Text('Valid for 10 minutes, single use.', style: c.tt.bodySmall)),
        const SizedBox(height: 14),
        Text('Server address', style: c.tt.labelMedium),
        const SizedBox(height: 4),
        SelectableText(server, style: c.mono()),
        if (local)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('This address is "localhost": a phone cannot reach it. Open the console from the server\'s LAN, Tailscale or public address instead.',
                style: c.tt.bodySmall?.copyWith(color: c.pal.warning)),
          ),
        const SizedBox(height: 16),
        Text('Steps on the phone or tablet', style: c.tt.titleSmall),
        const SizedBox(height: 6),
        step(1, 'Install the URDMS app. No sign-in is needed on the phone: open it and tap "Use this phone as a managed device".'),
        step(2, 'Scan the QR code below with the camera and open the link, or type the server address and code into Device mode.'),
        step(3, 'Tap "Pair this phone" and allow notifications. It appears here as online within seconds.'),
        step(4, 'Tap "Enable remote touch control", then switch on "URDMS remote control" in Accessibility. Needed for touch, lock and app monitoring.'),
        step(5, 'Set the app\'s battery usage to "Unrestricted" so Android does not stop the agent in the background.'),
        const SizedBox(height: 12),
        Center(
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(Radii.md), border: Border.all(color: c.line)),
            child: QrImageView(data: link, size: 164, padding: EdgeInsets.zero, backgroundColor: Colors.white, eyeStyle: const QrEyeStyle(color: Colors.black, eyeShape: QrEyeShape.square), dataModuleStyle: const QrDataModuleStyle(color: Colors.black, dataModuleShape: QrDataModuleShape.square)),
          ),
        ),
        const SizedBox(height: 6),
        Center(child: Text('Opens Device mode in the URDMS app with the server and code filled in.', style: c.tt.bodySmall)),
        const SizedBox(height: 16),
        Align(alignment: Alignment.centerRight, child: AppButton('Done', variant: BtnVariant.outline, onPressed: () => Navigator.pop(c))),
      ]);
    }),
  );
}
