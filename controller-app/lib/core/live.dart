import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'api.dart';
import 'app_update.dart';

/// Live progress of an agent updating itself ("downloading", "verifying", "restarting", "failed").
class AgentUpdateProgress {
  final String stage, message;
  final int percent;
  const AgentUpdateProgress(this.stage, this.percent, this.message);
}

class AlertItem {
  final int deviceId;
  final String device;
  final String message;
  final DateTime at;
  AlertItem(this.deviceId, this.device, this.message, this.at);
}

/// Real-time console connection (/ws/console): device list, live stats, thumbnails,
/// alerts and WebRTC signaling. Reconnects automatically.
class Live extends ChangeNotifier with WidgetsBindingObserver {
  Live._();
  static final Live I = Live._();

  final Map<int, Map<String, dynamic>> devices = {};

  /// Agents that are updating themselves right now, keyed by device id.
  final Map<int, AgentUpdateProgress> agentUpdates = {};
  final Set<int> _restartSeenOffline = {};
  final Map<int, ValueNotifier<Uint8List?>> _thumbs = {};
  final List<AlertItem> alerts = [];
  List<dynamic> iceServers = [];

  /// Labs with their rows x seats layout (staff only; empty for a client account).
  List<Map<String, dynamic>> labs = [];
  Future<void> loadLabs() async {
    if (!Api.I.isStaff) return;
    try {
      final r = await Api.I.get('/api/labs');
      labs = [for (final l in (r as List)) Map<String, dynamic>.from(l as Map)];
      notifyListeners();
    } catch (_) {}
  }
  Map<String, dynamic>? labNamed(String? name) {
    if (name == null) return null;
    for (final l in labs) {
      if ((l['name'] as String).toLowerCase() == name.toLowerCase()) return l;
    }
    return null;
  }

  /// PCs on the local network that asked to join and wait for an admin's approval (admins only).
  List<Map<String, dynamic>> enrollments = [];
  Future<void> loadEnrollments() async {
    if (!Api.I.isAdmin) return;
    try {
      final r = await Api.I.get('/api/enrollments');
      enrollments = [for (final e in (r as List)) Map<String, dynamic>.from(e as Map)];
      notifyListeners();
    } catch (_) {}
  }

  Future<void> approveEnrollment(String id, String lab) async {
    await Api.I.post('/api/enrollments/$id/approve', {'lab': lab});
    enrollments.removeWhere((e) => e['id'] == id);
    notifyListeners();
  }

  Future<void> rejectEnrollment(String id) async {
    await Api.I.post('/api/enrollments/$id/reject');
    enrollments.removeWhere((e) => e['id'] == id);
    notifyListeners();
  }

  String status = 'disconnected';

  final _signals = StreamController<Map<String, dynamic>>.broadcast();
  final _events = StreamController<Map<String, dynamic>>.broadcast();

  /// session_created / session_error / signal messages.
  Stream<Map<String, dynamic>> get signals => _signals.stream;

  /// command_result, request_new, request_update, alert ...
  Stream<Map<String, dynamic>> get events => _events.stream;

  WebSocketChannel? _ch;
  StreamSubscription? _sub;
  Timer? _retry;
  Timer? _ping;
  bool _wanted = false;
  int _backoff = 1;

  /// Device updates arrive constantly (every heartbeat of every PC). Rebuilding the whole console for each
  /// one made the desktop app sluggish, so they are folded into at most ~4 rebuilds a second.
  Timer? _notifyTimer;
  void _notifySoon() {
    if (_notifyTimer != null) return;
    _notifyTimer = Timer(const Duration(milliseconds: 250), () {
      _notifyTimer = null;
      notifyListeners();
    });
  }

  void clearAlerts() {
    alerts.clear();
    notifyListeners();
  }

  ValueNotifier<Uint8List?> thumb(int id) => _thumbs.putIfAbsent(id, () => ValueNotifier(null));

  // Thumbnails on demand: the server forwards (and agents send) only the thumbnails some console
  // shows. [ThumbBuilder] counts the visible tiles per device; the set goes to the server, debounced.
  final Map<int, int> _watching = {};
  Timer? _watchDebounce;
  bool _foreground = true;
  bool _observing = false;

  void watchThumb(int id) {
    _watching[id] = (_watching[id] ?? 0) + 1;
    if (_watching[id] == 1) _watchChanged();
  }

  void unwatchThumb(int id) {
    final n = (_watching[id] ?? 0) - 1;
    if (n > 0) {
      _watching[id] = n;
    } else if (_watching.remove(id) != null) {
      _watchChanged();
    }
  }

  void _watchChanged() {
    _watchDebounce?.cancel();
    _watchDebounce = Timer(const Duration(milliseconds: 300), _sendWatch);
  }

  void _sendWatch() => send({
        'type': 'watch_thumbnails',
        // Nothing while the app is in the background: no one is looking.
        'deviceIds': _foreground ? _watching.keys.toList() : <int>[],
      });

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final fg = state == AppLifecycleState.resumed || state == AppLifecycleState.inactive;
    if (fg == _foreground) return;
    _foreground = fg;
    _sendWatch();
  }

  /// Idempotent; safe to call from build methods (work is deferred to a microtask).
  void connect() {
    if (!_observing) {
      _observing = true;
      WidgetsBinding.instance.addObserver(this);
    }
    if (_wanted) return;
    _wanted = true;
    _backoff = 1;
    Future.microtask(_open);
  }

  void disconnect() {
    if (!_wanted && _ch == null) return;
    _wanted = false;
    Future.microtask(_close);
  }

  void _close() {
    _retry?.cancel();
    _ping?.cancel();
    _sub?.cancel();
    _ch?.sink.close();
    _ch = null;
    devices.clear();
    alerts.clear();
    status = 'disconnected';
    notifyListeners();
  }

  void _open() {
    if (!_wanted || !Api.I.loggedIn) return;
    _sub?.cancel();
    status = 'connecting';
    notifyListeners();
    try {
      // thumbs=watch: this console says which thumbnails it shows (an older server ignores it).
      _ch = WebSocketChannel.connect(Uri.parse('${Api.I.wsUrl('/ws/console')}&thumbs=watch'));
    } catch (e) {
      _scheduleRetry();
      return;
    }
    _sub = _ch!.stream.listen(_onMessage, onDone: () {
      status = 'disconnected';
      notifyListeners();
      _scheduleRetry();
    }, onError: (_) {});
    _ping?.cancel();
    _ping = Timer.periodic(const Duration(seconds: 25), (_) {
      send({'type': 'ping'});
      // A PC that gave up waiting disappears from the server's list without an event.
      if (enrollments.isNotEmpty) loadEnrollments();
    });
  }

  void _scheduleRetry() {
    _ping?.cancel();
    if (!_wanted) return;
    _retry?.cancel();
    final d = _backoff;
    _backoff = (_backoff * 2).clamp(1, 15);
    _retry = Timer(Duration(seconds: d), _open);
  }

  void send(Map<String, dynamic> m) {
    try {
      _ch?.sink.add(jsonEncode(m));
    } catch (_) {}
  }

  void _onMessage(dynamic raw) {
    final m = jsonDecode(raw as String) as Map<String, dynamic>;
    switch (m['type']) {
      case 'devices':
        status = 'connected';
        _backoff = 1;
        devices.clear();
        for (final d in (m['devices'] as List)) {
          devices[d['id'] as int] = Map<String, dynamic>.from(d);
        }
        iceServers = (m['iceServers'] as List?) ?? [];
        _sendWatch(); // a fresh connection starts with nothing watched
        notifyListeners();
        loadLabs();
        loadEnrollments();
        break;
      case 'app_update':
        AppUpdater.I.apply(Map<String, dynamic>.from(m['manifest'] as Map));
        break;
      case 'agent_update':
        final id = (m['deviceId'] as num).toInt();
        final stage = (m['stage'] ?? '').toString();
        agentUpdates[id] = AgentUpdateProgress(stage, (m['percent'] as num?)?.toInt() ?? 0, (m['message'] ?? '').toString());
        notifyListeners();
        if (stage == 'failed') {
          Timer(const Duration(seconds: 20), () {
            if (agentUpdates[id]?.stage == 'failed') {
              agentUpdates.remove(id);
              notifyListeners();
            }
          });
        }
        break;
      case 'labs_changed':
        loadLabs();
        break;
      case 'enrollments_changed':
        loadEnrollments();
        break;
      case 'device_update':
        final d = Map<String, dynamic>.from(m['device']);
        devices[d['id'] as int] = d;
        final upd = agentUpdates[d['id'] as int];
        if (upd != null && upd.stage != 'failed') {
          final did = d['id'] as int;
          if (d['online'] != true) {
            // Offline mid-download means the update was interrupted; offline after "restarting" is the swap itself.
            if (upd.stage == 'restarting') {
              _restartSeenOffline.add(did);
            } else {
              agentUpdates.remove(did);
            }
          } else if (_restartSeenOffline.remove(did)) {
            agentUpdates.remove(did);
          }
        }
        _notifySoon();
        break;
      case 'device_removed':
        devices.remove(m['deviceId']);
        notifyListeners();
        break;
      case 'thumbnail':
        try {
          thumb(m['deviceId'] as int).value = base64Decode(m['jpeg'] as String);
        } catch (_) {}
        break;
      case 'alert':
        alerts.insert(0, AlertItem(m['deviceId'], m['device'] ?? '', m['message'] ?? '', DateTime.now()));
        if (alerts.length > 100) alerts.removeLast();
        _events.add(m);
        notifyListeners();
        break;
      case 'session_created':
      case 'session_error':
      case 'signal':
        _signals.add(m);
        break;
      case 'pong':
        break;
      default:
        _events.add(m);
    }
  }

  List<Map<String, dynamic>> get sortedDevices {
    final l = devices.values.toList();
    l.sort((a, b) {
      final la = (a['lab'] ?? '').toString().compareTo((b['lab'] ?? '').toString());
      if (la != 0) return la;
      final ra = (a['seatRow'] ?? 999).compareTo(b['seatRow'] ?? 999);
      if (ra != 0) return ra;
      final ca = (a['seatCol'] ?? 999).compareTo(b['seatCol'] ?? 999);
      if (ca != 0) return ca;
      return (a['name'] ?? '').toString().compareTo((b['name'] ?? '').toString());
    });
    return l;
  }
}

String deviceLabel(Map<String, dynamic> d) {
  final n = (d['name'] ?? d['hostname'] ?? 'Device ${d['id']}').toString();
  return d['seatRow'] != null && d['seatCol'] != null ? '$n (R${d['seatRow']}-S${d['seatCol']})' : n;
}

String fmtBytes(num? b) {
  if (b == null) return '-';
  const u = ['B', 'KB', 'MB', 'GB', 'TB'];
  var v = b.toDouble();
  var i = 0;
  while (v >= 1024 && i < u.length - 1) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(v >= 10 || i == 0 ? 0 : 1)} ${u[i]}';
}

String fmtUptime(num? s) {
  if (s == null) return '-';
  final d = Duration(seconds: s.toInt());
  if (d.inDays > 0) return '${d.inDays}d ${d.inHours % 24}h';
  if (d.inHours > 0) return '${d.inHours}h ${d.inMinutes % 60}m';
  return '${d.inMinutes}m';
}

/// A device's live thumbnail. While this widget is mounted and its route is on screen, the device
/// counts as watched, so the server sends its thumbnails to this console (and the agent sends them).
class ThumbBuilder extends StatefulWidget {
  final int id;
  final ValueWidgetBuilder<Uint8List?> builder;
  const ThumbBuilder({super.key, required this.id, required this.builder});

  @override
  State<ThumbBuilder> createState() => _ThumbBuilderState();
}

class _ThumbBuilderState extends State<ThumbBuilder> {
  bool _on = false;

  void _set(bool on) {
    if (on == _on) return;
    _on = on;
    on ? Live.I.watchThumb(widget.id) : Live.I.unwatchThumb(widget.id);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // TickerMode turns off for routes covered by another page (e.g. a remote session on top of the
    // dashboard), so covered tiles stop costing bandwidth.
    _set(TickerMode.valuesOf(context).enabled);
  }

  @override
  void didUpdateWidget(ThumbBuilder old) {
    super.didUpdateWidget(old);
    if (old.id != widget.id && _on) {
      Live.I.unwatchThumb(old.id);
      Live.I.watchThumb(widget.id);
    }
  }

  @override
  void dispose() {
    _set(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      RepaintBoundary(child: ValueListenableBuilder<Uint8List?>(valueListenable: Live.I.thumb(widget.id), builder: widget.builder));
}
