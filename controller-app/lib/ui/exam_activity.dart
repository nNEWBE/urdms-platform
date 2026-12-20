import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'kit.dart';
import 'theme.dart';

/// Plain-language title and icon for an exam event kind sent by the PCs or the server.
({String title, IconData icon}) examEventLabel(String kind) => switch (kind) {
  'EXAM_STARTED' => (title: 'Exam lock started', icon: Icons.lock_rounded),
  'EXAM_ENDED' => (title: 'Exam lock removed', icon: Icons.lock_open_rounded),
  'STARTUP_CLEANUP' => (
    title: 'Closed programs that were open at the start',
    icon: Icons.cleaning_services_rounded,
  ),
  'APP_BLOCKED' => (title: 'Blocked an app', icon: Icons.block_rounded),
  'SITE_BLOCKED' => (
    title: 'Blocked a website',
    icon: Icons.public_off_rounded,
  ),
  'NEW_TAB_BLOCKED' => (
    title: 'Blocked a new browser tab',
    icon: Icons.tab_unselected_rounded,
  ),
  'TAB_LIMIT' => (title: 'Too many browser tabs', icon: Icons.tab_rounded),
  'TASKMGR_ATTEMPT' => (
    title: 'Tried to open Task Manager',
    icon: Icons.monitor_heart_outlined,
  ),
  'SHELL_ATTEMPT' => (
    title: 'Tried to open a command prompt',
    icon: Icons.terminal_rounded,
  ),
  'SHUTDOWN_ATTEMPT' => (
    title: 'Tried to shut down or restart',
    icon: Icons.power_settings_new_rounded,
  ),
  'KEY_BLOCKED' => (
    title: 'Blocked a keyboard shortcut',
    icon: Icons.keyboard_rounded,
  ),
  'MINIMIZE_ATTEMPT' => (
    title: 'Minimised the exam app',
    icon: Icons.minimize_rounded,
  ),
  'FOCUS_LOST' => (
    title: 'Left the exam window',
    icon: Icons.open_in_new_rounded,
  ),
  'NETWORK_LOST' => (
    title: 'Network disconnected',
    icon: Icons.wifi_off_rounded,
  ),
  'NETWORK_RESTORED' => (
    title: 'Network reconnected',
    icon: Icons.wifi_rounded,
  ),
  'DEVICE_OFFLINE' => (title: 'PC went offline', icon: Icons.cloud_off_rounded),
  'DEVICE_ONLINE' => (title: 'PC back online', icon: Icons.cloud_done_rounded),
  'PC_RESTARTED' => (
    title: 'PC was restarted',
    icon: Icons.restart_alt_rounded,
  ),
  'AGENT_KILLED' => (
    title: 'Monitoring agent was stopped',
    icon: Icons.report_rounded,
  ),
  _ => (
    title: kind.isEmpty
        ? 'Event'
        : '${kind[0]}${kind.substring(1).toLowerCase()}'.replaceAll('_', ' '),
    icon: Icons.circle_outlined,
  ),
};

Color examSeverityColor(BuildContext context, String severity) =>
    switch (severity) {
      'high' => context.pal.danger,
      'medium' => context.pal.warning,
      'info' => context.pal.info,
      _ => context.cs.onSurfaceVariant,
    };

bool _isAlert(Map<String, dynamic> v) => v['severity'] != 'info';

String _two(int n) => n.toString().padLeft(2, '0');

/// The exam activity log: every event from the PCs, filterable by PC and severity, as a timeline or grouped by PC.
/// The selected PC is controlled by the page so a PC card can open the log already filtered to that PC.
class ExamActivityLog extends StatefulWidget {
  final ValueListenable<List<Map<String, dynamic>>> feed;

  /// PCs that belong in the PC filter even before they have any events (id, name).
  final List<({int id, String name})> pcs;
  final int? selectedPc;
  final ValueChanged<int?> onSelectPc;
  final String title;

  const ExamActivityLog({
    super.key,
    required this.feed,
    required this.pcs,
    required this.selectedPc,
    required this.onSelectPc,
    this.title = 'Activity log',
  });

  @override
  State<ExamActivityLog> createState() => _ExamActivityLogState();
}

class _ExamActivityLogState extends State<ExamActivityLog> {
  bool _alertsOnly = false;
  bool _byPc = false;
  final _q = TextEditingController();

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: ValueListenableBuilder<List<Map<String, dynamic>>>(
        valueListenable: widget.feed,
        builder: (context, all, _) {
          // PC list: the exam's PCs first, then any other PC that appears in the events.
          final names = <int, String>{for (final p in widget.pcs) p.id: p.name};
          final total = <int, int>{}, alerts = <int, int>{};
          for (final v in all) {
            final id = v['deviceId'];
            if (id is! int) continue;
            names.putIfAbsent(id, () => '${v['deviceName'] ?? 'PC $id'}');
            total.update(id, (x) => x + 1, ifAbsent: () => 1);
            if (_isAlert(v)) alerts.update(id, (x) => x + 1, ifAbsent: () => 1);
          }
          final pcIds = names.keys.toList()
            ..sort((a, b) {
              final d = (alerts[b] ?? 0) - (alerts[a] ?? 0);
              return d != 0
                  ? d
                  : names[a]!.toLowerCase().compareTo(names[b]!.toLowerCase());
            });
          final pc = names.containsKey(widget.selectedPc)
              ? widget.selectedPc
              : null;
          final q = _q.text.trim().toLowerCase();
          final shown = [
            for (final v in all)
              if ((pc == null || v['deviceId'] == pc) &&
                  (!_alertsOnly || _isAlert(v)) &&
                  (q.isEmpty ||
                      '${v['deviceName']} ${examEventLabel('${v['kind']}').title} ${v['detail']}'
                          .toLowerCase()
                          .contains(q)))
                v,
          ];
          final alertTotal = all.where(_isAlert).length;
          final wide = MediaQuery.sizeOf(context).width >= 900;

          final toolbar = Wrap(
            spacing: 10,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (!wide)
                _PcDropdown(
                  ids: pcIds,
                  names: names,
                  alerts: alerts,
                  value: pc,
                  onChanged: widget.onSelectPc,
                ),
              SizedBox(
                width: 240,
                child: TextField(
                  controller: _q,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    isDense: true,
                    prefixIcon: Icon(Icons.search_rounded, size: 18),
                    hintText: 'Search events',
                  ),
                ),
              ),
              AppTabs(
                labels: ['All events', 'Alerts ($alertTotal)'],
                index: _alertsOnly ? 1 : 0,
                onChanged: (i) => setState(() => _alertsOnly = i == 1),
              ),
              if (pc == null)
                AppTabs(
                  labels: const ['Timeline', 'By PC'],
                  index: _byPc ? 1 : 0,
                  onChanged: (i) => setState(() => _byPc = i == 1),
                ),
            ],
          );

          final Widget list;
          if (shown.isEmpty) {
            list = Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.event_note_outlined,
                    size: 36,
                    color: context.cs.onSurfaceVariant,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    all.isEmpty
                        ? 'No activity yet. Events from the PCs show up here as they happen.'
                        : 'No events match these filters.',
                    style: TextStyle(color: context.cs.onSurfaceVariant),
                  ),
                ],
              ),
            );
          } else if (_byPc && pc == null) {
            final groups = <int, List<Map<String, dynamic>>>{};
            for (final v in shown) {
              final id = v['deviceId'];
              if (id is int) groups.putIfAbsent(id, () => []).add(v);
            }
            final ids = pcIds.where(groups.containsKey).toList();
            list = ListView.builder(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
              itemCount: ids.length,
              itemBuilder: (_, i) => _PcGroup(
                name: names[ids[i]]!,
                events: groups[ids[i]]!,
                alerts: groups[ids[i]]!.where(_isAlert).length,
                onOpen: () => widget.onSelectPc(ids[i]),
              ),
            );
          } else {
            // Timeline, newest first, with a heading whenever the day changes.
            final rows = <Object>[];
            String? lastDay;
            for (final v in shown) {
              final at = DateTime.tryParse('${v['at']}')?.toLocal();
              final day = at == null
                  ? ''
                  : '${at.year}-${_two(at.month)}-${_two(at.day)}';
              if (day != lastDay && day.isNotEmpty) rows.add(day);
              lastDay = day;
              rows.add(v);
            }
            list = ListView.builder(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
              itemCount: rows.length,
              itemBuilder: (_, i) {
                final r = rows[i];
                if (r is String) return _DayHeading(r);
                return _EventRow(r as Map<String, dynamic>, showPc: pc == null);
              },
            );
          }

          final main = ExamPanel(
            padding: EdgeInsets.zero,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              pc == null
                                  ? widget.title
                                  : '${widget.title} · ${names[pc]}',
                              style: context.tt.titleMedium,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          Text(
                            '${shown.length} event${shown.length == 1 ? '' : 's'}',
                            style: context.tt.bodySmall,
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      toolbar,
                    ],
                  ),
                ),
                Divider(height: 1, color: context.line),
                Expanded(child: list),
              ],
            ),
          );
          if (!wide) return main;
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: 240,
                child: _PcSidebar(
                  ids: pcIds,
                  names: names,
                  total: total,
                  alerts: alerts,
                  allCount: all.length,
                  value: pc,
                  onChanged: widget.onSelectPc,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(child: main),
            ],
          );
        },
      ),
    );
  }
}

class _PcSidebar extends StatelessWidget {
  final List<int> ids;
  final Map<int, String> names;
  final Map<int, int> total, alerts;
  final int allCount;
  final int? value;
  final ValueChanged<int?> onChanged;
  const _PcSidebar({
    required this.ids,
    required this.names,
    required this.total,
    required this.alerts,
    required this.allCount,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    Widget item(int? id, String label, int count, int alertCount) {
      final sel = value == id;
      return Padding(
        padding: const EdgeInsets.only(bottom: 2),
        child: Material(
          color: sel ? context.cs.surfaceContainer : Colors.transparent,
          borderRadius: BorderRadius.circular(Radii.md),
          child: InkWell(
            borderRadius: BorderRadius.circular(Radii.md),
            onTap: () => onChanged(id),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
              child: Row(
                children: [
                  Icon(
                    id == null
                        ? Icons.dashboard_outlined
                        : Icons.desktop_windows_outlined,
                    size: 16,
                    color: sel
                        ? context.cs.onSurface
                        : context.cs.onSurfaceVariant,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.tt.labelLarge?.copyWith(
                        color: sel
                            ? context.cs.onSurface
                            : context.cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                  if (alertCount > 0)
                    AppBadge('$alertCount', tone: BadgeTone.danger)
                  else
                    Text('$count', style: context.tt.bodySmall),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return ExamPanel(
      padding: const EdgeInsets.all(8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
            child: Text('PCs', style: context.tt.titleSmall),
          ),
          item(null, 'All PCs', allCount, 0),
          Divider(height: 12, color: context.line),
          Expanded(
            child: ListView(
              children: [
                for (final id in ids)
                  item(id, names[id]!, total[id] ?? 0, alerts[id] ?? 0),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PcDropdown extends StatelessWidget {
  final List<int> ids;
  final Map<int, String> names;
  final Map<int, int> alerts;
  final int? value;
  final ValueChanged<int?> onChanged;
  const _PcDropdown({
    required this.ids,
    required this.names,
    required this.alerts,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return DropdownButton<int?>(
      value: value,
      underline: const SizedBox.shrink(),
      items: [
        const DropdownMenuItem<int?>(value: null, child: Text('All PCs')),
        for (final id in ids)
          DropdownMenuItem<int?>(
            value: id,
            child: Text(
              '${names[id]}${(alerts[id] ?? 0) > 0 ? '  (${alerts[id]} alerts)' : ''}',
            ),
          ),
      ],
      onChanged: onChanged,
    );
  }
}

class _DayHeading extends StatelessWidget {
  final String day;
  const _DayHeading(this.day);

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final today = '${now.year}-${_two(now.month)}-${_two(now.day)}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 12, 4, 6),
      child: Text(
        day == today ? 'Today' : day,
        style: context.tt.labelMedium?.copyWith(
          color: context.cs.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// One event: time, a tinted severity icon, the plain-language title, the PC, and the full detail.
class _EventRow extends StatelessWidget {
  final Map<String, dynamic> v;
  final bool showPc;
  const _EventRow(this.v, {required this.showPc});

  @override
  Widget build(BuildContext context) {
    final color = examSeverityColor(context, '${v['severity']}');
    final label = examEventLabel('${v['kind']}');
    final at = DateTime.tryParse('${v['at']}')?.toLocal();
    final time = at == null
        ? ''
        : '${_two(at.hour)}:${_two(at.minute)}:${_two(at.second)}';
    final detail = '${v['detail'] ?? ''}'.trim();
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(10, 9, 12, 9),
      decoration: BoxDecoration(
        color: _isAlert(v) ? color.withValues(alpha: 0.05) : null,
        border: Border.all(color: context.line),
        borderRadius: BorderRadius.circular(Radii.md),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 64,
            child: Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                time,
                style: context.mono(
                  size: 11.5,
                  color: context.cs.onSurfaceVariant,
                ),
              ),
            ),
          ),
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.14),
              shape: BoxShape.circle,
            ),
            child: Icon(label.icon, size: 15, color: color),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 2,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      label.title,
                      style: context.tt.labelLarge?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (showPc)
                      AppBadge(
                        '${v['deviceName']}',
                        icon: Icons.desktop_windows_outlined,
                      ),
                  ],
                ),
                if (detail.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: SelectableText(
                      detail,
                      maxLines: 4,
                      style: context.tt.bodySmall?.copyWith(
                        color: context.cs.onSurfaceVariant,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A PC's events in the "By PC" view: a summary line and its latest events; tap to see only that PC.
class _PcGroup extends StatelessWidget {
  final String name;
  final List<Map<String, dynamic>> events;
  final int alerts;
  final VoidCallback onOpen;
  const _PcGroup({
    required this.name,
    required this.events,
    required this.alerts,
    required this.onOpen,
  });

  @override
  Widget build(BuildContext context) {
    const preview = 3;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(Radii.sm),
            onTap: onOpen,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
              child: Row(
                children: [
                  Icon(
                    Icons.desktop_windows_outlined,
                    size: 16,
                    color: context.cs.onSurfaceVariant,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      name,
                      style: context.tt.titleSmall,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (alerts > 0) ...[
                    AppBadge(
                      '$alerts alert${alerts == 1 ? '' : 's'}',
                      tone: BadgeTone.danger,
                    ),
                    const SizedBox(width: 6),
                  ],
                  Text(
                    '${events.length} event${events.length == 1 ? '' : 's'}',
                    style: context.tt.bodySmall,
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: context.cs.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
          for (final v in events.take(preview)) _EventRow(v, showPc: false),
          if (events.length > preview)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: onOpen,
                child: Text('Show all ${events.length} events for $name'),
              ),
            ),
        ],
      ),
    );
  }
}

/// Looks like [AppCard] but fills the height it is given, so children can use [Expanded]
/// (AppCard sizes itself to its content).
class ExamPanel extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  const ExamPanel({
    super.key,
    required this.child,
    this.padding = EdgeInsets.zero,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: padding,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        gradient: cardGradient(context),
        borderRadius: BorderRadius.circular(Radii.lg),
        border: Border.all(color: context.line),
      ),
      child: child,
    );
  }
}
