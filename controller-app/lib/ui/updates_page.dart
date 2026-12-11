import 'dart:async';

import 'package:flutter/material.dart';

import '../core/agent_bridge.dart';
import '../core/api.dart';
import '../core/app_update.dart';
import '../core/live.dart';
import '../core/version.dart';
import '../core/windows_agent_stub.dart' if (dart.library.io) '../core/windows_agent.dart';
import 'kit.dart';
import 'theme.dart';
import 'widgets.dart';

/// Clean software updates overview for both this app and paired lab PCs.
class UpdatesPage extends StatefulWidget {
  const UpdatesPage({super.key});

  @override
  State<UpdatesPage> createState() => _UpdatesPageState();
}

class _UpdatesPageState extends State<UpdatesPage> {
  Map<String, dynamic> _release = {};
  bool _busy = false, _checking = false;
  final Map<int, String> _progress = {};
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _load();
    _poll = Timer.periodic(const Duration(seconds: 15), (_) => _load(silent: true));
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    try {
      final r = await Api.I.get('/api/agent-release');
      if (!mounted) return;
      setState(() {
        if (r is Map) _release = Map<String, dynamic>.from(r);
      });
    } catch (e) {
      if (!silent && mounted) await guard(context, () async => throw e);
    }
  }

  Future<void> _checkNow() async {
    setState(() => _checking = true);
    final r = await guard(context, () => Api.I.post('/api/agent-release/check', {}));
    unawaited(AppUpdater.I.check());
    if (!mounted) return;
    setState(() {
      _checking = false;
      if (r is Map) _release = Map<String, dynamic>.from(r);
    });
    await _load(silent: true);
    if (mounted) toast(context, 'Checked for updates');
  }

  String get _publishedHash => (_release['sha256'] ?? '').toString();

  List<Map<String, dynamic>> get _pcs => Live.I.sortedDevices
      .where((d) => (d['platform'] ?? '').toString().toLowerCase() == 'windows')
      .map((d) => Map<String, dynamic>.from(d as Map))
      .toList();

  bool _agentOutdated(Map<String, dynamic> d) {
    final h = (d['agentHash'] ?? '').toString();
    return _publishedHash.isNotEmpty && h.isNotEmpty && h.toLowerCase() != _publishedHash.toLowerCase();
  }

  bool _appOutdated(Map<String, dynamic> d) => ((_release['pcsBehind'] as List?) ?? const []).contains(d['id']);

  bool _outdated(Map<String, dynamic> d) => _agentOutdated(d) || _appOutdated(d);

  Future<void> _publish() async {
    final build = await WindowsAgent.I.bundledAgent();
    if (!mounted) return;
    if (build == null) {
      await guard(context, () async => throw ApiException(0, 'This console has no bundled agent to publish.'));
      return;
    }
    setState(() => _busy = true);
    final r = await guard(
        context, () => Api.I.upload('/api/agent-release', 'urdms-agent.jar', build.bytes, {'version': build.label}),
        success: 'Published agent update');
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (r is Map) _release = Map<String, dynamic>.from(r);
    });
  }

  Future<void> _push(List<Map<String, dynamic>> targets) async {
    if (targets.isEmpty) return;
    final ok = await confirm(
      context,
      'Update ${targets.length} PC${targets.length == 1 ? '' : 's'}?',
      'Selected PCs will download the latest release, verify it, and restart into the updated version.',
      ok: 'Update',
    );
    if (!ok || !mounted) return;

    setState(() {
      _busy = true;
      for (final d in targets) {
        _progress[d['id'] as int] = 'Updating…';
      }
    });

    for (final d in targets) {
      final id = d['id'] as int;
      try {
        final r = await Api.I.command(id, _agentOutdated(d) ? 'update_agent' : 'update_app', const {}, 20);
        final out = (r['output'] ?? '').toString();
        if (!mounted) return;
        setState(() => _progress[id] = r['ok'] == false && out.isNotEmpty ? out : 'Restarting…');
      } catch (e) {
        if (!mounted) return;
        setState(() => _progress[id] = e is ApiException ? e.message : '$e');
      }
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Live.I,
      builder: (context, _) {
        final pcs = _pcs;
        final outdated = pcs.where(_outdated).toList();
        final onlineOutdated = outdated.where((d) => d['online'] == true).toList();
        final published = _publishedHash.isNotEmpty;
        final upToDateCount = pcs.length - outdated.length;

        return ListView(padding: pagePadding(context), children: [
          PageHeader(
            'Updates',
            subtitle: pcs.isEmpty
                ? 'Manage updates for this app and paired lab PCs.'
                : '$upToDateCount of ${pcs.length} lab PC${pcs.length == 1 ? '' : 's'} up to date',
            actions: [
              if (AgentBridge.onWindows && AgentBridge.agentInstalled)
                AppButton('Publish local agent', icon: Icons.upload_rounded, variant: BtnVariant.outline, compact: true, busy: _busy, onPressed: _busy ? null : _publish),
              AppButton('Check for updates', icon: Icons.sync_rounded, compact: true, busy: _checking, onPressed: _checking ? null : _checkNow),
            ],
          ),
          _ConsoleSummaryCard(
            release: _release,
            published: published,
            outdatedCount: outdated.length,
            onlineOutdatedCount: onlineOutdated.length,
            busy: _busy,
            onPushOnline: onlineOutdated.isEmpty || _busy ? null : () => _push(onlineOutdated),
          ),
          const SizedBox(height: 16),
          if (pcs.isEmpty)
            const EmptyState(Icons.computer_rounded, 'No Windows PCs have paired yet.')
          else ...[
            Text('Lab PCs (${pcs.length})', style: context.tt.titleSmall),
            const SizedBox(height: 8),
            RowGroup(
              children: [
                for (final d in pcs)
                  AppRow(
                    leading: IconTile(Icons.computer_rounded, color: d['online'] == true ? context.pal.success : null),
                    title: deviceLabel(d),
                    subtitle: _subtitle(d),
                    trailing: _trailing(context, d, published),
                  ),
              ],
            ),
          ],
        ]);
      },
    );
  }

  Widget _trailing(BuildContext context, Map<String, dynamic> d, bool published) {
    final prog = Live.I.agentUpdates[d['id']];
    if (prog != null && prog.stage != 'failed') {
      return SizedBox(
        width: 110,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text(prog.stage == 'downloading' ? '${prog.percent}%' : 'Installing…', style: context.tt.labelMedium),
          const SizedBox(height: 4),
          LinearProgressIndicator(value: prog.stage == 'downloading' ? prog.percent / 100 : null),
        ]),
      );
    }
    if (_busy && _progress.containsKey(d['id'])) {
      return const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2));
    }
    final isBehind = _outdated(d);
    if (d['online'] == true && published && !isBehind) {
      return const AppBadge('Up to date', tone: BadgeTone.success);
    }
    return AppButton(
      'Update',
      variant: isBehind ? BtnVariant.primary : BtnVariant.outline,
      compact: true,
      onPressed: !published || _busy || d['online'] != true ? null : () => _push([d]),
    );
  }

  String _subtitle(Map<String, dynamic> d) {
    final live = Live.I.agentUpdates[d['id']];
    if (live != null) return live.message;
    final note = _progress[d['id']];
    if (note != null) return note;
    if (d['online'] != true) return 'Offline · updates automatically when back online';
    final ver = '${d['appVersion'] ?? d['agentVersion'] ?? ''}'.trim();
    final verLabel = ver.isEmpty ? '' : 'v$ver';
    if (_agentOutdated(d) || _appOutdated(d)) {
      return verLabel.isEmpty ? 'Update available' : '$verLabel · update available';
    }
    return verLabel.isEmpty ? 'Online' : 'Online · $verLabel';
  }
}

class _ConsoleSummaryCard extends StatelessWidget {
  final Map<String, dynamic> release;
  final bool published, busy;
  final int outdatedCount, onlineOutdatedCount;
  final VoidCallback? onPushOnline;
  const _ConsoleSummaryCard({
    required this.release,
    required this.published,
    required this.outdatedCount,
    required this.onlineOutdatedCount,
    required this.busy,
    required this.onPushOnline,
  });

  static String _mb(Object? bytes) {
    final n = bytes is num ? bytes.toDouble() : 0.0;
    return n <= 0 ? '' : '${(n / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AppUpdater.I,
      builder: (context, _) {
        final u = AppUpdater.I;
        final newer = u.available != null;
        final agentVer = '${release['version'] ?? ''}'.trim();
        final agentSize = _mb(release['size']);

        return RowGroup(children: [
          AppRow(
            leading: IconTile(
              newer ? Icons.system_update_alt_rounded : Icons.check_circle_outline_rounded,
              color: newer ? context.pal.accent : context.pal.success,
            ),
            title: 'This app · v$kAppVersion',
            subtitle: u.error != null
                ? u.error!
                : u.installing
                    ? 'Downloading update… ${((u.progress ?? 0) * 100).round()}%'
                    : newer
                        ? 'Version ${u.available!.version} is ready to install'
                        : 'Up to date',
            trailing: (newer && u.canInstallHere)
                ? AppButton('Update app', compact: true, busy: u.installing, onPressed: u.install)
                : AppBadge(newer ? 'v${u.available!.version} out' : 'Up to date', tone: newer ? BadgeTone.accent : BadgeTone.success),
          ),
          AppRow(
            leading: IconTile(Icons.cloud_done_outlined, color: published ? context.pal.accent : null),
            title: published ? 'Lab release · v${agentVer.isEmpty ? kAppVersion : agentVer}' : 'No lab release published yet',
            subtitle: !published
                ? 'Deploy a build or click "Publish local agent" to enable PC auto-updates.'
                : outdatedCount == 0
                    ? '${agentSize.isEmpty ? '' : '$agentSize · '}All online PCs update automatically.'
                    : '${agentSize.isEmpty ? '' : '$agentSize · '}$outdatedCount PC${outdatedCount == 1 ? '' : 's'} behind ($onlineOutdatedCount online)',
            trailing: published
                ? AppButton('Update online ($onlineOutdatedCount)',
                    icon: Icons.system_update_alt_rounded,
                    variant: onlineOutdatedCount > 0 ? BtnVariant.primary : BtnVariant.outline,
                    compact: true,
                    busy: busy,
                    onPressed: onPushOnline)
                : null,
          ),
        ]);
      },
    );
  }
}
