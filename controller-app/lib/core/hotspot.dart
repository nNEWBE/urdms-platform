import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'api.dart';

/// The Windows Mobile hotspot, for a lab whose switch keeps PCs apart (port isolation) or that has no switch.
///
/// The teacher's PC (running the built-in server) turns its hotspot on; lab PCs join that Wi-Fi and reach the
/// server at [serverUrl] directly, so nothing between them can block remote control. Windows allows 8 devices.
class HotspotInfo {
  final bool on;
  final String ssid;
  final String passphrase;
  final int clients;
  final int maxClients;
  const HotspotInfo({required this.on, required this.ssid, required this.passphrase, required this.clients, required this.maxClients});
}

class Hotspot {
  Hotspot._();

  /// A Windows hotspot always gives the PC that shares it this address.
  static const serverUrl = 'http://192.168.137.1:8080';

  static bool get supported => !kIsWeb && Platform.isWindows;

  // Drives Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager (the API behind Settings >
  // Mobile hotspot). Shares the internet connection, or with none (a lab with no internet) the first connected
  // network. Prints one JSON line.
  static const _script = r'''
param([string]$Action = 'status')
$ErrorActionPreference = 'Stop'
try {
  Add-Type -AssemblyName System.Runtime.WindowsRuntime
  $asTask = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]
  function Await($op, $type) { $t = $asTask.MakeGenericMethod($type).Invoke($null, @($op)); $t.Wait(-1) | Out-Null; $t.Result }
  $null = [Windows.Networking.Connectivity.NetworkInformation, Windows.Networking.Connectivity, ContentType = WindowsRuntime]
  $null = [Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager, Windows.Networking.NetworkOperators, ContentType = WindowsRuntime]
  $null = [Windows.Networking.NetworkOperators.NetworkOperatorTetheringOperationResult, Windows.Networking.NetworkOperators, ContentType = WindowsRuntime]
  $p = [Windows.Networking.Connectivity.NetworkInformation]::GetInternetConnectionProfile()
  if ($p -eq $null) { $p = [Windows.Networking.Connectivity.NetworkInformation]::GetConnectionProfiles() | Where-Object { $_.NetworkAdapter -ne $null -and $_.GetNetworkConnectivityLevel() -ne 0 -and $_.IsWlanConnectionProfile -eq $false } | Select-Object -First 1 }
  if ($p -eq $null) { throw 'This PC has no network connection to share. Plug in its Ethernet cable first.' }
  $tm = [Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager]::CreateFromConnectionProfile($p)
  if ($Action -eq 'start' -and "$($tm.TetheringOperationalState)" -ne 'On') {
    try { [Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager]::DisableNoConnectionsTimeout() } catch { }
    $r = Await ($tm.StartTetheringAsync()) ([Windows.Networking.NetworkOperators.NetworkOperatorTetheringOperationResult])
    if ("$($r.Status)" -ne 'Success') { throw "Windows could not turn the hotspot on ($($r.Status)). $($r.AdditionalErrorMessage)" }
  }
  if ($Action -eq 'stop' -and "$($tm.TetheringOperationalState)" -eq 'On') {
    $r = Await ($tm.StopTetheringAsync()) ([Windows.Networking.NetworkOperators.NetworkOperatorTetheringOperationResult])
    if ("$($r.Status)" -ne 'Success') { throw "Windows could not turn the hotspot off ($($r.Status))." }
  }
  $cfg = $tm.GetCurrentAccessPointConfiguration()
  [pscustomobject]@{ on = ("$($tm.TetheringOperationalState)" -eq 'On'); ssid = $cfg.Ssid; pass = $cfg.Passphrase; clients = $tm.ClientCount; max = $tm.MaxClientCount } | ConvertTo-Json -Compress
} catch {
  [pscustomobject]@{ error = $_.Exception.Message } | ConvertTo-Json -Compress
}
''';

  static Future<HotspotInfo> _run(String action) async {
    final dir = await Directory.systemTemp.createTemp('urdms-hotspot');
    try {
      final f = File('${dir.path}\\hotspot.ps1');
      await f.writeAsString(_script);
      final r = await Process.run('powershell.exe', ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', f.path, action])
          .timeout(const Duration(seconds: 60));
      final line = r.stdout.toString().trim().split('\n').lastWhere((l) => l.trim().startsWith('{'), orElse: () => '');
      if (line.isEmpty) throw ApiException(0, 'Could not read the hotspot state. ${r.stderr.toString().trim()}');
      final m = jsonDecode(line) as Map<String, dynamic>;
      if (m['error'] != null) throw ApiException(0, m['error'].toString());
      return HotspotInfo(
        on: m['on'] == true,
        ssid: (m['ssid'] ?? '').toString(),
        passphrase: (m['pass'] ?? '').toString(),
        clients: (m['clients'] as num?)?.toInt() ?? 0,
        maxClients: (m['max'] as num?)?.toInt() ?? 8,
      );
    } finally {
      dir.delete(recursive: true).ignore();
    }
  }

  static Future<HotspotInfo> status() => _run('status');
  static Future<HotspotInfo> start() => _run('start');
  static Future<HotspotInfo> stop() => _run('stop');

  static String _xml(String s) =>
      s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;').replaceAll("'", '&apos;');

  /// True when this PC already has an address on a Windows hotspot (192.168.137.x).
  static Future<bool> onHotspotNetwork() async {
    for (final ni in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
      for (final a in ni.addresses) {
        if (a.address.startsWith('192.168.137.') && a.address != '192.168.137.1') return true;
      }
    }
    return false;
  }

  /// Lab PC: connects this PC's Wi-Fi to the teacher's hotspot and waits for an address on it.
  static Future<void> joinWifi(String ssid, String passphrase) async {
    ssid = ssid.trim();
    if (ssid.isEmpty) throw ApiException(0, 'Enter the Wi-Fi name of the teacher\'s hotspot.');
    if (passphrase.length < 8) throw ApiException(0, 'The hotspot password has at least 8 characters.');
    final dir = await Directory.systemTemp.createTemp('urdms-wifi');
    try {
      final f = File('${dir.path}\\wifi.xml');
      await f.writeAsString('<?xml version="1.0"?>'
          '<WLANProfile xmlns="http://www.microsoft.com/networking/WLAN/profile/v1">'
          '<name>${_xml(ssid)}</name><SSIDConfig><SSID><name>${_xml(ssid)}</name></SSID></SSIDConfig>'
          '<connectionType>ESS</connectionType><connectionMode>auto</connectionMode>'
          '<MSM><security><authEncryption><authentication>WPA2PSK</authentication><encryption>AES</encryption>'
          '<useOneX>false</useOneX></authEncryption><sharedKey><keyType>passPhrase</keyType><protected>false</protected>'
          '<keyMaterial>${_xml(passphrase)}</keyMaterial></sharedKey></security></MSM></WLANProfile>');
      final add = await Process.run('netsh', ['wlan', 'add', 'profile', 'filename=${f.path}', 'user=current']);
      if (add.exitCode != 0) {
        throw ApiException(0, 'Could not save the Wi-Fi network. Is Wi-Fi turned on? ${add.stdout.toString().trim()}');
      }
    } finally {
      dir.delete(recursive: true).ignore(); // the file holds the password
    }
    final con = await Process.run('netsh', ['wlan', 'connect', 'name=$ssid', 'ssid=$ssid']);
    if (con.exitCode != 0) {
      throw ApiException(0, 'Could not connect to "$ssid". ${con.stdout.toString().trim()}');
    }
    final end = DateTime.now().add(const Duration(seconds: 40));
    while (DateTime.now().isBefore(end)) {
      if (await onHotspotNetwork()) return;
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    throw ApiException(0, 'Connected to "$ssid" but got no address from it. Check the password and that the hotspot is on.');
  }
}
