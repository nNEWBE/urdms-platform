import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'file_io.dart';
import 'relay.dart';
import 'transfer.dart';

/// How a session talks to the other side through the server (signaling only; file bytes never use it).
abstract class SigPort {
  void sendSig(String toPeer, String sid, String kind, [Map<String, dynamic>? data]);
  List<dynamic> get iceServers;
}

const int kChunk = 64 * 1024; // 64 KB: 128 KB stalled on the native Windows stack in testing
const int kBlockChunks = 16; // a reader pulls 1 MiB at a time and cuts it into chunks
const int kChannels = 4; // parallel data channels
/// Diagnostics for the bench tool: how often and how long senders waited on backpressure.
int dbgWaits = 0, dbgWaitMs = 0, dbgSent = 0, dbgMaxBuf = 0;
const int kInFlight = 24; // sends queued per channel
const int kHighWater = 4 * 1024 * 1024; // pause sending on a channel above this many queued bytes

Map<String, dynamic> _config(List<dynamic> ice) => {
      'iceServers': [
        ...ice,
        {'urls': ['stun:stun.l.google.com:19302', 'stun:stun.cloudflare.com:3478']},
      ],
      'sdpSemantics': 'unified-plan',
    };

String _bits(Uint8List have) {
  final out = Uint8List((have.length + 7) >> 3);
  for (var i = 0; i < have.length; i++) {
    if (have[i] != 0) out[i >> 3] |= 1 << (i & 7);
  }
  return base64Encode(out);
}

Uint8List _unbits(String b64, int n) {
  final raw = base64Decode(b64);
  final have = Uint8List(n);
  for (var i = 0; i < n && (i >> 3) < raw.length; i++) {
    if (raw[i >> 3] & (1 << (i & 7)) != 0) have[i] = 1;
  }
  return have;
}

/// Shared WebRTC plumbing: candidates that arrive before the remote description are held back.
mixin _Rtc {
  RTCPeerConnection? pc;
  final List<RTCIceCandidate> _pendingIce = [];
  bool _remoteSet = false;

  Future<void> closePc() async {
    final p = pc;
    pc = null;
    _remoteSet = false;
    _pendingIce.clear();
    try {
      await p?.close();
    } catch (_) {}
  }

  Future<void> addIce(Map c) async {
    final cand = RTCIceCandidate(c['candidate'], c['sdpMid'], c['sdpMLineIndex']);
    if (!_remoteSet || pc == null) {
      _pendingIce.add(cand);
    } else {
      try {
        await pc!.addCandidate(cand);
      } catch (_) {}
    }
  }

  Future<void> setRemote(String sdp, String type) async {
    await pc!.setRemoteDescription(RTCSessionDescription(sdp, type));
    _remoteSet = true;
    for (final c in _pendingIce) {
      try {
        await pc!.addCandidate(c);
      } catch (_) {}
    }
    _pendingIce.clear();
  }
}

// ======================================================================= sender

class SendSession with _Rtc {
  final String sid, peerId, peerUser;
  final List<SrcFile> files;
  final List<Xfer> items;
  final SigPort port;

  /// Called when a direct connection cannot be made; uploads [remaining] via the server instead.
  final Future<void> Function(SendSession s, List<int> remaining) fallback;
  final void Function() changed;

  bool cancelled = false;
  final _accept = Completer<bool>();
  final _ctlMsgs = StreamController<Map<String, dynamic>>.broadcast();
  RTCDataChannel? _ctl;
  final List<RTCDataChannel> _data = [];
  Completer<void>? _lost;
  Future<void> _readLock = Future.value();
  final Map<int, Future<String>> _hashes = {};
  final Set<int> _done = {};

  SendSession(this.sid, this.peerId, this.peerUser, this.files, this.items, this.port, this.fallback, this.changed);

  void onSig(String kind, Map<String, dynamic> m) {
    switch (kind) {
      case 'accept':
        if (!_accept.isCompleted) _accept.complete(true);
      case 'decline':
        if (!_accept.isCompleted) _accept.complete(false);
      case 'answer':
        pc?.let((p) => setRemote(m['sdp'], m['stype'] ?? 'answer').catchError((_) {}));
      case 'ice':
        addIce(Map.from(m['c']));
      case 'cancel':
        cancelled = true;
        _fail('The other person cancelled');
        _lost?.completeError('cancelled');
    }
  }

  void cancel() {
    if (cancelled) return;
    cancelled = true;
    port.sendSig(peerId, sid, 'cancel');
    for (final x in items) {
      if (x.running) x.set(st: XState.cancelled);
    }
    _lost?.completeError('cancelled');
    closePc();
    _closeSrc();
  }

  void _fail(String why) {
    for (final x in items) {
      if (x.running) x.set(st: XState.failed, err: why);
    }
  }

  void _closeSrc() {
    for (final f in files) {
      f.close();
    }
  }

  /// Declined / no answer from the other person.
  void peerGone(String why) {
    if (_accept.isCompleted && _done.length == files.length) return;
    _fail(why);
    if (!_accept.isCompleted) _accept.complete(false);
    _lost?.completeError('gone');
  }

  Future<void> run() async {
    port.sendSig(peerId, sid, 'request', {
      'files': [for (final f in files) {'name': f.name, 'size': f.size, 'risky': isRisky(f.name)}],
    });
    bool ok;
    try {
      ok = await _accept.future.timeout(const Duration(minutes: 3));
    } on TimeoutException {
      ok = false;
      for (final x in items) {
        x.set(st: XState.failed, err: '$peerUser did not answer');
      }
      port.sendSig(peerId, sid, 'cancel');
      _closeSrc();
      return;
    }
    if (!ok || cancelled) {
      for (final x in items) {
        if (x.running) x.set(st: XState.declined, err: '$peerUser declined');
      }
      _closeSrc();
      return;
    }
    for (final x in items) {
      x.set(st: XState.connecting, n: 'Connecting directly…');
    }
    var attempt = 0;
    while (!cancelled && _done.length < files.length) {
      try {
        await _connect();
        for (final x in items) {
          if (x.state == XState.connecting) x.set(st: XState.active, n: 'Direct connection');
        }
        await _sendAll();
      } catch (e) {
        if (cancelled) return;
        attempt++;
        await closePc();
        final remaining = [for (var i = 0; i < files.length; i++) if (!_done.contains(i)) i];
        if (attempt >= 3 || e == 'gone') {
          if (e == 'gone') return;
          // Could not stay connected: send what is left through the server instead.
          try {
            await fallback(this, remaining);
          } catch (e2) {
            for (final i in remaining) {
              items[i].set(st: XState.failed, err: '$e2');
            }
          }
          _closeSrc();
          return;
        }
        for (final i in remaining) {
          items[i].set(st: XState.connecting, n: 'Connection lost. Reconnecting ($attempt/3)…');
        }
        await Future.delayed(Duration(seconds: attempt));
      }
    }
    if (_done.length == files.length) {
      _ctl?.send(RTCDataChannelMessage(jsonEncode({'t': 'bye'})));
      await Future.delayed(const Duration(milliseconds: 400));
      await closePc();
    }
    _closeSrc();
  }

  Future<T> _locked<T>(Future<T> Function() fn) {
    final r = _readLock.then((_) => fn());
    _readLock = r.then((_) {}, onError: (_) {});
    return r;
  }

  Future<void> _connect() async {
    await closePc();
    _data.clear();
    _lost = Completer<void>();
    _lost!.future.catchError((_) {});
    final p = await createPeerConnection(_config(port.iceServers));
    pc = p;
    p.onIceCandidate = (c) {
      if (c.candidate == null || c.candidate!.isEmpty) return;
      port.sendSig(peerId, sid, 'ice', {'c': {'candidate': c.candidate, 'sdpMid': c.sdpMid, 'sdpMLineIndex': c.sdpMLineIndex}});
    };
    p.onConnectionState = (s) {
      if (s == RTCPeerConnectionState.RTCPeerConnectionStateFailed || s == RTCPeerConnectionState.RTCPeerConnectionStateClosed) {
        if (!(_lost?.isCompleted ?? true)) _lost!.completeError('lost');
      }
    };
    var open = 0;
    final allOpen = Completer<void>();
    void opened() {
      if (++open == kChannels + 1 && !allOpen.isCompleted) allOpen.complete();
    }

    final ctl = await p.createDataChannel('ctl', RTCDataChannelInit()..ordered = true);
    _ctl = ctl;
    ctl.onDataChannelState = (s) {
      if (s == RTCDataChannelState.RTCDataChannelOpen) opened();
      if (s == RTCDataChannelState.RTCDataChannelClosed && !(_lost?.isCompleted ?? true)) _lost!.completeError('lost');
    };
    ctl.onMessage = (m) {
      if (!m.isBinary) _ctlMsgs.add(Map<String, dynamic>.from(jsonDecode(m.text)));
    };
    for (var k = 0; k < kChannels; k++) {
      final ch = await p.createDataChannel('d$k', RTCDataChannelInit()..ordered = true);
      ch.bufferedAmountLowThreshold = 1024 * 1024;
      ch.onDataChannelState = (s) {
        if (s == RTCDataChannelState.RTCDataChannelOpen) opened();
        if (s == RTCDataChannelState.RTCDataChannelClosed && !(_lost?.isCompleted ?? true)) _lost!.completeError('lost');
      };
      _data.add(ch);
    }
    final offer = await p.createOffer();
    await p.setLocalDescription(offer);
    port.sendSig(peerId, sid, 'offer', {'sdp': offer.sdp, 'stype': offer.type});
    await Future.any([
      allOpen.future,
      _lost!.future,
      Future.delayed(const Duration(seconds: 14), () => throw 'No direct route'),
    ]);
  }

  Future<Map<String, dynamic>> _waitCtl(bool Function(Map<String, dynamic>) test, Duration t) {
    final c = Completer<Map<String, dynamic>>();
    late StreamSubscription sub;
    sub = _ctlMsgs.stream.listen((m) {
      if (test(m) && !c.isCompleted) c.complete(m);
    });
    return Future.any([c.future, _lost!.future.then((_) => <String, dynamic>{})]).timeout(t).whenComplete(() => sub.cancel());
  }

  Future<void> _sendAll() async {
    for (var i = 0; i < files.length; i++) {
      if (_done.contains(i)) continue;
      if (cancelled) return;
      final f = files[i], x = items[i];
      x.set(st: XState.active, b: 0);
      _ctl!.send(RTCDataChannelMessage(jsonEncode({'t': 'meta', 'i': i, 'name': f.name, 'size': f.size, 'chunk': kChunk})));
      final total = f.size == 0 ? 0 : (f.size + kChunk - 1) ~/ kChunk;
      final haveMsg = await _waitCtl((m) => m['t'] == 'have' && m['i'] == i, const Duration(seconds: 25));
      if (haveMsg.isEmpty) throw 'lost';
      final have = _unbits(haveMsg['bits'] ?? '', total);
      var already = 0;
      for (var c = 0; c < total; c++) {
        if (have[c] != 0) already += (c == total - 1) ? f.size - c * kChunk : kChunk;
      }
      x.set(b: already);
      _hashes.putIfAbsent(i, () => hashSource(f));
      final blocks = (total + kBlockChunks - 1) ~/ kBlockChunks;
      var sent = already;
      var next = 0;
      final inFlight = List<int>.filled(kChannels, 0);
      Future<void> worker(int k) async {
        final ch = _data[k];
        while (true) {
          if (cancelled) throw 'cancelled';
          // Blocks are dealt out to whichever channel is free, so a slow channel never stalls the rest.
          if (next >= blocks) return;
          final b = next++;
          final first = b * kBlockChunks;
          final last = ((b + 1) * kBlockChunks).clamp(0, total);
          var any = false;
          for (var c = first; c < last; c++) {
            if (have[c] == 0) any = true;
          }
          if (!any) continue;
          final start = first * kChunk;
          final len = (last * kChunk).clamp(0, f.size) - start;
          final data = await _locked(() => f.read(start, len));
          for (var c = first; c < last; c++) {
            if (have[c] != 0) continue;
            final off = (c - first) * kChunk;
            final n = (off + kChunk > data.length) ? data.length - off : kChunk;
            final msg = Uint8List(4 + n);
            msg.buffer.asByteData().setUint32(0, c);
            msg.setRange(4, 4 + n, data, off);
            // Keep up to kInFlight sends queued per channel instead of waiting for each one, and stop when the
            // channel's own buffer is full (backpressure).
            final sw = Stopwatch()..start();
            var waited = false;
            while (inFlight[k] >= kInFlight || (ch.bufferedAmount ?? 0) > kHighWater) {
              if (ch.state != RTCDataChannelState.RTCDataChannelOpen) throw 'lost';
              waited = true;
              await Future.delayed(const Duration(milliseconds: 1));
            }
            if (waited) {
              dbgWaits++;
              dbgWaitMs += sw.elapsedMilliseconds;
            }
            dbgSent++;
            final bb = ch.bufferedAmount ?? 0;
            if (bb > dbgMaxBuf) dbgMaxBuf = bb;
            inFlight[k]++;
            ch.send(RTCDataChannelMessage.fromBinary(msg)).then((_) => inFlight[k]--, onError: (_) => inFlight[k]--);
            sent += n;
            x.bytes = sent; // read by the 400 ms sampler; no rebuild per chunk
          }
        }
      }

      await Future.any([Future.wait([for (var k = 0; k < kChannels; k++) worker(k)]), _lost!.future]);
      x.set(b: f.size, st: XState.verifying, n: 'Verifying…');
      final sha = await _hashes[i]!;
      _ctl!.send(RTCDataChannelMessage(jsonEncode({'t': 'done', 'i': i, 'sha': sha, 'size': f.size})));
      final r = await _waitCtl((m) => (m['t'] == 'ok' || m['t'] == 'bad') && m['i'] == i, const Duration(minutes: 5));
      if (r.isEmpty) throw 'lost';
      if (r['t'] == 'ok') {
        _done.add(i);
        x.set(st: XState.done, n: 'Delivered, checksum verified');
        port.sendSig(peerId, sid, 'logged', {'name': f.name, 'size': f.size, 'sha': sha});
      } else {
        _hashes.remove(i);
        throw 'checksum';
      }
    }
  }
}

// ======================================================================= receiver

class _RxFile {
  final String name;
  final int size;
  final int total;
  DstFile? dst;
  Uint8List have;
  int count = 0, bytes = 0, pending = 0;
  Completer<void>? complete;
  bool finished = false;
  _RxFile(this.name, this.size)
      : total = size == 0 ? 0 : (size + kChunk - 1) ~/ kChunk,
        have = Uint8List(size == 0 ? 0 : (size + kChunk - 1) ~/ kChunk);
}

class RecvSession with _Rtc {
  final String sid, peerId, peerUser;
  final List<Xfer> items;
  final SigPort port;
  final void Function() changed;
  final Map<int, _RxFile> _files = {};
  int _cur = -1;
  bool cancelled = false;
  Timer? _idle;
  DateTime _lastData = DateTime.now();

  RecvSession(this.sid, this.peerId, this.peerUser, this.items, this.port, this.changed);

  void accept() {
    port.sendSig(peerId, sid, 'accept');
    for (final x in items) {
      x.set(st: XState.connecting, n: 'Waiting for the sender…');
    }
    _idle = Timer.periodic(const Duration(seconds: 10), (_) {
      if (items.every((x) => !x.running)) {
        _idle?.cancel();
        return;
      }
      if (DateTime.now().difference(_lastData).inSeconds > 150) {
        _idle?.cancel();
        _fail('The sender stopped responding');
      }
    });
  }

  void decline() {
    port.sendSig(peerId, sid, 'decline');
    for (final x in items) {
      x.set(st: XState.declined);
    }
  }

  void cancel() {
    if (cancelled) return;
    cancelled = true;
    port.sendSig(peerId, sid, 'cancel');
    _cleanup(XState.cancelled, null);
  }

  void _fail(String why) => _cleanup(XState.failed, why);

  void _cleanup(XState st, String? why) {
    _idle?.cancel();
    for (final x in items) {
      if (x.running) x.set(st: st, err: why);
    }
    for (final f in _files.values) {
      if (!f.finished) f.dst?.abort();
    }
    closePc();
  }

  void onSig(String kind, Map<String, dynamic> m) {
    _lastData = DateTime.now();
    switch (kind) {
      case 'offer':
        _onOffer(m['sdp'], m['stype'] ?? 'offer');
      case 'ice':
        addIce(Map.from(m['c']));
      case 'cancel':
        cancelled = true;
        _fail('The sender cancelled');
      case 'relay':
        _onRelay(m);
    }
  }

  Future<void> _onOffer(String sdp, String type) async {
    await closePc();
    final p = await createPeerConnection(_config(port.iceServers));
    pc = p;
    p.onIceCandidate = (c) {
      if (c.candidate == null || c.candidate!.isEmpty) return;
      port.sendSig(peerId, sid, 'ice', {'c': {'candidate': c.candidate, 'sdpMid': c.sdpMid, 'sdpMLineIndex': c.sdpMLineIndex}});
    };
    p.onDataChannel = (ch) {
      if (ch.label == 'ctl') {
        ch.onMessage = (m) {
          if (!m.isBinary) _onCtl(Map<String, dynamic>.from(jsonDecode(m.text)), ch);
        };
      } else {
        ch.onMessage = (m) {
          if (m.isBinary) _onChunk(m.binary);
        };
      }
    };
    await setRemote(sdp, type);
    final ans = await p.createAnswer();
    await p.setLocalDescription(ans);
    port.sendSig(peerId, sid, 'answer', {'sdp': ans.sdp, 'stype': ans.type});
  }

  Future<void> _onCtl(Map<String, dynamic> m, RTCDataChannel ch) async {
    _lastData = DateTime.now();
    switch (m['t']) {
      case 'meta':
        final i = (m['i'] as num).toInt();
        _cur = i;
        var f = _files[i];
        final size = (m['size'] as num).toInt();
        if (f == null || f.size != size) {
          f = _files[i] = _RxFile(cleanName(m['name']), size);
          f.dst = await createDst(f.name, size);
        }
        items[i].set(st: XState.active, n: 'Direct connection', b: f.bytes);
        ch.send(RTCDataChannelMessage(jsonEncode({'t': 'have', 'i': i, 'bits': _bits(f.have)})));
      case 'done':
        final i = (m['i'] as num).toInt();
        final f = _files[i];
        if (f == null) return;
        if (f.count < f.total || f.pending > 0) {
          f.complete = Completer<void>();
          try {
            await f.complete!.future.timeout(const Duration(minutes: 2));
          } catch (_) {
            ch.send(RTCDataChannelMessage(jsonEncode({'t': 'bad', 'i': i})));
            return;
          }
        }
        items[i].set(st: XState.verifying, n: 'Verifying checksum…');
        final sum = await f.dst!.sha256Hex();
        if (sum == m['sha']) {
          final where = await f.dst!.finish();
          f.finished = true;
          items[i].set(st: XState.done, loc: where, n: 'Saved, checksum verified', b: f.size);
          ch.send(RTCDataChannelMessage(jsonEncode({'t': 'ok', 'i': i})));
        } else {
          await f.dst!.abort();
          _files.remove(i);
          items[i].set(b: 0, n: 'Checksum mismatch, retrying…');
          ch.send(RTCDataChannelMessage(jsonEncode({'t': 'bad', 'i': i})));
        }
      case 'bye':
        _idle?.cancel();
        await closePc();
    }
  }

  void _onChunk(Uint8List msg) {
    final f = _files[_cur];
    if (f == null || msg.length < 4) return;
    _lastData = DateTime.now();
    final idx = msg.buffer.asByteData(msg.offsetInBytes, 4).getUint32(0);
    if (idx >= f.total || f.have[idx] != 0) return;
    f.have[idx] = 1;
    f.count++;
    final data = Uint8List.sublistView(msg, 4);
    f.bytes += data.length;
    items[_cur].bytes = f.bytes;
    f.pending++;
    f.dst!.write(idx * kChunk, data).whenComplete(() {
      f.pending--;
      if (f.count == f.total && f.pending == 0 && !(f.complete?.isCompleted ?? true)) f.complete!.complete();
    });
  }

  /// The sender fell back to the server: pull the file from there.
  Future<void> _onRelay(Map<String, dynamic> m) async {
    final i = (m['i'] as num).toInt();
    final x = items[i];
    try {
      x.set(st: XState.active, m: 'Server', n: 'Downloading from the server', b: 0);
      final size = (m['size'] as num).toInt();
      final dst = await createDst(m['name'], size);
      await RelayClient.download(m['relayId'], dst, size, onProgress: (b) => x.bytes = b);
      x.set(st: XState.verifying, n: 'Verifying checksum…');
      final sum = await dst.sha256Hex();
      if (sum != m['sha']) {
        await dst.abort();
        throw 'Checksum mismatch. Ask for the file again.';
      }
      final where = await dst.finish();
      x.set(st: XState.done, loc: where, n: 'Saved, checksum verified', b: size);
    } catch (e) {
      x.set(st: XState.failed, err: '$e');
    }
  }
}

extension _Let<T> on T {
  R let<R>(R Function(T) f) => f(this);
}
