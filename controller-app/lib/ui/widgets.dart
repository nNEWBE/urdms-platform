import 'package:flutter/material.dart';

import '../core/api.dart';
import 'kit.dart';
import 'theme.dart';

/// A page-specific primary action that the phone shell shows on its centre button.
class ShellAction {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  const ShellAction(this.icon, this.label, this.onTap);
}

/// Current page action (null = shell default). Only the owner that set it can clear it,
/// so a page leaving after the next one registered can't wipe the new action.
final ValueNotifier<ShellAction?> shellAction = ValueNotifier(null);
Object? _shellActionOwner;

void claimShellAction(State owner, ShellAction a) {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!owner.mounted) return;
    _shellActionOwner = owner;
    shellAction.value = a;
  });
}

void releaseShellAction(State owner) {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (_shellActionOwner == owner) {
      _shellActionOwner = null;
      shellAction.value = null;
    }
  });
}

/// Toast: ink pill with a status icon. Errors use the danger colour.
void toast(BuildContext context, String msg, {bool error = false}) {
  final m = ScaffoldMessenger.maybeOf(context);
  if (m == null) return;
  final cs = Theme.of(context).colorScheme;
  final pal = Theme.of(context).extension<AppPalette>()!;
  final fg = error ? cs.onError : cs.onPrimary;
  m.hideCurrentSnackBar();
  m.showSnackBar(SnackBar(
    backgroundColor: error ? pal.danger : cs.primary,
    behavior: SnackBarBehavior.floating,
    width: MediaQuery.sizeOf(context).width > 520 ? 460 : null,
    content: Row(children: [
      Icon(error ? Icons.error_outline_rounded : Icons.check_circle_outline_rounded, size: 18, color: fg),
      const SizedBox(width: 10),
      Expanded(child: Text(msg, maxLines: 6, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg, fontWeight: FontWeight.w500))),
    ]),
  ));
}

Future<bool> confirm(BuildContext context, String title, String body, {String ok = 'Confirm', bool danger = false}) async {
  final r = await showAppDialog<bool>(
    context,
    title: title,
    body: Text(body, style: context.tt.bodyMedium?.copyWith(color: context.cs.onSurfaceVariant)),
    width: 420,
    actions: [
      Builder(builder: (c) => AppButton('Cancel', variant: BtnVariant.outline, onPressed: () => Navigator.pop(c, false))),
      Builder(builder: (c) => AppButton(ok, variant: danger ? BtnVariant.destructive : BtnVariant.primary, onPressed: () => Navigator.pop(c, true))),
    ],
  );
  return r == true;
}

Future<String?> prompt(BuildContext context, String title, {String label = '', String initial = '', int maxLines = 1}) {
  final ctl = TextEditingController(text: initial);
  return showAppDialog<String>(
    context,
    title: title,
    width: 420,
    body: Builder(
        builder: (c) => AppField(label.isEmpty ? title : label,
            controller: ctl, autofocus: true, maxLines: maxLines, onSubmitted: maxLines == 1 ? (v) => Navigator.pop(c, v) : null)),
    actions: [
      Builder(builder: (c) => AppButton('Cancel', variant: BtnVariant.outline, onPressed: () => Navigator.pop(c))),
      Builder(builder: (c) => AppButton('OK', onPressed: () => Navigator.pop(c, ctl.text))),
    ],
  );
}

/// Runs an API call with a toast for errors; returns null on failure.
Future<T?> guard<T>(BuildContext context, Future<T> Function() fn, {String? success}) async {
  try {
    final r = await fn();
    if (success != null && context.mounted) toast(context, success);
    return r;
  } on ApiException catch (e) {
    if (context.mounted) toast(context, e.message, error: true);
  } catch (e) {
    if (context.mounted) toast(context, e.toString(), error: true);
  }
  return null;
}

/// Metric tile: small label on top, large tabular number, optional icon at the corner.
class StatCard extends StatelessWidget {
  final String label;
  final String value;
  final IconData icon;
  final Color? color;
  const StatCard({super.key, required this.label, required this.value, required this.icon, this.color});

  @override
  Widget build(BuildContext context) {
    final n = int.tryParse(value);
    return LayoutBuilder(builder: (context, box) {
      final compact = box.maxWidth < 190;
      final style = (compact ? context.tt.headlineSmall : context.tt.headlineMedium)?.copyWith(
        height: 1.1);
      return Container(
        padding: EdgeInsets.all(compact ? 12 : 16),
        decoration: BoxDecoration(color: context.cs.surface, borderRadius: BorderRadius.circular(Radii.lg), border: Border.all(color: context.line)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Row(children: [
            Expanded(child: Text(label, style: context.tt.bodySmall?.copyWith(fontSize: compact ? 12 : 13), overflow: TextOverflow.ellipsis)),
            Icon(icon, size: 16, color: color ?? context.cs.onSurfaceVariant),
          ]),
          SizedBox(height: compact ? 6 : 10),
          n != null ? AnimatedCount(n, style: style) : Text(value, style: style, overflow: TextOverflow.ellipsis),
        ]),
      );
    });
  }
}

class StatusDot extends StatelessWidget {
  final bool online;
  final double size;
  const StatusDot(this.online, {super.key, this.size = 10});

  @override
  Widget build(BuildContext context) => PulseDot(
        color: online ? context.pal.success : context.cs.outline.withValues(alpha: 0.6),
        size: size * 0.8,
        pulse: online,
      );
}

class StatusChip extends StatelessWidget {
  final String status;
  const StatusChip(this.status, {super.key});

  @override
  Widget build(BuildContext context) {
    final tone = switch (status) {
      'PENDING' => BadgeTone.warning,
      'APPROVED' => BadgeTone.info,
      'REJECTED' => BadgeTone.danger,
      'COMPLETED' => BadgeTone.success,
      'OK' => BadgeTone.success,
      'FAILED' => BadgeTone.danger,
      'OFFLINE' => BadgeTone.neutral,
      'APP_USAGE' => BadgeTone.info,
      'SCREEN_STATE' => BadgeTone.accent,
      'SECURITY' => BadgeTone.warning,
      'NETWORK' => BadgeTone.info,
      'POLICY' => BadgeTone.accent,
      _ => BadgeTone.accent,
    };
    return AppBadge(status[0] + status.substring(1).toLowerCase(), tone: tone, dot: true);
  }
}

/// Empty state: quiet outlined icon tile, one line of text, optional action.
class EmptyState extends StatelessWidget {
  final IconData icon;
  final String text;
  final String? actionLabel;
  final VoidCallback? onAction;
  const EmptyState(this.icon, this.text, {super.key, this.actionLabel, this.onAction});

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            IconTile(icon, size: 48),
            const SizedBox(height: 16),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 340),
              child: Text(text, textAlign: TextAlign.center, style: context.tt.bodyMedium?.copyWith(color: context.cs.onSurfaceVariant, height: 1.5)),
            ),
            if (actionLabel != null) ...[
              const SizedBox(height: 16),
              AppButton(actionLabel!, variant: BtnVariant.outline, compact: true, onPressed: onAction),
            ],
          ]),
        ),
      );
}

/// Page title with optional subtitle and trailing actions. The title is hidden on phones, where the top bar shows it.
class PageHeader extends StatelessWidget {
  final String title;
  final String? subtitle;
  final List<Widget> actions;
  const PageHeader(this.title, {super.key, this.subtitle, this.actions = const []});

  @override
  Widget build(BuildContext context) {
    final narrow = MediaQuery.sizeOf(context).width < 700;
    final text = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (!narrow) Text(title, style: context.tt.headlineSmall),
      if (subtitle != null)
        Padding(
          padding: EdgeInsets.only(top: narrow ? 0 : 4),
          child: Text(subtitle!, style: context.tt.bodyMedium?.copyWith(color: context.cs.onSurfaceVariant)),
        ),
    ]);
    return Padding(
      padding: EdgeInsets.only(bottom: narrow ? 14 : 20),
      child: SizedBox(
        width: double.infinity,
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          runSpacing: 12,
          spacing: 16,
          children: [text, if (actions.isNotEmpty) Wrap(spacing: 8, runSpacing: 8, children: actions)],
        ),
      ),
    );
  }
}

/// Thin usage bar (CPU / RAM). Flat fill; colour steps at 70% and 90%.
class MiniBar extends StatelessWidget {
  final double value;
  final double height;
  const MiniBar(this.value, {super.key, this.height = 4});

  @override
  Widget build(BuildContext context) {
    final v = value.clamp(0.0, 1.0);
    final p = context.pal;
    final c = v > 0.9 ? p.danger : (v > 0.7 ? p.warning : context.cs.onSurface);
    return ClipRRect(
      borderRadius: BorderRadius.circular(height),
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: v),
        duration: kSlow,
        curve: kEase,
        builder: (_, x, _) => Stack(children: [
          Container(height: height, color: context.cs.surfaceContainerHighest),
          FractionallySizedBox(widthFactor: x, child: Container(height: height, color: c)),
        ]),
      ),
    );
  }
}

String fmtTime(dynamic iso) {
  if (iso == null) return '-';
  final t = DateTime.tryParse(iso.toString())?.toLocal();
  if (t == null) return iso.toString();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
}

/// Consistent outer padding for scrolling pages: roomier on desktop, tight on phones.
EdgeInsets pagePadding(BuildContext context) {
  final narrow = MediaQuery.sizeOf(context).width < 700;
  return narrow ? const EdgeInsets.fromLTRB(16, 4, 16, 24) : const EdgeInsets.fromLTRB(28, 28, 28, 32);
}
