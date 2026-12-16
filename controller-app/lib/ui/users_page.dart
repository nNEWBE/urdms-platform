import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/live.dart';
import 'admin_pages.dart' show fabFor;
import 'kit.dart';
import 'theme.dart';
import 'widgets.dart';

const _roles = <(String, String, String, IconData)>[
  ('SUPER_ADMIN', 'Super admin', 'Everything an admin can do, and the only role that can add, change or remove admins.', Icons.admin_panel_settings_outlined),
  ('ADMIN', 'Admin', 'Sees and controls every PC, manages labs, users and updates.', Icons.shield_outlined),
  ('OPERATOR', 'Operator', 'Controls every PC and answers requests, but cannot manage users or labs.', Icons.tune_rounded),
  ('VIEWER', 'Viewer', 'Sees every PC and can watch screens. Cannot control anything.', Icons.visibility_outlined),
  ('CLIENT', 'Client', 'A normal user: sees and connects to only the PCs assigned to them.', Icons.person_outline_rounded),
];

String _apiRole(String r) => r == 'CLIENT' ? 'USER' : r;
String _uiRole(String r) => r == 'USER' ? 'CLIENT' : r;

/// Admin-level accounts can only be created, changed or removed by a super admin (the server enforces it too).
bool _adminLevel(String r) => r == 'ADMIN' || r == 'SUPER_ADMIN';
bool _canManage(Map<String, dynamic> u) => Api.I.isSuperAdmin || !_adminLevel(u['role'].toString());

BadgeTone _tone(String r) => switch (r) {
      'SUPER_ADMIN' || 'ADMIN' => BadgeTone.accent,
      'OPERATOR' => BadgeTone.info,
      'USER' => BadgeTone.warning,
      _ => BadgeTone.neutral,
    };

/// Users, their roles, and which PCs each client may connect to. Admin only.
class UsersPage extends StatefulWidget {
  const UsersPage({super.key});

  @override
  State<UsersPage> createState() => _UsersPageState();
}

class _UsersPageState extends State<UsersPage> {
  List<Map<String, dynamic>>? _users;
  Object? _err;

  @override
  void initState() {
    super.initState();
    _load();
    claimShellAction(this, ShellAction(Icons.person_add_alt_1_rounded, 'Add user', _add));
  }

  @override
  void dispose() {
    releaseShellAction(this);
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final r = await Api.I.get('/api/users');
      if (mounted) setState(() { _users = [for (final u in r as List) Map<String, dynamic>.from(u as Map)]; _err = null; });
    } catch (e) {
      if (mounted) setState(() => _err = e);
    }
  }

  Future<void> _add() async {
    final u = TextEditingController(), p = TextEditingController();
    String role = 'CLIENT';
    final ok = await showAppDialog<bool>(
      context,
      title: 'Add user',
      description: 'They sign in with these details and can change the password later.',
      body: StatefulBuilder(
        builder: (c, set) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          AppField('Username', controller: u, hint: 'At least 3 characters'),
          const SizedBox(height: 12),
          AppField('Password', controller: p, obscure: true, hint: 'At least 8 characters'),
          const SizedBox(height: 14),
          Text('Role', style: c.tt.labelMedium?.copyWith(color: c.cs.onSurface)),
          const SizedBox(height: 8),
          _RolePicker(role: role, onChanged: (v) => set(() => role = v)),
        ]),
      ),
      actions: [
        Builder(builder: (c) => AppButton('Cancel', variant: BtnVariant.outline, onPressed: () => Navigator.pop(c, false))),
        Builder(builder: (c) => AppButton('Create user', onPressed: () => Navigator.pop(c, true))),
      ],
    );
    if (ok != true || !mounted) return;
    final r = await guard(context, () => Api.I.post('/api/users', {'username': u.text.trim(), 'password': p.text, 'role': _apiRole(role)}),
        success: 'User created');
    await _load();
    if (r != null && role == 'CLIENT' && mounted) {
      _assign(Map<String, dynamic>.from(r as Map)); // a client with no PCs can do nothing: go straight to picking them
    }
  }

  Future<void> _edit(Map<String, dynamic> u) async {
    String role = _uiRole(u['role'].toString());
    final pw = TextEditingController();
    final self = u['username'] == Api.I.username;
    if (!self && !_canManage(u)) {
      toast(context, 'Only a super admin can change admin accounts');
      return;
    }
    final ok = await showAppDialog<bool>(
      context,
      title: u['username'].toString(),
      description: 'Change the role or set a new password.',
      body: StatefulBuilder(
        builder: (c, set) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Role', style: c.tt.labelMedium?.copyWith(color: c.cs.onSurface)),
          const SizedBox(height: 8),
          if (self) Text('You cannot change your own role.', style: c.tt.bodySmall) else _RolePicker(role: role, onChanged: (v) => set(() => role = v)),
          const SizedBox(height: 14),
          AppField('New password (optional)', controller: pw, obscure: true, hint: 'At least 8 characters'),
        ]),
      ),
      actions: [
        Builder(builder: (c) => AppButton('Cancel', variant: BtnVariant.outline, onPressed: () => Navigator.pop(c, false))),
        Builder(builder: (c) => AppButton('Save', onPressed: () => Navigator.pop(c, true))),
      ],
    );
    if (ok != true || !mounted) return;
    await guard(context, () => Api.I.put('/api/users/${u['id']}', {
          if (!self && _apiRole(role) != u['role']) 'role': _apiRole(role),
          if (pw.text.isNotEmpty) 'password': pw.text,
        }), success: 'Saved');
    _load();
  }

  Future<void> _assign(Map<String, dynamic> u) async {
    final picked = <int>{for (final id in (u['deviceIds'] as List)) id as int};
    final q = TextEditingController();
    final ok = await showAppDialog<bool>(
      context,
      title: 'PCs for ${u['username']}',
      description: 'A client sees and connects to only the PCs ticked here.',
      width: 520,
      body: StatefulBuilder(builder: (c, set) {
        final needle = q.text.toLowerCase();
        final list = Live.I.sortedDevices.where((d) => '${d['name']} ${d['hostname']} ${d['lab']}'.toLowerCase().contains(needle)).toList();
        return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          TextField(controller: q, onChanged: (_) => set(() {}), decoration: const InputDecoration(prefixIcon: Icon(Icons.search_rounded), hintText: 'Search PCs')),
          const SizedBox(height: 8),
          Text('${picked.length} selected', style: c.tt.bodySmall),
          const SizedBox(height: 4),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 340),
            child: ListView(shrinkWrap: true, children: [
              for (final d in list)
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: picked.contains(d['id']),
                  onChanged: (v) => set(() => v == true ? picked.add(d['id'] as int) : picked.remove(d['id'])),
                  title: Text(d['name']?.toString() ?? d['hostname']?.toString() ?? '#${d['id']}'),
                  subtitle: Text([
                    if (d['lab'] != null) d['lab'],
                    if (d['ownerUsername'] != null && d['ownerUsername'] != u['username']) 'now ${d['ownerUsername']}\'s',
                  ].join(' · ')),
                ),
            ]),
          ),
        ]);
      }),
      actions: [
        Builder(builder: (c) => AppButton('Cancel', variant: BtnVariant.outline, onPressed: () => Navigator.pop(c, false))),
        Builder(builder: (c) => AppButton('Save', onPressed: () => Navigator.pop(c, true))),
      ],
    );
    if (ok != true || !mounted) return;
    await guard(context, () => Api.I.put('/api/users/${u['id']}/devices', {'deviceIds': picked.toList()}), success: 'Assignments saved');
    _load();
  }

  Future<void> _delete(Map<String, dynamic> u) async {
    if (!await confirm(context, 'Delete user', 'Delete ${u['username']}? Their PCs become unassigned.', danger: true, ok: 'Delete')) return;
    if (!mounted) return;
    await guard(context, () => Api.I.delete('/api/users/${u['id']}'));
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final users = _users;
    return Scaffold(
      floatingActionButton: fabFor(context, Icons.person_add_alt_1_rounded, 'Add user', _add),
      body: _err != null && users == null
          ? EmptyState(Icons.error_outline, '$_err')
          : users == null
              ? const Center(child: CircularProgressIndicator())
              : ListView(padding: pagePadding(context), children: [
                  PageHeader('Users & roles', subtitle: '${users.length} accounts', actions: [
                    if (MediaQuery.sizeOf(context).width >= 900) const SizedBox.shrink(),
                  ]),
                  const _RoleLegend(),
                  const SizedBox(height: 16),
                  RowGroup(children: [
                    for (final u in users)
                      AppRow(
                        onTap: () => _edit(u),
                        leading: Container(
                          width: 36,
                          height: 36,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(color: context.cs.surfaceContainer, borderRadius: BorderRadius.circular(Radii.md), border: Border.all(color: context.line)),
                          child: Text(u['username'].toString().characters.first.toUpperCase(), style: context.tt.titleSmall),
                        ),
                        title: u['username'].toString(),
                        subtitle: u['role'] == 'USER'
                            ? '${(u['deviceIds'] as List).length} assigned PC${(u['deviceIds'] as List).length == 1 ? '' : 's'}'
                            : 'Created ${fmtTime(u['createdAt'])}',
                        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                          AppBadge(Api.roleLabel(u['role'].toString()), tone: _tone(u['role'].toString())),
                          if (u['role'] == 'USER')
                            IconButton(tooltip: 'Assign PCs', icon: const Icon(Icons.computer_rounded), onPressed: () => _assign(u)),
                          if (u['username'] == Api.I.username)
                            const Padding(padding: EdgeInsets.only(left: 8), child: AppBadge('You'))
                          else if (_canManage(u))
                            IconButton(tooltip: 'Delete user', icon: const Icon(Icons.delete_outline_rounded), onPressed: () => _delete(u))
                          else
                            const Padding(
                              padding: EdgeInsets.only(left: 8),
                              child: Tooltip(message: 'Only a super admin can change admin accounts', child: Icon(Icons.lock_outline_rounded, size: 18)),
                            ),
                        ]),
                      ),
                  ]),
                  const SizedBox(height: 80),
                ]),
    );
  }
}

class _RolePicker extends StatelessWidget {
  final String role;
  final ValueChanged<String> onChanged;
  const _RolePicker({required this.role, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return Column(children: [
      for (final r in _roles)
        if (Api.I.isSuperAdmin || !_adminLevel(r.$1))
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: InkWell(
            borderRadius: BorderRadius.circular(Radii.md),
            onTap: () => onChanged(r.$1),
            child: AnimatedContainer(
              duration: kFast,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(Radii.md),
                border: Border.all(color: role == r.$1 ? context.cs.onSurface : context.line, width: role == r.$1 ? 1.5 : 1),
                color: role == r.$1 ? context.cs.surfaceContainer : null,
              ),
              child: Row(children: [
                Icon(r.$4, size: 20),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(r.$2, style: context.tt.titleSmall),
                    Text(r.$3, style: context.tt.bodySmall),
                  ]),
                ),
                if (role == r.$1) Icon(Icons.check_circle_rounded, size: 18, color: context.pal.accent),
              ]),
            ),
          ),
        ),
    ]);
  }
}

class _RoleLegend extends StatelessWidget {
  const _RoleLegend();

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final cols = c.maxWidth > 1100 ? 5 : c.maxWidth > 900 ? 3 : (c.maxWidth > 520 ? 2 : 1);
      final w = (c.maxWidth - (cols - 1) * 10) / cols;
      return Wrap(spacing: 10, runSpacing: 10, children: [
        for (final r in _roles)
          SizedBox(
            width: w,
            child: AppCard(
              padding: const EdgeInsets.all(14),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [Icon(r.$4, size: 18, color: context.pal.accent), const SizedBox(width: 8), Text(r.$2, style: context.tt.titleSmall)]),
                const SizedBox(height: 6),
                Text(r.$3, style: context.tt.bodySmall),
              ]),
            ),
          ),
      ]);
    });
  }
}
