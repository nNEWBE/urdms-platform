import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Runs the bundled agent as `--broadcast-send`: it captures this screen and uploads it to the server.
/// The key goes over stdin, not the command line. Closing stdin (or this app exiting) ends it.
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

  static Future<ShareSender> launch(String server, String id, String key,
      {required double fps, required void Function(Map<String, dynamic>) onEvent}) async {
    // Picture size follows the chosen smoothness: a slow line gets smaller, softer pictures too.
    final (width, quality) = fps <= 1 ? (1280, 0.45) : fps <= 3 ? (1366, 0.5) : (1600, 0.6);
    final bundled = File('${_dir.path}\\jre\\bin\\javaw.exe');
    final p = await Process.start(bundled.existsSync() ? bundled.path : 'javaw.exe', [
      r'-Djdk.net.unixdomain.tmpdir=C:\ProgramData\URDMS\tmp',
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
    ]);
    p.stdin.writeln(key);
    await p.stdin.flush();
    p.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen((l) {
      try {
        final m = jsonDecode(l);
        if (m is Map) onEvent(Map<String, dynamic>.from(m));
      } catch (_) {}
    });
    p.stderr.drain<void>();
    unawaited(p.exitCode.then((c) => onEvent({'event': 'exited', 'code': c})));
    return ShareSender._(p);
  }

  void stop() {
    try {
      _p.stdin.writeln('stop');
      unawaited(_p.stdin.flush().then((_) => _p.stdin.close()).catchError((_) {}));
    } catch (_) {}
    Timer(const Duration(seconds: 3), () => _p.kill());
  }
}
