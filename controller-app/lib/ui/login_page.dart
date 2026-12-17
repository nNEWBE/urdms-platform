import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../core/agent_bridge.dart';
import '../core/api.dart';
import '../core/lan.dart';
import '../core/local_server_stub.dart' if (dart.library.io) '../core/local_server.dart';
import 'device_mode_page.dart';
import 'kit.dart';
import 'theme.dart';

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

/// Where the console connects: the hosted server on the VPS, or a server on the local Ethernet (no internet).
enum _ConnMode { online, lan }

/// The hosted URDMS server (VPS). Used to prefill the address in Online mode.
const _hostedServer = 'https://103-120-194-19.sslip.io';

/// True for loopback, private (10/8, 172.16/12, 192.168/16) and link-local (169.254/16, a plain switch with no router)
/// addresses, so a saved address of a LAN server opens the sign-in screen in Local network mode.
bool _isLanUrl(String url) {
  final h = Uri.tryParse(url.trim())?.host ?? '';
  if (h == 'localhost' || h.startsWith('127.') || h.startsWith('10.') || h.startsWith('192.168.') || h.startsWith('169.254.')) return true;
  final m = RegExp(r'^172\.(\d+)\.').firstMatch(h);
  final b = m == null ? -1 : int.parse(m.group(1)!);
  return b >= 16 && b <= 31;
}

class _LoginPageState extends State<LoginPage> {
  final _server = TextEditingController(text: Api.I.baseUrl);
  late _ConnMode _mode = !kIsWeb && _isLanUrl(Api.I.baseUrl) ? _ConnMode.lan : _ConnMode.online;
  String? _savedOnlineUrl; // what the field held in Online mode, restored when switching back
  final _user = TextEditingController();
  final _pass = TextEditingController();
  final _form = GlobalKey<FormState>();
  bool _busy = false;
  bool _obscure = true;
  String? _error;
  List<LanServer> _found = const [];
  bool _scanning = false;
  String? _localStatus;

  @override
  void initState() {
    super.initState();
    if (_mode == _ConnMode.online && !kIsWeb && _server.text.trim().isEmpty) _server.text = _hostedServer;
    _scan();
  }

  void _setMode(_ConnMode m) {
    if (m == _mode) return;
    setState(() {
      _error = null;
      if (m == _ConnMode.lan) {
        _savedOnlineUrl = _server.text;
        _server.text = _found.isNotEmpty ? _found.first.url : '';
      } else {
        final back = _savedOnlineUrl ?? '';
        _server.text = back.trim().isEmpty || _isLanUrl(back) ? _hostedServer : back;
      }
      _mode = m;
    });
    if (m == _ConnMode.lan && _found.isEmpty && !_scanning) _scan();
  }

  @override
  void dispose() {
    _server.dispose();
    _user.dispose();
    _pass.dispose();
    super.dispose();
  }

  Future<void> _scan() async {
    if (kIsWeb) return; // a browser is already on the server it should use
    setState(() => _scanning = true);
    final r = await Lan.scan();
    if (!mounted) return;
    setState(() {
      _found = r;
      _scanning = false;
      // Local network mode: fill in the server that answered, so nobody has to type a 169.254.x.x address.
      if (_mode == _ConnMode.lan && r.isNotEmpty && _server.text.trim().isEmpty) _server.text = r.first.url;
    });
  }

  /// Windows only: run the bundled server on this PC, then sign in as its admin.
  Future<void> _startLocal() async {
    setState(() {
      _error = null;
      _localStatus = 'Starting the server on this PC...';
    });
    try {
      await LocalServer.I.ensureRunning(onStatus: (m) => mounted ? setState(() => _localStatus = m) : null);
      _server.text = LocalServer.url;
      await LocalServer.I.signIn();
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _localStatus = null);
    }
  }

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
      body: wide
          ? Row(children: [
              const Expanded(flex: 11, child: _BrandPanel()),
              Expanded(flex: 9, child: Center(child: _formBody(context, wide: true))),
            ])
          : AuroraBackground(child: SafeArea(child: Center(child: _formBody(context, wide: false)))),
    );
  }

  Widget _formBody(BuildContext context, {required bool wide}) {
    final cs = context.cs;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: Container(
          padding: wide ? EdgeInsets.zero : const EdgeInsets.fromLTRB(24, 28, 24, 24),
          decoration: wide
              ? null
              : BoxDecoration(
                  color: cs.surface,
                  borderRadius: BorderRadius.circular(Radii.xl),
                  border: Border.all(color: context.line),
                  boxShadow: elevation(context.isDark, level: 2),
                ),
          child: Form(
            key: _form,
            child: AutofillGroup(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
                if (!wide) ...[const Align(alignment: Alignment.centerLeft, child: BrandLogo(size: 36)), const SizedBox(height: 28)],
                Text('Sign in', style: context.tt.headlineSmall),
                const SizedBox(height: 4),
                Text('Use your console account to manage labs and devices.', style: context.tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant)),
                const SizedBox(height: 20),
                if (!kIsWeb) ...[
                  SegmentedButton<_ConnMode>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: _ConnMode.online, icon: Icon(Icons.cloud_outlined, size: 18), label: Text('Online (VPS)')),
                      ButtonSegment(value: _ConnMode.lan, icon: Icon(Icons.lan_outlined, size: 18), label: Text('Local network')),
                    ],
                    selected: {_mode},
                    onSelectionChanged: (v) => _setMode(v.first),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _mode == _ConnMode.online
                        ? 'Connect to the hosted server over the internet.'
                        : 'Ethernet or Wi-Fi in the lab, no internet needed. PCs on the same switch find the server by themselves.',
                    style: context.tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                  ),
                  const SizedBox(height: 20),
                ],
                if (_mode == _ConnMode.lan) ...[_lanPanel(context), const SizedBox(height: 16)],
                AppField(
                  'Server address',
                  controller: _server,
                  hint: _mode == _ConnMode.lan ? 'http://169.254.x.x:8080' : _hostedServer,
                  mono: true,
                  keyboardType: TextInputType.url,
                  validator: (v) => v == null || v.trim().isEmpty ? 'Enter the server address' : null,
                ),
                const SizedBox(height: 16),
                AppField(
                  'Username',
                  controller: _user,
                  autofillHints: const [AutofillHints.username],
                  textInputAction: TextInputAction.next,
                  validator: (v) => v == null || v.trim().isEmpty ? 'Enter your username' : null,
                ),
                const SizedBox(height: 16),
                AppField(
                  'Password',
                  controller: _pass,
                  obscure: _obscure,
                  autofillHints: const [AutofillHints.password],
                  suffix: IconButton(
                    tooltip: _obscure ? 'Show password' : 'Hide password',
                    icon: Icon(_obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined, size: 18),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                  validator: (v) => v == null || v.isEmpty ? 'Enter your password' : null,
                  onSubmitted: (_) => _login(),
                ),
                AnimatedSize(
                  duration: kMed,
                  curve: kEase,
                  alignment: Alignment.topCenter,
                  child: _error == null
                      ? const SizedBox(width: double.infinity)
                      : Container(
                          margin: const EdgeInsets.only(top: 16),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: context.pal.danger.withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(Radii.md),
                            border: Border.all(color: context.pal.danger.withValues(alpha: 0.3)),
                          ),
                          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Icon(Icons.error_outline, size: 18, color: context.pal.danger),
                            const SizedBox(width: 8),
                            Expanded(child: Text(_error!, style: context.tt.bodySmall?.copyWith(color: context.pal.danger))),
                          ]),
                        ),
                ),
                const SizedBox(height: 24),
                AppButton('Sign in', busy: _busy, expand: true, onPressed: _busy ? null : _login),
                if (AgentBridge.supported) ...[
                  const SizedBox(height: 12),
                  AppButton('Use this PC as a managed device',
                      icon: Icons.desktop_windows_outlined,
                      variant: BtnVariant.ghost,
                      expand: true,
                      onPressed: () => openDeviceMode(Navigator.of(context))),
                ],
              ]),
            ),
          ),
        ),
      ),
    );
  }

  /// Local network mode: servers found on the Ethernet, a rescan, and running the server on this PC.
  Widget _lanPanel(BuildContext context) {
    final cs = context.cs;
    final small = context.tt.bodySmall?.copyWith(color: cs.onSurfaceVariant);
    final canHost = AgentBridge.supported && LocalServer.I.available;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(Radii.md),
        border: Border.all(color: context.line),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          Expanded(child: Text('Servers on this network', style: context.tt.labelLarge)),
          if (_scanning)
            const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
          else
            TextButton.icon(onPressed: _scan, icon: const Icon(Icons.refresh_rounded, size: 16), label: const Text('Scan again')),
        ]),
        const SizedBox(height: 6),
        if (_found.isEmpty)
          Text(_scanning ? 'Looking for servers on this network...' : 'No server found yet. Start one on the teacher\'s PC, or type its address below.', style: small)
        else
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final f in _found)
              ChoiceChip(
                avatar: const Icon(Icons.lan_rounded, size: 16),
                label: Text('${f.name} · ${f.url.replaceFirst('http://', '')}'),
                selected: _server.text.trim() == f.url,
                onSelected: (_) => setState(() => _server.text = f.url),
              ),
          ]),
        if (AgentBridge.supported) ...[
          const SizedBox(height: 12),
          AppButton(_localStatus ?? 'Start a server on this PC',
              icon: Icons.dns_outlined,
              variant: BtnVariant.outline,
              busy: _localStatus != null,
              expand: true,
              onPressed: !canHost || _busy || _localStatus != null ? null : _startLocal),
          if (!canHost) ...[
            const SizedBox(height: 6),
            Text('This install has no built-in server. Install the latest URDMS setup on the teacher\'s PC to host one.', style: small),
          ],
        ],
      ]),
    );
  }
}

/// Left half on wide screens: a quiet, flat panel with the logo, one line of positioning and a seat-map motif.
class _BrandPanel extends StatelessWidget {
  const _BrandPanel();

  @override
  Widget build(BuildContext context) {
    final dark = context.isDark;
    return Container(
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF0B0B0D) : const Color(0xFF111113),
        border: Border(right: BorderSide(color: context.line)),
      ),
      padding: const EdgeInsets.fromLTRB(56, 48, 56, 48),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const _OnDark(child: BrandLogo(size: 34)),
        const Spacer(),
        const Align(alignment: Alignment.centerLeft, child: _SeatMap()),
        const SizedBox(height: 40),
        Text(
          'See every device in the lab.\nControl any of them.',
          style: context.tt.displaySmall?.copyWith(color: const Color(0xFFFAFAFA), height: 1.1),
        ),
        const SizedBox(height: 14),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Text(
            'Monitor Windows PCs, approve software requests and open a remote screen. Anyone at the device can always see when you are connected.',
            style: context.tt.bodyLarge?.copyWith(color: const Color(0xFFA1A1AA)),
          ),
        ),
        const SizedBox(height: 8),
      ]),
    );
  }
}

class _OnDark extends StatelessWidget {
  final Widget child;
  const _OnDark({required this.child});

  @override
  Widget build(BuildContext context) => Theme(
        data: buildTheme(Brightness.dark),
        child: child,
      );
}

/// Static 8x4 grid of "seats": most online, a few offline, one selected. Echoes the logo.
class _SeatMap extends StatelessWidget {
  const _SeatMap();

  static const _off = {3, 9, 14, 22, 27};
  static const _selected = 12;

  @override
  Widget build(BuildContext context) {
    final teal = AppPalette.dark.accent;
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        for (var i = 0; i < 32; i++)
          SizedBox(
            width: 38,
            height: 28,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(Radii.sm),
                color: i == _selected ? teal : Colors.white.withValues(alpha: _off.contains(i) ? 0.04 : 0.11),
                border: Border.all(color: i == _selected ? teal : Colors.white.withValues(alpha: _off.contains(i) ? 0.10 : 0.0)),
              ),
            ),
          ),
      ],
    ).sized(width: 8 * 38 + 7 * 10);
  }
}

extension on Widget {
  Widget sized({required double width}) => SizedBox(width: width, child: this);
}
