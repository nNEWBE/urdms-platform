import 'dart:math' as math;

import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;

import 'package:flutter/material.dart';

/// Semantic colours that Material's ColorScheme does not model, plus the brand accent.
/// `accent` is the "signal" teal: used for the logo, focus rings, live state and selection marks only.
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
    success: Color(0xFF4ADE80),
    warning: Color(0xFFFBBF24),
    danger: Color(0xFFF87171),
    info: Color(0xFF60A5FA),
    accent: Color(0xFF2DD4BF),
    raised: Color(0xFF18181B),
    subtle: Color(0xFF0E0E10),
  );

  static const light = AppPalette(
    success: Color(0xFF15803D),
    warning: Color(0xFFB45309),
    danger: Color(0xFFDC2626),
    info: Color(0xFF1D4ED8),
    accent: Color(0xFF0F766E),
    raised: Color(0xFFFFFFFF),
    subtle: Color(0xFFF4F4F5),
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

/// Inter for interface text, Manrope for headings and big numbers (both bundled, see pubspec.yaml).
const String kFont = 'Inter';
const String kDisplayFont = 'Manrope';
const String kMonoFont = 'GeistMono';
const List<String> kFontFallback = ['NotoSansBengali'];

extension AppThemeX on BuildContext {
  AppPalette get pal => Theme.of(this).extension<AppPalette>()!;
  ColorScheme get cs => Theme.of(this).colorScheme;
  TextTheme get tt => Theme.of(this).textTheme;
  bool get isDark => Theme.of(this).brightness == Brightness.dark;

  /// Hairline border colour.
  Color get line => cs.outlineVariant;

  /// Monospace style for IDs, commands, addresses and numbers that should align.
  TextStyle mono({double size = 12.5, FontWeight weight = FontWeight.w400, Color? color}) => TextStyle(
      fontFamily: kMonoFont, fontFamilyFallback: kFontFallback, fontSize: size, fontWeight: weight, color: color ?? cs.onSurface, height: 1.45);
}

/// Spacing (4pt grid) and radius tokens. Radii are tight on purpose: controls 8, cards 12, sheets 16.
class Gap {
  static const double xs = 4, sm = 8, md = 12, lg = 16, xl = 24, xxl = 32;
}

class Radii {
  static const double sm = 6, md = 8, lg = 12, xl = 16;
}

const Duration kFast = Duration(milliseconds: 140);
const Duration kMed = Duration(milliseconds: 220);
const Duration kSlow = Duration(milliseconds: 420);
const Curve kEase = Curves.easeOutCubic;

/// Elevation: one subtle shadow for floating things (menus, dialogs, toasts). Cards stay flat with a hairline.
List<BoxShadow> elevation(bool dark, {double level = 1}) => [
      BoxShadow(color: Colors.black.withValues(alpha: dark ? 0.5 : 0.07), blurRadius: 8 * level, offset: Offset(0, 2 * level)),
      BoxShadow(color: Colors.black.withValues(alpha: dark ? 0.35 : 0.04), blurRadius: 1),
    ];

ThemeData buildTheme(Brightness b) {
  final dark = b == Brightness.dark;
  final pal = dark ? AppPalette.dark : AppPalette.light;
  // shadcn-style: the primary action is ink (near-white on dark, near-black on light).
  final ink = dark ? const Color(0xFFFAFAFA) : const Color(0xFF18181B);
  final onInk = dark ? const Color(0xFF18181B) : const Color(0xFFFAFAFA);
  final bg = dark ? const Color(0xFF07080A) : const Color(0xFFF6F7F9);
  final surface = dark ? const Color(0xFF0D0F12) : Colors.white;
  final line = dark ? const Color(0xFF22262C) : const Color(0xFFE3E6EB);
  final onSurface = dark ? const Color(0xFFFAFAFA) : const Color(0xFF18181B);
  final muted = dark ? const Color(0xFFA1A1AA) : const Color(0xFF63636B);
  final fill = dark ? const Color(0xFF171A1F) : const Color(0xFFF0F2F5);

  final scheme = ColorScheme.fromSeed(seedColor: pal.accent, brightness: b).copyWith(
    primary: ink,
    onPrimary: onInk,
    primaryContainer: fill,
    onPrimaryContainer: onSurface,
    secondary: pal.accent,
    onSecondary: onInk,
    surface: surface,
    onSurface: onSurface,
    onSurfaceVariant: muted,
    outline: muted,
    outlineVariant: line,
    error: pal.danger,
    onError: dark ? const Color(0xFF18181B) : Colors.white,
    surfaceTint: Colors.transparent,
    surfaceContainerLowest: bg,
    surfaceContainerLow: dark ? const Color(0xFF0C0C0F) : const Color(0xFFFAFAFA),
    surfaceContainer: fill,
    surfaceContainerHigh: pal.raised,
    surfaceContainerHighest: dark ? const Color(0xFF232328) : const Color(0xFFEDEDF0),
  );

  OutlineInputBorder inputBorder(Color c, [double w = 1]) =>
      OutlineInputBorder(borderRadius: BorderRadius.circular(Radii.md), borderSide: BorderSide(color: c, width: w));

  TextStyle t(double size, FontWeight w, {double ls = 0, double h = 1.4, Color? c}) => TextStyle(
      fontFamily: kFont, fontFamilyFallback: kFontFallback, fontSize: size, fontWeight: w, letterSpacing: ls, height: h, color: c ?? onSurface);

  TextStyle d(double size, FontWeight w, {double ls = 0, double h = 1.2}) => TextStyle(
      fontFamily: kDisplayFont, fontFamilyFallback: kFontFallback, fontSize: size, fontWeight: w, letterSpacing: ls, height: h, color: onSurface);

  // Type scale (px): 48/40/32 display, 30/26/22 headline, 18/15/14 title, 15/14/12.5 body, 14/12.5/11.5 label.
  // Headings tighten with size; small text stays open.
  final text = TextTheme(
    displayLarge: d(48, FontWeight.w700, ls: -1.6, h: 1.05),
    displayMedium: d(40, FontWeight.w700, ls: -1.2, h: 1.08),
    displaySmall: d(32, FontWeight.w700, ls: -1.0, h: 1.12),
    headlineLarge: d(30, FontWeight.w700, ls: -0.8, h: 1.15),
    headlineMedium: d(26, FontWeight.w700, ls: -0.6, h: 1.15),
    headlineSmall: d(22, FontWeight.w700, ls: -0.45, h: 1.2),
    titleLarge: d(18, FontWeight.w700, ls: -0.25, h: 1.25),
    titleMedium: t(15, FontWeight.w600, ls: -0.1, h: 1.3),
    titleSmall: t(14, FontWeight.w600, h: 1.3),
    bodyLarge: t(15, FontWeight.w400, h: 1.5),
    bodyMedium: t(14, FontWeight.w400, h: 1.45),
    bodySmall: t(12.5, FontWeight.w400, h: 1.45, c: muted),
    labelLarge: t(14, FontWeight.w500, h: 1.2),
    labelMedium: t(12.5, FontWeight.w500, h: 1.2),
    labelSmall: t(11.5, FontWeight.w500, ls: 0.1, h: 1.2),
  );

  final focusRing = pal.accent;
  RoundedRectangleBorder rr(double r) => RoundedRectangleBorder(borderRadius: BorderRadius.circular(r));

  final base = ThemeData(
      brightness: b, useMaterial3: true, colorScheme: scheme, scaffoldBackgroundColor: bg, fontFamily: kFont, fontFamilyFallback: kFontFallback);
  return base.copyWith(
    textTheme: text,
    primaryTextTheme: text,
    extensions: [pal],
    dividerTheme: DividerThemeData(color: line, space: 1, thickness: 1),
    splashFactory: NoSplash.splashFactory,
    highlightColor: onSurface.withValues(alpha: 0.04),
    hoverColor: onSurface.withValues(alpha: 0.045),
    focusColor: focusRing.withValues(alpha: 0.12),
    pageTransitionsTheme: const PageTransitionsTheme(builders: {
      TargetPlatform.android: QuickFadePageTransitionsBuilder(),
      TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
      TargetPlatform.windows: QuickFadePageTransitionsBuilder(),
      TargetPlatform.linux: QuickFadePageTransitionsBuilder(),
      TargetPlatform.macOS: CupertinoPageTransitionsBuilder(),
    }),
    appBarTheme: AppBarTheme(
      backgroundColor: bg,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      toolbarHeight: 56,
      titleTextStyle: text.titleLarge,
      iconTheme: IconThemeData(color: onSurface, size: 20),
      shape: Border(bottom: BorderSide(color: line)),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: surface,
      surfaceTintColor: Colors.transparent,
      shadowColor: Colors.transparent,
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.lg), side: BorderSide(color: line)),
    ),
    listTileTheme: ListTileThemeData(
      shape: rr(Radii.md),
      iconColor: muted,
      titleTextStyle: text.titleSmall,
      subtitleTextStyle: text.bodySmall,
      minVerticalPadding: 8,
    ),
    iconTheme: IconThemeData(size: 20, color: onSurface),
    inputDecorationTheme: InputDecorationTheme(
      isDense: true,
      filled: true,
      fillColor: dark ? const Color(0xFF0C0C0F) : Colors.white,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
      border: inputBorder(line),
      enabledBorder: inputBorder(line),
      focusedBorder: inputBorder(focusRing, 1.5),
      errorBorder: inputBorder(pal.danger),
      focusedErrorBorder: inputBorder(pal.danger, 1.5),
      hintStyle: text.bodyMedium?.copyWith(color: muted.withValues(alpha: 0.75)),
      labelStyle: text.bodyMedium?.copyWith(color: muted),
      floatingLabelStyle: text.bodySmall?.copyWith(color: onSurface, fontWeight: FontWeight.w500),
      helperStyle: text.bodySmall,
      errorStyle: text.bodySmall?.copyWith(color: pal.danger),
      prefixIconColor: muted,
      suffixIconColor: muted,
    ),
    textSelectionTheme: TextSelectionThemeData(cursorColor: onSurface, selectionColor: pal.accent.withValues(alpha: 0.28)),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        shape: rr(Radii.md),
        elevation: 0,
        textStyle: text.labelLarge,
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        minimumSize: const Size(0, 44),
        elevation: 0,
        backgroundColor: fill,
        foregroundColor: onSurface,
        shape: rr(Radii.md),
        textStyle: text.labelLarge,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        side: BorderSide(color: line),
        foregroundColor: onSurface,
        shape: rr(Radii.md),
        textStyle: text.labelLarge,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        minimumSize: const Size(0, 40),
        foregroundColor: onSurface,
        shape: rr(Radii.md),
        textStyle: text.labelLarge,
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        minimumSize: const Size(44, 44),
        foregroundColor: muted,
        shape: rr(Radii.md),
      ),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      elevation: 0,
      highlightElevation: 0,
      hoverElevation: 0,
      focusElevation: 0,
      backgroundColor: ink,
      foregroundColor: onInk,
      shape: rr(Radii.lg),
    ),
    chipTheme: ChipThemeData(
      side: BorderSide(color: line),
      backgroundColor: Colors.transparent,
      selectedColor: fill,
      labelStyle: text.labelMedium,
      shape: rr(Radii.md),
      showCheckmark: false,
      padding: const EdgeInsets.symmetric(horizontal: 4),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: SegmentedButton.styleFrom(
        side: BorderSide(color: line),
        shape: rr(Radii.md),
        backgroundColor: Colors.transparent,
        foregroundColor: muted,
        selectedBackgroundColor: fill,
        selectedForegroundColor: onSurface,
        textStyle: text.labelLarge,
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: dark ? const Color(0xFF0F0F12) : Colors.white,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shadowColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.xl), side: BorderSide(color: line)),
      titleTextStyle: text.titleLarge,
      contentTextStyle: text.bodyMedium?.copyWith(color: muted),
      actionsPadding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: ink,
      contentTextStyle: text.bodyMedium?.copyWith(color: onInk, fontWeight: FontWeight.w500),
      actionTextColor: dark ? const Color(0xFF0F766E) : pal.accent,
      shape: rr(Radii.md),
      elevation: 0,
      insetPadding: const EdgeInsets.all(16),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: dark ? const Color(0xFF0F0F12) : Colors.white,
      surfaceTintColor: Colors.transparent,
      showDragHandle: true,
      dragHandleColor: line,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(Radii.xl)),
        side: BorderSide(color: line),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      height: 64,
      indicatorColor: fill,
      indicatorShape: rr(Radii.md),
      labelTextStyle: WidgetStatePropertyAll(text.labelSmall),
    ),
    tabBarTheme: TabBarThemeData(
      dividerColor: line,
      dividerHeight: 1,
      indicatorSize: TabBarIndicatorSize.label,
      labelStyle: text.labelLarge,
      unselectedLabelStyle: text.labelLarge,
      labelColor: onSurface,
      unselectedLabelColor: muted,
      overlayColor: const WidgetStatePropertyAll(Colors.transparent),
      indicator: UnderlineTabIndicator(borderSide: BorderSide(color: onSurface, width: 2)),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: dark ? const Color(0xFF131316) : Colors.white,
      surfaceTintColor: Colors.transparent,
      elevation: 6,
      shadowColor: Colors.black.withValues(alpha: dark ? 0.6 : 0.15),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.md), side: BorderSide(color: line)),
      textStyle: text.bodyMedium,
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(color: ink, borderRadius: BorderRadius.circular(Radii.sm)),
      textStyle: text.labelMedium?.copyWith(color: onInk),
      waitDuration: const Duration(milliseconds: 400),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: onSurface, linearTrackColor: line, circularTrackColor: Colors.transparent),
    scrollbarTheme: ScrollbarThemeData(
      thickness: const WidgetStatePropertyAll(6),
      radius: const Radius.circular(8),
      thumbColor: WidgetStatePropertyAll(muted.withValues(alpha: 0.4)),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? onInk : (dark ? const Color(0xFFA1A1AA) : Colors.white)),
      trackColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? ink : (dark ? const Color(0xFF2A2A30) : const Color(0xFFD4D4D8))),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
    checkboxTheme: CheckboxThemeData(
      shape: rr(4),
      side: BorderSide(color: muted, width: 1.5),
      fillColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? ink : Colors.transparent),
      checkColor: WidgetStatePropertyAll(onInk),
    ),
  );
}

// ------------------------------------------------------------------ motion helpers

/// Short fade (+ small settle) for content that appears. Kept quiet; reserve delays for one hero moment.
class FadeSlideIn extends StatefulWidget {
  final Widget child;
  final Duration delay;
  final Offset from;
  const FadeSlideIn({super.key, required this.child, this.delay = Duration.zero, this.from = const Offset(0, 0.012)});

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

/// Hover/press feedback for tappable cards: the hairline darkens on hover and the card sinks 1px on press.
/// No scaling or glow; motion stays under 150ms.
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
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Listener(
        onPointerDown: (_) => setState(() => _down = true),
        onPointerUp: (_) => setState(() => _down = false),
        onPointerCancel: (_) => setState(() => _down = false),
        child: AnimatedContainer(
          duration: kFast,
          curve: kEase,
          transform: Matrix4.translationValues(0, _down ? 1 : 0, 0),
          decoration: BoxDecoration(
            borderRadius: widget.radius,
            boxShadow: _hover ? elevation(context.isDark, level: 1.2) : const [],
          ),
          // Own layer: hover/press only moves the shadow, it must not repaint the card (a live thumbnail).
          child: RepaintBoundary(child: widget.child),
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
    // Own layer: a repeating animation must only repaint its dot, never the page around it.
    return RepaintBoundary(child: SizedBox(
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
    ));
  }
}

/// Soft shimmering placeholder for loading content.
class Skeleton extends StatefulWidget {
  final double? width, height;
  final BorderRadius radius;
  final bool onDark; // placeholder sitting on a fixed dark surface (screen thumbnails)
  const Skeleton({super.key, this.width, this.height, this.radius = const BorderRadius.all(Radius.circular(Radii.sm)), this.onDark = false});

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
    final dk = widget.onDark || context.isDark;
    final base = widget.onDark ? const Color(0xFF16161A) : context.cs.surfaceContainer;
    final hi = dk ? const Color(0xFF2C2C33) : const Color(0xFFF7F7F8);
    return RepaintBoundary(child: AnimatedBuilder(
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
    ));
  }
}

/// Flat page background with a faint dot grid (the same grid as the logo). Static: no animation, no gradients.
class AuroraBackground extends StatelessWidget {
  final Widget child;
  const AuroraBackground({super.key, required this.child});

  @override
  Widget build(BuildContext context) => Stack(children: [
        Positioned.fill(child: ColoredBox(color: context.cs.surfaceContainerLowest)),
        Positioned.fill(child: CustomPaint(painter: _DotGrid(context.cs.onSurface.withValues(alpha: context.isDark ? 0.07 : 0.09)))),
        child,
      ]);
}

class _DotGrid extends CustomPainter {
  final Color color;
  _DotGrid(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()..color = color;
    const step = 28.0;
    for (double x = step / 2; x < size.width; x += step) {
      for (double y = step / 2; y < size.height; y += step) {
        canvas.drawCircle(Offset(x, y), 1, p);
      }
    }
  }

  @override
  bool shouldRepaint(_DotGrid old) => old.color != color;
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


/// A short plain fade between screens. The stock Material transition slides and scales two full-window pages
/// through offscreen layers at once, which stutters on desktop when the page underneath is busy (live thumbnails).
class QuickFadePageTransitionsBuilder extends PageTransitionsBuilder {
  const QuickFadePageTransitionsBuilder();

  @override
  Duration get transitionDuration => const Duration(milliseconds: 150);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 120);

  @override
  Widget buildTransitions<T>(PageRoute<T> route, BuildContext context, Animation<double> animation,
      Animation<double> secondaryAnimation, Widget child) {
    return FadeTransition(
      opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut),
      child: child,
    );
  }
}
