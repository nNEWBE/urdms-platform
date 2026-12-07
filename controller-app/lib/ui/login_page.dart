import 'package:flutter/material.dart';

import '../core/api.dart';
import 'theme.dart';

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _server = TextEditingController(text: Api.I.baseUrl);
  final _user = TextEditingController();
  final _pass = TextEditingController();
  final _form = GlobalKey<FormState>();
  bool _busy = false;
  bool _obscure = true;
  String? _error;

  Future<void> _login() async {
    if (!_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await Api.I.login(_server.text, _user.text.trim(), _pass.text);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 940;
    return Scaffold(
      body: AuroraBackground(
        child: SafeArea(
          child: wide
              ? Row(children: [
                  const Expanded(flex: 11, child: _BrandPanel()),
                  Expanded(flex: 9, child: Center(child: _formCard(context, wide: true))),
                ])
              : Center(child: _formCard(context, wide: false)),
        ),
      ),
    );
  }

  Widget _formCard(BuildContext context, {required bool wide}) {
    final cs = context.cs;
    Widget field(Widget w, int i) => FadeSlideIn(delay: Duration(milliseconds: 120 + i * 70), child: w);
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: FadeSlideIn(
          from: const Offset(0, 0.04),
          child: Container(
            padding: const EdgeInsets.fromLTRB(28, 30, 28, 28),
            decoration: BoxDecoration(
              color: cs.surface.withValues(alpha: context.isDark ? 0.88 : 0.94),
              borderRadius: BorderRadius.circular(Radii.xl + 4),
              border: Border.all(color: cs.outlineVariant),
              boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: context.isDark ? 0.45 : 0.08), blurRadius: 48, offset: const Offset(0, 24))],
            ),
            child: Form(
              key: _form,
              child: AutofillGroup(
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
                  if (!wide)
                    field(
                      Padding(
                        padding: const EdgeInsets.only(bottom: 18),
                        child: Row(children: [
                          const _Logo(size: 44),
                          const SizedBox(width: 12),
                          Text('URDMS', style: context.tt.titleLarge?.copyWith(letterSpacing: 1.4, fontWeight: FontWeight.w800)),
                        ]),
                      ),
                      0,
                    ),
                  field(Text('Welcome back', style: context.tt.headlineSmall), 0),
                  const SizedBox(height: 4),
                  field(Text('Sign in to manage your labs and devices.', style: TextStyle(color: cs.onSurfaceVariant)), 1),
                  const SizedBox(height: 24),
                  field(
                    TextFormField(
                      controller: _server,
                      decoration: const InputDecoration(
                        labelText: 'Server address',
                        prefixIcon: Icon(Icons.dns_outlined),
                        hintText: 'http://100.x.y.z:8080 or https://name.duckdns.org',
                      ),
                      keyboardType: TextInputType.url,
                      validator: (v) => v == null || v.trim().isEmpty ? 'Required' : null,
                    ),
                    2,
                  ),
                  const SizedBox(height: 14),
                  field(
                    TextFormField(
                      controller: _user,
                      autofillHints: const [AutofillHints.username],
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration(labelText: 'Username', prefixIcon: Icon(Icons.person_outline)),
                      validator: (v) => v == null || v.trim().isEmpty ? 'Required' : null,
                    ),
                    3,
                  ),
                  const SizedBox(height: 14),
                  field(
                    TextFormField(
                      controller: _pass,
                      obscureText: _obscure,
                      autofillHints: const [AutofillHints.password],
                      decoration: InputDecoration(
                        labelText: 'Password',
                        prefixIcon: const Icon(Icons.lock_outline),
                        suffixIcon: IconButton(
                          icon: Icon(_obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                          onPressed: () => setState(() => _obscure = !_obscure),
                        ),
                      ),
                      validator: (v) => v == null || v.isEmpty ? 'Required' : null,
                      onFieldSubmitted: (_) => _login(),
                    ),
                    4,
                  ),
                  AnimatedSize(
                    duration: kMed,
                    curve: kEase,
                    alignment: Alignment.topCenter,
                    child: _error == null
                        ? const SizedBox(width: double.infinity)
                        : Container(
                            margin: const EdgeInsets.only(top: 14),
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: context.pal.danger.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(Radii.md),
                            ),
                            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Icon(Icons.error_outline, size: 18, color: context.pal.danger),
                              const SizedBox(width: 8),
                              Expanded(child: Text(_error!, style: TextStyle(color: context.pal.danger, fontSize: 13))),
                            ]),
                          ),
                  ),
                  const SizedBox(height: 22),
                  field(
                    FilledButton(
                      onPressed: _busy ? null : _login,
                      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                      child: AnimatedSwitcher(
                        duration: kFast,
                        child: _busy
                            ? SizedBox(
                                key: const ValueKey('busy'),
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(strokeWidth: 2.4, color: cs.onPrimary),
                              )
                            : const Row(
                                key: ValueKey('idle'),
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [Text('Sign in'), SizedBox(width: 8), Icon(Icons.chevron_right_rounded, size: 24)],
                              ),
                      ),
                    ),
                    5,
                  ),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Logo extends StatelessWidget {
  final double size;
  const _Logo({this.size = 48});

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(size * 0.3),
          gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [context.cs.primary, context.pal.accent]),
          boxShadow: [BoxShadow(color: context.cs.primary.withValues(alpha: 0.4), blurRadius: 20, offset: const Offset(0, 8))],
        ),
        child: Icon(Icons.hub_rounded, color: context.cs.onPrimary, size: size * 0.55),
      );
}

class _BrandPanel extends StatelessWidget {
  const _BrandPanel();

  @override
  Widget build(BuildContext context) {
    final features = const [
      (Icons.grid_view_rounded, 'Live lab map', 'Every seat, thumbnail and alert in real time.'),
      (Icons.screen_share_outlined, 'Remote screen & control', 'Peer-to-peer, always visible to the person at the device.'),
      (Icons.auto_awesome_outlined, 'JARVIS assistant', 'Ask in plain language. Risky actions need your approval.'),
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(64, 48, 32, 48),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
        FadeSlideIn(child: Row(children: [
          const _Logo(),
          const SizedBox(width: 14),
          Text('URDMS', style: context.tt.headlineSmall?.copyWith(letterSpacing: 2, fontWeight: FontWeight.w800)),
        ])),
        const SizedBox(height: 36),
        FadeSlideIn(
          delay: const Duration(milliseconds: 100),
          child: Text('Every lab device,\none calm console.',
              style: context.tt.displaySmall?.copyWith(fontWeight: FontWeight.w800, letterSpacing: -1.5, height: 1.08)),
        ),
        const SizedBox(height: 16),
        FadeSlideIn(
          delay: const Duration(milliseconds: 180),
          child: Text('Monitor, control and manage Windows PCs and Android devices from anywhere.',
              style: TextStyle(fontSize: 17, color: context.cs.onSurfaceVariant, height: 1.5)),
        ),
        const SizedBox(height: 40),
        for (var i = 0; i < features.length; i++)
          FadeSlideIn(
            delay: Duration(milliseconds: 260 + i * 90),
            child: Padding(
              padding: const EdgeInsets.only(bottom: 18),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(color: context.cs.primary.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(Radii.md)),
                  child: Icon(features[i].$1, color: context.cs.primary, size: 22),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(features[i].$2, style: context.tt.titleMedium),
                    const SizedBox(height: 2),
                    Text(features[i].$3, style: TextStyle(color: context.cs.onSurfaceVariant)),
                  ]),
                ),
              ]),
            ),
          ),
      ]),
    );
  }
}
