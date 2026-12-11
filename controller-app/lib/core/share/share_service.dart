import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../api.dart';
import 'file_io.dart';
import 'p2p.dart';
import 'relay.dart';
import 'transfer.dart';

/// Everything the Share and Class screens need: who is online, pairing keys, direct and relayed transfers,
/// and real-time class events. One WebSocket (/ws/share); file bytes go peer to peer or through /api/share.
class ShareService extends ChangeNotifier implements SigPort {
  ShareService._();
  static final ShareService I = ShareService._();

  WebSocketChannel? _ch;
  StreamSubscription? _sub;
  Timer? _retry, _ping, _sampler;
  int _backoff = 1;
  bool _wanted = false;
  bool _attached = false;

  String status = 'offline';
  String myPeerId = '';
  bool enabled = true;
  @override
  List<dynamic> iceServers = [];
  List<Peer> peers = [];
  Map<String, dynamic> config = {};

  /// 6-digit pairing key this device is showing, and when it expires.
  String? myKey;
  DateTime? myKeyExpires;
  String? keyError;
  Peer? keyPeer;

  final List<Xfer> transfers = [];
  final List<Incoming> incoming = [];
  final List<Map<String, dynamic>> relayInbox = [];
  final _events = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get events => _events.stream;
  final Map<String, SendSession> _send = {};
  final Map<String, RecvSession> _recv = {};
  final _rnd = Random.secure();

  /// Called by the UI to show a request dialog anywhere in the app.
  void Function(Incoming)? onIncoming;

  /// Connect while logged in, disconnect on sign-out. Call once at start-up.
  void attach() {
    if (_attached) return;
    _attached = true;
    Api.I.addListener(_sync);
    _sync();
  }

  void _sync() {
    if (Api.I.loggedIn) {
      connect();
    } else {
      disconnect();
    }
  }

  static String get deviceLabel {
    if (kIsWeb) return 'Web browser';
    return switch (defaultTargetPlatform) {
      TargetPlatform.android => 'Android',
      TargetPlatform.windows => 'Windows PC',
      TargetPlatform.iOS => 'iPhone',
      TargetPlatform.macOS => 'Mac',
      _ => 'Linux',
    };
  }

  void connect() {
    if (_ch != null || !Api.I.loggedIn) return;
    _wanted = true;
    status = 'connecting';
    try {
      _ch = WebSocketChannel.connect(Uri.parse('${Api.I.wsUrl('/ws/share')}&device=${Uri.encodeQueryComponent(deviceLabel)}'));
      _sub = _ch!.stream.listen(_onMsg, onDone: _closed, onError: (_) => _closed());
      _ping?.cancel();
      _ping = Timer.periodic(const Duration(seconds: 25), (_) => _raw({'type': 'ping'}));
      _sampler ??= Timer.periodic(const Duration(milliseconds: 400), (_) => _tick());
    } catch (_) {
      _closed();
    }
    notifyListeners();
  }

  void disconnect() {
    _wanted = false;
    _retry?.cancel();
    _ping?.cancel();
    _sub?.cancel();
    _ch?.sink.close();
    _ch = null;
    status = 'offline';
    peers = [];
    myKey = null;
    notifyListeners();
  }

  void _closed() {
    _sub?.cancel();
    _ch = null;
    _ping?.cancel();
    status = 'offline';
    peers = [];
    notifyListeners();
    if (!_wanted) return;
    _retry?.cancel();
    _retry = Timer(Duration(seconds: _backoff), connect);
    _backoff = min(_backoff * 2, 20);
  }

  void _raw(Map<String, dynamic> m) {
    try {
      _ch?.sink.add(jsonEncode(m));
    } catch (_) {}
  }

  void _tick() {
    var active = false;
    for (final x in transfers) {
      if (x.state == XState.active || x.state == XState.verifying) {
        x.sample();
        x.notifyListeners();
        active = true;
      }
    }
    if (active) notifyListeners();
  }

  // ----------------------------------------------------------------- inbound

  void _onMsg(dynamic raw) {
    final m = Map<String, dynamic>.from(jsonDecode(raw as String));
    switch (m['type']) {
      case 'welcome':
        _backoff = 1;
        myPeerId = m['peerId'];
        enabled = m['enabled'] != false;
        iceServers = (m['iceServers'] as List?) ?? [];
        status = 'online';
        refreshConfig();
        refreshInbox();
      case 'peers':
        peers = [for (final p in (m['peers'] as List)) Peer.fromJson(p)];
        peers.sort((a, b) => a.nearby != b.nearby ? (a.nearby ? -1 : 1) : a.user.toLowerCase().compareTo(b.user.toLowerCase()));
      case 'key':
        myKey = m['code'];
        myKeyExpires = DateTime.now().add(Duration(seconds: (m['ttl'] as num).toInt()));
        keyError = null;
      case 'key_ok':
        keyPeer = Peer(m['peerId'], m['user'], 'USER', m['device'] ?? '', false);
        keyError = null;
        _events.add({'type': 'key_ok'});
      case 'key_error':
        keyError = m['message'];
        keyPeer = null;
        _events.add({'type': 'key_error'});
      case 'key_joined':
        _events.add(m);
      case 'disabled':
        enabled = false;
      case 'sig':
        _onSig(m);
      case 'sig_fail':
        final s = _send[m['transferId']] ?? _send[m['sid']];
        s?.peerGone('That person went offline');
      case 'relay_incoming':
        refreshInbox();
        _events.add(m);
      default:
        _events.add(m); // notice_new, help_new, assignment_new, submission_new, help_update, classfile_new
    }
    notifyListeners();
  }

  void _onSig(Map<String, dynamic> m) {
    final sid = m['sid'] as String;
    final kind = m['kind'] as String;
    final from = m['from'] as String;
    if (kind == 'request') {
      final files = [
        for (final f in (m['files'] as List)) (name: cleanName(f['name']), size: (f['size'] as num).toInt(), risky: f['risky'] == true),
      ];
      final inc = Incoming(sid, from, m['fromUser'], m['fromDevice'] ?? '', files);
      incoming.add(inc);
      onIncoming?.call(inc);
      _events.add({'type': 'incoming', 'sid': sid});
      return;
    }
    if (kind == 'logged') {
      return; // the sender logs
    }
    _send[sid]?.onSig(kind, m);
    final r = _recv[sid];
    if (r != null) {
      r.onSig(kind, m);
    } else if (kind == 'cancel') {
      incoming.removeWhere((i) => i.sid == sid);
    }
  }

  // ----------------------------------------------------------------- SigPort

  @override
  void sendSig(String toPeer, String sid, String kind, [Map<String, dynamic>? data]) {
    _raw({'type': 'sig', 'to': toPeer, 'sid': sid, 'transferId': sid, 'kind': kind, ...?data});
  }

  // ----------------------------------------------------------------- config / pairing

  Future<void> refreshConfig() async {
    try {
      config = Map<String, dynamic>.from(await Api.I.get('/api/share/config'));
      enabled = config['enabled'] != false;
      notifyListeners();
    } catch (_) {}
  }

  Future<void> refreshInbox() async {
    try {
      final r = await Api.I.get('/api/share/relay/inbox');
      relayInbox
        ..clear()
        ..addAll([for (final e in (r as List)) Map<String, dynamic>.from(e)]);
      notifyListeners();
    } catch (_) {}
  }

  void createKey() => _raw({'type': 'key_create'});
  void joinKey(String code) {
    keyPeer = null;
    keyError = null;
    _raw({'type': 'key_join', 'code': code.trim()});
  }

  String _newId() => List.generate(12, (_) => _rnd.nextInt(36).toRadixString(36)).join();

  // ----------------------------------------------------------------- send

  /// Sends [files] straight to [peer]. Falls back to the server if no direct route exists.
  void sendDirect(Peer peer, List<SrcFile> files) {
    final sid = _newId();
    final items = [
      for (var i = 0; i < files.length; i++)
        Xfer(id: '$sid-$i', outgoing: true, peer: peer.user, name: files[i].name, size: files[i].size, risky: isRisky(files[i].name)),
    ];
    transfers.insertAll(0, items);
    final s = SendSession(sid, peer.peerId, peer.user, files, items, this, (s, remaining) async {
      for (final i in remaining) {
        final x = items[i];
        if (!(config['relayEnabled'] ?? true)) {
          x.set(st: XState.failed, err: 'No direct route and the server relay is switched off');
          continue;
        }
        x.set(st: XState.active, m: 'Server', n: 'No direct route, sending through the server', b: 0);
        final r = await RelayClient.upload(files[i], toUser: peer.user, onProgress: (b) => x.bytes = b);
        sendSig(peer.peerId, sid, 'relay', {'i': i, 'relayId': r['id'], 'name': files[i].name, 'size': files[i].size, 'sha': r['sha256']});
        x.set(st: XState.done, b: files[i].size, n: 'Delivered through the server');
      }
    }, notifyListeners);
    _send[sid] = s;
    notifyListeners();
    s.run().whenComplete(() {
      _logSent(peer.user, items);
      notifyListeners();
    });
  }

  void _logSent(String peer, List<Xfer> items) {
    for (final x in items) {
      if (x.state == XState.done && x.mode == 'Direct') {
        Api.I.post('/api/share/log', {'peer': peer, 'name': x.name, 'size': x.size, 'ok': true, 'sent': true}).catchError((_) {});
      }
    }
  }

  /// Uploads to the server for a named classmate (works even when they are offline).
  Future<void> sendViaServer(String toUser, List<SrcFile> files) async {
    for (final f in files) {
      final x = Xfer(id: _newId(), outgoing: true, peer: toUser, name: f.name, size: f.size, mode: 'Server', risky: isRisky(f.name), state: XState.active);
      transfers.insert(0, x);
      notifyListeners();
      try {
        await RelayClient.upload(f, toUser: toUser, onProgress: (b) => x.bytes = b);
        x.set(st: XState.done, b: f.size, n: 'Waiting in $toUser\'s inbox');
      } catch (e) {
        x.set(st: XState.failed, err: '$e');
      } finally {
        await f.close();
      }
    }
    notifyListeners();
  }

  /// Uploads and returns a public link that works in any browser until it expires.
  Future<String?> makeLink(SrcFile f, int hours) async {
    final x = Xfer(id: _newId(), outgoing: true, peer: 'Link', name: f.name, size: f.size, mode: 'Link', risky: isRisky(f.name), state: XState.active);
    transfers.insert(0, x);
    notifyListeners();
    try {
      final r = await RelayClient.upload(f, link: true, expiryHours: hours, onProgress: (b) => x.bytes = b);
      final url = '${Api.I.baseUrl}/s/${r['linkToken']}';
      x.set(st: XState.done, b: f.size, lnk: url, n: 'Link ready');
      return url;
    } catch (e) {
      x.set(st: XState.failed, err: '$e');
      return null;
    } finally {
      await f.close();
      notifyListeners();
    }
  }

  // ----------------------------------------------------------------- receive

  void respond(Incoming inc, bool accept) {
    incoming.remove(inc);
    final items = [
      for (var i = 0; i < inc.files.length; i++)
        Xfer(id: '${inc.sid}-$i', outgoing: false, peer: inc.fromUser, name: inc.files[i].name, size: inc.files[i].size, risky: inc.files[i].risky || isRisky(inc.files[i].name)),
    ];
    transfers.insertAll(0, items);
    final r = RecvSession(inc.sid, inc.fromPeer, inc.fromUser, items, this, notifyListeners);
    _recv[inc.sid] = r;
    if (accept) {
      r.accept();
    } else {
      r.decline();
    }
    notifyListeners();
  }

  /// Download a file someone left in this user's server inbox.
  Future<void> receiveFromInbox(Map<String, dynamic> f) async {
    final size = (f['size'] as num).toInt();
    final x = Xfer(id: f['id'], outgoing: false, peer: f['owner'], name: f['name'], size: size, mode: 'Server', risky: f['risky'] == true, state: XState.active);
    transfers.insert(0, x);
    notifyListeners();
    try {
      final dst = await createDst(f['name'], size);
      await RelayClient.download(f['id'], dst, size, onProgress: (b) => x.bytes = b);
      x.set(st: XState.verifying, n: 'Verifying checksum…');
      final sum = await dst.sha256Hex();
      if (f['sha256'] != null && sum != f['sha256']) {
        await dst.abort();
        throw 'Checksum mismatch. Ask the sender to send it again.';
      }
      final where = await dst.finish();
      x.set(st: XState.done, loc: where, b: size, n: 'Saved, checksum verified');
      await Api.I.delete('/api/share/relay/${f['id']}');
      relayInbox.removeWhere((e) => e['id'] == f['id']);
    } catch (e) {
      x.set(st: XState.failed, err: '$e');
    }
    notifyListeners();
  }

  void cancel(Xfer x) {
    final sid = x.id.contains('-') ? x.id.substring(0, x.id.lastIndexOf('-')) : x.id;
    _send[sid]?.cancel();
    _recv[sid]?.cancel();
    if (x.running) x.set(st: XState.cancelled);
    notifyListeners();
  }

  void clearFinished() {
    transfers.removeWhere((x) => !x.running);
    notifyListeners();
  }
}
