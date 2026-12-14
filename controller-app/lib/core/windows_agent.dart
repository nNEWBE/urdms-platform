import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'agent_bridge.dart';
import 'api.dart';

/// Device mode on Windows.
///
/// The Windows agent is a Java program (webrtc-java and JNA need native libraries, so it cannot be
/// compiled into the Flutter runner). It ships inside the app
/// folder as `agent\urdms-agent.jar` with its own `agent\jre`, so the console .exe and the agent are
/// one download. This class pairs it, runs it detached and reads the state file it keeps next to its
/// config, which is also how a restarted console finds an agent it started earlier.
class WindowsAgent {
  WindowsAgent._();

  static final WindowsAgent I = WindowsAgent._();

  static const _tmp = r'C:\ProgramData\URDMS\tmp';

  Directory get _dir {
    final override = Platform.environment['URDMS_AGENT_DIR'];
    if (override != null && override.isNotEmpty) return Directory(override);
    return Directory('${File(Platform.resolvedExecutable).parent.path}\\agent');
  }

  File get _jar => File('${_dir.path}\\urdms-agent.jar');

  /// The bundled runtime, or whatever `java` is on PATH when the app runs from a dev build.
  String _java({required bool windowless}) {
    final name = windowless ? 'javaw.exe' : 'java.exe';
    final bundled = File('${_dir.path}\\jre\\bin\\$name');
    return bundled.existsSync() ? bundled.path : name;
  }

  bool get installed => _jar.existsSync();

  /// The agent build shipped with this console, which an admin can publish as the release for lab PCs.
  /// [label] is the build's timestamp, which is what distinguishes one build from the next here.
  Future<({List<int> bytes, String label})?> bundledAgent() async {
    if (!installed) return null;
    return (
      bytes: await _jar.readAsBytes(),
      label: (await _jar.lastModified()).toLocal().toString().split('.').first,
    );
  }

  /// Same two locations `AgentConfig` picks between, most-preferred first.
  Iterable<String> get _configDirs sync* {
    final pd = Platform.environment['ProgramData'];
    if (pd != null && pd.isNotEmpty) yield '$pd\\URDMS';
    final home = Platform.environment['USERPROFILE'];
    if (home != null && home.isNotEmpty) yield '$home\\AppData\\Roaming\\URDMS';
  }

  File? _find(String name) {
    for (final d in _configDirs) {
      final f = File('$d\\$name');
      if (f.existsSync()) return f;
    }
    return null;
  }

  Map<String, String> _props(File? f) {
    if (f == null) return const {};
    final out = <String, String>{};
    for (final line in f.readAsLinesSync()) {
      if (line.startsWith('#')) continue;
      final i = line.indexOf('=');
      if (i > 0) out[line.substring(0, i).trim()] = line.substring(i + 1).trim();
    }
    return out;
  }

  Future<bool> _alive(int pid) async {
    if (pid <= 0) return false;
    final r = await Process.run('tasklist', ['/FI', 'PID eq $pid', '/NH']);
    return r.stdout.toString().contains('$pid');
  }

  Future<AgentStatus> read() async {
    final cfg = _props(_find('agent.properties'));
    final paired = (cfg['token'] ?? '').isNotEmpty && (cfg['serverUrl'] ?? '').isNotEmpty;
    final st = _props(_find('agent.state'));
    final pid = int.tryParse(st['pid'] ?? '') ?? 0;
    final running = await _alive(pid);
    final guard = _props(_find('vault\\guard.dat'));
    return AgentStatus(
      paired: paired,
      server: cfg['serverUrl'],
      deviceId: int.tryParse(cfg['deviceId'] ?? '') ?? 0,
      // The Windows agent injects input through the OS directly, so there is no extra switch to turn on.
      touchControl: true,
      autoStart: cfg['autoStart'] != 'false',
      tamperProtected: guard['tamperProtected'] == 'true',
      state: running ? (st['state'] ?? 'connecting') : 'stopped',
    );
  }

  /// Checks effective tamper protection (server first, then local vault/guard.dat).
  Future<bool> isTamperProtected() async {
    if (!installed) {
      return _props(_find('vault\\guard.dat'))['tamperProtected'] == 'true';
    }
    try {
      final r = await Process.run(_java(windowless: true), _args(['--tamper-status']));
      return r.exitCode == 10;
    } catch (_) {
      return _props(_find('vault\\guard.dat'))['tamperProtected'] == 'true';
    }
  }

  /// [strict]: a client (not an admin) is acting, so "no password set" is a refusal, not a free pass.
  Future<void> _runControl(String action, String? password, {bool strict = false}) async {
    _require();
    final proc = await Process.start(
        _java(windowless: true), _args(['--control', action, '--password-stdin', if (strict) '--require-password']));
    proc.stdin.writeln(password ?? '');
    await proc.stdin.flush();
    await proc.stdin.close();
    final outF = utf8.decodeStream(proc.stdout);
    final errF = utf8.decodeStream(proc.stderr);
    final rc = await proc.exitCode;
    final err = (await errF).trim();
    final out = (await outF).trim();
    if (rc != 0) {
      throw ApiException(0, err.isNotEmpty ? err : (out.isNotEmpty ? out : 'Action denied (exit $rc).'));
    }
  }

  Stream<AgentStatus> watch() async* {
    while (true) {
      yield await read();
      await Future<void>.delayed(const Duration(seconds: 2));
    }
  }

  List<String> _args(List<String> rest) => [
        '--enable-native-access=ALL-UNNAMED',
        '-Djdk.net.unixdomain.tmpdir=$_tmp',
        '-jar',
        _jar.path,
        ...rest,
      ];

  void _require() {
    if (!installed) {
      throw ApiException(0,
          'The agent is not bundled with this build. Expected ${_jar.path}. Build it with agent-windows\\build-dist.cmd and reinstall.');
    }
  }

  Future<AgentStatus> pair(String server, String code) async {
    _require();
    await Directory(_tmp).create(recursive: true);
    final r = await Process.run(_java(windowless: false), _args(['--pair', server, code]));
    if (r.exitCode != 0) {
      final msg = '${r.stderr}'.trim().isEmpty ? '${r.stdout}'.trim() : '${r.stderr}'.trim();
      throw ApiException(0, msg.isEmpty ? 'Pairing failed (exit ${r.exitCode}).' : msg.split('\n').last);
    }
    return start();
  }

  Process? _enrolling;

  /// Joins a server on the local network without a code: finds it (or uses [server]), asks to enroll and waits
  /// until an admin approves this PC in the console (up to 15 minutes), then starts the agent.
  Future<AgentStatus> enroll(String? server) async {
    _require();
    await Directory(_tmp).create(recursive: true);
    final p = await Process.start(_java(windowless: false), _args(['--enroll', if (server != null && server.isNotEmpty) server]));
    _enrolling = p;
    final out = utf8.decodeStream(p.stdout);
    final err = utf8.decodeStream(p.stderr);
    final rc = await p.exitCode;
    _enrolling = null;
    final e = (await err).trim();
    if (rc != 0) {
      final msg = e.isEmpty ? (await out).trim() : e;
      throw ApiException(0, msg.isEmpty ? 'Joining failed (exit $rc).' : msg.split('\n').last);
    }
    return start();
  }

  /// Stops waiting for approval.
  void cancelEnroll() => _enrolling?.kill();

  Future<AgentStatus> start() async {
    _require();
    final s = await read();
    if (s.running) return s;
    await Directory(_tmp).create(recursive: true);
    await Process.start(_java(windowless: true), _args(const []), mode: ProcessStartMode.detached);
    // The agent writes its state file as it comes up; give it a moment so the UI does not flash "Stopped".
    await Future<void>.delayed(const Duration(milliseconds: 600));
    return read();
  }

  Future<AgentStatus> stop({String? password, bool strict = false}) async {
    if (installed) {
      await _runControl('STOP_AGENT', password, strict: strict);
      return read();
    }
    final pid = int.tryParse(_props(_find('agent.state'))['pid'] ?? '') ?? 0;
    if (pid > 0) await Process.run('taskkill', ['/PID', '$pid', '/T', '/F']);
    final f = _find('agent.state');
    if (f != null && f.existsSync()) f.deleteSync();
    return read();
  }

  /// Registers or removes the agent's start at Windows logon (the agent does the work; see Autostart.java).
  /// A running agent re-applies the saved setting each time it starts, so this also survives updates.
  Future<AgentStatus> setAutoStart(bool on, {String? password, bool strict = false}) async {
    _require();
    if (!on) {
      await _runControl('AUTOSTART_OFF', password, strict: strict);
      return read();
    }
    final r = await Process.run(_java(windowless: true), _args(['--autostart', 'on']));
    if (r.exitCode != 0) {
      final msg = '${r.stderr}'.trim();
      throw ApiException(0, msg.isEmpty ? 'Could not change auto-start (exit ${r.exitCode}).' : msg.split('\n').last);
    }
    return read();
  }

  /// True when the inbound Windows Firewall rule "URDMS Agent" exists (netsh exits non-zero when no rule
  /// matches, which works on any Windows language). Without it Windows asks to "Allow access" on the
  /// first remote session.
  Future<bool> firewallAllowed() async {
    try {
      final r = await Process.run('netsh', ['advfirewall', 'firewall', 'show', 'rule', 'name=URDMS Agent', 'dir=in']);
      return r.exitCode == 0;
    } catch (_) {
      return true;
    }
  }

  Future<AgentStatus> unpair({String? password, bool strict = false}) async {
    if (installed) {
      await _runControl('UNPAIR', password, strict: strict);
      return read();
    }
    await stop(password: password, strict: strict);
    return read();
  }
}
