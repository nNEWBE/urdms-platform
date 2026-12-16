import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'app_update_stub.dart' if (dart.library.io) 'app_update_io.dart' as impl;
import 'version.dart';

/// A newer build published on the server (deploy/publish-site.sh writes /downloads/manifest.json).
class AppRelease {
  final String version, notes, url, sha256, file;
  final int build, size;
  const AppRelease({
    required this.version,
    required this.build,
    required this.notes,
    required this.url,
    required this.sha256,
    required this.size,
    required this.file,
  });
}

/// "Update available" logic, like ordinary desktop software: look at the server's manifest at start-up, every
/// few hours, and whenever the server says a deploy just happened; offer to install in place.
///
/// - Windows app: downloads the installer, verifies it and runs it silently; the app restarts on the new version.
/// - Android app: opens the APK download.
/// - Web console: always runs the newest build already, so it never offers anything.
class AppUpdater extends ChangeNotifier {
  AppUpdater._();
  static final AppUpdater I = AppUpdater._();

  AppRelease? available;
  double? progress; // 0..1 while downloading
  String? error;
  bool installing = false;
  Timer? _timer;

  /// The version that was already offered in a dialog, so the pop-up is not repeated on every check.
  String? _announced;
  bool get shouldAnnounce => available != null && _announced != available!.version;
  void markAnnounced() => _announced = available?.version;

  bool get canInstallHere => !kIsWeb && (impl.canInstallInPlace || defaultTargetPlatform == TargetPlatform.android);

  /// The version the last "Update now" tried to install. If this build is still older than that on the next
  /// start, the install did not finish (UAC declined, setup aborted), so say so instead of silently re-offering it.
  String? _attempted;

  Future<void> start() async {
    _timer ??= Timer.periodic(const Duration(hours: 3), (_) => check());
    try {
      _attempted = (await SharedPreferences.getInstance()).getString('update_attempted');
    } catch (_) {}
    await check();
  }

  static int _cmp(String a, String b) {
    List<int> p(String s) => s.split('+').first.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    final x = p(a), y = p(b);
    for (var i = 0; i < 3; i++) {
      final d = (i < x.length ? x[i] : 0) - (i < y.length ? y[i] : 0);
      if (d != 0) return d;
    }
    return 0;
  }

  /// Fetches the manifest; sets [available] when it is newer than this build.
  Future<void> check() async {
    if (kIsWeb || Api.I.baseUrl.isEmpty) return;
    try {
      final r = await http.get(Uri.parse('${Api.I.baseUrl}/downloads/manifest.json?t=${DateTime.now().millisecondsSinceEpoch}'))
          .timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) return;
      apply(jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>);
    } catch (_) {
      // Offline or an older server without a manifest: try again later.
    }
  }

  /// Also used for the manifest the server pushes over the websocket.
  void apply(Map<String, dynamic> m) {
    final version = (m['version'] ?? '').toString();
    final build = (m['build'] as num?)?.toInt() ?? 0;
    final newer = _cmp(version, kAppVersion) > 0 || (_cmp(version, kAppVersion) == 0 && build > kAppBuild);
    if (!newer) {
      if (available != null) {
        available = null;
        notifyListeners();
      }
      return;
    }
    final isAndroid = defaultTargetPlatform == TargetPlatform.android;
    final entry = (isAndroid ? m['android'] : m['windows']) as Map?;
    if (entry == null) return;
    available = AppRelease(
      version: version,
      build: build,
      notes: (m['notes'] ?? '').toString(),
      file: entry['file'].toString(),
      url: '${Api.I.baseUrl}/downloads/${entry['file']}',
      sha256: (entry['sha256'] ?? '').toString(),
      size: (entry['size'] as num?)?.toInt() ?? 0,
    );
    if (_attempted == version && error == null && impl.canInstallInPlace) {
      final log = impl.updateLogPath();
      error = 'The last update to $version did not finish, so this PC is still on $kAppVersion. '
          'Try again and accept the administrator prompt${log.isEmpty ? '' : ' (setup log: $log)'}.';
    }
    notifyListeners();
  }

  Future<void> install() async {
    final r = available;
    if (r == null || installing) return;
    installing = true;
    error = null;
    progress = 0;
    notifyListeners();
    try {
      if (impl.canInstallInPlace) {
        _attempted = r.version;
        await (await SharedPreferences.getInstance()).setString('update_attempted', r.version);
        await impl.installWindows(r.url, r.sha256, r.size, (p) {
          progress = p;
          notifyListeners();
        });
      } else {
        await impl.openExternal(r.url);
      }
    } catch (e) {
      error = e.toString();
    } finally {
      installing = false;
      progress = null;
      notifyListeners();
    }
  }

  Future<void> remindLater() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('update_snoozed', available?.version ?? '');
  }
}
