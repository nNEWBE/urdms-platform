import 'package:flutter/foundation.dart';

import 'file_io.dart';

enum XState { asking, connecting, active, verifying, done, failed, declined, cancelled }

/// One file moving between two people (either direction, direct or via the server).
class Xfer extends ChangeNotifier {
  final String id;
  final bool outgoing;
  final String peer; // the other person's name
  String name;
  int size;
  XState state;
  String mode; // Direct, Server, Link
  int bytes = 0;
  String? error, location, note, link;
  bool risky;
  final DateTime started = DateTime.now();
  DateTime? finished;
  /// When the last byte went over the wire (the checksum check after it is not counted).
  DateTime? dataDone;

  // Smoothed speed in bytes/s, sampled by the service every 400 ms.
  double speed = 0;
  int _lastBytes = 0;
  DateTime _lastAt = DateTime.now();
  double peakSpeed = 0;

  Xfer({required this.id, required this.outgoing, required this.peer, required this.name, required this.size, this.state = XState.asking, this.mode = 'Direct', this.risky = false});

  bool get running => state == XState.asking || state == XState.connecting || state == XState.active || state == XState.verifying;
  double get fraction => size <= 0 ? (state == XState.done ? 1 : 0) : (bytes / size).clamp(0, 1).toDouble();
  Duration? get eta => speed > 1 && size > bytes ? Duration(seconds: ((size - bytes) / speed).ceil()) : null;

  /// Average speed over the whole transfer, for the finished summary.
  double get avgSpeed {
    final secs = ((dataDone ?? finished ?? DateTime.now()).difference(started).inMilliseconds) / 1000;
    return secs <= 0 ? 0 : bytes / secs;
  }

  void sample() {
    final now = DateTime.now();
    final dt = now.difference(_lastAt).inMilliseconds / 1000;
    if (dt < 0.3) return;
    final inst = (bytes - _lastBytes) / dt;
    speed = speed == 0 ? inst : speed * 0.6 + inst * 0.4;
    if (speed > peakSpeed) peakSpeed = speed;
    _lastBytes = bytes;
    _lastAt = now;
    if (state != XState.active) speed = 0;
  }

  void set({XState? st, int? b, String? err, String? loc, String? m, String? n, String? lnk}) {
    if (st != null) {
      if (st == XState.verifying && dataDone == null) dataDone = DateTime.now();
      state = st;
      if (!running) finished = DateTime.now();
    }
    if (b != null) bytes = b;
    if (err != null) error = err;
    if (loc != null) location = loc;
    if (m != null) mode = m;
    if (n != null) note = n;
    if (lnk != null) link = lnk;
    notifyListeners();
  }
}

/// A teammate who is online right now.
class Peer {
  final String peerId, user, role, device;
  final bool nearby;
  Peer(this.peerId, this.user, this.role, this.device, this.nearby);
  factory Peer.fromJson(Map m) => Peer(m['peerId'], m['user'], m['role'] ?? 'USER', m['device'] ?? '', m['nearby'] == true);
  bool get isStaff => role != 'USER';
}

/// A request from someone else to send files to this device, waiting for Accept / Decline.
class Incoming {
  final String sid, fromPeer, fromUser, fromDevice;
  final List<({String name, int size, bool risky})> files;
  Incoming(this.sid, this.fromPeer, this.fromUser, this.fromDevice, this.files);
  int get total => files.fold(0, (a, f) => a + f.size);
  bool get anyRisky => files.any((f) => f.risky || isRisky(f.name));
}
