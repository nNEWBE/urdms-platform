import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Live notification for exam violations, shown anywhere in the console. Call from the shell's event listener.
class ExamAlerts {
  ExamAlerts._();
  static const _win = MethodChannel('urdms/window');
  static final Map<String, DateTime> _recent = {};
  static Timer? _dismissTimer;

  static bool get _onWindows => !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  /// Posts a native Windows notification when running on Windows; returns true if handled natively.
  static bool notifyWindows(String title, String body, {bool warning = true}) {
    if (!_onWindows) return false;
    _win.invokeMethod('notify', {
      'title': title,
      'body': body,
      'warning': warning,
    }).catchError((_) {});
    return true;
  }

  /// Clears any pending in-app exam alert banners and native tray notification state (e.g. when an exam ends).
  static void clear([BuildContext? context]) {
    _dismissTimer?.cancel();
    _dismissTimer = null;
    _recent.clear();
    if (_onWindows) {
      _win.invokeMethod('clearNotifications').catchError((_) {});
    }
    if (context != null) {
      ScaffoldMessenger.maybeOf(context)?.clearSnackBars();
    }
  }

  /// Sends a Windows native notification on desktop (never a sticky red SnackBar inside the UI),
  /// or a brief auto-clearing SnackBar on web/mobile.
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
    final key = '${m['deviceId']}|${m['kind'] ?? m['type']}|${m['detail']}';
    if (_recent.containsKey(key)) return;
    _recent[key] = now;

    final device = '${m['deviceName'] ?? 'Lab PC'}';
    final detail = '${m['detail'] ?? 'Exam rule triggered'}';

    if (_onWindows) {
      _win.invokeMethod('notify', {
        'title': 'URDMS Exam Alert — $device',
        'body': detail,
        'warning': true,
      }).catchError((_) {});
      return;
    }

    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    final cs = Theme.of(context).colorScheme;
    messenger.clearSnackBars();
    _dismissTimer?.cancel();
    messenger.showSnackBar(
      SnackBar(
        backgroundColor: const Color(0xFFB3261E),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 4),
        content: Row(
          children: [
            const Icon(Icons.gpp_maybe_rounded, color: Colors.white, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'EXAM  $device: $detail',
                style: TextStyle(
                  color: cs.onError,
                  fontWeight: FontWeight.w600,
                ),
                maxLines: 2,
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
                onPressed: () {
                  _dismissTimer?.cancel();
                  messenger.hideCurrentSnackBar();
                  onOpen();
                },
              ),
      ),
    );
    // Guarantee auto-dismiss even when a SnackBarAction is present.
    _dismissTimer = Timer(const Duration(seconds: 4), () {
      messenger.hideCurrentSnackBar();
    });
  }
}
