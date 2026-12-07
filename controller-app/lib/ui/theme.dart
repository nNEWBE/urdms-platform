import 'dart:math' as math;

import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;

import 'package:flutter/material.dart';

/// Semantic colours that Material's ColorScheme does not model (success / warning / info).
@immutable
class AppPalette extends ThemeExtension<AppPalette> {
  final Color success, warning, danger, info, accent, raised, subtle;
  const AppPalette({
    required this.success,
    required this.warning,
    required this.danger,
    required this.info,
    required this.accent,
    required this.raised,
    required this.subtle,
  });

  static const dark = AppPalette(
    success: Color(0xFF34D399),
    warning: Color(0xFFFBBF24),
    danger: Color(0xFFF87171),
    info: Color(0xFF60A5FA),
    accent: Color(0xFFA78BFA),
    raised: Color(0xFF1A2132),
    subtle: Color(0xFF0F131C),
  );

  static const light = AppPalette(
    success: Color(0xFF059669),
    warning: Color(0xFFD97706),
    danger: Color(0xFFDC2626),
    info: Color(0xFF2563EB),
    accent: Color(0xFF7C3AED),
    raised: Color(0xFFFFFFFF),
    subtle: Color(0xFFEEF1F8),
  );

  @override
  AppPalette copyWith({Color? success, Color? warning, Color? danger, Color? info, Color? accent, Color? raised, Color? subtle}) =>
      AppPalette(
        success: success ?? this.success,
        warning: warning ?? this.warning,
        danger: danger ?? this.danger,
        info: info ?? this.info,
        accent: accent ?? this.accent,
        raised: raised ?? this.raised,
        subtle: subtle ?? this.subtle,
      );

  @override
  AppPalette lerp(ThemeExtension<AppPalette>? other, double t) {
    if (other is! AppPalette) return this;
    return AppPalette(
      success: Color.lerp(success, other.success, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
      info: Color.lerp(info, other.info, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      raised: Color.lerp(raised, other.raised, t)!,
      subtle: Color.lerp(subtle, other.subtle, t)!,
    );
  }
}

extension AppThemeX on BuildContext {
  AppPalette get pal => Theme.of(this).extension<AppPalette>()!;
  ColorScheme get cs => Theme.of(this).colorScheme;
  TextTheme get tt => Theme.of(this).textTheme;
  bool get isDark => Theme.of(this).brightness == Brightness.dark;
}

/// Spacing and radius tokens.
class Gap {
  static const double xs = 4, sm = 8, md = 12, lg = 16, xl = 24, xxl = 32;
}

class Radii {
  static const double sm = 10, md = 14, lg = 18, xl = 24;
}

const Duration kFast = Duration(milliseconds: 160);
const Duration kMed = Duration(milliseconds: 260);
const Duration kSlow = Duration(milliseconds: 480);
const Curve kEase = Curves.easeOutCubic;

ThemeData buildTheme(Brightness b) {
  final dark = b == Brightness.dark;
  final pal = dark ? AppPalette.dark : AppPalette.light;
  final primary = dark ? const Color(0xFF7C9BFF) : const Color(0xFF3459F0);
  final bg = dark ? const Color(0xFF0A0D14) : const Color(0xFFF3F5FA);
  final surface = dark ? const Color(0xFF111622) : Colors.white;
  final outline = dark ? const Color(0xFF232B3D) : const Color(0xFFE2E6F0);
  final onSurface = dark ? const Color(0xFFE8ECF6) : const Color(0xFF111827);
  final muted = dark ? const Color(0xFF8D98B1) : const Color(0xFF5B6479);

  final scheme = ColorScheme.fromSeed(seedColor: primary, brightness: b).copyWith(
    primary: primary,
    onPrimary: dark ? const Color(0xFF0A1030) : Colors.white,
    primaryContainer: dark ? const Color(0xFF1F2A55) : const Color(0xFFE0E7FF),
    onPrimaryContainer: dark ? const Color(0xFFDCE4FF) : const Color(0xFF1B2A78),
    secondary: pal.accent,
    surface: surface,
    onSurface: onSurface,
    onSurfaceVariant: muted,
    outline: muted,
    outlineVariant: outline,
    error: pal.danger,
    surfaceContainerLowest: bg,
    surfaceContainerLow: dark ? const Color(0xFF0E131D) : const Color(0xFFF8F9FD),
    surfaceContainer: dark ? const Color(0xFF141A27) : const Color(0xFFF1F3F9),
    surfaceContainerHigh: pal.raised,
    surfaceContainerHighest: dark ? const Color(0xFF1F2738) : const Color(0xFFE9EDF6),
  );

  OutlineInputBorder inputBorder(Color c, [double w = 1]) =>
      OutlineInputBorder(borderRadius: BorderRadius.circular(Radii.md), borderSide: BorderSide(color: c, width: w));

  final base = ThemeData(brightness: b, useMaterial3: true, colorScheme: scheme, scaffoldBackgroundColor: bg);
  final text = base.textTheme.apply(bodyColor: onSurface, displayColor: onSurface).copyWith(
        headlineMedium: base.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.8, color: onSurface),
        headlineSmall: base.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.6, color: onSurface),
        titleLarge: base.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.3, color: onSurface),
        titleMedium: base.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600, letterSpacing: -0.1, color: onSurface),
        titleSmall: base.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600, color: onSurface),
        labelLarge: base.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600, letterSpacing: 0.1),
        bodyMedium: base.textTheme.bodyMedium?.copyWith(height: 1.4),
      );

  return base.copyWith(
    textTheme: text,
    extensions: [pal],
    dividerTheme: DividerThemeData(color: outline, space: 1, thickness: 1),
    splashFactory: InkSparkle.splashFactory,
    pageTransitionsTheme: const PageTransitionsTheme(builders: {
      TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
      TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
      TargetPlatform.windows: FadeForwardsPageTransitionsBuilder(),
      TargetPlatform.linux: FadeForwardsPageTransitionsBuilder(),
      TargetPlatform.macOS: CupertinoPageTransitionsBuilder(),
    }),
    appBarTheme: AppBarTheme(
      backgroundColor: bg,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: text.titleLarge,
      iconTheme: IconThemeData(color: onSurface),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: surface,
      surfaceTintColor: Colors.transparent,
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.lg), side: BorderSide(color: outline)),
    ),
    listTileTheme: ListTileThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.md)),
      iconColor: muted,
    ),
    inputDecorationTheme: InputDecorationTheme(
      isDense: true,
      filled: true,
      fillColor: dark ? const Color(0xFF0E1320) : const Color(0xFFF6F8FC),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      border: inputBorder(outline),
      enabledBorder: inputBorder(outline),
      focusedBorder: inputBorder(primary, 1.6),
      errorBorder: inputBorder(pal.danger),
      focusedErrorBorder: inputBorder(pal.danger, 1.6),
      hintStyle: TextStyle(color: muted.withValues(alpha: 0.8)),
      labelStyle: TextStyle(color: muted),
      prefixIconColor: muted,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: 18),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.md)),
        textStyle: text.labelLarge,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        side: BorderSide(color: outline),
        foregroundColor: onSurface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.md)),
        textStyle: text.labelLarge,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.sm)),
        textStyle: text.labelLarge,
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.sm))),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      elevation: 2,
      highlightElevation: 4,
      backgroundColor: primary,
      foregroundColor: scheme.onPrimary,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.lg)),
    ),
    chipTheme: ChipThemeData(
      side: BorderSide(color: outline),
      backgroundColor: surface,
      selectedColor: scheme.primaryContainer,
      labelStyle: text.labelLarge,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(40)),
      showCheckmark: false,
      padding: const EdgeInsets.symmetric(horizontal: 4),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: SegmentedButton.styleFrom(
        side: BorderSide(color: outline),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.md)),
        backgroundColor: surface,
        selectedBackgroundColor: scheme.primaryContainer,
        selectedForegroundColor: scheme.onPrimaryContainer,
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: dark ? const Color(0xFF151B29) : Colors.white,
      surfaceTintColor: Colors.transparent,
      elevation: 8,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.xl), side: BorderSide(color: outline)),
      titleTextStyle: text.titleLarge,
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: dark ? const Color(0xFF232C41) : const Color(0xFF1F2937),
      contentTextStyle: const TextStyle(color: Colors.white, fontSize: 14),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.md)),
      insetPadding: const EdgeInsets.all(16),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: dark ? const Color(0xFF131927) : Colors.white,
      surfaceTintColor: Colors.transparent,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl))),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: dark ? const Color(0xFF0F1420) : Colors.white,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      height: 68,
      indicatorColor: scheme.primaryContainer,
      indicatorShape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      labelTextStyle: WidgetStatePropertyAll(text.labelSmall?.copyWith(fontWeight: FontWeight.w600, fontSize: 11.5, overflow: TextOverflow.ellipsis)),
    ),
    tabBarTheme: TabBarThemeData(
      dividerColor: outline,
      indicatorSize: TabBarIndicatorSize.label,
      labelStyle: text.labelLarge,
      unselectedLabelColor: muted,
      indicator: UnderlineTabIndicator(borderSide: BorderSide(color: primary, width: 3), borderRadius: BorderRadius.circular(3)),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: dark ? const Color(0xFF171D2D) : Colors.white,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.md), side: BorderSide(color: outline)),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(color: dark ? const Color(0xFF2A3350) : const Color(0xFF1F2937), borderRadius: BorderRadius.circular(8)),
      textStyle: const TextStyle(color: Colors.white, fontSize: 12),
      waitDuration: const Duration(milliseconds: 400),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: primary, linearTrackColor: outline, circularTrackColor: Colors.transparent),
    scrollbarTheme: ScrollbarThemeData(thickness: const WidgetStatePropertyAll(6), radius: const Radius.circular(8)),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? scheme.onPrimary : muted),
      trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? primary : outline),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
  );
}

// ------------------------------------------------------------------ motion helpers

/// Fades and slides its child in once, optionally after a delay (use for staggered lists).
class FadeSlideIn extends StatefulWidget {
  final Widget child;
  final Duration delay;
  final Offset from;
  const FadeSlideIn({super.key, required this.child, this.delay = Duration.zero, this.from = const Offset(0, 0.06)});

  /// Stagger helper: items beyond the 10th share the same delay to keep long lists snappy.
  static Duration stagger(int i, {int stepMs = 45}) => Duration(milliseconds: math.min(i, 10) * stepMs);

  @override
  State<FadeSlideIn> createState() => _FadeSlideInState();
}

class _FadeSlideInState extends State<FadeSlideIn> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: kSlow);
  late final Animation<double> _a = CurvedAnimation(parent: _c, curve: kEase);

  @override
  void initState() {
    super.initState();
    if (widget.delay == Duration.zero) {
      _c.forward();
    } else {
      Future.delayed(widget.delay, () {
        if (mounted) _c.forward();
      });
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
        opacity: _a,
        child: SlideTransition(
          position: Tween(begin: widget.from, end: Offset.zero).animate(_a),
          child: widget.child,
        ),
      );
}

/// Subtle hover lift for desktop/web (no-op on touch) plus a press-scale for every platform.
class Lift extends StatefulWidget {
  final Widget child;
  final BorderRadius radius;
  const Lift({super.key, required this.child, this.radius = const BorderRadius.all(Radius.circular(Radii.lg))});

  @override
  State<Lift> createState() => _LiftState();
}

class _LiftState extends State<Lift> {
  bool _hover = false, _down = false;

  @override
  Widget build(BuildContext context) {
    final scale = _down ? 0.985 : (_hover ? 1.012 : 1.0);
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Listener(
        onPointerDown: (_) => setState(() => _down = true),
        onPointerUp: (_) => setState(() => _down = false),
        onPointerCancel: (_) => setState(() => _down = false),
        child: AnimatedScale(
          scale: scale,
          duration: kFast,
          curve: kEase,
          child: AnimatedContainer(
            duration: kMed,
            curve: kEase,
            decoration: BoxDecoration(
              borderRadius: widget.radius,
              boxShadow: _hover
                  ? [BoxShadow(color: Colors.black.withValues(alpha: context.isDark ? 0.45 : 0.10), blurRadius: 24, offset: const Offset(0, 10))]
                  : const [],
            ),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// Pulsing ring used for "online" and "live" indicators. Costs one ticker only while visible and active.
class PulseDot extends StatefulWidget {
  final Color color;
  final double size;
  final bool pulse;
  const PulseDot({super.key, required this.color, this.size = 10, this.pulse = true});

  @override
  State<PulseDot> createState() => _PulseDotState();
}

class _PulseDotState extends State<PulseDot> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1800));

  @override
  void initState() {
    super.initState();
    if (widget.pulse) _c.repeat();
  }

  @override
  void didUpdateWidget(PulseDot old) {
    super.didUpdateWidget(old);
    if (widget.pulse && !_c.isAnimating) _c.repeat();
    if (!widget.pulse && _c.isAnimating) _c.stop();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.size;
    return SizedBox(
      width: s * 2.2,
      height: s * 2.2,
      child: Stack(alignment: Alignment.center, children: [
        if (widget.pulse)
          AnimatedBuilder(
            animation: _c,
            builder: (_, _) => Container(
              width: s + s * 1.2 * _c.value,
              height: s + s * 1.2 * _c.value,
              decoration: BoxDecoration(shape: BoxShape.circle, color: widget.color.withValues(alpha: 0.35 * (1 - _c.value))),
            ),
          ),
        AnimatedContainer(
          duration: kMed,
          width: s,
          height: s,
          decoration: BoxDecoration(shape: BoxShape.circle, color: widget.color),
        ),
      ]),
    );
  }
}

/// Soft shimmering placeholder for loading content.
class Skeleton extends StatefulWidget {
  final double? width, height;
  final BorderRadius radius;
  const Skeleton({super.key, this.width, this.height, this.radius = const BorderRadius.all(Radius.circular(Radii.sm))});

  @override
  State<Skeleton> createState() => _SkeletonState();
}

class _SkeletonState extends State<Skeleton> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400))..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final base = context.cs.surfaceContainerHighest;
    final hi = context.isDark ? const Color(0xFF2A3348) : const Color(0xFFF4F6FB);
    return AnimatedBuilder(
      animation: _c,
      builder: (_, _) => Container(
        width: widget.width,
        height: widget.height,
        decoration: BoxDecoration(
          borderRadius: widget.radius,
          gradient: LinearGradient(
            begin: Alignment(-1.5 + 3 * _c.value, 0),
            end: Alignment(-0.5 + 3 * _c.value, 0),
            colors: [base, hi, base],
          ),
        ),
      ),
    );
  }
}

/// Slow drifting gradient glow behind the login screen. Three radial gradients, no blur filters.
class AuroraBackground extends StatefulWidget {
  final Widget child;
  const AuroraBackground({super.key, required this.child});

  @override
  State<AuroraBackground> createState() => _AuroraBackgroundState();
}

class _AuroraBackgroundState extends State<AuroraBackground> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(seconds: 18))..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final primary = context.cs.primary;
    final dark = context.isDark;
    return AnimatedBuilder(
      animation: _c,
      builder: (_, child) {
        final t = _c.value * 2 * math.pi;
        Alignment a(double ph, double rx, double ry) => Alignment(math.cos(t + ph) * rx, math.sin(t + ph) * ry);
        Widget blob(Alignment al, Color c, double r) => Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(center: al, radius: r, colors: [c.withValues(alpha: dark ? 0.30 : 0.22), c.withValues(alpha: 0)]),
                ),
              ),
            );
        return Stack(children: [
          Positioned.fill(child: ColoredBox(color: context.cs.surfaceContainerLowest)),
          blob(a(0, 0.8, 0.5), primary, 0.9),
          blob(a(2.1, 0.7, 0.8), pal.accent, 0.8),
          blob(a(4.2, 0.9, 0.6), pal.info, 0.7),
          child!,
        ]);
      },
      child: widget.child,
    );
  }
}

/// Count-up number for stat cards.
class AnimatedCount extends StatelessWidget {
  final int value;
  final TextStyle? style;
  const AnimatedCount(this.value, {super.key, this.style});

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<int>(
        tween: IntTween(begin: 0, end: value),
        duration: kSlow,
        curve: kEase,
        builder: (_, v, _) => Text('$v', style: style),
      );
}
