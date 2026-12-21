import 'dart:async';

import 'package:flutter/material.dart';

import '../core/agent_bridge.dart';
import '../core/api.dart';
import '../core/live.dart';
import '../main.dart' show themeMode, setTheme;
import 'admin_pages.dart';
import 'bottom_bar.dart';
import 'broadcast_page.dart';
import 'analytics_page.dart';
import 'dashboard_page.dart';
import 'labs_page.dart';
import 'my_pcs_page.dart';
import 'update_ui.dart';
import 'users_page.dart';
import '../core/app_update.dart';
import 'device_mode_page.dart';
import 'device_page.dart';
import 'exam_alerts.dart';
import 'exam_page.dart';
import 'requests_page.dart';
import 'share/class_hub.dart';
import 'share/share_hub.dart';
import 'settings_page.dart';
import 'updates_page.dart';
import 'kit.dart';
import 'theme.dart';
import 'widgets.dart';

class _Dest {
  final String label;
  final IconData icon;
  final IconData iconOn;
  final String section;
  final Widget Function() page;
  final bool adminOnly;
  const _Dest(this.label, this.icon, this.iconOn, this.section, this.page, {this.adminOnly = false});
}

/// Responsive shell: sidebar on desktop/web, bottom bar + "More" sheet on phones.
class Shell extends StatefulWidget {
  const Shell({super.key});

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int _index = 0;
  StreamSubscription? _sub;

  /// What each role may open. A client (USER) gets their own PCs and settings only; staff get the lab tools,
  /// and the destinations that change things are filtered by role.
  List<_Dest> get _dests {
    if (Api.I.isClient) {
      return [
        _Dest('My PCs', Icons.computer_outlined, Icons.computer_rounded, 'Home', () => const MyPcsPage()),
        _Dest('Share', Icons.swap_horiz_outlined, Icons.swap_horiz_rounded, 'Home', () => const ShareHubPage()),
        _Dest('Class', Icons.school_outlined, Icons.school_rounded, 'Home', () => const ClassHubPage()),
        // Windows only: lets this PC be reached by an admin or viewer. Pairing needs a code from an admin.
        if (AgentBridge.supported)
          _Dest('Device mode', Icons.desktop_windows_outlined, Icons.desktop_windows_rounded, 'Home', () => const DeviceModePage()),
        _Dest('Settings', Icons.settings_outlined, Icons.settings_rounded, 'Account', () => const SettingsPage()),
      ];
    }
    return [
      _Dest('Lab Monitor', Icons.grid_view_outlined, Icons.grid_view_rounded, 'Monitor', () => const DashboardPage()),
      _Dest('Labs', Icons.meeting_room_outlined, Icons.meeting_room_rounded, 'Monitor', () => const LabsPage()),
      _Dest('Analytics', Icons.insights_outlined, Icons.insights_rounded, 'Monitor', () => const AnalyticsPage()),
      if (Api.I.isOperator) _Dest('Requests', Icons.inbox_outlined, Icons.inbox_rounded, 'Monitor', () => const RequestsPage()),
      _Dest('Share', Icons.swap_horiz_outlined, Icons.swap_horiz_rounded, 'Monitor', () => const ShareHubPage()),
      _Dest('Class', Icons.school_outlined, Icons.school_rounded, 'Monitor', () => const ClassHubPage()),
      if (AgentBridge.supported)
        _Dest('Device mode', Icons.desktop_windows_outlined, Icons.desktop_windows_rounded, 'Manage', () => const DeviceModePage()),
      if (Api.I.isOperator) _Dest('Exam mode', Icons.shield_outlined, Icons.shield_rounded, 'Manage', () => const ExamPage()),
      _Dest('Share screen', Icons.cast_outlined, Icons.cast_rounded, 'Manage', () => const BroadcastPage()),
      _Dest('Software Catalog', Icons.apps_outlined, Icons.apps_rounded, 'Manage', () => const CatalogPage()),
      _Dest('Blocklist', Icons.block_outlined, Icons.block_rounded, 'Manage', () => const BlocklistPage()),
      _Dest('Users', Icons.manage_accounts_outlined, Icons.manage_accounts_rounded, 'Admin', () => const UsersPage(), adminOnly: true),
      _Dest('Updates', Icons.system_update_alt_rounded, Icons.system_update_alt_rounded, 'Admin', () => const UpdatesPage(), adminOnly: true),
      _Dest('Audit Log', Icons.receipt_long_outlined, Icons.receipt_long_rounded, 'Admin', () => const AuditPage(), adminOnly: true),
      _Dest('Settings', Icons.settings_outlined, Icons.settings_rounded, 'Admin', () => const SettingsPage()),
    ].where((d) => !d.adminOnly || Api.I.isAdmin).toList();
  }

  @override
  void initState() {
    super.initState();
    AppUpdater.I.addListener(_onUpdate);
    AppUpdater.I.start();
    if (AgentBridge.onWindows) _resumeAgent();
    // Pop-up notification for blocked-app alerts and new student requests.
    _sub = Live.I.events.listen((m) {
      if (!mounted) return;
      if (m['type'] == 'alert') {
        if (ExamAlerts.notifyWindows('URDMS Alert — ${m['device'] ?? 'Lab PC'}', '${m['message'] ?? ''}')) return;
        final messenger = ScaffoldMessenger.of(context);
        messenger.clearSnackBars();
        messenger.showSnackBar(SnackBar(
          backgroundColor: context.pal.danger,
          duration: const Duration(seconds: 4),
          content: Row(children: [
            Icon(Icons.warning_amber_rounded, color: context.cs.onError, size: 18),
            const SizedBox(width: 10),
            Expanded(child: Text('${m['device']}: ${m['message']}', style: TextStyle(color: context.cs.onError, fontWeight: FontWeight.w500))),
          ]),
          action: SnackBarAction(
            label: 'Open',
            textColor: context.cs.onError,
            onPressed: () {
              messenger.hideCurrentSnackBar();
              Navigator.push(context, MaterialPageRoute(builder: (_) => DevicePage(deviceId: m['deviceId'] as int)));
            },
          ),
        ));
      } else if (m['type'] == 'exam_violation') {
        ExamAlerts.show(context, m, onOpen: () => Navigator.push(context, MaterialPageRoute(builder: (_) => DevicePage(deviceId: m['deviceId'] as int))));
      } else if (m['type'] == 'exam_changed') {
        ExamAlerts.clear(context);
      } else if (m['type'] == 'request_new') {
        final r = m['request'];
        toast(context, 'New request from ${r['deviceName']}: ${r['software']}');
      }
    });
  }

  /// After an in-place update (or a reboot) the console comes back by itself; bring a paired agent back with it.
  Future<void> _resumeAgent() async {
    try {
      final st = await AgentBridge.status.first;
      if (st.paired && st.autoStart && !st.running) await AgentBridge.start();
    } catch (_) {}
  }

  bool _dialogOpen = false;
  void _onUpdate() {
    final u = AppUpdater.I;
    if (!mounted || _dialogOpen || !u.shouldAnnounce || !u.canInstallHere) return;
    _dialogOpen = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (mounted) await showUpdateDialog(context);
      _dialogOpen = false;
    });
  }

  @override
  void dispose() {
    AppUpdater.I.removeListener(_onUpdate);
    _sub?.cancel();
    super.dispose();
  }

  void _go(int i) => setState(() => _index = i);

  @override
  Widget build(BuildContext context) {
    final dests = _dests;
    if (_index >= dests.length) _index = 0;
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= 900;
    final page = AnimatedSwitcher(
      duration: kFast,
      switchInCurve: kEase,
      switchOutCurve: Curves.easeIn,
      transitionBuilder: (child, anim) => FadeTransition(
        opacity: anim,
        child: SlideTransition(position: Tween(begin: const Offset(0, 0.015), end: Offset.zero).animate(anim), child: child),
      ),
      child: RepaintBoundary(key: ValueKey(_index), child: dests[_index].page()),
    );

    final withBanner = Column(children: [const UpdateBanner(), Expanded(child: page)]);
    if (wide) {
      return Scaffold(
        body: Row(children: [
          _Sidebar(dests: dests, index: _index, extended: width >= 1180, onSelect: _go),
          Expanded(child: withBanner),
        ]),
      );
    }

    final bottomIndex = _index < 3 ? _index : 3;
    if (dests.length <= 3) return _phoneSimple(dests);
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        title: Row(children: [
          const BrandMark(size: 26),
          const SizedBox(width: 12),
          Expanded(child: Text(dests[_index].label, overflow: TextOverflow.ellipsis)),
        ]),
        actions: const [Padding(padding: EdgeInsets.only(right: 16), child: _ConnectionPill())],
      ),
      body: withBanner,
      // Not extendBody: the body ends above the bar, so no page content is ever hidden.
      bottomNavigationBar: ValueListenableBuilder<ShellAction?>(
        valueListenable: shellAction,
        builder: (context, pageAction, _) {
          // Centre action: the page's own (Catalog/Users add) > admin "Add device" > none.
          BarAction? action;
          if (pageAction != null) {
            action = BarAction(pageAction.icon, pageAction.label, pageAction.onTap);
          } else if (Api.I.isAdmin) {
            action = BarAction(Icons.add_rounded, 'Add device', () => showPairingDialog(context, null));
          }
          // Visual order: Lab Monitor, Requests | third page (Reports, or Device mode on Windows), More.
          const order = [0, 1, 2, 3];
          return NotchedNavBar(
            selected: bottomIndex,
            action: action,
            onSelect: (i) {
              if (order[i] < 3) {
                _go(order[i]);
              } else {
                _showMore(dests);
              }
            },
            items: [
              for (var i = 0; i < 3; i++)
                BarItem(dests[i].label, dests[i].icon, dests[i].iconOn, wrap: i == 0 ? (w) => _AlertBadge(show: true, child: w) : null),
              BarItem(_index >= 3 ? dests[_index].label : 'More', Icons.more_horiz_rounded, _index >= 3 ? dests[_index].iconOn : Icons.more_horiz_rounded),
            ],
          );
        },
      ),
    );
  }

  /// Phones with only a couple of destinations (a client account): a plain bottom navigation bar.
  Widget _phoneSimple(List<_Dest> dests) {
    final page = Column(children: [const UpdateBanner(), Expanded(child: AnimatedSwitcher(duration: kFast, child: KeyedSubtree(key: ValueKey(_index), child: dests[_index].page())))]);
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        title: Row(children: [const BrandMark(size: 26), const SizedBox(width: 12), Expanded(child: Text(dests[_index].label))]),
        actions: [
          const Padding(padding: EdgeInsets.only(right: 4), child: _ConnectionPill()),
          IconButton(tooltip: 'Sign out', icon: const Icon(Icons.logout_rounded), onPressed: () => Api.I.logout()),
        ],
      ),
      body: page,
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: _go,
        destinations: [for (final d in dests) NavigationDestination(icon: Icon(d.icon), selectedIcon: Icon(d.iconOn), label: d.label)],
      ),
    );
  }

  void _showMore(List<_Dest> dests) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (c) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _UserTile(onSignOut: () {
              Navigator.pop(c);
              Api.I.logout();
            }),
            const SizedBox(height: 12),
            for (var i = 3; i < dests.length; i++)
              ListTile(
                leading: Icon(_index == i ? dests[i].iconOn : dests[i].icon, color: _index == i ? c.cs.onSurface : null),
                title: Text(dests[i].label, style: TextStyle(fontWeight: _index == i ? FontWeight.w600 : FontWeight.w500)),
                selected: _index == i,
                minTileHeight: 48,
                selectedTileColor: c.cs.surfaceContainer,
                onTap: () {
                  Navigator.pop(c);
                  _go(i);
                },
              ),
          ]),
        ),
      ),
    );
  }
}

/// Red dot when there are unread alerts. Wraps the Lab Monitor icon.
class _AlertBadge extends StatelessWidget {
  final bool show;
  final Widget child;
  const _AlertBadge({required this.show, required this.child});

  @override
  Widget build(BuildContext context) {
    if (!show) return child;
    return ListenableBuilder(
      listenable: Live.I,
      builder: (_, _) {
        final n = Live.I.alerts.length;
        return Badge(label: Text('$n'), isLabelVisible: n > 0, backgroundColor: context.pal.danger, child: child);
      },
    );
  }
}

class _ConnectionPill extends StatelessWidget {
  const _ConnectionPill();

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Live.I,
      builder: (_, _) {
        final s = Live.I.status;
        final p = context.pal;
        final c = s == 'connected' ? p.success : (s == 'connecting' ? p.warning : p.danger);
        return Tooltip(
          message: 'Server: ${Api.I.baseUrl}',
          child: Container(
            padding: const EdgeInsets.fromLTRB(4, 3, 10, 3),
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(Radii.md), border: Border.all(color: context.line)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              PulseDot(color: c, size: 7, pulse: s == 'connected' || s == 'connecting'),
              Text(s[0].toUpperCase() + s.substring(1), style: context.tt.labelMedium),
            ]),
          ),
        );
      },
    );
  }
}

class _UserTile extends StatelessWidget {
  final VoidCallback onSignOut;
  final bool compact;
  const _UserTile({required this.onSignOut, this.compact = false});

  @override
  Widget build(BuildContext context) {
    final name = Api.I.username ?? '?';
    final avatar = Container(
      width: 40,
      height: 40,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(Radii.md),
        color: context.cs.surfaceContainerHighest,
        border: Border.all(color: context.line),
      ),
      child: Text(name.characters.first.toUpperCase(), style: context.tt.titleSmall),
    );
    if (compact) {
      return Tooltip(message: '$name · Sign out', child: InkWell(borderRadius: BorderRadius.circular(Radii.md), onTap: onSignOut, child: avatar));
    }
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(Radii.lg),
        border: Border.all(color: context.cs.outlineVariant),
      ),
      child: Row(children: [
        avatar,
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(name, style: context.tt.titleSmall, overflow: TextOverflow.ellipsis),
            Text(Api.roleLabel(Api.I.role), style: context.tt.bodySmall),
          ]),
        ),
        ValueListenableBuilder<ThemeMode>(
          valueListenable: themeMode,
          builder: (_, m, _) => IconButton(
            tooltip: m == ThemeMode.dark ? 'Light mode' : 'Dark mode',
            icon: AnimatedSwitcher(
              duration: kMed,
              transitionBuilder: (c, a) => RotationTransition(turns: Tween(begin: 0.75, end: 1.0).animate(a), child: FadeTransition(opacity: a, child: c)),
              child: Icon(m == ThemeMode.dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined, key: ValueKey(m)),
            ),
            onPressed: () => setTheme(m == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark),
          ),
        ),
        IconButton(tooltip: 'Sign out', icon: const Icon(Icons.logout_rounded), onPressed: onSignOut),
      ]),
    );
  }
}

class _Sidebar extends StatelessWidget {
  final List<_Dest> dests;
  final int index;
  final bool extended;
  final ValueChanged<int> onSelect;
  const _Sidebar({required this.dests, required this.index, required this.extended, required this.onSelect});

  @override
  Widget build(BuildContext context) {
    final cs = context.cs;
    final sections = <String>[];
    for (final d in dests) {
      if (!sections.contains(d.section)) sections.add(d.section);
    }
    return AnimatedContainer(
      duration: kMed,
      curve: kEase,
      width: extended ? 272 : 80,
      decoration: BoxDecoration(
        color: context.isDark ? const Color(0xFF0B0B0D) : Colors.white,
        border: Border(right: BorderSide(color: cs.outlineVariant)),
      ),
      child: SafeArea(
        child: Column(children: [
          Padding(
            padding: EdgeInsets.fromLTRB(extended ? 20 : 0, 22, extended ? 20 : 0, 14),
            child: Row(mainAxisAlignment: extended ? MainAxisAlignment.start : MainAxisAlignment.center, children: [
              BrandLogo(size: extended ? 30 : 34, wordmark: extended),
            ]),
          ),
          Expanded(
            child: ListView(
              padding: EdgeInsets.symmetric(horizontal: extended ? 12 : 10, vertical: 4),
              children: [
                for (final sec in sections) ...[
                  if (extended)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 14, 12, 6),
                      child: Text(sec, style: context.tt.labelMedium?.copyWith(color: cs.onSurfaceVariant)),
                    )
                  else
                    const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: Divider()),
                  for (var i = 0; i < dests.length; i++)
                    if (dests[i].section == sec)
                      _NavItem(dest: dests[i], selected: i == index, extended: extended, onTap: () => onSelect(i), badge: i == 0),
                ],
              ],
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(extended ? 12 : 0, 8, extended ? 12 : 0, 14),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const _ConnectionPill(),
              const SizedBox(height: 10),
              _UserTile(onSignOut: () => Api.I.logout(), compact: !extended),
            ]),
          ),
        ]),
      ),
    );
  }
}

class _NavItem extends StatefulWidget {
  final _Dest dest;
  final bool selected, extended, badge;
  final VoidCallback onTap;
  const _NavItem({required this.dest, required this.selected, required this.extended, required this.onTap, required this.badge});

  @override
  State<_NavItem> createState() => _NavItemState();
}

class _NavItemState extends State<_NavItem> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final cs = context.cs;
    final sel = widget.selected;
    final fg = sel ? cs.onSurface : cs.onSurfaceVariant;
    final bg = sel ? cs.surfaceContainer : (_hover ? cs.onSurface.withValues(alpha: 0.05) : Colors.transparent);
    final icon = _AlertBadge(show: widget.badge, child: Icon(sel ? widget.dest.iconOn : widget.dest.icon, color: sel ? context.pal.accent : fg, size: 20));

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Tooltip(
        message: widget.extended ? '' : widget.dest.label,
        child: MouseRegion(
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            child: AnimatedContainer(
              duration: kFast,
              curve: kEase,
              height: 40,
              padding: EdgeInsets.symmetric(horizontal: widget.extended ? 10 : 0),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(Radii.md),
                border: Border.all(color: sel ? context.line : Colors.transparent),
              ),
              child: Row(
                mainAxisAlignment: widget.extended ? MainAxisAlignment.start : MainAxisAlignment.center,
                children: [
                  icon,
                  if (widget.extended) ...[
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(widget.dest.label,
                          overflow: TextOverflow.ellipsis,
                          style: context.tt.labelLarge?.copyWith(color: fg)),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
