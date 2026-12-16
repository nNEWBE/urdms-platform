import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

/// Only the Windows app has an installer to run in place.
bool get canInstallInPlace => Platform.isWindows;

/// Downloads the installer, checks its SHA-256 against the manifest, then runs it silently and quits.
/// The installer closes whatever still runs from the install folder, replaces the files and starts the
/// console (and the agent, if this PC is paired) again, so the user sees the app restart on the new version.
Future<void> installWindows(String url, String sha256Hex, int size, void Function(double) progress) async {
  final dir = await Directory.systemTemp.createTemp('urdms-update-');
  final file = File('${dir.path}\\URDMS-Setup.exe');
  final client = http.Client();
  try {
    final res = await client.send(http.Request('GET', Uri.parse(url)));
    if (res.statusCode != 200) throw 'The server answered ${res.statusCode} for the installer.';
    final total = res.contentLength ?? size;
    final sink = file.openWrite();
    var got = 0;
    await for (final chunk in res.stream) {
      sink.add(chunk);
      got += chunk.length;
      if (total > 0) progress(got / total);
    }
    await sink.close();
  } finally {
    client.close();
  }
  if (sha256Hex.isNotEmpty) {
    final digest = (await sha256.bind(file.openRead()).first).toString();
    if (digest.toLowerCase() != sha256Hex.toLowerCase()) {
      await file.delete();
      throw 'The downloaded installer does not match the checksum the server published. Nothing was changed.';
    }
  }
  progress(1);

  // The setup always needs administrator rights (PrivilegesRequired=admin), so start it elevated and wait until
  // Windows has actually started it. Quitting before that hid every failure: a declined or unanswered UAC prompt
  // (or a student account without admin rights) left the old version in place, and the next start offered the
  // same update again. The setup closes this app itself (PrepareToInstall) and starts the new version.
  final log = updateLogPath();
  final args = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /CLOSEAPPLICATIONS /ALLUSERS /LOG="$log"';
  String q(String s) => s.replaceAll("'", "''");
  final ps = await Process.run('powershell.exe', [
    '-NoProfile', '-NonInteractive', '-WindowStyle', 'Hidden', '-Command',
    "try { Start-Process -FilePath '${q(file.path)}' -ArgumentList '${q(args)}' -Verb RunAs -ErrorAction Stop; exit 0 } "
        "catch { [Console]::Error.WriteLine(\$_.Exception.Message); exit 2 }",
  ]);
  if (ps.exitCode != 0) {
    throw 'The update was not installed: Windows did not get administrator permission '
        '(the prompt was declined, or this account is not an administrator). Ask an administrator to click '
        '"Update now" on this PC, or install ${file.path} by hand.';
  }
  // Give the setup a moment to start; it then closes this app. If it is still open after that, quit anyway.
  await Future<void>.delayed(const Duration(seconds: 4));
  exit(0);
}

/// Where the silent setup writes its log, so a failed update can be diagnosed on the PC.
String updateLogPath() {
  // The user's temp folder: always writable, and the elevated setup runs as the same user.
  return '${Directory.systemTemp.path}\\URDMS-update.log';
}

Future<void> openExternal(String url) async {
  await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
}
