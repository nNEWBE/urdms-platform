import 'lan_stub.dart' if (dart.library.io) 'lan_io.dart' as impl;

/// A URDMS server that announced itself on the local network.
class LanServer {
  final String url, name;
  const LanServer(this.url, this.name);
}

/// Finds URDMS servers on the local network without anyone typing an address.
///
/// The server broadcasts "URDMS1|port|name" over UDP 47808 every two seconds (see `LanBeacon` on the server).
/// A browser cannot listen for UDP, so the web build gets an empty list; it is served by the server it
/// should talk to anyway.
class Lan {
  Lan._();

  static Future<List<LanServer>> scan({Duration timeout = const Duration(seconds: 3)}) async => [
        for (final s in await impl.scan(timeout)) LanServer(s.$1, s.$2),
      ];
}
