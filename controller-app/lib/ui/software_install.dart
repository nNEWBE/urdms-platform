import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../core/api.dart';
import 'kit.dart';
import 'theme.dart';
import 'widgets.dart';

typedef InstallStarter = void Function(String title, String action, Map<String, dynamic> args);

/// Install any software unattended: from the approved catalog, any winget package, or an uploaded .exe/.msi.
Future<void> showInstallDialog(BuildContext context, {required int deviceId, required InstallStarter onInstall}) {
  return showDialog(
    context: context,
    builder: (c) => Dialog(
      insetPadding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 640),
        child: _InstallDialog(
          deviceId: deviceId,
          onInstall: (t, a, g) {
            Navigator.pop(c);
            onInstall(t, a, g);
          },
        ),
      ),
    ),
  );
}

class _InstallDialog extends StatefulWidget {
  final int deviceId;
  final InstallStarter onInstall;
  const _InstallDialog({required this.deviceId, required this.onInstall});

  @override
  State<_InstallDialog> createState() => _InstallDialogState();
}

class _InstallDialogState extends State<_InstallDialog> with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 3, vsync: this);
  List<dynamic> _catalog = [];
  List<dynamic> _packages = [];
  List<Map<String, dynamic>>? _found;
  bool _searching = false;
  bool _uploading = false;
  final _query = TextEditingController();
  final _wingetId = TextEditingController();
  final _pkgName = TextEditingController();
  final _silent = TextEditingController();
  String _kind = 'auto';
  String _scope = 'machine';
  PlatformFile? _file;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    try {
      final c = await Api.I.get('/api/catalog');
      final p = await Api.I.get('/api/software/packages');
      if (mounted) {
        setState(() {
          _catalog = c as List;
          _packages = p as List;
        });
      }
    } catch (_) {}
  }

  Future<void> _search() async {
    final q = _query.text.trim();
    if (q.isEmpty) return;
    setState(() {
      _searching = true;
      _found = null;
    });
    final r = await guard(context, () => Api.I.command(widget.deviceId, 'winget_search', {'query': q}, 90));
    if (!mounted) return;
    setState(() {
      _searching = false;
      if (r != null && r['status'] == 'OK') {
        _found = [for (final x in jsonDecode(r['output']) as List) Map<String, dynamic>.from(x as Map)];
      } else if (r != null) {
        toast(context, '${r['output'] ?? 'Search failed'}', error: true);
      }
    });
  }

  void _wingetInstall(String id, String name) {
    widget.onInstall('Install $name', 'install_app', {'wingetId': id, 'name': name, 'scope': _scope});
  }

  Future<void> _pick() async {
    final f = await FilePicker.pickFile(dialogTitle: 'Select installer (.exe or .msi)');
    if (f == null) return;
    setState(() {
      _file = f;
      if (_pkgName.text.isEmpty) _pkgName.text = f.name.replaceAll(RegExp(r'\.(exe|msi)$', caseSensitive: false), '');
    });
  }

  Future<void> _upload() async {
    final f = _file;
    if (f == null || _pkgName.text.trim().isEmpty) {
      toast(context, 'Choose a file and give it a name', error: true);
      return;
    }
    setState(() => _uploading = true);
    try {
      final bytes = await f.readAsBytes();
      if (!mounted) return;
      final r = await guard(
          context, () => Api.I.upload('/api/software/packages', f.name, bytes, {'name': _pkgName.text.trim(), 'kind': _kind, 'silentArgs': _silent.text.trim()}));
      if (r != null) {
        if (mounted) toast(context, 'Uploaded ${f.name}');
        setState(() {
          _file = null;
          _pkgName.clear();
          _silent.clear();
        });
        await _refresh();
      }
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _deletePackage(Map p) async {
    if (!await confirm(context, 'Delete package', 'Remove ${p['name']} from the server?', danger: true, ok: 'Delete')) return;
    if (!mounted) return;
    await guard(context, () => Api.I.delete('/api/software/packages/${p['id']}'));
    _refresh();
  }

  static const _kinds = {
    'auto': 'Auto-detect (.exe)',
    'inno': 'Inno Setup: /VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP-',
    'nsis': 'NSIS: /S',
    'installshield': 'InstallShield: /s /v"/qn /norestart"',
    'wix': 'WiX Burn: /quiet /norestart',
    'custom': 'Custom (type the switches below)',
    'msi': 'MSI: /qn /norestart',
  };

  @override
  Widget build(BuildContext context) {
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 12, 0),
        child: Row(children: [
          Expanded(child: Text('Install software', style: context.tt.titleLarge)),
          IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Text('Installs run silently with administrator rights; nobody needs to be at the PC.', style: context.tt.bodySmall),
        ),
      ),
      TabBar(controller: _tabs, tabs: const [Tab(text: 'Approved catalog'), Tab(text: 'Search winget'), Tab(text: 'Upload installer')]),
      Expanded(child: TabBarView(controller: _tabs, children: [_catalogTab(), _wingetTab(), _uploadTab()])),
    ]);
  }

  Widget _catalogTab() => _catalog.isEmpty
      ? const EmptyState(Icons.apps, 'The approved catalog is empty. Add packages in Software Catalog, or search winget.')
      : ListView(padding: const EdgeInsets.all(12), children: [
          for (final i in _catalog)
            ListTile(
              title: Text('${i['name']}'),
              subtitle: Text('${i['wingetId'] ?? ''} · ${i['category'] ?? ''}'),
              trailing: AppButton('Install', compact: true, onPressed: () => widget.onInstall('Install ${i['name']}', 'install_app', {'catalogId': i['id']})),
            ),
        ]);

  Widget _wingetTab() => Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Row(children: [
            Expanded(
              child: TextField(
                controller: _query,
                decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search winget (e.g. vlc, python, notepad++)', isDense: true),
                onSubmitted: (_) => _search(),
              ),
            ),
            const SizedBox(width: 8),
            AppButton('Search', compact: true, busy: _searching, onPressed: _search),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
          child: Row(children: [
            Expanded(child: TextField(controller: _wingetId, decoration: const InputDecoration(hintText: 'Or an exact package ID, e.g. VideoLAN.VLC', isDense: true))),
            const SizedBox(width: 8),
            DropdownButton<String>(
              value: _scope,
              underline: const SizedBox.shrink(),
              items: const [DropdownMenuItem(value: 'machine', child: Text('All users')), DropdownMenuItem(value: 'user', child: Text('Current user'))],
              onChanged: (v) => setState(() => _scope = v ?? 'machine'),
            ),
            const SizedBox(width: 8),
            AppButton('Install', compact: true, onPressed: () {
              final id = _wingetId.text.trim();
              if (id.isNotEmpty) _wingetInstall(id, id);
            }),
          ]),
        ),
        Expanded(
          child: _searching
              ? const Center(child: CircularProgressIndicator())
              : _found == null
                  ? const EmptyState(Icons.manage_search_rounded, 'The search runs on this PC against the winget catalog.')
                  : _found!.isEmpty
                      ? const EmptyState(Icons.search_off_rounded, 'Nothing found.')
                      : ListView(padding: const EdgeInsets.all(12), children: [
                          for (final f in _found!)
                            ListTile(
                              dense: true,
                              title: Text('${f['name']}'),
                              subtitle: Text('${f['id']} · ${f['version']}'),
                              trailing: AppButton('Install', compact: true, onPressed: () => _wingetInstall('${f['id']}', '${f['name']}')),
                            ),
                        ]),
        ),
      ]);

  Widget _uploadTab() => ListView(padding: const EdgeInsets.all(16), children: [
        Row(children: [
          AppButton('Choose .exe / .msi', icon: Icons.upload_file_rounded, variant: BtnVariant.outline, compact: true, onPressed: _pick),
          const SizedBox(width: 10),
          Expanded(child: Text(_file?.name ?? 'No file chosen', overflow: TextOverflow.ellipsis)),
        ]),
        const SizedBox(height: 10),
        TextField(controller: _pkgName, decoration: const InputDecoration(labelText: 'Name shown in the console', isDense: true)),
        const SizedBox(height: 10),
        DropdownButtonFormField<String>(
          initialValue: _kind,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Installer type (default silent switches)', isDense: true),
          items: [for (final e in _kinds.entries) DropdownMenuItem(value: e.key, child: Text(e.value, overflow: TextOverflow.ellipsis))],
          onChanged: (v) => setState(() => _kind = v ?? 'auto'),
        ),
        const SizedBox(height: 10),
        TextField(controller: _silent, decoration: const InputDecoration(labelText: 'Silent arguments (optional, overrides the default above)', isDense: true)),
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerLeft,
          child: AppButton('Upload to server', icon: Icons.cloud_upload_outlined, busy: _uploading, compact: true, onPressed: _uploading ? null : _upload),
        ),
        const Divider(height: 28),
        Text('Uploaded installers', style: context.tt.titleSmall),
        if (_packages.isEmpty) const Padding(padding: EdgeInsets.all(12), child: Text('None yet.')),
        for (final p in _packages)
          ListTile(
            dense: true,
            title: Text('${p['name']}'),
            subtitle: Text('${p['filename']} · ${p['kind']}${(p['silentArgs'] ?? '').toString().isEmpty ? '' : ' · ${p['silentArgs']}'}'),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              AppButton('Install here', compact: true, onPressed: () => widget.onInstall('Install ${p['name']}', 'install_package', {'packageId': p['id']})),
              IconButton(icon: Icon(Icons.delete_outline, color: context.pal.danger), onPressed: () => _deletePackage(p)),
            ]),
          ),
      ]);
}
