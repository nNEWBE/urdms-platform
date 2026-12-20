import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'live.dart';
import 'screen_share_stub.dart' if (dart.library.io) 'screen_share_io.dart';

/// Admin screen broadcast: this console shares its screen (or one window) with lab PCs.
///
/// The server relays JPEG frames (see the server's ScreenBroadcast for why not WebRTC). On Windows the
/// frames come from the bundled agent run as `--broadcast-send` ([ShareSender]); any console can watch.
class ScreenShare extends ChangeNotifier {
  ScreenShare._() {
    Live.I.events.listen(_onLive);
  }

  static final ScreenShare I = ScreenShare._();

  /// Server status: active, by, lab, picked, lock, viewers, agents, fpsIn, kbpsIn, targets (admins), ...
  Map<String, dynamic> status = const {'active': false};
  bool get active => status['active'] == true;

  ShareSender? _sender;

  /// This console is the one sending frames.
  bool get sending => _sender != null;

  /// Last stats line from the sender: fps, kbps, avgKB, unchanged, busy, viewers, agents.
  Map<String, dynamic> senderStats = const {};

  /// A problem that stopped (or keeps stopping) the share.
  String? error;

  /// A passing condition worth showing (shared window minimized, capture restarted, ...).
  String? warning;

  /// What is being captured: `monitor:N` (-1 = main screen) or `window:HWND`.
  String source = 'monitor:-1';

  // Kept to restart the capture if it dies while the broadcast still runs.
  String? _id, _key;
  double _fps = 3;
  int _restarts = 0;
  bool _ended = false;

  /// Admins (and super admins) on the Windows app with the bundled agent can share.
  bool get canSend => Api.I.isAdmin && ShareSender.supported;

  /// Per-PC rows (admins only): deviceId, name, lab, state (watching/connecting/failed/closed/offline), fps, latencyMs.
  List<Map<String, dynamic>> get targets => [for (final t in (status['targets'] as List? ?? const [])) Map<String, dynamic>.from(t as Map)];

  /// This PC's own device id when its agent is paired with the same server; it is never sent the share.
  int? get ownDeviceId {
    if (_ownFor != Api.I.baseUrl) {
      _ownFor = Api.I.baseUrl;
      _own = ShareSender.ownDeviceId(Api.I.baseUrl);
    }
    return _own;
  }

  int? _own;
  String? _ownFor;

  Future<void> refresh() async {
    try {
      status = Map<String, dynamic>.from(await Api.I.get('/api/broadcast') as Map);
    } catch (_) {}
    notifyListeners();
  }

  /// Monitors and windows this PC can share: {monitors: [{index,width,height,primary}], windows: [{hwnd,title}]}.
  Future<Map<String, dynamic>> listSources() => ShareSender.listSources();

  Future<void> start({int? labId, List<int>? deviceIds, required bool lock, required double fps, String? source}) async {
    error = null;
    warning = null;
    final own = ownDeviceId;
    final r = Map<String, dynamic>.from(
      await Api.I.post('/api/broadcast/start', {
        'labId': ?labId,
        if (deviceIds != null && deviceIds.isNotEmpty) 'deviceIds': deviceIds,
        if (own != null) 'exclude': [own],
        'lock': lock,
      }) as Map,
    );
    _key = r.remove('key') as String;
    _id = r['id'].toString();
    _fps = fps;
    _restarts = 0;
    this.source = source ?? 'monitor:-1';
    status = r;
    senderStats = const {};
    try {
      await _launch();
    } catch (e) {
      _id = _key = null;
      try {
        await Api.I.post('/api/broadcast/stop');
      } catch (_) {}
      await refresh();
      rethrow;
    }
    notifyListeners();
    unawaited(refresh());
  }

  Future<void> _launch() async {
    _ended = false;
    _sender = await ShareSender.launch(Api.I.baseUrl, _id!, _key!, fps: _fps, source: source, onEvent: _onSender);
  }

  Future<void> stop() async {
    final s = _sender;
    _sender = null;
    _id = _key = null;
    s?.stop();
    try {
      await Api.I.post('/api/broadcast/stop');
    } finally {
      await refresh();
    }
  }

  /// Asks one PC to open its viewer again.
  Future<void> retry(int deviceId) async {
    status = Map<String, dynamic>.from(await Api.I.post('/api/broadcast/retry', {'deviceId': deviceId}) as Map);
    notifyListeners();
  }

  /// Switches what is shown without stopping the share.
  void setSource(String s) {
    source = s;
    warning = null;
    _sender?.send('source $s');
    notifyListeners();
  }

  void _onSender(ShareSender from, Map<String, dynamic> e) {
    if (from != _sender) return; // a sender that was replaced or stopped
    switch (e['event']) {
      case 'stats':
        senderStats = e;
      case 'error':
        error = e['message']?.toString();
      case 'warn':
        warning = e['message']?.toString();
      case 'warn_clear':
        warning = null;
      case 'source':
        source = e['source']?.toString() ?? source;
        if (e['reason'] != null) warning = e['reason'].toString();
      case 'connected':
        error = null;
      case 'ended':
        _ended = true;
      case 'exited':
        _sender = null;
        _senderExited(e['code']);
    }
    notifyListeners();
  }

  /// The capture process ended. If the broadcast was not ended on purpose, start it again (twice at most), so
  /// the lab PCs do not sit on a frozen picture; after that, end the broadcast so their viewers close.
  void _senderExited(Object? code) {
    if (_ended || _id == null || !active) {
      unawaited(refresh());
      return;
    }
    if (_restarts < 2) {
      _restarts++;
      warning = 'Screen capture stopped (code $code); restarting it...';
      Timer(const Duration(seconds: 1), () async {
        if (_id == null || _sender != null) return;
        try {
          await _launch();
          notifyListeners();
        } catch (e) {
          error = 'Could not restart the screen capture: $e';
          unawaited(stop());
        }
      });
      return;
    }
    error ??= 'Screen capture keeps stopping (code $code). Sharing ended.';
    unawaited(stop());
  }

  void _onLive(Map<String, dynamic> m) {
    if (m['type'] != 'screen_broadcast') return;
    // The live event has no per-PC detail; keep the last list until the next refresh.
    final keep = status['targets'];
    status = Map<String, dynamic>.from(m)..remove('type');
    if (active && keep != null && status['id'] == _id) status['targets'] = keep;
    if (!active && _sender != null) {
      final s = _sender!;
      _sender = null;
      _id = _key = null;
      s.stop();
    }
    if (active) unawaited(refresh());
    notifyListeners();
  }
}
