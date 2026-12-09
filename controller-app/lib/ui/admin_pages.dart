import 'dart:async';

import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/live.dart';
import 'kit.dart';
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
    final ok = await showAppDialog<bool>(
      context,
      title: 'Add to ${widget.title}',
      body: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final f in widget.fields)
          Padding(padding: const EdgeInsets.only(bottom: 12), child: AppField(f.$2, controller: ctls[f.$1])),
      ]),
      actions: [
        Builder(builder: (c) => AppButton('Cancel', variant: BtnVariant.outline, onPressed: () => Navigator.pop(c, false))),
        Builder(builder: (c) => AppButton('Add', onPressed: () => Navigator.pop(c, true))),
      ],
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
            if (l.isNotEmpty)
              RowGroup(children: [
                for (var n = 0; n < l.length; n++)
                  AppRow(
                    leading: IconTile(widget.icon, size: 36),
                    title: widget.titleOf(l[n]),
                    subtitle: widget.subtitleOf(l[n]),
                    trailing: widget.canEdit
                        ? IconButton(tooltip: 'Remove', icon: Icon(Icons.delete_outline_rounded, color: context.cs.onSurfaceVariant), onPressed: () => _delete(l[n]))
                        : null,
                  ),
              ]),
            const SizedBox(height: 80),
          ]);
        },
      ),
    );
  }
}

class CatalogPage extends StatefulWidget {
  const CatalogPage({super.key});

  @override
  State<CatalogPage> createState() => _CatalogPageState();
}

class _CatalogPageState extends State<CatalogPage> {
  late Future<dynamic> _f = Api.I.get('/api/catalog');

  void _reload() => setState(() => _f = Api.I.get('/api/catalog'));

  @override
  void initState() {
    super.initState();
    if (Api.I.isAdmin) claimShellAction(this, ShellAction(Icons.add_rounded, 'Add software', _add));
  }

  @override
  void dispose() {
    releaseShellAction(this);
    super.dispose();
  }

  Future<void> _add() async {
    String platform = 'windows';
    final nameCtl = TextEditingController();
    final wingetCtl = TextEditingController();
    final pkgCtl = TextEditingController();
    final apkCtl = TextEditingController();
    final catCtl = TextEditingController();

    final ok = await showAppDialog<bool>(
      context,
      title: 'Add to Approved software catalog',
      body: StatefulBuilder(
        builder: (c, setInner) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          DropdownButtonFormField<String>(
            initialValue: platform,
            decoration: const InputDecoration(labelText: 'Platform'),
            items: const [
              DropdownMenuItem(value: 'windows', child: Text('Windows (winget)')),
              DropdownMenuItem(value: 'android', child: Text('Android (APK / Play Store)')),
            ],
            onChanged: (v) => setInner(() => platform = v ?? 'windows'),
          ),
          const SizedBox(height: 12),
          AppField('Display name', controller: nameCtl),
          const SizedBox(height: 12),
          if (platform == 'windows')
            AppField('winget package ID', controller: wingetCtl, mono: true, hint: 'Microsoft.VisualStudioCode')
          else ...[
            AppField('Android package name', controller: pkgCtl, mono: true, hint: 'org.mozilla.firefox'),
            const SizedBox(height: 12),
            AppField('APK URL (optional — blank opens Play Store)', controller: apkCtl, mono: true, hint: 'https://example.com/app.apk'),
          ],
          const SizedBox(height: 12),
          AppField('Category (IDE, Utility, ...)', controller: catCtl),
        ]),
      ),
      actions: [
        Builder(builder: (c) => AppButton('Cancel', variant: BtnVariant.outline, onPressed: () => Navigator.pop(c, false))),
        Builder(builder: (c) => AppButton('Add', onPressed: () => Navigator.pop(c, true))),
      ],
    );
    if (ok != true || !mounted) return;
    await guard(
      context,
      () => Api.I.post('/api/catalog', {
        'platform': platform,
        'name': nameCtl.text.trim(),
        'category': catCtl.text.trim(),
        if (platform == 'windows') 'wingetId': wingetCtl.text.trim(),
        if (platform == 'android') 'packageName': pkgCtl.text.trim(),
        if (platform == 'android' && apkCtl.text.trim().isNotEmpty) 'apkUrl': apkCtl.text.trim(),
      }),
      success: 'Added',
    );
    _reload();
  }

  Future<void> _delete(Map item) async {
    if (!await confirm(context, 'Remove', 'Remove "${item['name']}"?', danger: true, ok: 'Remove')) return;
    if (!mounted) return;
    await guard(context, () => Api.I.delete('/api/catalog/${item['id']}'), success: 'Removed');
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      floatingActionButton: Api.I.isAdmin ? _fab(context, Icons.add_rounded, 'Add', _add) : null,
      body: FutureBuilder(
        future: _f,
        builder: (_, s) {
          if (s.hasError) return EmptyState(Icons.error_outline, '${s.error}');
          if (!s.hasData) return const Center(child: CircularProgressIndicator());
          final l = s.data as List;
          return ListView(padding: pagePadding(context), children: [
            const PageHeader(
              'Approved software catalog',
              subtitle: 'Only these approved packages can be installed remotely on Windows (winget) or Android (APK / Play Store).',
            ),
            if (l.isEmpty) const EmptyState(Icons.inbox_rounded, 'Nothing here yet.'),
            if (l.isNotEmpty)
              RowGroup(children: [
                for (var n = 0; n < l.length; n++)
                  AppRow(
                    leading: IconTile(_catalogIcon(l[n]), size: 36),
                    title: l[n]['name'],
                    subtitle: '${(l[n]['platform'] ?? 'windows').toString().toUpperCase()} · ${l[n]['category'] ?? 'Software'} · '
                        '${l[n]['platform'] == 'android' ? (l[n]['packageName'] ?? '') : (l[n]['wingetId'] ?? '')}'
                        '${l[n]['apkUrl'] != null ? ' (APK)' : ''}',
                    trailing: Api.I.isAdmin
                        ? IconButton(tooltip: 'Remove', icon: Icon(Icons.delete_outline_rounded, color: context.cs.onSurfaceVariant), onPressed: () => _delete(l[n]))
                        : null,
                  ),
              ]),
            const SizedBox(height: 80),
          ]);
        },
      ),
    );
  }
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
    final ok = await showAppDialog<bool>(
      context,
      title: 'Add user',
      description: 'They sign in with these details and can change the password later.',
      body: StatefulBuilder(
        builder: (c, set) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          AppField('Username', controller: u, hint: 'At least 3 characters'),
          const SizedBox(height: 12),
          AppField('Password', controller: p, obscure: true, hint: 'At least 8 characters'),
          const SizedBox(height: 12),
          Text('Role', style: c.tt.labelMedium),
          const SizedBox(height: 6),
          DropdownButtonFormField<String>(
            initialValue: role,
            isExpanded: true,
            items: const [
              DropdownMenuItem(value: 'ADMIN', child: Text('Admin: everything')),
              DropdownMenuItem(value: 'OPERATOR', child: Text('Operator: view, control, lock, message')),
              DropdownMenuItem(value: 'VIEWER', child: Text('Viewer: watch only')),
            ],
            onChanged: (v) => set(() => role = v!),
          ),
        ]),
      ),
      actions: [
        Builder(builder: (c) => AppButton('Cancel', variant: BtnVariant.outline, onPressed: () => Navigator.pop(c, false))),
        Builder(builder: (c) => AppButton('Create user', onPressed: () => Navigator.pop(c, true))),
      ],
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
            RowGroup(children: [
              for (final u in s.data as List)
                AppRow(
                  leading: Container(
                    width: 36,
                    height: 36,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(color: context.cs.surfaceContainer, borderRadius: BorderRadius.circular(Radii.md), border: Border.all(color: context.line)),
                    child: Text(u['username'].toString().characters.first.toUpperCase(), style: context.tt.titleSmall),
                  ),
                  title: u['username'],
                  subtitle: 'Created ${fmtTime(u['createdAt'])}',
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    AppBadge('${u['role']}'[0] + '${u['role']}'.substring(1).toLowerCase(), tone: u['role'] == 'ADMIN' ? BadgeTone.accent : BadgeTone.neutral),
                    if (u['username'] == Api.I.username)
                      const Padding(padding: EdgeInsets.only(left: 8), child: AppBadge('You'))
                    else
                      IconButton(
                        tooltip: 'Delete user',
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () async {
                          if (!await confirm(context, 'Delete user', 'Delete ${u['username']}?', danger: true)) return;
                          if (!context.mounted) return;
                          await guard(context, () => Api.I.delete('/api/users/${u['id']}'));
                          setState(() => _f = Api.I.get('/api/users'));
                        },
                      ),
                  ]),
                ),
            ]),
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
                IconButton.outlined(
                  tooltip: 'Refresh',
                  icon: const Icon(Icons.refresh_rounded),
                  onPressed: () => setState(() => _f = Api.I.get('/api/audit')),
                ),
              ]),
              const SizedBox(height: 12),
            ]),
          ),
          Expanded(
            child: ListView(
              padding: EdgeInsets.fromLTRB(pagePadding(context).left, 0, pagePadding(context).right, 24),
              children: [
                if (l.isEmpty)
                  const EmptyState(Icons.history_rounded, 'No matching entries.')
                else
                  RowGroup(children: [
                    for (final e in l)
                      AppRow(
                        title: '${e['action']}${e['target'] != null ? '  ${e['target']}' : ''}',
                        subtitle: '${e['actor']}${e['details'] != null ? ' - ${e['details']}' : ''}',
                        trailing: Text(fmtTime(e['at']), style: context.mono(size: 11.5, color: context.cs.onSurfaceVariant)),
                      ),
                  ]),
              ],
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
            AppCard(
              title: 'Apps in use right now',
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (sortedApps.isEmpty) Text('No online devices.', style: context.tt.bodySmall),
                for (final e in sortedApps)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Row(children: [
                      SizedBox(width: 150, child: Text(e.key, overflow: TextOverflow.ellipsis, style: context.mono(size: 12.5))),
                      Expanded(child: _GrowBar(value: (e.value as num).toDouble() / maxApp)),
                      SizedBox(width: 56, child: Text('${e.value} PC', textAlign: TextAlign.end, style: context.tt.labelMedium)),
                    ]),
                  ),
              ]),
            ),
            const SizedBox(height: 12),
            AppCard(
              title: 'Software requests by status',
              child: Wrap(spacing: 16, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
                for (final e in req.entries)
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    StatusChip(e.key),
                    const SizedBox(width: 8),
                    Text('${e.value}', style: context.mono(size: 14, weight: FontWeight.w500)),
                  ]),
                if (req.isEmpty) Text('No requests yet.', style: context.tt.bodySmall),
              ]),
            ),
            const SizedBox(height: 16),
            const SectionTitle('Devices'),
            RowGroup(children: [
              for (final d in Live.I.sortedDevices)
                AppRow(
                  title: deviceLabel(d),
                  subtitle: '${d['lab']} - ${d['ip'] ?? '-'} - last seen ${fmtTime(d['lastSeen'])}',
                  trailing: StatusDot(d['online'] == true),
                ),
            ]),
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
        borderRadius: BorderRadius.circular(4),
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: value.clamp(0.0, 1.0)),
          duration: kSlow,
          curve: kEase,
          builder: (_, v, _) => LinearProgressIndicator(value: v, minHeight: 8, color: context.cs.onSurface, backgroundColor: context.cs.outlineVariant),
        ),
      );
}

/// Picks a recognisable icon from the package name / category (no network icon lookups needed).
IconData _catalogIcon(Map i) {
  final t = '${i['name']} ${i['wingetId'] ?? ''} ${i['packageName'] ?? ''} ${i['category']}'.toLowerCase();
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

  Widget _metric(String label, num used, num total, String unit) {
    final frac = total <= 0 ? 0.0 : (used / total).clamp(0.0, 1.0).toDouble();
    final dp = unit == 'GB' || unit == 'cores' ? 1 : 0;
    return AppCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(label, style: context.tt.bodySmall)),
          Text('${(frac * 100).round()}%', style: context.mono(size: 12.5, color: frac > 0.9 ? context.pal.danger : context.cs.onSurfaceVariant)),
        ]),
        const SizedBox(height: 8),
        Text('${used.toStringAsFixed(dp)} / ${total.toStringAsFixed(dp)} $unit', style: context.tt.headlineSmall),
        const SizedBox(height: 12),
        MiniBar(frac, height: 6),
        const SizedBox(height: 8),
        Text('${(total - used).toStringAsFixed(dp)} $unit remaining', style: context.tt.bodySmall),
      ]),
    );
  }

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

  @override
  Widget build(BuildContext context) {
    if (_err != null && _d == null) return ListView(children: [EmptyState(Icons.error_outline, '$_err')]);
    final d = _d;
    if (d == null) return const Center(child: CircularProgressIndicator());
    final cores = (d['cores'] as num).toInt();
    final load = (d['load1'] as num?)?.toDouble();
    final up = (d['uptimeSeconds'] as num).toInt();
    return ListView(padding: pagePadding(context), children: [
      PageHeader('Server', subtitle: '${d['os']}, $cores CPU cores, up ${up ~/ 86400}d ${(up % 86400) ~/ 3600}h ${(up % 3600) ~/ 60}m. Refreshes every 5 s.'),
      LayoutBuilder(builder: (context, c) {
        final cols = c.maxWidth > 900 ? 2 : 1;
        final w = (c.maxWidth - (cols - 1) * 12) / cols;
        final cards = [
          _metric('CPU load (1 min)', load ?? 0, cores, 'cores'),
          _metric('Memory', d['memUsedMb'] as num, d['memTotalMb'] as num, 'MB'),
          if ((d['swapTotalMb'] as num) > 0) _metric('Swap', d['swapUsedMb'] as num, d['swapTotalMb'] as num, 'MB'),
          _metric('Disk', (d['diskTotalGb'] as num) - (d['diskFreeGb'] as num), d['diskTotalGb'] as num, 'GB'),
          _metric('URDMS server heap', d['jvmHeapUsedMb'] as num, d['jvmHeapMaxMb'] as num, 'MB'),
        ];
        return Wrap(spacing: 12, runSpacing: 12, children: [for (final w2 in cards) SizedBox(width: w, child: w2)]);
      }),
    ]);
  }
}

