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

  final exe = Platform.resolvedExecutable.toLowerCase();
  final pf = [Platform.environment['ProgramFiles'], Platform.environment['ProgramFiles(x86)']]
      .whereType<String>()
      .map((s) => s.toLowerCase());
  final allUsers = pf.any(exe.startsWith);
  const common = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /CLOSEAPPLICATIONS';
  if (allUsers) {
    // Installed under Program Files: the same setup must run elevated (Windows asks once).
    await Process.start(
      'powershell.exe',
      ['-NoProfile', '-WindowStyle', 'Hidden', '-Command',
       "Start-Process -FilePath '${file.path}' -ArgumentList '$common /ALLUSERS' -Verb RunAs"],
      mode: ProcessStartMode.detached,
    );
  } else {
    await Process.start(file.path, [...common.split(' '), '/CURRENTUSER'], mode: ProcessStartMode.detached);
  }
  await Future<void>.delayed(const Duration(milliseconds: 1200));
  exit(0);
}

Future<void> openExternal(String url) async {
  await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
}
