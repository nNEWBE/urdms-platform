import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';

/// The URDMS server running on this Windows PC, for a lab with no other server (no internet needed).
///
/// It is the same Spring Boot server as the hosted one, shipped as `agent\urdms-server.jar` and run with the
/// agent's private Java runtime. Lab PCs find it by the LAN beacon it sends, ask to join, and the admin
/// approves them in the console. It keeps running when the console closes, so students' PCs stay connected;
/// [stop] ends it. Its data lives in `ProgramData\URDMS\server`.
class LocalServer {
  LocalServer._();

  static final LocalServer I = LocalServer._();

  static const url = 'http://127.0.0.1:8080';
  static const _data = r'C:\ProgramData\URDMS\server';
  static const _tmp = r'C:\ProgramData\URDMS\tmp';

  /// The hosted site whose releases this server copies for the lab PCs (see UpdateMirror on the server).
  static const _updateSource = 'https://103-120-194-19.sslip.io';

  Directory get _agentDir {
    final override = Platform.environment['URDMS_AGENT_DIR'];
    if (override != null && override.isNotEmpty) return Directory(override);
    return Directory('${File(Platform.resolvedExecutable).parent.path}\\agent');
  }

  File get _jar => File('${_agentDir.path}\\urdms-server.jar');

  bool get available => Platform.isWindows && _jar.existsSync();

  Future<bool> healthy() async {
    try {
      final r = await http.get(Uri.parse('$url/api/health')).timeout(const Duration(seconds: 2));
      return r.statusCode == 200 && r.body.contains('urdms-server');
    } catch (_) {
      return false;
    }
  }

  static String _secret(int bytes) {
    final r = Random.secure();
    return base64UrlEncode(List<int>.generate(bytes, (_) => r.nextInt(256))).replaceAll('=', '');
  }

  /// Starts the server if it is not already answering, and waits until it is ready (first start takes ~20 s).
  Future<void> ensureRunning({void Function(String)? onStatus}) async {
    if (!available) throw ApiException(0, 'The server is not bundled with this build. Build the Windows app after agent-windows\\build-dist.cmd.');
    if (await healthy()) return;
    onStatus?.call('Starting the server...');
    final prefs = await SharedPreferences.getInstance();
    final pw = prefs.getString('localAdminPw') ?? _secret(15);
    final jwt = prefs.getString('localJwt') ?? _secret(40);
    await prefs.setString('localAdminPw', pw);
    await prefs.setString('localJwt', jwt);
    await Directory(_data).create(recursive: true);
    await Directory(_tmp).create(recursive: true);

    final bundled = File('${_agentDir.path}\\jre\\bin\\javaw.exe');
    final proc = await Process.start(
      bundled.existsSync() ? bundled.path : 'javaw.exe',
      [
        '-Xmx512m',
        '-Djdk.net.unixdomain.tmpdir=$_tmp',
        '-Dlogging.file.name=$_data\\server.log',
        '-jar',
        _jar.path,
      ],
      workingDirectory: _data,
      environment: {
        'URDMS_ADMIN_PASSWORD': pw,
        'URDMS_JWT_SECRET': jwt,
        'URDMS_PORT': '8080',
        // Lab PCs check this server for updates. Whenever it can reach the website, it keeps a copy of the
        // latest Windows installer and agent in web\downloads, so they update with no internet of their own.
        'URDMS_WEB_ROOT': '$_data\\web',
        'URDMS_UPDATE_SOURCE': _updateSource,
      },
      mode: ProcessStartMode.detached,
    );
    await File('$_data\\server.pid').writeAsString('${proc.pid}');

    final end = DateTime.now().add(const Duration(seconds: 90));
    while (DateTime.now().isBefore(end)) {
      await Future<void>.delayed(const Duration(seconds: 1));
      if (await healthy()) return;
    }
    throw ApiException(0, 'The server did not start in time. See $_data\\server.log.');
  }

  /// Signs the console in as the built-in server's admin. Fails if the admin password was changed in the
  /// console (then sign in with it by hand).
  Future<void> signIn() async {
    final prefs = await SharedPreferences.getInstance();
    final pw = prefs.getString('localAdminPw');
    if (pw == null) throw ApiException(0, 'Sign in with the admin account of this server.');
    await Api.I.login(url, 'admin', pw);
  }

  Future<void> stop() async {
    final f = File('$_data\\server.pid');
    if (!f.existsSync()) return;
    final pid = int.tryParse(f.readAsStringSync().trim()) ?? 0;
    if (pid > 0) await Process.run('taskkill', ['/PID', '$pid', '/T', '/F']);
    f.deleteSync();
  }
}
