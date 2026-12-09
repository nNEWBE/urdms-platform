import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'api.dart';

class AlertItem {
  final int deviceId;
  final String device;
  final String message;
  final DateTime at;
  AlertItem(this.deviceId, this.device, this.message, this.at);
}

/// Real-time console connection (/ws/console): device list, live stats, thumbnails,
/// alerts and WebRTC signaling. Reconnects automatically.
class Live extends ChangeNotifier {
  Live._();
  static final Live I = Live._();

  final Map<int, Map<String, dynamic>> devices = {};
  final Map<int, ValueNotifier<Uint8List?>> _thumbs = {};
  final List<AlertItem> alerts = [];
  List<dynamic> iceServers = [];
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

  void clearAlerts() {
    alerts.clear();
    notifyListeners();
  }

  ValueNotifier<Uint8List?> thumb(int id) => _thumbs.putIfAbsent(id, () => ValueNotifier(null));

  /// Idempotent; safe to call from build methods (work is deferred to a microtask).
  void connect() {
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
      _ch = WebSocketChannel.connect(Uri.parse(Api.I.wsUrl('/ws/console')));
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
    _ping = Timer.periodic(const Duration(seconds: 25), (_) => send({'type': 'ping'}));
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
        notifyListeners();
        break;
      case 'device_update':
        final d = Map<String, dynamic>.from(m['device']);
        devices[d['id'] as int] = d;
        notifyListeners();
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

/// True for devices enrolled by the Android agent (phones and tablets).
bool isMobileDevice(Map<String, dynamic> d) => (d['platform'] ?? '').toString().toLowerCase() == 'android';

/// "Tablet" or "Phone" (the agent reports formFactor; older agents fall back to "Phone").
String mobileKind(Map<String, dynamic> d) => d['formFactor'] == 'tablet' ? 'Tablet' : 'Phone';

/// Battery percent if the agent reported one.
int? batteryOf(Map<String, dynamic> d) {
  final v = d['battery'] ?? d['batteryLevel']; // older Android agents send battery, the managed agent batteryLevel
  return v is num ? v.round() : null;
}

/// Network type if the agent reported one (Wi-Fi, Mobile data, ... or the managed agent's WIFI / CELLULAR).
String? networkOf(Map<String, dynamic> d) => (d['network'] ?? d['networkType'])?.toString();
