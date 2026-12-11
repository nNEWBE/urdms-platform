import 'dart:convert';

import 'package:flutter/services.dart';

import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/live.dart';
import 'kit.dart';
import 'software_install.dart';
import 'theme.dart';
import 'widgets.dart';

/// Categories shown as filters. "Other" is the fallback.
const kSoftwareCategories = ['Games', 'Development', 'Office', 'Browsers', 'Media', 'Utilities', 'System', 'Other'];

/// Rules list: first match wins. Matches the app name and publisher (registry hints) in lower case.
const _rules = <String, List<String>>{
  'Browsers': ['chrome', 'firefox', 'edge', 'opera', 'brave', 'vivaldi', 'tor browser', 'chromium', 'safari'],
  'Games': ['steam', 'epic games', 'riot', 'valorant', 'league of legends', 'minecraft', 'ubisoft', 'battle.net', 'blizzard', 'gog galaxy',
    'fortnite', 'roblox', 'game', 'xbox', 'discord'],
  'Development': ['visual studio', 'vscode', 'code', 'jetbrains', 'intellij', 'pycharm', 'webstorm', 'clion', 'android studio', 'eclipse', 'netbeans',
    'git', 'python', 'node.js', 'nodejs', 'java', 'jdk', 'openjdk', 'docker', 'postman', 'sdk', 'gradle', 'maven', 'cmake', 'mingw', 'xampp', 'wamp',
    'mysql', 'postgres', 'mongodb', 'sql server', 'dbeaver', 'putty', 'winscp', 'filezilla', 'sublime', 'notepad++', 'arduino', 'flutter', 'dart',
    'rust', 'golang', 'npm', 'wsl', 'unity', 'cursor', 'powershell', 'terminal'],
  'Office': ['microsoft office', 'office', 'word', 'excel', 'powerpoint', 'outlook', 'onenote', 'libreoffice', 'openoffice', 'wps', 'acrobat', 'adobe reader',
    'foxit', 'sumatra', 'pdf', 'onedrive', 'teams', 'zoom', 'slack', 'skype', 'thunderbird', 'evernote', 'notion', 'calibre'],
  'Media': ['vlc', 'media player', 'spotify', 'itunes', 'audacity', 'obs', 'handbrake', 'kodi', 'photoshop', 'gimp', 'blender', 'premiere', 'after effects',
    'davinci', 'inkscape', 'krita', 'paint', 'k-lite', 'codec', 'potplayer', 'mpv', 'foobar', 'winamp', 'shotcut', 'kdenlive', 'canva', 'lightroom', 'illustrator'],
  'System': ['driver', 'nvidia', 'radeon', 'intel(r)', 'realtek', 'bios', 'chipset', 'redistributable', 'runtime', '.net', 'visual c++', 'directx',
    'windows ', 'microsoft update', 'webview2', 'vulkan', 'framework', 'bluetooth', 'wifi', 'wi-fi', 'touchpad', 'logitech', 'razer', 'synapse', 'firmware', 'hotfix'],
  'Utilities': ['7-zip', '7zip', 'winrar', 'winzip', 'peazip', 'ccleaner', 'everything', 'teamviewer', 'anydesk', 'rustdesk', 'powertoys', 'sharex', 'greenshot',
    'treesize', 'cpu-z', 'gpu-z', 'hwmonitor', 'crystaldisk', 'rufus', 'etcher', 'balena', 'vpn', 'antivirus', 'defender', 'malwarebytes', 'kaspersky', 'avast',
    'bitdefender', 'keepass', 'bitwarden', 'lastpass', 'qbittorrent', 'utorrent', 'bittorrent', 'java(tm)', 'utility', 'manager', 'cleaner', 'backup', 'urdms'],
};

String categoryOf(Map app, Map<String, String> overrides) {
  final name = '${app['name'] ?? ''}'.toLowerCase();
  final o = overrides[name];
  if (o != null) return o;
  final hay = '$name ${'${app['publisher'] ?? ''}'.toLowerCase()}';
  for (final e in _rules.entries) {
    for (final k in e.value) {
      if (hay.contains(k)) return e.key;
    }
  }
  return 'Other';
}

IconData _catIcon(String c) => switch (c) {
      'Games' => Icons.sports_esports_outlined,
      'Development' => Icons.code_rounded,
      'Office' => Icons.description_outlined,
      'Browsers' => Icons.public_rounded,
      'Media' => Icons.movie_outlined,
      'Utilities' => Icons.build_outlined,
      'System' => Icons.memory_rounded,
      _ => Icons.apps_rounded,
    };

/// One install / uninstall the admin started from this tab, shown with its live result.
class _Job {
  final String title;
  String state = 'RUNNING'; // RUNNING | OK | FAILED
  String message = 'Working... installers can take several minutes.';
  _Job(this.title);
}

/// Installed apps of one PC: real icons, categories, sort, launch, unattended install and verified uninstall.
class SoftwareTab extends StatefulWidget {
  final int deviceId;
  final bool online;
  const SoftwareTab({super.key, required this.deviceId, required this.online});

  @override
  State<SoftwareTab> createState() => _SoftwareTabState();
}

class _SoftwareTabState extends State<SoftwareTab> with AutomaticKeepAliveClientMixin {
  List<Map<String, dynamic>>? _apps;
  Map<String, String> _tags = {};
  bool _loading = false;
  bool _selecting = false;
  final Set<String> _selected = {};
  final List<_Job> _jobs = [];
  String _q = '';
  String _cat = 'All';
  String _sort = 'name';

  @override
  bool get wantKeepAlive => true;

  // ---- protected software: apps nobody may uninstall on this PC without the uninstall password ----

  List<Map<String, dynamic>> _protected() {
    final p = Live.I.devices[widget.deviceId]?['protectedApps'];
    return p is List ? [for (final e in p) Map<String, dynamic>.from(e as Map)] : [];
  }

  bool _isProtected(Map app) => _protected().any((e) =>
      '${e['key']}'.toLowerCase() == '${app['appKey']}'.toLowerCase() || '${e['name']}'.toLowerCase() == '${app['name']}'.toLowerCase());

  Future<String?> _askUnlockPassword(String verb, String subject) async {
    if (Live.I.devices[widget.deviceId]?['tamperProtected'] != true) return '';
    final ctl = TextEditingController();
    try {
      return await showAppDialog<String>(
        context,
        title: 'Uninstall password required',
        description: 'Enter this PC\'s administrator uninstall password to $verb $subject.',
        width: 420,
        body: Builder(
          builder: (c) => AppField('Uninstall password',
              controller: ctl, obscure: true, autofocus: true, onSubmitted: (v) => Navigator.pop(c, v)),
        ),
        actions: [
          Builder(builder: (c) => AppButton('Cancel', variant: BtnVariant.outline, onPressed: () => Navigator.pop(c))),
          Builder(builder: (c) => AppButton('Unlock', onPressed: () => Navigator.pop(c, ctl.text))),
        ],
      );
    } finally {
      ctl.dispose();
    }
  }

  Future<void> _saveProtected(List<Map<String, dynamic>> list, {bool wholeLab = false, String? password, String? success}) async {
    final body = <String, dynamic>{
      'apps': list,
      'wholeLab': wholeLab,
      if (password != null && password.isNotEmpty) 'password': password,
    };
    final r = await guard(context, () => Api.I.put('/api/devices/${widget.deviceId}/protected-apps', body), success: success);
    if (r is Map && mounted) {
      Live.I.devices[widget.deviceId] = Map<String, dynamic>.from(r);
      setState(() {});
    }
  }

  Future<void> _toggleProtect(Map app) async {
    final list = _protected();
    final on = _isProtected(app);
    if (!on && Live.I.devices[widget.deviceId]?['tamperProtected'] != true) {
      await confirm(context, 'Set an uninstall password first',
          'Protected apps ask for this PC\'s uninstall password before they can be removed. Choose "Set uninstall password" at the top of this PC\'s page, then lock the app.',
          ok: 'OK');
      return;
    }
    String? pwd;
    if (on) {
      pwd = await _askUnlockPassword('unlock', '${app['name']}');
      if (pwd == null || !mounted) return;
      list.removeWhere((e) =>
          '${e['key']}'.toLowerCase() == '${app['appKey']}'.toLowerCase() || '${e['name']}'.toLowerCase() == '${app['name']}'.toLowerCase());
    } else {
      list.add({'key': '${app['appKey']}', 'name': '${app['name']}'});
    }
    await _saveProtected(list, password: pwd, success: on ? '${app['name']} can be uninstalled again' : '${app['name']} is locked against uninstall');
  }

  Future<void> _copyToLab() async {
    final lab = '${Live.I.devices[widget.deviceId]?['lab'] ?? ''}';
    if (lab.isEmpty) {
      toast(context, 'This PC is not in a lab.', error: true);
      return;
    }
    if (!await confirm(context, 'Protect the same apps on every PC in $lab?',
        'The lock list of this PC is applied to all PCs of $lab by app name. Their own lists are replaced. Each PC still needs its own uninstall password.',
        ok: 'Apply to lab')) {
      return;
    }
    await _saveProtected(_protected(), wholeLab: true, success: 'Applied to all PCs in $lab');
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final t = await Api.I.get('/api/software/tags');
      _tags = {for (final e in (t['tags'] as Map).entries) '${e.key}': '${e.value}'};
    } catch (_) {}
    if (!mounted) return;
    final r = await guard(context, () => Api.I.command(widget.deviceId, 'list_apps', {}, 60));
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (r != null && r['status'] == 'OK') {
        _apps = [for (final a in jsonDecode(r['output']) as List) Map<String, dynamic>.from(a as Map)];
        _selected.removeWhere((k) => !_apps!.any((a) => a['appKey'] == k));
      } else if (r != null) {
        toast(context, 'Failed: ${r['output']}', error: true);
      }
    });
  }

  /// Sends a command and follows it until the PC reports a result (installs can take half an hour).
  Future<Map<String, dynamic>?> _follow(String action, Map<String, dynamic> args, _Job job) async {
    try {
      var r = await Api.I.command(widget.deviceId, action, args, 20);
      final id = r['id'];
      final deadline = DateTime.now().add(const Duration(minutes: 45));
      while ((r['status'] == 'SENT' || r['status'] == 'RUNNING') && DateTime.now().isBefore(deadline)) {
        if (!mounted) return null;
        setState(() => job.message = r['status'] == 'RUNNING' ? 'Running on the PC with no prompts...' : 'Sent, waiting for the PC to pick it up...');
        r = Map<String, dynamic>.from(await Api.I.get('/api/commands/$id?wait=25') as Map);
      }
      return r;
    } catch (e) {
      return {'status': 'FAILED', 'output': '$e'};
    }
  }

  /// Turns the agent's output (JSON summary or plain error text) into one readable line.
  String _explain(dynamic out) {
    if (out == null) return '';
    final s = '$out';
    try {
      final j = jsonDecode(s);
      if (j is Map && j['summary'] != null) return '${j['summary']}';
    } catch (_) {}
    return s;
  }

  Future<void> _run(String title, String action, Map<String, dynamic> args) async {
    final job = _Job(title);
    setState(() => _jobs.insert(0, job));
    final r = await _follow(action, args, job);
    if (!mounted) return;
    setState(() {
      final ok = r != null && r['status'] == 'OK';
      job.state = ok ? 'OK' : 'FAILED';
      job.message = r == null ? 'No answer' : _explain(r['output']).isEmpty ? '${r['status']}' : _explain(r['output']);
    });
    if (r != null && r['status'] == 'OK') _load();
  }

  Future<void> _install() async {
    await showInstallDialog(context, deviceId: widget.deviceId, onInstall: (title, action, args) {
      _run(title, action, args);
    });
  }

  Future<void> _uninstall(Map app) async {
    final warn = app['silentUninstall'] == true ? '' : '\n\nThis app has no registered silent uninstaller; common silent switches will be tried.';
    if (!await confirm(context, 'Uninstall', 'Uninstall ${app['name']} ${app['version'] ?? ''} from this PC? The removal is verified and leftover shortcuts are deleted.$warn',
        danger: true, ok: 'Uninstall')) {
      return;
    }
    String? pwd;
    if (_isProtected(app)) {
      pwd = await _askUnlockPassword('uninstall', '${app['name']}');
      if (pwd == null || !mounted) return;
    }
    _run('Uninstall ${app['name']}', 'uninstall_app', {
      'appKey': app['appKey'],
      'appName': app['name'],
      if (pwd != null && pwd.isNotEmpty) 'uninstallPassword': pwd,
    });
  }

  Future<void> _batchUninstall() async {
    if (_selected.isEmpty) return;
    final selectedApps = (_apps ?? const <Map<String, dynamic>>[]).where((a) => _selected.contains('${a['appKey']}')).toList();
    final n = _selected.length;
    if (!await confirm(context, 'Uninstall $n apps', 'Uninstall $n selected application(s) from this PC?', danger: true, ok: 'Uninstall $n')) return;
    String? pwd;
    if (selectedApps.any(_isProtected)) {
      pwd = await _askUnlockPassword('uninstall', 'locked selected application(s)');
      if (pwd == null || !mounted) return;
    }
    final keys = _selected.toList();
    final names = [for (final a in selectedApps) '${a['name']}'];
    setState(() {
      _selecting = false;
      _selected.clear();
    });
    _run('Uninstall $n apps', 'batch_uninstall', {
      'appKeys': keys,
      'appNames': names,
      if (pwd != null && pwd.isNotEmpty) 'uninstallPassword': pwd,
    });
  }

  Future<void> _launch(Map app) async {
    final r = await guard(context, () => Api.I.command(widget.deviceId, 'launch_app', {'appKey': app['appKey']}, 20));
    if (r != null && mounted) toast(context, r['status'] == 'OK' ? 'Launched ${app['name']}' : '${r['output']}', error: r['status'] != 'OK');
  }

  Future<void> _openPath(String path) async {
    final r = await guard(context, () => Api.I.command(widget.deviceId, 'open_path', {'path': path}, 20));
    if (r != null && mounted) toast(context, r['status'] == 'OK' ? 'Opened in Explorer on the PC' : '${r['output']}', error: r['status'] != 'OK');
  }

  Future<void> _copyPath(String path) async {
    await Clipboard.setData(ClipboardData(text: path));
    if (mounted) toast(context, 'Path copied');
  }

  Future<void> _retag(Map app) async {
    final cur = categoryOf(app, _tags);
    final pick = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        title: Text('Category of ${app['name']}'),
        children: [
          for (final k in kSoftwareCategories)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, k),
              child: Row(children: [Icon(_catIcon(k), size: 18), const SizedBox(width: 10), Text(k), if (k == cur) const Text('  (current)')]),
            ),
          SimpleDialogOption(onPressed: () => Navigator.pop(c, ''), child: const Text('Reset to automatic')),
        ],
      ),
    );
    if (pick == null || !mounted) return;
    final ok = await guard(context, () => Api.I.put('/api/software/tags', {'name': app['name'], 'category': pick.isEmpty ? null : pick}));
    if (ok != null) {
      setState(() {
        final k = '${app['name']}'.toLowerCase();
        if (pick.isEmpty) {
          _tags.remove(k);
        } else {
          _tags[k] = pick;
        }
      });
    }
  }

  Widget _icon(Map a) {
    final k = a['iconKey'];
    if (k is String && k.isNotEmpty) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: Image.network('${Api.I.baseUrl}/api/software/icons/$k',
            headers: {'Authorization': 'Bearer ${Api.I.token}'},
            width: 36,
            height: 36,
            filterQuality: FilterQuality.medium,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => _fallbackIcon(a)),
      );
    }
    return _fallbackIcon(a);
  }

  /// Only seen for a moment while the real icon loads: a tile with the app's first letter, never a generic picture.
  Widget _fallbackIcon(Map a) {
    final name = '${a['name'] ?? ''}'.trim();
    final letter = name.isEmpty ? '?' : String.fromCharCode(name.runes.first).toUpperCase();
    final hue = (name.toLowerCase().hashCode.abs() % 360).toDouble();
    return Container(
      width: 36,
      height: 36,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: HSLColor.fromAHSL(1, hue, 0.45, 0.42).toColor(), borderRadius: BorderRadius.circular(8)),
      child: Text(letter, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 16)),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final all = _apps ?? const <Map<String, dynamic>>[];
    final counts = <String, int>{};
    for (final a in all) {
      counts.update(categoryOf(a, _tags), (v) => v + 1, ifAbsent: () => 1);
    }
    final apps = all.where((a) {
      if (_cat != 'All' && categoryOf(a, _tags) != _cat) return false;
      return _q.isEmpty || '${a['name']} ${a['publisher']}'.toLowerCase().contains(_q);
    }).toList();
    int cmp(String x, String y) => x.toLowerCase().compareTo(y.toLowerCase());
    apps.sort((a, b) {
      switch (_sort) {
        case 'publisher':
          final p = cmp('${a['publisher'] ?? ''}', '${b['publisher'] ?? ''}');
          return p != 0 ? p : cmp('${a['name']}', '${b['name']}');
        case 'category':
          final p = categoryOf(a, _tags).compareTo(categoryOf(b, _tags));
          return p != 0 ? p : cmp('${a['name']}', '${b['name']}');
        case 'version':
          return cmp('${b['version'] ?? ''}', '${a['version'] ?? ''}');
        default:
          return cmp('${a['name']}', '${b['name']}');
      }
    });
    final isAdmin = Api.I.isAdmin;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
        child: AppCard(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
              AppButton(_apps == null ? 'Scan installed apps' : 'Rescan',
                  icon: Icons.refresh_rounded, variant: BtnVariant.secondary, compact: true, busy: _loading, onPressed: widget.online && !_loading ? _load : null),
              if (isAdmin) AppButton('Install software', icon: Icons.download_rounded, compact: true, onPressed: widget.online ? _install : null),
              if (isAdmin && _protected().isNotEmpty)
                AppButton('Locked: ${_protected().length} · copy to lab', icon: Icons.lock_outline_rounded, variant: BtnVariant.outline, compact: true, onPressed: _copyToLab),
              if (isAdmin && _apps != null && _apps!.isNotEmpty)
                AppButton(_selecting ? 'Cancel select' : 'Select',
                    icon: _selecting ? Icons.close : Icons.checklist_rounded,
                    variant: BtnVariant.outline,
                    compact: true,
                    onPressed: widget.online ? () => setState(() { _selecting = !_selecting; if (!_selecting) _selected.clear(); }) : null),
              if (_selecting && apps.isNotEmpty) ...[
                AppButton('Select all', variant: BtnVariant.ghost, compact: true, onPressed: () => setState(() => _selected.addAll(apps.map((a) => '${a['appKey']}')))),
                if (_selected.isNotEmpty)
                  AppButton('Uninstall (${_selected.length})', icon: Icons.delete_sweep_rounded, variant: BtnVariant.destructive, compact: true, onPressed: widget.online ? _batchUninstall : null),
              ],
              if (_apps != null) ...[
                SizedBox(
                  width: 220,
                  child: TextField(
                    decoration: InputDecoration(prefixIcon: const Icon(Icons.search_rounded, size: 18), hintText: 'Search ${all.length} apps', isDense: true),
                    onChanged: (v) => setState(() => _q = v.toLowerCase()),
                  ),
                ),
                DropdownButton<String>(
                  value: _sort,
                  underline: const SizedBox.shrink(),
                  items: const [
                    DropdownMenuItem(value: 'name', child: Text('Sort: name')),
                    DropdownMenuItem(value: 'publisher', child: Text('Sort: publisher')),
                    DropdownMenuItem(value: 'category', child: Text('Sort: category')),
                    DropdownMenuItem(value: 'version', child: Text('Sort: version')),
                  ],
                  onChanged: (v) => setState(() => _sort = v ?? 'name'),
                ),
              ],
            ]),
            if (_apps != null) ...[
              const SizedBox(height: 8),
              SizedBox(
                height: 36,
                child: ListView(scrollDirection: Axis.horizontal, children: [
                  for (final c in ['All', ...kSoftwareCategories])
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text('$c${c == 'All' ? ' (${all.length})' : counts.containsKey(c) ? ' (${counts[c]})' : ''}'),
                        selected: _cat == c,
                        onSelected: (_) => setState(() => _cat = c),
                      ),
                    ),
                ]),
              ),
            ],
          ]),
        ),
      ),
      if (_jobs.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
          child: AppCard(
            padding: const EdgeInsets.all(10),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              for (final j in _jobs.take(4))
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    j.state == 'RUNNING'
                        ? const Padding(padding: EdgeInsets.all(2), child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)))
                        : Icon(j.state == 'OK' ? Icons.check_circle_rounded : Icons.error_rounded, size: 18, color: j.state == 'OK' ? context.pal.success : context.pal.danger),
                    const SizedBox(width: 8),
                    Expanded(
                      child: SelectableText.rich(
                        TextSpan(children: [
                          TextSpan(text: '${j.title}  ', style: const TextStyle(fontWeight: FontWeight.w600)),
                          TextSpan(text: j.message, style: TextStyle(color: j.state == 'FAILED' ? context.pal.danger : context.cs.onSurfaceVariant)),
                        ]),
                        style: const TextStyle(fontSize: 12.5),
                      ),
                    ),
                  ]),
                ),
            ]),
          ),
        ),
      Expanded(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Container(
            decoration: BoxDecoration(
              color: context.cs.surface,
              borderRadius: BorderRadius.circular(Radii.lg),
              border: Border.all(color: context.line),
            ),
            clipBehavior: Clip.antiAlias,
            child: _apps == null
                ? const EmptyState(Icons.apps_rounded, 'Scan the PC to list installed applications with their icons.')
                : apps.isEmpty
                    ? const EmptyState(Icons.search_off_rounded, 'No app matches this filter.')
                    : ListView.separated(
                        padding: EdgeInsets.zero,
                        itemCount: apps.length,
                        separatorBuilder: (_, _) => Divider(height: 1, color: context.line),
                        itemBuilder: (_, i) {
                          final a = apps[i];
                          final key = '${a['appKey']}';
                          final checked = _selected.contains(key);
                          final cat = categoryOf(a, _tags);
                          return ListTile(
                            dense: true,
                            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 3),
                            onTap: _selecting ? () => setState(() => checked ? _selected.remove(key) : _selected.add(key)) : null,
                            leading: _selecting
                                ? Checkbox(value: checked, onChanged: (v) => setState(() => v == true ? _selected.add(key) : _selected.remove(key)))
                                : _icon(a),
                            title: Text('${a['name']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: context.tt.titleSmall),
                            subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text([if (_isProtected(a)) 'Locked', a['version'], a['publisher'], a['scope']].where((e) => e != null && '$e'.isNotEmpty).join(' · '),
                                  maxLines: 1, overflow: TextOverflow.ellipsis, style: context.tt.bodySmall),
                              if ('${a['installPath'] ?? ''}'.isNotEmpty)
                                Tooltip(
                                  message: widget.online && isAdmin ? 'Open this folder in Explorer on the PC' : 'Install folder',
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(4),
                                    onTap: widget.online && isAdmin && !_selecting ? () => _openPath('${a['installPath']}') : null,
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(vertical: 2),
                                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                                        Icon(Icons.folder_open_rounded, size: 13, color: context.pal.accent),
                                        const SizedBox(width: 4),
                                        Flexible(child: Text('${a['installPath']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11.5, color: context.pal.accent))),
                                      ]),
                                    ),
                                  ),
                                ),
                            ]),
                            trailing: _selecting
                                ? null
                                : Row(mainAxisSize: MainAxisSize.min, children: [
                                    Tooltip(
                                      message: isAdmin ? 'Category (tap to change)' : 'Category',
                                      child: ActionChip(
                                        visualDensity: VisualDensity.compact,
                                        avatar: Icon(_catIcon(cat), size: 14),
                                        label: Text(cat, style: const TextStyle(fontSize: 11)),
                                        onPressed: isAdmin ? () => _retag(a) : null,
                                      ),
                                    ),
                                    if ('${a['installPath'] ?? ''}'.isNotEmpty)
                                      IconButton(tooltip: 'Copy install path', icon: const Icon(Icons.copy_rounded, size: 18), onPressed: () => _copyPath('${a['installPath']}')),
                                    if (isAdmin && a['launchable'] == true)
                                      IconButton(tooltip: 'Launch on the PC', icon: const Icon(Icons.play_arrow_rounded), onPressed: widget.online ? () => _launch(a) : null),
                                    if (isAdmin)
                                      IconButton(
                                          tooltip: _isProtected(a) ? 'Locked: students need the uninstall password (tap to unlock)' : 'Lock against uninstall by students',
                                          icon: Icon(_isProtected(a) ? Icons.lock_rounded : Icons.lock_open_rounded, color: _isProtected(a) ? context.pal.accent : null),
                                          onPressed: () => _toggleProtect(a)),
                                    if (isAdmin)
                                      IconButton(
                                          tooltip: 'Uninstall', icon: Icon(Icons.delete_outline_rounded, color: context.pal.danger), onPressed: widget.online ? () => _uninstall(a) : null),
                                  ]),
                          );
                        },
                      ),
          ),
        ),
      ),
    ]);
  }
}
