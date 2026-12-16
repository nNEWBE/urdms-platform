import 'package:flutter/material.dart';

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
    final time = at == null ? '' : '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}:${at.second.toString().padLeft(2, '0')}';
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(border: Border(left: BorderSide(color: color, width: 3)), color: context.cs.surfaceContainer.withValues(alpha: 0.5), borderRadius: BorderRadius.circular(8)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text('${v['deviceName']}', style: const TextStyle(fontWeight: FontWeight.w600), overflow: TextOverflow.ellipsis)),
          Text(time, style: context.mono(size: 11, color: context.cs.onSurfaceVariant)),
        ]),
        const SizedBox(height: 2),
        Text('${v['kind']}'.replaceAll('_', ' '), style: TextStyle(color: color, fontSize: 11.5, fontWeight: FontWeight.w700)),
        Text('${v['detail']}', style: const TextStyle(fontSize: 12.5)),
      ]),
    );
  }
}

/// Live pop-up for exam violations, shown anywhere in the console. Call from the shell's event listener.
class ExamAlerts {
  ExamAlerts._();
  static final Map<String, DateTime> _recent = {};

  /// Shows a floating banner for a violation event; low-severity and info events are left to the feed.
  /// The same kind of alert from the same PC is shown at most once every 20 s (the exam page feed still lists each one).
  static void show(BuildContext context, Map<String, dynamic> m, {VoidCallback? onOpen}) {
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
    messenger.showSnackBar(SnackBar(
      backgroundColor: const Color(0xFFB3261E),
      behavior: SnackBarBehavior.floating,
      duration: const Duration(seconds: 6),
      content: Row(children: [
        const Icon(Icons.gpp_maybe_rounded, color: Colors.white, size: 20),
        const SizedBox(width: 10),
        Expanded(child: Text('EXAM  ${m['deviceName']}: ${m['detail']}', style: TextStyle(color: cs.onError, fontWeight: FontWeight.w600), maxLines: 3, overflow: TextOverflow.ellipsis)),
      ]),
      action: onOpen == null ? null : SnackBarAction(label: 'Open', textColor: Colors.white, onPressed: onOpen),
    ));
  }
}
