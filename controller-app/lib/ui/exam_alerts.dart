import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'kit.dart';
import 'theme.dart';

/// One violation row (used by the exam page feed).
class ViolationTile extends StatelessWidget {
  final Map<String, dynamic> v;
  const ViolationTile(this.v, {super.key});

  @override
  Widget build(BuildContext context) {
    final sev = '${v['severity']}';
    final color = switch (sev) {
      'high' => context.pal.danger,
      'medium' => context.pal.warning,
      'info' => context.pal.info,
      _ => context.cs.onSurfaceVariant,
    };
    final at = DateTime.tryParse('${v['at']}')?.toLocal();
    final time = at == null
        ? ''
        : '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}:${at.second.toString().padLeft(2, '0')}';
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        border: Border(left: BorderSide(color: color, width: 3)),
        color: context.cs.surfaceContainer.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '${v['deviceName']}',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Text(
                time,
                style: context.mono(
                  size: 11,
                  color: context.cs.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            '${v['kind']}'.replaceAll('_', ' '),
            style: TextStyle(
              color: color,
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
            ),
          ),
          Text('${v['detail']}', style: const TextStyle(fontSize: 12.5)),
        ],
      ),
    );
  }
}

/// One-line activity row: severity icon, PC, event, time. Full text in the tooltip.
class ActivityRow extends StatelessWidget {
  final Map<String, dynamic> v;
  const ActivityRow(this.v, {super.key});

  @override
  Widget build(BuildContext context) {
    final sev = '${v['severity']}';
    final color = switch (sev) {
      'high' => context.pal.danger,
      'medium' => context.pal.warning,
      'info' => context.pal.info,
      _ => context.cs.onSurfaceVariant,
    };
    final icon = switch (sev) {
      'high' => Icons.gpp_bad_rounded,
      'medium' => Icons.warning_amber_rounded,
      'info' => Icons.info_outline_rounded,
      _ => Icons.circle_outlined,
    };
    final at = DateTime.tryParse('${v['at']}')?.toLocal();
    final time = at == null
        ? ''
        : '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}:${at.second.toString().padLeft(2, '0')}';
    final kind = '${v['kind']}'.replaceAll('_', ' ');
    final detail = '${v['detail'] ?? ''}';
    return Tooltip(
      message: '${v['deviceName']} · $kind\n$detail',
      waitDuration: const Duration(milliseconds: 400),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        child: Row(
          children: [
            Icon(icon, size: 16, color: color),
            const SizedBox(width: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 110),
              child: Text(
                '${v['deviceName']}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 12.5,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                detail.isEmpty ? kind : '$kind · $detail',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  color: context.cs.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              time,
              style: context.mono(size: 11, color: context.cs.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

/// Compact live activity feed (newest first, capped, lazily built). Only this panel rebuilds on new events.
class LiveActivityPanel extends StatefulWidget {
  final ValueListenable<List<Map<String, dynamic>>> feed;
  final int cap;
  const LiveActivityPanel({super.key, required this.feed, this.cap = 100});

  @override
  State<LiveActivityPanel> createState() => _LiveActivityPanelState();
}

class _LiveActivityPanelState extends State<LiveActivityPanel> {
  int _tab = 0; // 0 = alerts only, 1 = everything

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: ValueListenableBuilder<List<Map<String, dynamic>>>(
        valueListenable: widget.feed,
        builder: (context, all, _) {
          final alerts = <Map<String, dynamic>>[];
          for (final v in all) {
            if (v['severity'] != 'info') alerts.add(v);
          }
          final shown = _tab == 0 ? alerts : all;
          final n = shown.length < widget.cap ? shown.length : widget.cap;
          return AppCard(
            padding: EdgeInsets.zero,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 12, 8),
                  child: Row(
                    children: [
                      Text('Live activity', style: context.tt.titleSmall),
                      const SizedBox(width: 8),
                      if (alerts.isNotEmpty)
                        AppBadge('${alerts.length}', tone: BadgeTone.danger),
                      const Spacer(),
                      AppTabs(
                        labels: const ['Alerts', 'All'],
                        index: _tab,
                        onChanged: (i) => setState(() => _tab = i),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: context.line),
                Expanded(
                  child: shown.isEmpty
                      ? Center(
                          child: Text(
                            _tab == 0
                                ? 'No violations yet.'
                                : 'No activity yet.',
                            style: TextStyle(
                              color: context.cs.onSurfaceVariant,
                            ),
                          ),
                        )
                      : ListView.builder(
                          itemCount: n,
                          itemExtent: 34,
                          itemBuilder: (_, i) => ActivityRow(shown[i]),
                        ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// Live pop-up for exam violations, shown anywhere in the console. Call from the shell's event listener.
class ExamAlerts {
  ExamAlerts._();
  static final Map<String, DateTime> _recent = {};

  /// Shows a floating banner for a violation event; low-severity and info events are left to the feed.
  /// The same kind of alert from the same PC is shown at most once every 20 s (the exam page feed still lists each one).
  static void show(
    BuildContext context,
    Map<String, dynamic> m, {
    VoidCallback? onOpen,
  }) {
    final sev = '${m['severity']}';
    if (sev == 'info' || sev == 'low') return;
    final now = DateTime.now();
    _recent.removeWhere((_, t) => now.difference(t).inSeconds >= 20);
    final key = '${m['deviceId']}|${m['kind']}|${m['detail']}';
    if (_recent.containsKey(key)) return;
    _recent[key] = now;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    final cs = Theme.of(context).colorScheme;
    messenger.showSnackBar(
      SnackBar(
        backgroundColor: const Color(0xFFB3261E),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 6),
        content: Row(
          children: [
            const Icon(Icons.gpp_maybe_rounded, color: Colors.white, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'EXAM  ${m['deviceName']}: ${m['detail']}',
                style: TextStyle(
                  color: cs.onError,
                  fontWeight: FontWeight.w600,
                ),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        action: onOpen == null
            ? null
            : SnackBarAction(
                label: 'Open',
                textColor: Colors.white,
                onPressed: onOpen,
              ),
      ),
    );
  }
}
