import 'dart:async';

import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/live.dart';
import 'admin_pages.dart';
import 'dashboard_page.dart';
import 'device_page.dart';
import 'jarvis_page.dart';
import 'requests_page.dart';
import 'settings_page.dart';
import 'widgets.dart';

class _Dest {
  final String label;
  final IconData icon;
  final Widget Function() page;
  final bool adminOnly;
  const _Dest(this.label, this.icon, this.page, {this.adminOnly = false});
}

/// Responsive navigation shell: side rail on wide screens, drawer on phones.
class Shell extends StatefulWidget {
  const Shell({super.key});

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int _index = 0;
  StreamSubscription? _sub;

  List<_Dest> get _dests => [
        _Dest('Lab Monitor', Icons.grid_view_rounded, () => const DashboardPage()),
        _Dest('Requests', Icons.inbox_rounded, () => const RequestsPage()),
        _Dest('JARVIS', Icons.graphic_eq_rounded, () => const JarvisPage()),
        _Dest('Reports', Icons.insights_rounded, () => const ReportsPage()),
        _Dest('Software Catalog', Icons.apps_rounded, () => const CatalogPage()),
        _Dest('Blocklist', Icons.block_rounded, () => const BlocklistPage()),
        _Dest('Users', Icons.manage_accounts_rounded, () => const UsersPage(), adminOnly: true),
        _Dest('Server', Icons.memory_rounded, () => const ServerPage(), adminOnly: true),
        _Dest('Audit Log', Icons.receipt_long_rounded, () => const AuditPage(), adminOnly: true),
        _Dest('Settings', Icons.settings_rounded, () => const SettingsPage()),
      ].where((d) => !d.adminOnly || Api.I.isAdmin).toList();

  @override
  void initState() {
    super.initState();
    // Pop-up notification for blocked-app alerts and new student requests.
    _sub = Live.I.events.listen((m) {
      if (!mounted) return;
      if (m['type'] == 'alert') {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          backgroundColor: Colors.red.shade700,
          behavior: SnackBarBehavior.floating,
          content: Text('${m['device']}: ${m['message']}'),
          action: SnackBarAction(
            label: 'OPEN',
            textColor: Colors.white,
            onPressed: () => Navigator.push(context,
                MaterialPageRoute(builder: (_) => DevicePage(deviceId: m['deviceId'] as int))),
          ),
        ));
      } else if (m['type'] == 'request_new') {
        final r = m['request'];
        toast(context, 'New request from ${r['deviceName']}: ${r['software']}');
      }
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dests = _dests;
    if (_index >= dests.length) _index = 0;
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final page = KeyedSubtree(key: ValueKey(_index), child: dests[_index].page());

    final status = ListenableBuilder(
      listenable: Live.I,
      builder: (_, __) {
        final s = Live.I.status;
        final c = s == 'connected' ? Colors.green : (s == 'connecting' ? Colors.orange : Colors.red);
        return Tooltip(
          message: 'Server: ${Api.I.baseUrl} ($s)',
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.circle, size: 10, color: c),
            const SizedBox(width: 6),
            Text(s, style: const TextStyle(fontSize: 12)),
          ]),
        );
      },
    );

    if (wide) {
      return Scaffold(
        body: Row(children: [
          NavigationRail(
            extended: MediaQuery.sizeOf(context).width >= 1200,
            selectedIndex: _index,
            onDestinationSelected: (i) => setState(() => _index = i),
            leading: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Column(children: [
                Icon(Icons.hub_rounded, color: Theme.of(context).colorScheme.primary, size: 32),
                const SizedBox(height: 8),
                status,
              ]),
            ),
            trailing: Expanded(
              child: Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text('${Api.I.username}\n${Api.I.role}', textAlign: TextAlign.center, style: const TextStyle(fontSize: 11)),
                    IconButton(tooltip: 'Sign out', icon: const Icon(Icons.logout), onPressed: () => Api.I.logout()),
                  ]),
                ),
              ),
            ),
            destinations: [
              for (final d in dests) NavigationRailDestination(icon: Icon(d.icon), label: Text(d.label)),
            ],
          ),
          const VerticalDivider(width: 1),
          Expanded(child: page),
        ]),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(dests[_index].label),
        actions: [Padding(padding: const EdgeInsets.only(right: 12), child: status)],
      ),
      drawer: NavigationDrawer(
        selectedIndex: _index,
        onDestinationSelected: (i) {
          setState(() => _index = i);
          Navigator.pop(context);
        },
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 20, 16, 12),
            child: Text('URDMS · ${Api.I.username} (${Api.I.role})', style: Theme.of(context).textTheme.titleSmall),
          ),
          for (final d in dests) NavigationDrawerDestination(icon: Icon(d.icon), label: Text(d.label)),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.logout),
            title: const Text('Sign out'),
            onTap: () => Api.I.logout(),
          ),
        ],
      ),
      body: page,
    );
  }
}
