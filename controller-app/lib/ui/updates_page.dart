import 'package:flutter/material.dart';

import '../core/agent_bridge.dart';
import '../core/api.dart';
import '../core/live.dart';
import '../core/windows_agent_stub.dart' if (dart.library.io) '../core/windows_agent.dart';
import 'kit.dart';
import 'theme.dart';
import 'widgets.dart';

/// Rolling the agent out to lab PCs.
///
/// The Windows console ships the matching agent build, so an admin publishes that one jar to the
/// server and then pushes it to every PC that is not already running it. Devices are compared by the
/// SHA-256 of the build they reported, so "up to date" is exact rather than a version-string guess.
class UpdatesPage extends StatefulWidget {
  const UpdatesPage({super.key});

  @override
  State<UpdatesPage> createState() => _UpdatesPageState();
}

class _UpdatesPageState extends State<UpdatesPage> {
  Map<String, dynamic> _release = {};
  bool _loading = true, _busy = false;
  final Map<int, String> _progress = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final r = await guard(context, () => Api.I.get('/api/agent-release'));
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (r is Map) _release = Map<String, dynamic>.from(r);
    });
  }

  String get _publishedHash => (_release['sha256'] ?? '').toString();

  /// Windows PCs only: phones update through the app store / a new APK, not through this.
  List<Map<String, dynamic>> get _pcs => Live.I.sortedDevices
      .where((d) => (d['platform'] ?? '').toString().toLowerCase() == 'windows')
      .map((d) => Map<String, dynamic>.from(d as Map))
      .toList();

  bool _outdated(Map<String, dynamic> d) {
    final h = (d['agentHash'] ?? '').toString();
    return _publishedHash.isNotEmpty && h.isNotEmpty && h.toLowerCase() != _publishedHash.toLowerCase();
  }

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
        success: 'Published. Lab PCs can be updated to this build.');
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
      'Each agent downloads the published build, checks it against the server\'s checksum and restarts '
          'into it. Any live screen session on those PCs ends. A PC that is offline is skipped.',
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
        // The agent restarts as it answers, so a short wait and a timeout both mean "it took the job".
        final r = await Api.I.command(id, 'update_agent', const {}, 20);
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
        final online = outdated.where((d) => d['online'] == true).toList();
        final published = _publishedHash.isNotEmpty;

        return ListView(padding: pagePadding(context), children: [
          PageHeader(
            'Updates',
            subtitle: published
                ? '${pcs.length - outdated.length} of ${pcs.length} lab PCs on the published build'
                : 'No agent build published yet',
            actions: [
              AppButton('Refresh', icon: Icons.refresh_rounded, variant: BtnVariant.outline, compact: true, onPressed: _loading ? null : _load),
            ],
          ),
          AppCard(
            title: 'Published build',
            description: published
                ? 'Version ${_release['version']} · ${_mb(_release['size'])} · published ${_release['publishedAt']} by ${_release['publishedBy']}'
                : 'Publish the agent that ships with this console, then push it to the lab PCs.',
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (published) ...[
                SelectableText('sha256 ${_publishedHash.substring(0, 16)}…', style: context.tt.bodySmall),
                const SizedBox(height: 8),
              ],
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(Icons.autorenew_rounded, size: 16, color: context.pal.accent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Automatic: when a release is deployed to the server, every online lab PC that runs another build '
                    'updates itself (never while someone is connected to it), and PCs that were off do so as soon as they reconnect. '
                    'The buttons below are for pushing it right now.',
                    style: context.tt.bodySmall,
                  ),
                ),
              ]),
              const SizedBox(height: 12),
              if (!AgentBridge.onWindows)
                Text(
                  'Publishing needs the Windows console, which is the build that ships the agent. '
                  'You can still push the already published build to PCs from here.',
                  style: context.tt.bodySmall,
                )
              else if (!AgentBridge.agentInstalled)
                Text('This console was built without the bundled agent, so there is nothing to publish.',
                    style: context.tt.bodySmall)
              else
                Align(
                  alignment: Alignment.centerLeft,
                  child: AppButton(published ? 'Publish this console\'s agent again' : 'Publish this console\'s agent',
                      icon: Icons.upload_rounded, busy: _busy, onPressed: _busy ? null : _publish),
                ),
            ]),
          ),
          const SizedBox(height: 12),
          if (published)
            AppCard(
              title: 'Roll out',
              description: outdated.isEmpty
                  ? 'Every lab PC that has reported in is already on this build.'
                  : '${outdated.length} PC${outdated.length == 1 ? '' : 's'} on an older build, ${online.length} of them online.',
              child: Align(
                alignment: Alignment.centerLeft,
                child: AppButton('Update all online (${online.length})',
                    icon: Icons.system_update_alt_rounded,
                    busy: _busy,
                    onPressed: _busy || online.isEmpty ? null : () => _push(online)),
              ),
            ),
          const SizedBox(height: 16),
          if (pcs.isEmpty)
            const EmptyState(Icons.computer_rounded, 'No Windows PCs have paired yet.')
          else
            RowGroup(
              children: [
                for (final d in pcs)
                  AppRow(
                    leading: const IconTile(Icons.computer_rounded),
                    title: (d['name'] ?? d['hostname'] ?? 'Device ${d['id']}').toString(),
                    subtitle: _subtitle(d),
                    trailing: Live.I.agentUpdates[d['id']] != null && Live.I.agentUpdates[d['id']]!.stage != 'failed'
                        ? SizedBox(
                            width: 120,
                            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
                              Text(Live.I.agentUpdates[d['id']]!.stage == 'downloading' ? '${Live.I.agentUpdates[d['id']]!.percent}%' : 'Installing…',
                                  style: context.tt.labelMedium),
                              const SizedBox(height: 4),
                              LinearProgressIndicator(
                                  value: Live.I.agentUpdates[d['id']]!.stage == 'downloading' ? Live.I.agentUpdates[d['id']]!.percent / 100 : null),
                            ]),
                          )
                        : _busy && _progress.containsKey(d['id'])
                        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        : AppButton('Update',
                            variant: BtnVariant.outline,
                            compact: true,
                            onPressed: !published || _busy || d['online'] != true ? null : () => _push([d])),
                  ),
              ],
            ),
        ]);
      },
    );
  }

  String _subtitle(Map<String, dynamic> d) {
    final live = Live.I.agentUpdates[d['id']];
    if (live != null) return live.message;
    final note = _progress[d['id']];
    if (note != null) return note;
    if (d['online'] != true) return 'Offline · will not update until it reconnects';
    final h = (d['agentHash'] ?? '').toString();
    if (h.isEmpty) return 'Agent ${d['agentVersion'] ?? '?'} · too old to report its build';
    if (_publishedHash.isEmpty) return 'Agent ${d['agentVersion'] ?? '?'}';
    return _outdated(d) ? 'Needs update · agent ${d['agentVersion'] ?? '?'}' : 'Up to date';
  }

  static String _mb(Object? bytes) {
    final n = bytes is num ? bytes.toDouble() : 0.0;
    return '${(n / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}
