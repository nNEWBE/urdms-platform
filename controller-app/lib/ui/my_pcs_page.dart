import 'package:flutter/material.dart';

import '../core/live.dart';
import 'device_page.dart';
import 'kit.dart';
import 'remote_page.dart';
import 'theme.dart';
import 'widgets.dart';

/// Home of a client account: the PCs assigned to them, each with a live preview and a Connect button.
/// A client sees nothing else; the server only sends them these devices.
class MyPcsPage extends StatelessWidget {
  const MyPcsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Live.I,
      builder: (context, _) {
        final list = Live.I.sortedDevices;
        final online = list.where((d) => d['online'] == true).length;
        return ListView(padding: pagePadding(context), children: [
          PageHeader('My PCs',
              subtitle: list.isEmpty ? 'Nothing assigned to you yet' : '$online of ${list.length} online'),
          if (list.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 24),
              child: EmptyState(
                  Live.I.status == 'connected' ? Icons.computer_outlined : Icons.sync_rounded,
                  Live.I.status == 'connected'
                      ? 'No PCs are assigned to your account. Ask an administrator to assign one.'
                      : 'Connecting…'),
            )
          else
            LayoutBuilder(builder: (context, c) {
              final cols = c.maxWidth >= 1000 ? 3 : (c.maxWidth >= 620 ? 2 : 1);
              final w = (c.maxWidth - (cols - 1) * 14) / cols;
              return Wrap(spacing: 14, runSpacing: 14, children: [
                for (var i = 0; i < list.length; i++)
                  SizedBox(width: w, child: FadeSlideIn(delay: FadeSlideIn.stagger(i, stepMs: 60), child: _MyPc(d: list[i]))),
              ]);
            }),
        ]);
      },
    );
  }
}

class _MyPc extends StatelessWidget {
  final Map<String, dynamic> d;
  const _MyPc({required this.d});

  @override
  Widget build(BuildContext context) {
    final id = d['id'] as int;
    final online = d['online'] == true;
    return Lift(
      child: Container(
        decoration: BoxDecoration(gradient: cardGradient(context), borderRadius: BorderRadius.circular(Radii.lg), border: Border.all(color: context.line)),
        clipBehavior: Clip.antiAlias,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          AspectRatio(
            aspectRatio: 16 / 9,
            child: Stack(fit: StackFit.expand, children: [
              Container(color: const Color(0xFF05070C)),
              if (online)
                ThumbBuilder(
                  id: id,
                  builder: (_, img, _) => AnimatedSwitcher(
                    duration: kMed,
                    child: img == null
                        ? const Skeleton(key: ValueKey('sk'), radius: BorderRadius.zero, onDark: true)
                        : Image.memory(img, key: const ValueKey('img'), fit: BoxFit.contain, gaplessPlayback: true, cacheWidth: 640, filterQuality: FilterQuality.low),
                  ),
                )
              else
                Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.power_settings_new_rounded, color: Colors.white.withValues(alpha: 0.3), size: 32),
                    const SizedBox(height: 4),
                    Text('Offline', style: TextStyle(color: Colors.white.withValues(alpha: 0.4), fontSize: 12)),
                  ]),
                ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text(d['name']?.toString() ?? 'PC', style: context.tt.titleMedium, overflow: TextOverflow.ellipsis)),
                AppBadge(online ? 'Online' : 'Offline', tone: online ? BadgeTone.success : BadgeTone.neutral, dot: true),
              ]),
              const SizedBox(height: 2),
              Text(
                online ? 'Using ${(d['foregroundApp'] ?? 'nothing in particular')}' : 'Last seen ${fmtTime(d['lastSeen'])}',
                style: context.tt.bodySmall,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 14),
              Row(children: [
                Expanded(
                  child: AppButton('Connect',
                      icon: Icons.mouse_rounded,
                      onPressed: online ? () => Navigator.push(context, MaterialPageRoute(builder: (_) => RemotePage(deviceId: id, control: true))) : null),
                ),
                const SizedBox(width: 8),
                AppButton('Details',
                    variant: BtnVariant.outline,
                    onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => DevicePage(deviceId: id)))),
              ]),
            ]),
          ),
        ]),
      ),
    );
  }
}
