import 'package:flutter/material.dart';

import 'theme.dart';

/// Shows [child] after a short animated splash. Skips the animation when the OS asks for reduced motion.
class SplashGate extends StatefulWidget {
  final Widget child;
  const SplashGate({super.key, required this.child});

  @override
  State<SplashGate> createState() => _SplashGateState();
}

class _SplashGateState extends State<SplashGate> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 2100));
  bool _done = false, _gone = false;

  @override
  void initState() {
    super.initState();
    _c.forward().whenComplete(() {
      if (mounted) setState(() => _done = true);
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.disableAnimationsOf(context);
    if (reduce && !_done) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _done = true);
      });
    }
    return Stack(fit: StackFit.expand, children: [
      widget.child,
      if (!_gone)
        IgnorePointer(
          ignoring: _done,
          child: AnimatedOpacity(
            opacity: _done ? 0 : 1,
            duration: const Duration(milliseconds: 380),
            curve: Curves.easeOut,
            onEnd: () {
              if (_done && mounted) setState(() => _gone = true);
            },
            child: _SplashView(animation: _c),
          ),
        ),
    ]);
  }
}

/// Always dark: the mark is a dark tile, and the same frame is used by the web and Android launch screens.
class _SplashView extends StatelessWidget {
  final Animation<double> animation;
  const _SplashView({required this.animation});

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: const Color(0xFF09090B),
      child: Center(
        child: AnimatedBuilder(
          animation: animation,
          builder: (context, _) {
            final t = animation.value;
            double seg(double a, double b, [Curve c = Curves.easeOutCubic]) => c.transform(((t - a) / (b - a)).clamp(0.0, 1.0));
            final word = seg(0.50, 0.80);
            return Column(mainAxisSize: MainAxisSize.min, children: [
              CustomPaint(size: const Size.square(112), painter: _SplashMark(t)),
              const SizedBox(height: 28),
              Opacity(
                opacity: word,
                child: Transform.translate(
                  offset: Offset(0, 8 * (1 - word)),
                  child: Text('urdms',
                      style: TextStyle(
                        fontFamily: kFont,
                        fontFamilyFallback: kFontFallback,
                        fontSize: 30,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.6 + 6 * (1 - word),
                        color: const Color(0xFFFAFAFA),
                        decoration: TextDecoration.none,
                      )),
                ),
              ),
              const SizedBox(height: 10),
              Opacity(
                opacity: seg(0.62, 0.9),
                child: const Text('Device console',
                    style: TextStyle(
                        fontFamily: kFont,
                        fontFamilyFallback: kFontFallback,
                        fontSize: 13.5,
                        color: Color(0xFF8A8A93),
                        decoration: TextDecoration.none)),
              ),
              const SizedBox(height: 36),
              // Thin progress line: fills over the whole splash.
              SizedBox(
                width: 120,
                height: 2,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: Stack(children: [
                    const ColoredBox(color: Color(0xFF1F1F24), child: SizedBox.expand()),
                    FractionallySizedBox(
                      widthFactor: Curves.easeInOut.transform(t),
                      child: const ColoredBox(color: Color(0xFF2DD4BF), child: SizedBox.expand()),
                    ),
                  ]),
                ),
              ),
            ]);
          },
        ),
      ),
    );
  }
}

/// The logo, built up in stages: tile, seats lighting one by one along the diagonal, then the teal node with two expanding rings.
class _SplashMark extends CustomPainter {
  final double t;
  _SplashMark(this.t);

  double seg(double a, double b, [Curve c = Curves.easeOutCubic]) => c.transform(((t - a) / (b - a)).clamp(0.0, 1.0));

  @override
  void paint(Canvas canvas, Size size) {
    final u = size.width / 100;
    final tile = seg(0.0, 0.25);
    canvas.save();
    final s = 0.86 + 0.14 * tile;
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(s);
    canvas.translate(-size.width / 2, -size.height / 2);
    final r = RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(24 * u));
    canvas.drawRRect(r, Paint()..color = const Color(0xFF111113).withValues(alpha: tile));
    canvas.drawRRect(r.deflate(0.5), Paint()..color = const Color(0xFFFFFFFF).withValues(alpha: 0.14 * tile)..style = PaintingStyle.stroke);

    const xs = [28.0, 50.0, 72.0];
    for (var i = 0; i < 3; i++) {
      for (var j = 0; j < 3; j++) {
        if (i == 2 && j == 0) continue; // node position (x=72, y=28)
        final delay = 0.12 + (i + j) * 0.06;
        final p = seg(delay, delay + 0.2, Curves.easeOutBack);
        if (p <= 0) continue;
        canvas.drawCircle(Offset(xs[i] * u, xs[j] * u), 6 * u * p, Paint()..color = const Color(0xFFFFFFFF).withValues(alpha: 0.38 * p.clamp(0, 1)));
      }
    }

    // Node: pops in, then two rings expand outward and fade.
    const teal = Color(0xFF2DD4BF);
    final c = Offset(72 * u, 28 * u);
    final pop = seg(0.38, 0.55, Curves.easeOutBack);
    for (final start in [0.45, 0.62]) {
      final k = seg(start, start + 0.3, Curves.easeOut);
      if (k > 0 && k < 1) {
        canvas.drawCircle(c, (9 + 22 * k) * u, Paint()..color = teal.withValues(alpha: 0.5 * (1 - k))..style = PaintingStyle.stroke..strokeWidth = 2.2 * u);
      }
    }
    final ring = seg(0.5, 0.7);
    canvas.drawCircle(c, 16 * u, Paint()..color = teal.withValues(alpha: 0.45 * ring)..style = PaintingStyle.stroke..strokeWidth = 2.6 * u);
    if (pop > 0) canvas.drawCircle(c, 8.5 * u * pop, Paint()..color = teal);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SplashMark old) => old.t != t;
}
