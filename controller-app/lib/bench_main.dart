// Developer tool, not shipped: drives real file transfers through the real sharing engine without a UI.
//   flutter run -d windows -t lib/bench_main.dart   (settings in BENCH_* env vars)
//   flutter build web -t lib/bench_main.dart        (settings in the URL query)
// mode=recv  : sign in, auto-accept everything, report each finished file
// mode=send  : sign in, wait for `peer`, send `sizemb` MB of generated data `count` times (direct, or relay=1)
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import 'bench/bench_env.dart';
import 'core/api.dart';
import 'core/share/file_io.dart';
import 'core/share/p2p.dart' show dbgWaits, dbgWaitMs, dbgSent, dbgMaxBuf;
import 'core/share/share_service.dart';
import 'core/share/transfer.dart';

SrcFile _gen(String name, int size) {
  // cheap deterministic pseudo-random content (incompressible)
  final b = Uint8List(size);
  var x = 12345;
  for (var i = 0; i < size; i += 8) {
    x = (x * 1664525 + 1013904223) & 0xFFFFFFFF;
    b[i] = x & 255;
    if (i + 1 < size) b[i + 1] = (x >> 8) & 255;
    if (i + 2 < size) b[i + 2] = (x >> 16) & 255;
  }
  return memorySrc(name, b);
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final p = benchParams();
  final mode = p['mode'] ?? 'recv';
  final svc = ShareService.I;
  try {
    await Api.I.login(p['server']!, p['user']!, p['pass'] ?? 'password1');
  } catch (e) {
    benchLog('BENCH login failed: $e');
    return;
  }
  svc.attach();
  while (svc.status != 'online') {
    await Future.delayed(const Duration(milliseconds: 200));
  }
  benchLog('BENCH ${p['user']} online as ${svc.myPeerId} mode=$mode');
  final seen = <String>{};
  void report() {
    for (final x in svc.transfers) {
      if (!x.running && seen.add(x.id)) {
        benchLog('BENCH ${x.outgoing ? 'sent' : 'received'} ${x.name} ${x.size} bytes state=${x.state.name} mode=${x.mode} '
            'avg=${(x.avgSpeed / 1048576).toStringAsFixed(1)}MB/s peak=${(x.peakSpeed / 1048576).toStringAsFixed(1)}MB/s '
            'wire_secs=${((x.dataDone ?? x.finished!).difference(x.started).inMilliseconds / 1000).toStringAsFixed(2)} total_secs=${(x.finished!.difference(x.started).inMilliseconds / 1000).toStringAsFixed(2)} err=${x.error ?? ''} note=${x.note ?? ''}');
      }
    }
  }

  svc.addListener(report);
  if (mode == 'recv') {
    svc.onIncoming = (inc) {
      benchLog('BENCH incoming from ${inc.fromUser}: ${inc.files.map((f) => '${f.name}:${f.size}').join(',')}');
      svc.respond(inc, true);
    };
    if (p['relay'] == '1') {
      svc.events.listen((e) async {
        if (e['type'] == 'relay_incoming') await svc.receiveFromInbox(Map<String, dynamic>.from(e['file']));
      });
    }
    return;
  }
  final peer = p['peer']!;
  Peer? target;
  while (target == null) {
    target = svc.peers.where((e) => e.user == peer).firstOrNull;
    await Future.delayed(const Duration(milliseconds: 300));
  }
  final mb = int.parse(p['sizemb'] ?? '50');
  final count = int.parse(p['count'] ?? '1');
  final files = [for (var i = 0; i < count; i++) _gen('bench_${mb}MB_$i.bin', mb * 1048576)];
  benchLog('BENCH sending $count x $mb MB to $peer (${target.nearby ? 'nearby' : 'remote'}) relay=${p['relay'] ?? '0'}');
  if (p['relay'] == '1') {
    await svc.sendViaServer(peer, files);
  } else {
    svc.sendDirect(target, files);
  }
  while (svc.transfers.any((t) => t.running)) {
    await Future.delayed(const Duration(milliseconds: 250));
  }
  report();
  benchLog('BENCH sender stats: msgs=$dbgSent waits=$dbgWaits waitMs=$dbgWaitMs maxBuffered=$dbgMaxBuf');
  benchLog('BENCH done');
}
