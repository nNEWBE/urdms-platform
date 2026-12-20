import 'package:flutter/material.dart';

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
