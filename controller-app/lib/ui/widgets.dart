import 'package:flutter/material.dart';

import '../core/api.dart';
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

void toast(BuildContext context, String msg, {bool error = false}) {
  final m = ScaffoldMessenger.maybeOf(context);
  m?.hideCurrentSnackBar();
  m?.showSnackBar(SnackBar(
    content: Text(msg, maxLines: 6, overflow: TextOverflow.ellipsis),
    backgroundColor: error ? Theme.of(context).colorScheme.error : null,
    behavior: SnackBarBehavior.floating,
  ));
}

Future<bool> confirm(BuildContext context, String title, String body, {String ok = 'Confirm', bool danger = false}) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(
          style: danger ? FilledButton.styleFrom(backgroundColor: Theme.of(c).colorScheme.error) : null,
          onPressed: () => Navigator.pop(c, true),
          child: Text(ok),
        ),
      ],
    ),
  );
  return r == true;
}

Future<String?> prompt(BuildContext context, String title, {String label = '', String initial = '', int maxLines = 1}) {
  final ctl = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 400,
        child: TextField(
          controller: ctl,
          autofocus: true,
          maxLines: maxLines,
          decoration: InputDecoration(labelText: label),
          onSubmitted: maxLines == 1 ? (v) => Navigator.pop(c, v) : null,
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, ctl.text), child: const Text('OK')),
      ],
    ),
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

class StatCard extends StatelessWidget {
  final String label;
  final String value;
  final IconData icon;
  final Color? color;
  const StatCard({super.key, required this.label, required this.value, required this.icon, this.color});

  @override
  Widget build(BuildContext context) {
    final c = color ?? context.cs.primary;
    final n = int.tryParse(value);
    return Card(
      margin: EdgeInsets.zero,
      child: LayoutBuilder(builder: (context, box) {
        final compact = box.maxWidth < 190;
        final style = (compact ? context.tt.headlineSmall : context.tt.headlineMedium)?.copyWith(height: 1.1);
        return Padding(
          padding: EdgeInsets.all(compact ? 12 : 16),
          child: Row(children: [
            Container(
              width: compact ? 38 : 46,
              height: compact ? 38 : 46,
              decoration: BoxDecoration(color: c.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(Radii.md)),
              child: Icon(icon, color: c, size: compact ? 20 : 24),
            ),
            SizedBox(width: compact ? 10 : 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                n != null ? AnimatedCount(n, style: style) : Text(value, style: style, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 2),
                Text(label, style: TextStyle(color: context.cs.onSurfaceVariant, fontSize: compact ? 12 : 13), overflow: TextOverflow.ellipsis),
              ]),
            ),
          ]),
        );
      }),
    );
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
    final p = context.pal;
    final c = switch (status) {
      'PENDING' => p.warning,
      'APPROVED' => p.info,
      'REJECTED' => p.danger,
      'COMPLETED' => p.success,
      'OK' => p.success,
      'FAILED' => p.danger,
      'OFFLINE' => context.cs.outline,
      _ => p.accent,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(color: c.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(20)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 6, height: 6, decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
        const SizedBox(width: 6),
        Text(status[0] + status.substring(1).toLowerCase(), style: TextStyle(color: c, fontSize: 12, fontWeight: FontWeight.w700)),
      ]),
    );
  }
}

class EmptyState extends StatelessWidget {
  final IconData icon;
  final String text;
  const EmptyState(this.icon, this.text, {super.key});

  @override
  Widget build(BuildContext context) => Center(
        child: FadeSlideIn(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Container(
                width: 84,
                height: 84,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [context.cs.primary.withValues(alpha: 0.18), context.pal.accent.withValues(alpha: 0.10)],
                  ),
                ),
                child: Icon(icon, size: 38, color: context.cs.primary),
              ),
              const SizedBox(height: 18),
              Text(text, textAlign: TextAlign.center, style: TextStyle(color: context.cs.onSurfaceVariant, height: 1.5)),
            ]),
          ),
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
          padding: EdgeInsets.only(top: narrow ? 0 : 2),
          child: Text(subtitle!, style: TextStyle(color: context.cs.onSurfaceVariant, fontSize: narrow ? 14 : 14)),
        ),
    ]);
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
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

/// Thin animated usage bar (CPU / RAM). Colour shifts as it fills.
class MiniBar extends StatelessWidget {
  final double value;
  final double height;
  const MiniBar(this.value, {super.key, this.height = 6});

  @override
  Widget build(BuildContext context) {
    final v = value.clamp(0.0, 1.0);
    final p = context.pal;
    final c = v > 0.9 ? p.danger : (v > 0.7 ? p.warning : p.success);
    return ClipRRect(
      borderRadius: BorderRadius.circular(height),
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: v),
        duration: kSlow,
        curve: kEase,
        builder: (_, x, _) => Stack(children: [
          Container(height: height, color: context.cs.outlineVariant),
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
