import 'package:flutter/material.dart';

import 'theme.dart';

/// shadcn-style component layer: Button, Card, Field, Badge, Tabs, Dialog/Sheet, Row, Toast.
/// Everything reads tokens from theme.dart; nothing here hard-codes a colour.

// ------------------------------------------------------------------ brand

/// The URDMS mark: a 3x3 grid of lab seats with one device selected. Always on a near-black tile so it reads in both themes.
class BrandMark extends StatelessWidget {
  final double size;
  const BrandMark({super.key, this.size = 32});

  @override
  Widget build(BuildContext context) => CustomPaint(size: Size.square(size), painter: _MarkPainter());
}

class _MarkPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final u = size.width / 100;
    canvas.drawRRect(RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(24 * u)), Paint()..color = const Color(0xFF111113));
    canvas.drawRRect(RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(24 * u)).deflate(0.5),
        Paint()..color = const Color(0x24FFFFFF)..style = PaintingStyle.stroke..strokeWidth = 1);
    final dot = Paint()..color = const Color(0x62FFFFFF);
    for (final gx in const [28.0, 50.0, 72.0]) {
      for (final gy in const [28.0, 50.0, 72.0]) {
        if (gx == 72 && gy == 28) continue;
        canvas.drawCircle(Offset(gx * u, gy * u), 6 * u, dot);
      }
    }
    const teal = Color(0xFF2DD4BF);
    canvas.drawCircle(
        Offset(72 * u, 28 * u), 16 * u, Paint()..color = teal.withValues(alpha: 0.45)..style = PaintingStyle.stroke..strokeWidth = 2.6 * u);
    canvas.drawCircle(Offset(72 * u, 28 * u), 8.5 * u, Paint()..color = teal);
  }

  @override
  bool shouldRepaint(_MarkPainter old) => false;
}

/// Mark plus lowercase wordmark.
class BrandLogo extends StatelessWidget {
  final double size;
  final bool wordmark;
  const BrandLogo({super.key, this.size = 28, this.wordmark = true});

  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        BrandMark(size: size),
        if (wordmark) ...[
          SizedBox(width: size * 0.36),
          Text('urdms', style: context.tt.titleLarge?.copyWith(fontSize: size * 0.68, letterSpacing: -0.6, fontWeight: FontWeight.w600)),
        ],
      ]);
}

// ------------------------------------------------------------------ button

enum BtnVariant { primary, secondary, outline, ghost, destructive }

/// 44px tall by default (touch target), 36 when `compact`.
class AppButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final BtnVariant variant;
  final bool compact, busy, expand;
  const AppButton(this.label,
      {super.key, this.icon, this.onPressed, this.variant = BtnVariant.primary, this.compact = false, this.busy = false, this.expand = false});

  @override
  Widget build(BuildContext context) {
    final cs = context.cs;
    final (bg, fg, border) = switch (variant) {
      BtnVariant.primary => (cs.primary, cs.onPrimary, null as Color?),
      BtnVariant.secondary => (cs.surfaceContainer, cs.onSurface, null),
      BtnVariant.outline => (Colors.transparent, cs.onSurface, context.line),
      BtnVariant.ghost => (Colors.transparent, cs.onSurfaceVariant, null),
      BtnVariant.destructive => (context.pal.danger, cs.onError, null),
    };
    final enabled = onPressed != null && !busy;
    final h = compact ? 36.0 : 44.0;
    final child = Row(mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, children: [
      if (busy)
        SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: fg))
      else if (icon != null)
        Icon(icon, size: 18, color: fg),
      if (busy || icon != null) const SizedBox(width: 8),
      Flexible(child: Text(label, overflow: TextOverflow.ellipsis, style: context.tt.labelLarge?.copyWith(color: fg))),
    ]);
    return Opacity(
      opacity: onPressed == null && !busy ? 0.5 : 1,
      child: Material(
        color: bg,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.md), side: border == null ? BorderSide.none : BorderSide(color: border)),
        child: InkWell(
          onTap: enabled ? onPressed : null,
          borderRadius: BorderRadius.circular(Radii.md),
          hoverColor: fg.withValues(alpha: 0.10),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: h, minWidth: h),
            child: Padding(padding: EdgeInsets.symmetric(horizontal: compact ? 12 : 16, vertical: 8), child: child),
          ),
        ),
      ),
    );
  }
}

// ------------------------------------------------------------------ card

/// Flat surface with a hairline border. Optional title row and footer; `onTap` makes it interactive.
class AppCard extends StatelessWidget {
  final Widget child;
  final String? title;
  final String? description;
  final Widget? trailing;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  final bool muted;
  const AppCard({
    super.key,
    required this.child,
    this.title,
    this.description,
    this.trailing,
    this.padding = const EdgeInsets.all(16),
    this.onTap,
    this.muted = false,
  });

  @override
  Widget build(BuildContext context) {
    final body = Padding(
      padding: padding,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        if (title != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(title!, style: context.tt.titleMedium),
                  if (description != null) Padding(padding: const EdgeInsets.only(top: 2), child: Text(description!, style: context.tt.bodySmall)),
                ]),
              ),
              ?trailing,
            ]),
          ),
        child,
      ]),
    );
    return Container(
      decoration: BoxDecoration(
        color: muted ? context.cs.surfaceContainer.withValues(alpha: 0.5) : null,
        gradient: muted ? null : cardGradient(context),
        borderRadius: BorderRadius.circular(Radii.lg),
        border: Border.all(color: context.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: onTap == null ? body : InkWell(onTap: onTap, child: body),
    );
  }
}

// ------------------------------------------------------------------ field

/// Text input with the label above it (shadcn layout) instead of Material's floating label.
class AppField extends StatelessWidget {
  final String label;
  final TextEditingController? controller;
  final String? hint, helper;
  final IconData? icon;
  final bool obscure;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final Iterable<String>? autofillHints;
  final String? Function(String?)? validator;
  final ValueChanged<String>? onSubmitted, onChanged;
  final Widget? suffix;
  final int maxLines;
  final bool mono, autofocus;
  const AppField(
    this.label, {
    super.key,
    this.controller,
    this.hint,
    this.helper,
    this.icon,
    this.obscure = false,
    this.keyboardType,
    this.textInputAction,
    this.autofillHints,
    this.validator,
    this.onSubmitted,
    this.onChanged,
    this.suffix,
    this.maxLines = 1,
    this.mono = false,
    this.autofocus = false,
  });

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: context.tt.labelMedium?.copyWith(color: context.cs.onSurface)),
      const SizedBox(height: 6),
      TextFormField(
        controller: controller,
        obscureText: obscure,
        keyboardType: keyboardType,
        textInputAction: textInputAction,
        autofillHints: autofillHints,
        validator: validator,
        onFieldSubmitted: onSubmitted,
        onChanged: onChanged,
        maxLines: maxLines,
        autofocus: autofocus,
        style: mono ? context.mono(size: 13.5) : null,
        decoration: InputDecoration(
          hintText: hint,
          helperText: helper,
          helperMaxLines: 2,
          prefixIcon: icon == null ? null : Icon(icon, size: 18),
          suffixIcon: suffix,
        ),
      ),
    ]);
  }
}

// ------------------------------------------------------------------ badge

enum BadgeTone { neutral, success, warning, danger, info, accent }

class AppBadge extends StatelessWidget {
  final String text;
  final BadgeTone tone;
  final bool dot;
  final IconData? icon;
  const AppBadge(this.text, {super.key, this.tone = BadgeTone.neutral, this.dot = false, this.icon});

  Color color(BuildContext context) {
    final p = context.pal;
    return switch (tone) {
      BadgeTone.neutral => context.cs.onSurfaceVariant,
      BadgeTone.success => p.success,
      BadgeTone.warning => p.warning,
      BadgeTone.danger => p.danger,
      BadgeTone.info => p.info,
      BadgeTone.accent => p.accent,
    };
  }

  @override
  Widget build(BuildContext context) {
    final c = color(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: c.withValues(alpha: tone == BadgeTone.neutral ? 0.0 : 0.10),
        borderRadius: BorderRadius.circular(Radii.sm),
        border: Border.all(color: tone == BadgeTone.neutral ? context.line : c.withValues(alpha: 0.28)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (dot) ...[Container(width: 6, height: 6, decoration: BoxDecoration(color: c, shape: BoxShape.circle)), const SizedBox(width: 6)],
        if (icon != null) ...[Icon(icon, size: 12, color: c), const SizedBox(width: 4)],
        Text(text, style: context.tt.labelSmall?.copyWith(color: c, fontWeight: FontWeight.w600)),
      ]),
    );
  }
}

// ------------------------------------------------------------------ tabs

/// Pill-style tabs on a muted track (shadcn Tabs). Controlled; pair with an IndexedStack or switch.
class AppTabs extends StatelessWidget {
  final List<String> labels;
  final int index;
  final ValueChanged<int> onChanged;
  const AppTabs({super.key, required this.labels, required this.index, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(color: context.cs.surfaceContainer, borderRadius: BorderRadius.circular(Radii.md + 2)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        for (var i = 0; i < labels.length; i++)
          InkWell(
            borderRadius: BorderRadius.circular(Radii.md - 1),
            onTap: () => onChanged(i),
            child: AnimatedContainer(
              duration: kFast,
              constraints: const BoxConstraints(minHeight: 34),
              padding: const EdgeInsets.symmetric(horizontal: 14),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: i == index ? context.cs.surface : Colors.transparent,
                borderRadius: BorderRadius.circular(Radii.md - 1),
                border: Border.all(color: i == index ? context.line : Colors.transparent),
              ),
              child: Text(labels[i],
                  style: context.tt.labelLarge?.copyWith(color: i == index ? context.cs.onSurface : context.cs.onSurfaceVariant)),
            ),
          ),
      ]),
    );
  }
}

// ------------------------------------------------------------------ dialog / sheet

/// Dialog on wide screens, bottom sheet on phones. `builder` receives a close callback.
Future<T?> showAppDialog<T>(
  BuildContext context, {
  required String title,
  String? description,
  required Widget body,
  List<Widget> actions = const [],
  double width = 440,
}) {
  final content = Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    Text(title, style: context.tt.titleLarge),
    if (description != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text(description, style: context.tt.bodySmall)),
    const SizedBox(height: 16),
    Flexible(child: SingleChildScrollView(child: body)),
    if (actions.isNotEmpty) ...[
      const SizedBox(height: 20),
      Wrap(alignment: WrapAlignment.end, spacing: 8, runSpacing: 8, children: actions),
    ],
  ]);
  if (MediaQuery.sizeOf(context).width < 600) {
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      builder: (c) => Padding(
        padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(c).bottom),
        child: SafeArea(top: false, child: content),
      ),
    );
  }
  return showDialog<T>(
    context: context,
    builder: (c) => Dialog(
      child: ConstrainedBox(constraints: BoxConstraints(maxWidth: width), child: Padding(padding: const EdgeInsets.all(24), child: content)),
    ),
  );
}

// ------------------------------------------------------------------ rows / table

/// A list row inside an AppCard-like container: leading, title/subtitle, trailing. Use [RowGroup] to stack rows with dividers.
class AppRow extends StatelessWidget {
  final Widget? leading;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  const AppRow({super.key, this.leading, required this.title, this.subtitle, this.trailing, this.onTap});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(children: [
            if (leading != null) ...[leading!, const SizedBox(width: 12)],
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: context.tt.titleSmall, overflow: TextOverflow.ellipsis),
                if (subtitle != null) Text(subtitle!, style: context.tt.bodySmall, overflow: TextOverflow.ellipsis, maxLines: 2),
              ]),
            ),
            if (trailing != null) ...[const SizedBox(width: 8), trailing!],
          ]),
        ),
      ),
    );
  }
}

/// Bordered group of rows separated by hairlines (the "table" for list data).
class RowGroup extends StatelessWidget {
  final List<Widget> children;
  const RowGroup({super.key, required this.children});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(color: context.cs.surface, borderRadius: BorderRadius.circular(Radii.lg), border: Border.all(color: context.line)),
      clipBehavior: Clip.antiAlias,
      child: Column(children: [
        for (var i = 0; i < children.length; i++) ...[
          if (i > 0) Divider(height: 1, color: context.line),
          children[i],
        ],
      ]),
    );
  }
}

/// Square icon holder used as a row/stat leading element: neutral tile, no tint wash.
class IconTile extends StatelessWidget {
  final IconData icon;
  final Color? color;
  final double size;
  const IconTile(this.icon, {super.key, this.color, this.size = 36});

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: context.cs.surfaceContainer,
          borderRadius: BorderRadius.circular(Radii.md),
          border: Border.all(color: context.line),
        ),
        child: Icon(icon, size: size * 0.5, color: color ?? context.cs.onSurface),
      );
}

// ------------------------------------------------------------------ section label

/// Sentence-case section heading with optional trailing widget.
class SectionTitle extends StatelessWidget {
  final String text;
  final Widget? trailing;
  const SectionTitle(this.text, {super.key, this.trailing});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 10, top: 4),
        child: Row(children: [
          Expanded(child: Text(text, style: context.tt.titleSmall)),
          ?trailing,
        ]),
      );
}

// ------------------------------------------------------------------ surfaces

/// Card fill: the surface colour with a faint light from the top edge, so cards read as raised without a shadow.
LinearGradient cardGradient(BuildContext context) {
  final s = context.cs.surface;
  final top = Color.alphaBlend(context.cs.onSurface.withValues(alpha: context.isDark ? 0.035 : 0.0), s);
  return LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [top, s]);
}

/// A bright arc that travels around the border (the "border beam" of Magic UI). Reserve it for the one thing on a
/// screen that deserves attention, such as "an update is ready". Static when [animate] is false.
class BorderBeam extends StatefulWidget {
  final Widget child;
  final double radius;
  final Color? color;
  final bool animate;
  const BorderBeam({super.key, required this.child, this.radius = Radii.lg, this.color, this.animate = true});

  @override
  State<BorderBeam> createState() => _BorderBeamState();
}

class _BorderBeamState extends State<BorderBeam> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(seconds: 5));

  @override
  void initState() {
    super.initState();
    if (widget.animate) _c.repeat();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.color ?? context.pal.accent;
    return RepaintBoundary(child: CustomPaint(
      foregroundPainter: _BeamPainter(_c, color, widget.radius, context.line),
      child: widget.child,
    ));
  }
}

class _BeamPainter extends CustomPainter {
  final Animation<double> t;
  final Color color, base;
  final double radius;
  _BeamPainter(this.t, this.color, this.radius, this.base) : super(repaint: t);

  @override
  void paint(Canvas canvas, Size size) {
    final rrect = RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radius)).deflate(0.5);
    canvas.drawRRect(rrect, Paint()..style = PaintingStyle.stroke..strokeWidth = 1..color = base);
    final shader = SweepGradient(
      transform: GradientRotation(t.value * 6.2831853),
      colors: [Colors.transparent, color.withValues(alpha: 0.0), color, Colors.transparent],
      stops: const [0.0, 0.7, 0.92, 1.0],
    ).createShader(Offset.zero & size);
    canvas.drawRRect(rrect, Paint()..style = PaintingStyle.stroke..strokeWidth = 1.6..shader = shader);
  }

  @override
  bool shouldRepaint(_BeamPainter old) => old.color != color || old.base != base;
}

/// Tiny uppercase-free caption used above big figures.
class Eyebrow extends StatelessWidget {
  final String text;
  const Eyebrow(this.text, {super.key});

  @override
  Widget build(BuildContext context) =>
      Text(text, style: context.tt.labelSmall?.copyWith(color: context.cs.onSurfaceVariant, letterSpacing: 0.4));
}
