import 'package:flutter/material.dart';

import 'theme.dart';

/// One icon slot of the floating bar.
class BarItem {
  final String label;
  final IconData icon;
  final IconData iconOn;
  final Widget Function(Widget icon)? wrap; // e.g. alert badge
  const BarItem(this.label, this.icon, this.iconOn, {this.wrap});
}

class BarAction {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  const BarAction(this.icon, this.label, this.onTap);
}

const double _barH = 64;
const double _fabD = 56;
const double _lift = 16; // how far the centre button rises above the bar
const double _notchHalf = 56;
const double _notchDepth = 46;

/// Floating, fully rounded bottom bar with a concave notch holding a round centre button.
/// Four icon slots (two each side). Icon-only; labels live in tooltips/semantics.
/// With [action] == null the notch disappears and the bar becomes a clean 4-icon pill.
class NotchedNavBar extends StatelessWidget {
  final List<BarItem> items; // exactly 4
  final int selected;
  final ValueChanged<int> onSelect;
  final BarAction? action;
  const NotchedNavBar({super.key, required this.items, required this.selected, required this.onSelect, this.action});

  /// Total height the bar occupies (excluding bottom safe inset).
  static const double height = _barH + _lift + 12;

  @override
  Widget build(BuildContext context) {
    final cs = context.cs;
    final hasAction = action != null;
    final bottom = MediaQuery.paddingOf(context).bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(14, 0, 14, 12 + bottom),
      child: SizedBox(
        height: _barH + _lift,
        child: LayoutBuilder(builder: (context, box) {
          final w = box.maxWidth;
          final gap = hasAction ? 92.0 : 0.0;
          final slot = (w - gap - 16) / 4;
          double cx(int i) => 8 + slot * (i + 0.5) + (i >= 2 ? gap : 0);
          return Stack(clipBehavior: Clip.none, children: [
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: _barH,
              child: TweenAnimationBuilder<double>(
                tween: Tween(end: hasAction ? 1 : 0),
                duration: kMed,
                curve: kEase,
                builder: (_, t, _) => CustomPaint(
                  painter: _BarPainter(
                    fill: context.isDark ? cs.surfaceContainerHigh : cs.surface,
                    border: cs.outlineVariant,
                    shadow: Colors.black.withValues(alpha: context.isDark ? 0.55 : 0.16),
                    notch: t,
                  ),
                ),
              ),
            ),
            // Sliding indicator dot.
            AnimatedPositioned(
              duration: kMed,
              curve: Curves.easeOutBack,
              bottom: 8,
              left: cx(selected) - 3,
              child: Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: cs.primary,
                  boxShadow: [BoxShadow(color: cs.primary.withValues(alpha: 0.6), blurRadius: 6)],
                ),
              ),
            ),
            Positioned(
              left: 8,
              right: 8,
              bottom: 0,
              height: _barH - 6,
              child: Row(children: [
                for (var i = 0; i < 4; i++) ...[
                  if (i == 2) AnimatedContainer(duration: kMed, curve: kEase, width: gap),
                  Expanded(child: _Slot(item: items[i], selected: i == selected, onTap: () => onSelect(i))),
                ],
              ]),
            ),
            Positioned(
              left: w / 2 - _fabD / 2,
              top: 0,
              child: IgnorePointer(
                ignoring: !hasAction,
                child: AnimatedScale(
                  scale: hasAction ? 1 : 0,
                  duration: kMed,
                  curve: Curves.easeOutBack,
                  child: hasAction ? _CentreButton(action: action!) : const SizedBox(width: _fabD, height: _fabD),
                ),
              ),
            ),
          ]);
        }),
      ),
    );
  }
}

class _Slot extends StatelessWidget {
  final BarItem item;
  final bool selected;
  final VoidCallback onTap;
  const _Slot({required this.item, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final cs = context.cs;
    final color = selected ? cs.primary : cs.onSurfaceVariant;
    Widget icon = TweenAnimationBuilder<Color?>(
      tween: ColorTween(end: color),
      duration: kMed,
      builder: (_, c, _) => AnimatedSwitcher(
        duration: kFast,
        transitionBuilder: (ch, a) => ScaleTransition(scale: a, child: FadeTransition(opacity: a, child: ch)),
        child: Icon(selected ? item.iconOn : item.icon, key: ValueKey(selected), color: c, size: 26),
      ),
    );
    if (item.wrap != null) icon = item.wrap!(icon);
    return Semantics(
      button: true,
      selected: selected,
      label: item.label,
      excludeSemantics: true,
      onTap: onTap,
      child: Tooltip(
        message: item.label,
        excludeFromSemantics: true,
        child: InkResponse(
          onTap: onTap,
          radius: 30,
          highlightShape: BoxShape.circle,
          child: Center(
            child: AnimatedSlide(
              duration: kMed,
              curve: Curves.easeOutBack,
              offset: Offset(0, selected ? -0.12 : 0),
              child: AnimatedScale(duration: kMed, curve: Curves.easeOutBack, scale: selected ? 1.12 : 1, child: icon),
            ),
          ),
        ),
      ),
    );
  }
}

class _CentreButton extends StatefulWidget {
  final BarAction action;
  const _CentreButton({required this.action});

  @override
  State<_CentreButton> createState() => _CentreButtonState();
}

class _CentreButtonState extends State<_CentreButton> {
  bool _down = false;
  double _turns = 0;

  void _tap() {
    setState(() => _turns += 0.25);
    widget.action.onTap();
  }

  @override
  Widget build(BuildContext context) {
    final cs = context.cs;
    final a = widget.action;
    return Semantics(
      button: true,
      label: a.label,
      excludeSemantics: true,
      onTap: _tap,
      child: Tooltip(
        message: a.label,
        excludeFromSemantics: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => setState(() => _down = true),
          onTapCancel: () => setState(() => _down = false),
          onTapUp: (_) => setState(() => _down = false),
          onTap: _tap,
          child: AnimatedScale(
            scale: _down ? 0.88 : 1,
            duration: _down ? const Duration(milliseconds: 90) : kMed,
            curve: _down ? Curves.easeOut : Curves.easeOutBack,
            child: Container(
              width: _fabD,
              height: _fabD,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [cs.primary, context.pal.accent]),
                boxShadow: [BoxShadow(color: cs.primary.withValues(alpha: _down ? 0.25 : 0.45), blurRadius: _down ? 8 : 16, offset: const Offset(0, 6))],
              ),
              child: AnimatedRotation(
                turns: _turns,
                duration: kSlow,
                curve: kEase,
                child: AnimatedSwitcher(
                  duration: kMed,
                  transitionBuilder: (c, an) => ScaleTransition(scale: an, child: FadeTransition(opacity: an, child: c)),
                  child: Icon(a.icon, key: ValueKey(a.icon), color: cs.onPrimary, size: 28),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BarPainter extends CustomPainter {
  final Color fill, border, shadow;
  final double notch; // 0..1 notch depth factor
  const _BarPainter({required this.fill, required this.border, required this.shadow, required this.notch});

  @override
  void paint(Canvas canvas, Size s) {
    final r = s.height / 2;
    final cx = s.width / 2;
    final w = _notchHalf * notch, d = _notchDepth * notch;
    final p = Path()..moveTo(r, 0);
    if (notch > 0.01) {
      p
        ..lineTo(cx - w, 0)
        ..cubicTo(cx - w + 20 * notch, 0, cx - 34 * notch, d, cx, d)
        ..cubicTo(cx + 34 * notch, d, cx + w - 20 * notch, 0, cx + w, 0);
    }
    p
      ..lineTo(s.width - r, 0)
      ..arcToPoint(Offset(s.width - r, s.height), radius: Radius.circular(r))
      ..lineTo(r, s.height)
      ..arcToPoint(Offset(r, 0), radius: Radius.circular(r))
      ..close();
    canvas.drawShadow(p, shadow, 10, false);
    canvas.drawPath(p, Paint()..color = fill);
    canvas.drawPath(p, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = border);
  }

  @override
  bool shouldRepaint(_BarPainter o) => o.fill != fill || o.border != border || o.shadow != shadow || o.notch != notch;
}
