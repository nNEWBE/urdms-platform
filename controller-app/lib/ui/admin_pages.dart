import 'dart:async';

import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/live.dart';
import 'theme.dart';
import 'widgets.dart';

/// Generic "list + add + delete" page backed by a REST collection.
class _CrudPage extends StatefulWidget {
  final String title;
  final String path;
  final String help;
  final IconData icon;
  final String Function(Map) titleOf;
  final String Function(Map) subtitleOf;
  final List<(String key, String label)> fields;
  final bool canEdit;
  final IconData Function(Map)? iconOf;
  const _CrudPage({
    required this.title,
    required this.path,
    required this.help,
    required this.icon,
    required this.titleOf,
    required this.subtitleOf,
    required this.fields,
    required this.canEdit,
    this.iconOf,
  });

  @override
  State<_CrudPage> createState() => _CrudPageState();
}

class _CrudPageState extends State<_CrudPage> {
  late Future<dynamic> _f = Api.I.get(widget.path);

  void _reload() => setState(() => _f = Api.I.get(widget.path));

  @override
  void initState() {
    super.initState();
    if (widget.canEdit) claimShellAction(this, ShellAction(Icons.add_rounded, 'Add ${widget.title}', _add));
  }

  @override
  void dispose() {
    releaseShellAction(this);
    super.dispose();
  }

  Future<void> _add() async {
    final ctls = {for (final f in widget.fields) f.$1: TextEditingController()};
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Add to ${widget.title}'),
        content: SizedBox(
          width: 400,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            for (final f in widget.fields)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: TextField(controller: ctls[f.$1], decoration: InputDecoration(labelText: f.$2)),
              ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Add')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await guard(context, () => Api.I.post(widget.path, {for (final e in ctls.entries) e.key: e.value.text.trim()}), success: 'Added');
    _reload();
  }

  Future<void> _delete(Map item) async {
    if (!await confirm(context, 'Remove', 'Remove "${widget.titleOf(item)}"?', danger: true, ok: 'Remove')) return;
    if (!mounted) return;
    await guard(context, () => Api.I.delete('${widget.path}/${item['id']}'), success: 'Removed');
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      floatingActionButton: widget.canEdit ? _fab(context, Icons.add_rounded, 'Add', _add) : null,
      body: FutureBuilder(
        future: _f,
        builder: (_, s) {
          if (s.hasError) return EmptyState(Icons.error_outline, '${s.error}');
          if (!s.hasData) return const Center(child: CircularProgressIndicator());
          final l = s.data as List;
          return ListView(padding: pagePadding(context), children: [
            PageHeader(widget.title, subtitle: widget.help),
            if (l.isEmpty) const EmptyState(Icons.inbox_rounded, 'Nothing here yet.'),
            for (var n = 0; n < l.length; n++)
              FadeSlideIn(
                delay: FadeSlideIn.stagger(n, stepMs: 30),
                child: Card(
                  child: ListTile(
                    leading: Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(color: context.cs.primary.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(Radii.sm)),
                      child: Icon(widget.iconOf?.call(l[n]) ?? widget.icon, color: context.cs.primary, size: 20),
                    ),
                    title: Text(widget.titleOf(l[n]), style: const TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: Text(widget.subtitleOf(l[n]), maxLines: 2, overflow: TextOverflow.ellipsis),
                    trailing: widget.canEdit
                        ? IconButton(icon: Icon(Icons.delete_outline_rounded, color: context.pal.danger), onPressed: () => _delete(l[n]))
                        : null,
                  ),
                ),
              ),
            const SizedBox(height: 80),
          ]);
        },
      ),
    );
  }
}

class CatalogPage extends StatelessWidget {
  const CatalogPage({super.key});

  @override
  Widget build(BuildContext context) => _CrudPage(
        title: 'Approved software catalog',
        path: '/api/catalog',
        help: 'Only these packages can be installed remotely (via winget). Find IDs with "winget search <name>".',
        icon: Icons.apps,
        iconOf: _catalogIcon,
        titleOf: (i) => i['name'],
        subtitleOf: (i) => '${i['category'] ?? 'Software'} · ${i['wingetId']}',
        fields: const [('name', 'Display name'), ('wingetId', 'winget package ID'), ('category', 'Category (IDE, Compiler, ...)')],
        canEdit: Api.I.isAdmin,
      );
}

class BlocklistPage extends StatelessWidget {
  const BlocklistPage({super.key});

  @override
  Widget build(BuildContext context) => _CrudPage(
        title: 'Blocked apps',
        path: '/api/blocklist',
        help: 'If the foreground app or window title contains a pattern, the seat turns red and an alert is raised.',
        icon: Icons.block,
        titleOf: (i) => i['label'] ?? i['pattern'],
        subtitleOf: (i) => 'pattern: ${i['pattern']}',
        fields: const [('pattern', 'Pattern (e.g. candycrush)'), ('label', 'Label (e.g. Candy Crush)')],
        canEdit: Api.I.isAdmin,
      );
}

class UsersPage extends StatefulWidget {
  const UsersPage({super.key});

  @override
  State<UsersPage> createState() => _UsersPageState();
}

class _UsersPageState extends State<UsersPage> {
  late Future<dynamic> _f = Api.I.get('/api/users');

  @override
  void initState() {
    super.initState();
    claimShellAction(this, ShellAction(Icons.person_add_alt_1_rounded, 'Add user', _add));
  }

  @override
  void dispose() {
    releaseShellAction(this);
    super.dispose();
  }

  Future<void> _add() async {
    final u = TextEditingController(), p = TextEditingController();
    String role = 'OPERATOR';
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: const Text('Add user'),
          content: SizedBox(
            width: 380,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(controller: u, decoration: const InputDecoration(labelText: 'Username (min 3)')),
              const SizedBox(height: 10),
              TextField(controller: p, obscureText: true, decoration: const InputDecoration(labelText: 'Password (min 8)')),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                initialValue: role,
                decoration: const InputDecoration(labelText: 'Role'),
                items: const [
                  DropdownMenuItem(value: 'ADMIN', child: Text('Admin — everything')),
                  DropdownMenuItem(value: 'OPERATOR', child: Text('Operator / Teacher — view, control, lock, message')),
                  DropdownMenuItem(value: 'VIEWER', child: Text('Viewer — watch only')),
                ],
                onChanged: (v) => set(() => role = v!),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Create')),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    await guard(context, () => Api.I.post('/api/users', {'username': u.text.trim(), 'password': p.text, 'role': role}), success: 'User created');
    setState(() => _f = Api.I.get('/api/users'));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      floatingActionButton: _fab(context, Icons.person_add_alt_1_rounded, 'Add user', _add),
      body: FutureBuilder(
        future: _f,
        builder: (_, s) {
          if (s.hasError) return EmptyState(Icons.error_outline, '${s.error}');
          if (!s.hasData) return const Center(child: CircularProgressIndicator());
          return ListView(padding: pagePadding(context), children: [
            const PageHeader('Users & roles', subtitle: 'Admins manage everything, operators control devices, viewers watch.'),
            for (final u in s.data as List)
              Card(
                child: ListTile(
                  leading: CircleAvatar(
                    backgroundColor: context.cs.primary.withValues(alpha: 0.14),
                    foregroundColor: context.cs.primary,
                    child: Text(u['username'].toString().characters.first.toUpperCase(), style: const TextStyle(fontWeight: FontWeight.w800)),
                  ),
                  title: Text(u['username'], style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text('${u['role']} · created ${fmtTime(u['createdAt'])}'),
                  trailing: u['username'] == Api.I.username
                      ? const Text('you')
                      : IconButton(
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () async {
                            if (!await confirm(context, 'Delete user', 'Delete ${u['username']}?', danger: true)) return;
                            if (!context.mounted) return;
                            await guard(context, () => Api.I.delete('/api/users/${u['id']}'));
                            setState(() => _f = Api.I.get('/api/users'));
                          },
                        ),
                ),
              ),
          ]);
        },
      ),
    );
  }
}

class AuditPage extends StatefulWidget {
  const AuditPage({super.key});

  @override
  State<AuditPage> createState() => _AuditPageState();
}

class _AuditPageState extends State<AuditPage> {
  late Future<dynamic> _f = Api.I.get('/api/audit');
  String _q = '';

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      future: _f,
      builder: (_, s) {
        if (s.hasError) return EmptyState(Icons.error_outline, '${s.error}');
        if (!s.hasData) return const Center(child: CircularProgressIndicator());
        final l = (s.data as List)
            .where((e) => _q.isEmpty || '${e['actor']} ${e['action']} ${e['target']} ${e['details']}'.toLowerCase().contains(_q))
            .toList();
        return Column(children: [
          Padding(
            padding: EdgeInsets.fromLTRB(pagePadding(context).left, pagePadding(context).top, pagePadding(context).right, 0),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const PageHeader('Audit log', subtitle: 'Every sensitive action, who did it and when.'),
              Row(children: [
                Expanded(
                  child: TextField(
                    decoration: const InputDecoration(prefixIcon: Icon(Icons.search_rounded), hintText: 'Filter by actor, action or target'),
                    onChanged: (v) => setState(() => _q = v.toLowerCase()),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filledTonal(
                  tooltip: 'Refresh',
                  icon: const Icon(Icons.refresh_rounded),
                  onPressed: () => setState(() => _f = Api.I.get('/api/audit')),
                ),
              ]),
              const SizedBox(height: 12),
            ]),
          ),
          Expanded(
            child: ListView.builder(
              padding: EdgeInsets.fromLTRB(pagePadding(context).left, 0, pagePadding(context).right, 24),
              itemCount: l.length,
              itemBuilder: (_, i) {
                final e = l[i];
                return Card(
                  margin: const EdgeInsets.only(bottom: 6),
                  child: ListTile(
                    dense: true,
                    leading: Icon(Icons.history_rounded, color: context.cs.outline),
                    title: Text('${e['action']} · ${e['target'] ?? ''}', style: const TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: Text('${e['actor']} · ${fmtTime(e['at'])}${e['details'] != null ? '\n${e['details']}' : ''}'),
                    isThreeLine: e['details'] != null,
                  ),
                );
              },
            ),
          ),
        ]);
      },
    );
  }
}

class ReportsPage extends StatefulWidget {
  const ReportsPage({super.key});

  @override
  State<ReportsPage> createState() => _ReportsPageState();
}

class _ReportsPageState extends State<ReportsPage> {
  late Future<dynamic> _f = Api.I.get('/api/reports/summary');

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: () async {
        setState(() => _f = Api.I.get('/api/reports/summary'));
        await _f;
      },
      child: FutureBuilder(
        future: _f,
        builder: (_, s) {
          if (s.hasError) return ListView(children: [EmptyState(Icons.error_outline, '${s.error}')]);
          if (!s.hasData) return const Center(child: CircularProgressIndicator());
          final r = s.data as Map;
          final apps = Map<String, dynamic>.from(r['foregroundApps'] ?? {});
          final sortedApps = apps.entries.toList()..sort((a, b) => (b.value as num).compareTo(a.value as num));
          final req = Map<String, dynamic>.from(r['requestsByStatus'] ?? {});
          final maxApp = sortedApps.isEmpty ? 1 : (sortedApps.first.value as num).toDouble();
          final pal = context.pal;
          return ListView(padding: pagePadding(context), children: [
            const PageHeader('Reports', subtitle: 'A snapshot of your fleet.'),
            LayoutBuilder(builder: (context, c) {
              final cols = c.maxWidth > 1000 ? 4 : 2;
              final w = (c.maxWidth - (cols - 1) * 12) / cols;
              final cards = [
                StatCard(label: 'Registered devices', value: '${r['devices']}', icon: Icons.computer_rounded),
                StatCard(label: 'Online now', value: '${r['online']}', icon: Icons.wifi_rounded, color: pal.success),
                StatCard(label: 'Active alerts', value: '${r['alerts']}', icon: Icons.warning_amber_rounded, color: pal.danger),
                StatCard(label: 'Commands issued', value: '${r['commands']}', icon: Icons.terminal_rounded, color: pal.accent),
              ];
              return Wrap(spacing: 12, runSpacing: 12, children: [
                for (var i = 0; i < cards.length; i++) SizedBox(width: w, child: FadeSlideIn(delay: FadeSlideIn.stagger(i, stepMs: 60), child: cards[i])),
              ]);
            }),
            const SizedBox(height: 24),
            Card(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Apps in use right now', style: context.tt.titleMedium),
                  const SizedBox(height: 12),
                  if (sortedApps.isEmpty) Text('No online devices.', style: TextStyle(color: context.cs.onSurfaceVariant)),
                  for (final e in sortedApps)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: Row(children: [
                        SizedBox(width: 180, child: Text(e.key, overflow: TextOverflow.ellipsis)),
                        Expanded(child: _GrowBar(value: (e.value as num).toDouble() / maxApp)),
                        SizedBox(width: 60, child: Text('${e.value} PC', textAlign: TextAlign.end, style: const TextStyle(fontWeight: FontWeight.w600))),
                      ]),
                    ),
                ]),
              ),
            ),
            const SizedBox(height: 16),
            Card(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Software requests by status', style: context.tt.titleMedium),
                  const SizedBox(height: 12),
                  Wrap(spacing: 10, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
                    for (final e in req.entries)
                      Row(mainAxisSize: MainAxisSize.min, children: [
                        StatusChip(e.key),
                        const SizedBox(width: 6),
                        Text('${e.value}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
                      ]),
                    if (req.isEmpty) Text('No requests yet.', style: TextStyle(color: context.cs.onSurfaceVariant)),
                  ]),
                ]),
              ),
            ),
            const SizedBox(height: 16),
            Text('Devices', style: context.tt.titleMedium),
            const SizedBox(height: 8),
            for (final d in Live.I.sortedDevices)
              Card(
                margin: const EdgeInsets.only(bottom: 6),
                child: ListTile(
                  dense: true,
                  title: Text(deviceLabel(d), style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text('${d['lab']} · ${d['ip'] ?? '-'} · last seen ${fmtTime(d['lastSeen'])}'),
                  trailing: StatusDot(d['online'] == true),
                ),
              ),
          ]);
        },
      ),
    );
  }
}

/// Horizontal bar that grows to its value on first paint.
class _GrowBar extends StatelessWidget {
  final double value;
  const _GrowBar({required this.value});

  @override
  Widget build(BuildContext context) => ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: value.clamp(0.0, 1.0)),
          duration: kSlow,
          curve: kEase,
          builder: (_, v, _) => LinearProgressIndicator(value: v, minHeight: 12, color: context.cs.primary, backgroundColor: context.cs.outlineVariant),
        ),
      );
}

/// Picks a recognisable icon from the package name / category (no network icon lookups needed).
IconData _catalogIcon(Map i) {
  final t = '${i['name']} ${i['wingetId']} ${i['category']}'.toLowerCase();
  bool has(List<String> k) => k.any(t.contains);
  if (has(['python'])) return Icons.data_object_rounded;
  if (has(['java', 'jdk', 'temurin'])) return Icons.coffee_rounded;
  if (has(['git'])) return Icons.merge_type_rounded;
  if (has(['node', 'npm'])) return Icons.hexagon_outlined;
  if (has(['chrome', 'firefox', 'edge', 'browser'])) return Icons.public_rounded;
  if (has(['pycharm', 'intellij', 'studio', 'code', 'ide', 'eclipse', 'netbeans'])) return Icons.code_rounded;
  if (has(['compiler', 'gcc', 'mingw', 'cmake'])) return Icons.build_circle_outlined;
  if (has(['office', 'libre', 'word', 'excel'])) return Icons.description_outlined;
  if (has(['zip', '7z', 'rar'])) return Icons.folder_zip_outlined;
  if (has(['vlc', 'media', 'video'])) return Icons.play_circle_outline_rounded;
  if (has(['pdf', 'reader'])) return Icons.picture_as_pdf_outlined;
  if (has(['database', 'sql', 'mongo', 'postgres'])) return Icons.storage_rounded;
  return Icons.apps_rounded;
}

/// Extended FAB on desktop. On phones (shell bottom bar) there is none: the bar's centre
/// button takes over this page's action instead (see [claimShellAction]).
Widget? _fab(BuildContext context, IconData icon, String label, VoidCallback onTap) {
  if (MediaQuery.sizeOf(context).width < 900) return null;
  return FloatingActionButton.extended(onPressed: onTap, icon: Icon(icon), label: Text(label));
}

/// Host resource usage (CPU / RAM / swap / disk), admin only. Auto-refreshes every 5 s.
class ServerPage extends StatefulWidget {
  const ServerPage({super.key});

  @override
  State<ServerPage> createState() => _ServerPageState();
}

class _ServerPageState extends State<ServerPage> {
  Map? _d;
  Object? _err;
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _load();
    _t = Timer.periodic(const Duration(seconds: 5), (_) => _load());
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final d = await Api.I.get('/api/admin/system');
      if (mounted) setState(() { _d = d as Map; _err = null; });
    } catch (e) {
      if (mounted) setState(() => _err = e);
    }
  }

  Widget _bar(String label, num used, num total, String unit) {
    final frac = total <= 0 ? 0.0 : (used / total).clamp(0.0, 1.0).toDouble();
    final color = frac > 0.9 ? Colors.red : frac > 0.75 ? Colors.orange : Colors.green;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('$label: ${used.toStringAsFixed(unit == 'GB' ? 1 : 0)} / ${total.toStringAsFixed(unit == 'GB' ? 1 : 0)} $unit used, '
            '${(total - used).toStringAsFixed(unit == 'GB' ? 1 : 0)} $unit remaining (${(frac * 100).round()}%)'),
        const SizedBox(height: 4),
        LinearProgressIndicator(value: frac, minHeight: 14, color: color, borderRadius: BorderRadius.circular(6)),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_err != null && _d == null) return ListView(children: [EmptyState(Icons.error_outline, '$_err')]);
    final d = _d;
    if (d == null) return const Center(child: CircularProgressIndicator());
    final cores = (d['cores'] as num).toInt();
    final load = (d['load1'] as num?)?.toDouble();
    final up = (d['uptimeSeconds'] as num).toInt();
    return ListView(padding: const EdgeInsets.all(16), children: [
      Text('Server resources', style: Theme.of(context).textTheme.headlineSmall),
      const SizedBox(height: 4),
      Text('${d['os']} · $cores CPU cores · up ${up ~/ 86400}d ${(up % 86400) ~/ 3600}h ${(up % 3600) ~/ 60}m · refreshes every 5 s'),
      const SizedBox(height: 12),
      _bar('CPU load (1 min)', load ?? 0, cores, 'cores'),
      _bar('Memory', d['memUsedMb'] as num, d['memTotalMb'] as num, 'MB'),
      if ((d['swapTotalMb'] as num) > 0) _bar('Swap', d['swapUsedMb'] as num, d['swapTotalMb'] as num, 'MB'),
      _bar('Disk', (d['diskTotalGb'] as num) - (d['diskFreeGb'] as num), d['diskTotalGb'] as num, 'GB'),
      _bar('URDMS server heap', d['jvmHeapUsedMb'] as num, d['jvmHeapMaxMb'] as num, 'MB'),
    ]);
  }
}

