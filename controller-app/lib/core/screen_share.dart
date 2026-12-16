import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'live.dart';
import 'screen_share_stub.dart' if (dart.library.io) 'screen_share_io.dart';

/// Admin screen broadcast: this console shares its screen with every lab PC (or one lab).
///
/// The server relays JPEG frames (see the server's ScreenBroadcast for why not WebRTC). On Windows the
/// frames come from the bundled agent run as `--broadcast-send` ([ShareSender]); any console can watch.
class ScreenShare extends ChangeNotifier {
  ScreenShare._() {
    Live.I.events.listen(_onLive);
  }

  static final ScreenShare I = ScreenShare._();

  /// Server status: active, by, lab, lock, viewers, agents, fpsIn, kbpsIn, ...
  Map<String, dynamic> status = const {'active': false};
  bool get active => status['active'] == true;

  ShareSender? _sender;

  /// This console is the one sending frames.
  bool get sending => _sender != null;

  /// Last stats line from the sender: fps, kbps, avgKB, unchanged, busy, viewers, agents.
  Map<String, dynamic> senderStats = const {};
  String? error;

  /// Admins (and super admins) on the Windows app with the bundled agent can share.
  bool get canSend => Api.I.isAdmin && ShareSender.supported;

  Future<void> refresh() async {
    try {
      status = Map<String, dynamic>.from(await Api.I.get('/api/broadcast') as Map);
    } catch (_) {}
    notifyListeners();
  }

  Future<void> start({int? labId, required bool lock, required double fps}) async {
    error = null;
    final r = Map<String, dynamic>.from(await Api.I.post('/api/broadcast/start', {
      'labId': ?labId,
      'lock': lock,
    }) as Map);
    final key = r.remove('key') as String;
    status = r;
    senderStats = const {};
    try {
      _sender = await ShareSender.launch(Api.I.baseUrl, r['id'].toString(), key, fps: fps, onEvent: _onSender);
    } catch (e) {
      try {
        await Api.I.post('/api/broadcast/stop');
      } catch (_) {}
      await refresh();
      rethrow;
    }
    notifyListeners();
  }

  Future<void> stop() async {
    final s = _sender;
    _sender = null;
    s?.stop();
    try {
      await Api.I.post('/api/broadcast/stop');
    } finally {
      await refresh();
    }
  }

  void _onSender(Map<String, dynamic> e) {
    switch (e['event']) {
      case 'stats':
        senderStats = e;
      case 'error':
      case 'warn':
        error = e['message']?.toString();
      case 'ended':
      case 'exited':
        _sender = null;
        unawaited(refresh());
      case 'connected':
        error = null;
    }
    notifyListeners();
  }

  void _onLive(Map<String, dynamic> m) {
    if (m['type'] != 'screen_broadcast') return;
    status = Map<String, dynamic>.from(m)..remove('type');
    if (!active && _sender != null) {
      _sender!.stop();
      _sender = null;
    }
    notifyListeners();
  }
}
