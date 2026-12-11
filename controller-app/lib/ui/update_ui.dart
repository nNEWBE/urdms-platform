import 'package:flutter/material.dart';

import '../core/app_update.dart';
import '../core/version.dart';
import 'kit.dart';
import 'theme.dart';

/// Slim banner shown above the page whenever a newer build is published; hidden otherwise.
class UpdateBanner extends StatelessWidget {
  const UpdateBanner({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AppUpdater.I,
      builder: (context, _) {
        final u = AppUpdater.I;
        final r = u.available;
        return AnimatedSize(
          duration: kMed,
          curve: kEase,
          child: r == null || !u.canInstallHere
              ? const SizedBox(width: double.infinity)
              : Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
                  child: BorderBeam(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      decoration: BoxDecoration(color: context.cs.surfaceContainer, borderRadius: BorderRadius.circular(Radii.lg)),
                      child: Row(children: [
                        Icon(Icons.system_update_alt_rounded, size: 20, color: context.pal.accent),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text('Version ${r.version} is available', style: context.tt.titleSmall),
                            Text(
                              u.error != null
                                  ? u.error!
                                  : u.installing && u.progress != null
                                      ? downloadText(u, r)
                                      : 'You have $kAppVersion. Updating takes a minute and the app restarts.',
                              style: context.tt.bodySmall?.copyWith(color: u.error != null ? context.pal.danger : null),
                            ),
                          ]),
                        ),
                        const SizedBox(width: 8),
                        AppButton('What\'s new', variant: BtnVariant.ghost, compact: true, onPressed: () => showUpdateDialog(context)),
                        const SizedBox(width: 4),
                        AppButton('Update', compact: true, busy: u.installing, onPressed: u.install),
                      ]),
                    ),
                  ),
                ),
        );
      },
    );
  }
}

/// "Downloading 12.3 of 51.4 MB · 24%", or "Installing…" once everything is downloaded.
String downloadText(AppUpdater u, AppRelease r) {
  final p = u.progress ?? 0;
  if (p >= 1) return 'Installing… the app restarts in a moment';
  final mb = r.size / 1048576;
  return r.size > 0
      ? 'Downloading ${(mb * p).toStringAsFixed(1)} of ${mb.toStringAsFixed(1)} MB · ${(p * 100).round()}%'
      : 'Downloading… ${(p * 100).round()}%';
}

/// The pop-up: what changed and a button to install now or later.
Future<void> showUpdateDialog(BuildContext context) {
  final r = AppUpdater.I.available;
  if (r == null) return Future.value();
  AppUpdater.I.markAnnounced();
  return showAppDialog<void>(
    context,
    title: 'URDMS ${r.version} is ready',
    description: 'You are on $kAppVersion.',
    body: ListenableBuilder(
      listenable: AppUpdater.I,
      builder: (c, _) {
        final u = AppUpdater.I;
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          if (r.notes.trim().isNotEmpty)
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: c.cs.surfaceContainer, borderRadius: BorderRadius.circular(Radii.md), border: Border.all(color: c.line)),
              child: Text(r.notes.trim(), style: c.tt.bodyMedium),
            )
          else
            Text('Improvements and fixes. The app downloads the new version, installs it and restarts by itself.', style: c.tt.bodyMedium),
          if (u.installing) ...[
            const SizedBox(height: 14),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(minHeight: 8, value: (u.progress ?? 0) >= 1 ? null : u.progress),
            ),
            const SizedBox(height: 8),
            Text(downloadText(u, r), style: c.tt.bodySmall),
          ],
          if (u.error != null) ...[
            const SizedBox(height: 10),
            Text(u.error!, style: c.tt.bodySmall?.copyWith(color: c.pal.danger)),
          ],
        ]);
      },
    ),
    actions: [
      Builder(builder: (c) => AppButton('Later', variant: BtnVariant.outline, onPressed: () { AppUpdater.I.remindLater(); Navigator.pop(c); })),
      Builder(builder: (c) => ListenableBuilder(
            listenable: AppUpdater.I,
            builder: (_, _) => AppButton('Update now', icon: Icons.download_rounded, busy: AppUpdater.I.installing, onPressed: AppUpdater.I.install),
          )),
    ],
  );
}
