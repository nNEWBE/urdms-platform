import 'package:flutter/material.dart';

import '../../core/api.dart';
import '../../core/share/file_io.dart';
import '../../core/share/share_service.dart';
import '../../core/share/transfer.dart';
import '../../main.dart' show navigatorKey;
import '../kit.dart';
import '../theme.dart';
import '../widgets.dart';

/// One-time start-up hook (call from main after the session is restored): keeps the share connection alive
/// while signed in and pops a request dialog wherever the user happens to be in the app.
void initShare() {
  final s = ShareService.I;
  s.onIncoming = _showIncoming;
  s.attach();
  s.events.listen((e) {
    switch (e['type']) {
      case 'notice_new':
        _say('New notice: ${e['notice']['title']}');
      case 'assignment_new':
        _say('New assignment: ${e['assignment']['title']}');
      case 'help_new':
        if (Api.I.isStaff) _say('${e['help']['student']} needs help: ${e['help']['message']}');
      case 'help_update':
        _say('Your teacher replied to your help request');
      case 'submission_new':
        _say('${e['student']} handed in ${e['title']}${e['late'] == true ? ' (late)' : ''}');
      case 'relay_incoming':
        _say('New file from ${e['file']['owner']}: ${e['file']['name']} (Share > Inbox)');
      case 'classfile_new':
        _say('New class file: ${e['name']}');
    }
  });
}

void _say(String m) {
  final c = navigatorKey.currentContext;
  if (c != null && c.mounted) toast(c, m);
}

void _showIncoming(Incoming inc) {
  final c = navigatorKey.currentContext;
  if (c == null) {
    ShareService.I.respond(inc, false);
    return;
  }
  showAppDialog<void>(
    c,
    title: '${inc.fromUser} wants to send you ${inc.files.length == 1 ? 'a file' : '${inc.files.length} files'}',
    description: 'From ${inc.fromDevice.isEmpty ? 'another device' : inc.fromDevice} · ${humanSize(inc.total)}',
    body: Builder(builder: (ctx) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        for (final f in inc.files.take(6))
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(children: [
              Icon(f.risky ? Icons.warning_amber_rounded : Icons.insert_drive_file_outlined, size: 18, color: f.risky ? ctx.pal.warning : null),
              const SizedBox(width: 8),
              Expanded(child: Text(f.name, overflow: TextOverflow.ellipsis)),
              Text(humanSize(f.size), style: ctx.tt.bodySmall),
            ]),
          ),
        if (inc.files.length > 6) Text('and ${inc.files.length - 6} more', style: ctx.tt.bodySmall),
        if (inc.anyRisky) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: ctx.pal.warning.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(Radii.md)),
            child: Row(children: [
              Icon(Icons.shield_outlined, size: 18, color: ctx.pal.warning),
              const SizedBox(width: 8),
              Expanded(child: Text('This kind of file can run programs. Only accept it if you know and trust the sender. URDMS does not scan files for viruses.', style: ctx.tt.bodySmall)),
            ]),
          ),
        ],
      ]);
    }),
    actions: [
      Builder(builder: (d) => AppButton('Decline', variant: BtnVariant.outline, onPressed: () {
            ShareService.I.respond(inc, false);
            Navigator.pop(d);
          })),
      Builder(builder: (d) => AppButton('Accept', icon: Icons.download_rounded, onPressed: () {
            ShareService.I.respond(inc, true);
            Navigator.pop(d);
          })),
    ],
  );
}
