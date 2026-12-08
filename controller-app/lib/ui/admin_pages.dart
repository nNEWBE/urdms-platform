import 'dart:async';

import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/live.dart';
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
  const _CrudPage({
    required this.title,
    required this.path,
    required this.help,
    required this.icon,
    required this.titleOf,
    required this.subtitleOf,
    required this.fields,
    required this.canEdit,
  });

  @override
  State<_CrudPage> createState() => _CrudPageState();
}

class _CrudPageState extends State<_CrudPage> {
  late Future<dynamic> _f = Api.I.get(widget.path);

  void _reload() => setState(() => _f = Api.I.get(widget.path));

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
      floatingActionButton: widget.canEdit ? FloatingActionButton.extended(onPressed: _add, icon: const Icon(Icons.add), label: const Text('Add')) : null,
      body: FutureBuilder(
        future: _f,
        builder: (_, s) {
          if (s.hasError) return EmptyState(Icons.error_outline, '${s.error}');
          if (!s.hasData) return const Center(child: CircularProgressIndicator());
          final l = s.data as List;
          return ListView(padding: const EdgeInsets.all(16), children: [
            Text(widget.title, style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 4),
            Text(widget.help, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
            const SizedBox(height: 12),
            if (l.isEmpty) const EmptyState(Icons.inbox, 'Nothing here yet.'),
            for (final i in l)
              Card(
                child: ListTile(
                  leading: Icon(widget.icon),
                  title: Text(widget.titleOf(i)),
                  subtitle: Text(widget.subtitleOf(i)),
                  trailing: widget.canEdit
                      ? IconButton(icon: const Icon(Icons.delete_outline), onPressed: () => _delete(i))
                      : null,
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
        titleOf: (i) => i['name'],
        subtitleOf: (i) => '${i['wingetId']} · ${i['category'] ?? ''}',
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
      floatingActionButton: FloatingActionButton.extended(onPressed: _add, icon: const Icon(Icons.person_add), label: const Text('Add user')),
      body: FutureBuilder(
        future: _f,
        builder: (_, s) {
          if (s.hasError) return EmptyState(Icons.error_outline, '${s.error}');
          if (!s.hasData) return const Center(child: CircularProgressIndicator());
          return ListView(padding: const EdgeInsets.all(16), children: [
            Text('Users & roles', style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 12),
            for (final u in s.data as List)
              Card(
                child: ListTile(
                  leading: const Icon(Icons.person),
                  title: Text(u['username']),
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
            padding: const EdgeInsets.all(16),
            child: Row(children: [
              Text('Audit log', style: Theme.of(context).textTheme.headlineSmall),
              const SizedBox(width: 16),
              Expanded(
                child: TextField(
                  decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Filter'),
                  onChanged: (v) => setState(() => _q = v.toLowerCase()),
                ),
              ),
              IconButton(icon: const Icon(Icons.refresh), onPressed: () => setState(() => _f = Api.I.get('/api/audit'))),
            ]),
          ),
          Expanded(
            child: ListView.separated(
              itemCount: l.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (_, i) {
                final e = l[i];
                return ListTile(
                  dense: true,
                  title: Text('${e['action']} · ${e['target'] ?? ''}'),
                  subtitle: Text('${e['actor']} · ${fmtTime(e['at'])}${e['details'] != null ? '\n${e['details']}' : ''}'),
                  isThreeLine: e['details'] != null,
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
          return ListView(padding: const EdgeInsets.all(16), children: [
            Text('Reports', style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 12),
            Wrap(spacing: 12, runSpacing: 12, children: [
              for (final c in [
                StatCard(label: 'Registered devices', value: '${r['devices']}', icon: Icons.computer),
                StatCard(label: 'Online now', value: '${r['online']}', icon: Icons.wifi, color: Colors.green),
                StatCard(label: 'Active alerts', value: '${r['alerts']}', icon: Icons.warning, color: Colors.red),
                StatCard(label: 'Commands issued', value: '${r['commands']}', icon: Icons.terminal, color: Colors.indigo),
              ])
                SizedBox(width: 240, child: c),
            ]),
            const SizedBox(height: 20),
            Text('Apps in use right now', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            if (sortedApps.isEmpty) const Text('No online devices.'),
            for (final e in sortedApps)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(children: [
                  SizedBox(width: 200, child: Text(e.key, overflow: TextOverflow.ellipsis)),
                  Expanded(
                    child: LinearProgressIndicator(value: (e.value as num) / maxApp, minHeight: 14, borderRadius: BorderRadius.circular(6)),
                  ),
                  SizedBox(width: 50, child: Text('  ${e.value} PC')),
                ]),
              ),
            const SizedBox(height: 20),
            Text('Software requests by status', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            Wrap(spacing: 8, children: [
              for (final e in req.entries) Chip(avatar: StatusChip(e.key), label: Text('${e.value}')),
              if (req.isEmpty) const Text('No requests yet.'),
            ]),
            const SizedBox(height: 20),
            Text('Devices', style: Theme.of(context).textTheme.titleMedium),
            for (final d in Live.I.sortedDevices)
              ListTile(
                dense: true,
                title: Text(deviceLabel(d)),
                subtitle: Text('${d['lab']} · ${d['ip'] ?? '-'} · last seen ${fmtTime(d['lastSeen'])}'),
                trailing: StatusDot(d['online'] == true),
              ),
          ]);
        },
      ),
    );
  }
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
