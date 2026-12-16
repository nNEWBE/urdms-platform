import 'dart:async';
import 'dart:convert';
import 'dart:io';

const _port = 47808;

/// Listens for server beacons for [timeout]; also checks for a server on this very PC.
Future<List<(String, String)>> scan(Duration timeout) async {
  final found = <String, String>{}; // url -> name
  RawDatagramSocket? sock;
  try {
    sock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, _port, reuseAddress: true);
    sock.listen((e) {
      if (e != RawSocketEvent.read) return;
      final d = sock!.receive();
      if (d == null) return;
      final f = utf8.decode(d.data, allowMalformed: true).split('|');
      if (f.length < 2 || f[0] != 'URDMS1') return;
      final port = int.tryParse(f[1].trim());
      if (port == null) return;
      found['http://${d.address.address}:$port'] = f.length > 2 ? f[2] : d.address.address;
    });
  } catch (_) {
    // Port in use or no network permission: the local probe below still works.
  }
  final local = _probeLocal();
  await Future<void>.delayed(timeout);
  sock?.close();
  final l = await local;
  // A server on this PC also announces itself on the LAN, so list the loopback address only when no beacon arrived.
  if (l != null && found.isEmpty) found['http://127.0.0.1:8080'] = l;
  return [for (final e in found.entries) (e.key, e.value)];
}

Future<String?> _probeLocal() async {
  final c = HttpClient()..connectionTimeout = const Duration(milliseconds: 700);
  try {
    final r = await (await c.getUrl(Uri.parse('http://127.0.0.1:8080/api/health'))).close().timeout(const Duration(seconds: 2));
    final body = await utf8.decodeStream(r);
    return r.statusCode == 200 && body.contains('urdms-server') ? 'This PC' : null;
  } catch (_) {
    return null;
  } finally {
    c.close(force: true);
  }
}
