import 'dart:async';

import 'package:flutter/material.dart';

import '../core/api.dart';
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
      floatingActionButton: widget.canEdit ? fabFor(context, Icons.add_rounded, 'Add', _add) : null,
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
    final nameCtl = TextEditingController();
    final wingetCtl = TextEditingController();
    final catCtl = TextEditingController();

    final ok = await showAppDialog<bool>(
      context,
      title: 'Add to Approved software catalog',
      body: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        AppField('Display name', controller: nameCtl),
        const SizedBox(height: 12),
        AppField('winget package ID', controller: wingetCtl, mono: true, hint: 'Microsoft.VisualStudioCode'),
        const SizedBox(height: 12),
        AppField('Category (IDE, Utility, ...)', controller: catCtl),
      ]),
      actions: [
        Builder(builder: (c) => AppButton('Cancel', variant: BtnVariant.outline, onPressed: () => Navigator.pop(c, false))),
        Builder(builder: (c) => AppButton('Add', onPressed: () => Navigator.pop(c, true))),
      ],
    );
    if (ok != true || !mounted) return;
    await guard(
      context,
      () => Api.I.post('/api/catalog', {
        'platform': 'windows',
        'name': nameCtl.text.trim(),
        'category': catCtl.text.trim(),
        'wingetId': wingetCtl.text.trim(),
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
      floatingActionButton: Api.I.isAdmin ? fabFor(context, Icons.add_rounded, 'Add', _add) : null,
      body: FutureBuilder(
        future: _f,
        builder: (_, s) {
          if (s.hasError) return EmptyState(Icons.error_outline, '${s.error}');
          if (!s.hasData) return const Center(child: CircularProgressIndicator());
          final l = s.data as List;
          return ListView(padding: pagePadding(context), children: [
            const PageHeader(
              'Approved software catalog',
              subtitle: 'Only these approved packages can be installed remotely on Windows PCs (winget).',
            ),
            if (l.isEmpty) const EmptyState(Icons.inbox_rounded, 'Nothing here yet.'),
            if (l.isNotEmpty)
              RowGroup(children: [
                for (var n = 0; n < l.length; n++)
                  AppRow(
                    leading: IconTile(_catalogIcon(l[n]), size: 36),
                    title: l[n]['name'],
                    subtitle: '${l[n]['category'] ?? 'Software'} · ${l[n]['wingetId'] ?? ''}',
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
Widget? fabFor(BuildContext context, IconData icon, String label, VoidCallback onTap) {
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

