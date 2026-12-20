import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Runs the bundled agent as `--broadcast-send`: it captures this screen (or one window) and uploads it to the
/// server. The key goes over stdin, not the command line. Later stdin lines switch the source or stop it;
/// closing stdin (or this app exiting) ends it.
class ShareSender {
  final Process _p;
  ShareSender._(this._p);

  static Directory get _dir {
    final override = Platform.environment['URDMS_AGENT_DIR'];
    if (override != null && override.isNotEmpty) return Directory(override);
    return Directory('${File(Platform.resolvedExecutable).parent.path}\\agent');
  }

  static File get _jar => File('${_dir.path}\\urdms-agent.jar');

  static bool get supported => Platform.isWindows && _jar.existsSync();

  static String get _java {
    final bundled = File('${_dir.path}\\jre\\bin\\javaw.exe');
    return bundled.existsSync() ? bundled.path : 'javaw.exe';
  }

  static const _tmp = r'-Djdk.net.unixdomain.tmpdir=C:\ProgramData\URDMS\tmp';

  /// The device id of this PC's own agent when it is paired with [server] (same host), so the share is not sent
  /// back to this PC: its locked viewer would cover this screen and be captured in turn.
  static int? ownDeviceId(String server) {
    if (!Platform.isWindows) return null;
    final env = Platform.environment;
    final dirs = [
      if ((env['URDMS_AGENT_HOME'] ?? '').isNotEmpty) env['URDMS_AGENT_HOME']!,
      if ((env['ProgramData'] ?? '').isNotEmpty) '${env['ProgramData']}\\URDMS',
      if ((env['APPDATA'] ?? '').isNotEmpty) '${env['APPDATA']}\\URDMS',
    ];
    for (final d in dirs) {
      try {
        final f = File('$d\\agent.properties');
        if (!f.existsSync()) continue;
        final props = <String, String>{};
        for (final line in f.readAsLinesSync()) {
          final i = line.indexOf('=');
          if (line.startsWith('#') || i <= 0) continue;
          // java.util.Properties escapes ':' and '=' with a backslash.
          props[line.substring(0, i).trim()] = line.substring(i + 1).trim().replaceAllMapped(RegExp(r'\\(.)'), (m) => m[1]!);
        }
        final id = int.tryParse(props['deviceId'] ?? '');
        final agentHost = Uri.tryParse(props['serverUrl'] ?? '')?.host.toLowerCase();
        final ourHost = Uri.tryParse(server)?.host.toLowerCase();
        if (id != null && id > 0 && agentHost != null && agentHost == ourHost) return id;
        return null;
      } catch (_) {}
    }
    return null;
  }

  static Future<Map<String, dynamic>> listSources() async {
    if (!supported) return const {'monitors': [], 'windows': []};
    final r = await Process.run(_java, [
      _tmp,
      '-jar',
      _jar.path,
      '--list-sources',
    ], stdoutEncoding: utf8).timeout(const Duration(seconds: 20));
    for (final l in const LineSplitter().convert(r.stdout as String)) {
      try {
        final m = jsonDecode(l);
        if (m is Map && m['event'] == 'sources') return Map<String, dynamic>.from(m);
      } catch (_) {}
    }
    throw Exception('Could not list screens and windows (exit code ${r.exitCode})');
  }

  static Future<ShareSender> launch(
    String server,
    String id,
    String key, {
    required double fps,
    required String source,
    required void Function(ShareSender, Map<String, dynamic>) onEvent,
  }) async {
    // Picture size follows the chosen smoothness: a slow line gets smaller, softer pictures too.
    final (width, quality) = fps <= 1
        ? (1280, 0.45)
        : fps <= 3
        ? (1366, 0.5)
        : (1600, 0.6);
    final p = await Process.start(_java, [
      _tmp,
      '-jar',
      _jar.path,
      '--broadcast-send',
      server,
      id,
      '--fps',
      '$fps',
      '--width',
      '$width',
      '--quality',
      '$quality',
      '--source',
      source,
    ]);
    final s = ShareSender._(p);
    p.stdin.writeln(key);
    await p.stdin.flush();
    p.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen((l) {
      try {
        final m = jsonDecode(l);
        if (m is Map) onEvent(s, Map<String, dynamic>.from(m));
      } catch (_) {}
    });
    p.stderr.drain<void>();
    unawaited(p.exitCode.then((c) => onEvent(s, {'event': 'exited', 'code': c})));
    return s;
  }

  bool _closed = false;

  void send(String line) {
    if (_closed) return;
    try {
      _p.stdin.writeln(line);
      unawaited(_p.stdin.flush().catchError((_) {}));
    } catch (_) {}
  }

  void stop() {
    if (_closed) return;
    try {
      _p.stdin.writeln('stop');
      _closed = true;
      unawaited(_p.stdin.flush().then((_) => _p.stdin.close()).catchError((_) {}));
    } catch (_) {}
    Timer(const Duration(seconds: 3), () => _p.kill());
  }
}
