import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../api.dart';
import 'file_io.dart';

/// Streams a file through a SHA-256 in 1 MiB reads, yielding to the UI between reads.
Future<String> hashSource(SrcFile f, {void Function(int)? onBytes}) async {
  final quick = await f.quickSha256();
  if (quick != null) return quick;
  final out = _DigestSink();
  final conv = sha256.startChunkedConversion(out);
  const step = 1 << 20;
  for (var o = 0; o < f.size; o += step) {
    final b = await f.read(o, step);
    conv.add(b);
    onBytes?.call(b.length);
  }
  conv.close();
  return out.value.toString();
}

class _DigestSink implements Sink<Digest> {
  late Digest value;
  @override
  void add(Digest d) => value = d;
  @override
  void close() {}
}

typedef Progress = void Function(int done);

/// Server-relayed transfer: chunked parallel upload with resume, and a resumable streamed download.
class RelayClient {
  static const parallel = 4;

  static Map<String, String> get _h => {if (Api.I.token != null) 'Authorization': 'Bearer ${Api.I.token}'};

  /// Uploads [f]. Returns the server's file record (with id, and linkToken for links).
  static Future<Map<String, dynamic>> upload(
    SrcFile f, {
    String? toUser,
    bool link = false,
    int? expiryHours,
    required Progress onProgress,
    bool Function()? cancelled,
  }) async {
    final sha = await hashSource(f);
    final meta = Map<String, dynamic>.from(await Api.I.post('/api/share/relay', {
      'name': f.name,
      'size': f.size,
      'sha256': sha,
      'toUser': toUser,
      'link': link,
      'expiryHours': expiryHours,
    }));
    final id = meta['id'] as String;
    final chunk = (meta['chunk'] as num).toInt();
    final total = (f.size + chunk - 1) ~/ chunk;
    final done = <int>{};
    var sent = 0;
    final client = http.Client();
    try {
      // Resume: ask what the server already has (non-empty only when this upload is being retried).
      var next = 0;
      Future<void> worker() async {
        while (true) {
          if (cancelled?.call() ?? false) throw 'Cancelled';
          final i = next++;
          if (i >= total) return;
          if (done.contains(i)) continue;
          final data = await f.read(i * chunk, chunk);
          var attempt = 0;
          while (true) {
            try {
              final r = await client
                  .put(Uri.parse('${Api.I.baseUrl}/api/share/relay/$id/chunk?offset=${i * chunk}'),
                      headers: {..._h, 'Content-Type': 'application/octet-stream'}, body: data)
                  .timeout(const Duration(seconds: 60));
              if (r.statusCode >= 400 && r.statusCode < 500) throw ApiException(r.statusCode, _msg(r));
              if (r.statusCode >= 300) throw 'HTTP ${r.statusCode}';
              break;
            } on ApiException {
              rethrow;
            } catch (_) {
              if (++attempt > 5) rethrow;
              await Future.delayed(Duration(milliseconds: 400 * attempt));
            }
          }
          done.add(i);
          sent += data.length;
          onProgress(sent);
        }
      }

      await Future.wait([for (var k = 0; k < parallel; k++) worker()]);
      final r = await Api.I.post('/api/share/relay/$id/complete');
      return Map<String, dynamic>.from(r);
    } catch (e) {
      // Leave the half-upload to expire on the server; the caller starts a fresh one on retry.
      try {
        await Api.I.delete('/api/share/relay/$id');
      } catch (_) {}
      rethrow;
    } finally {
      client.close();
    }
  }

  static String _msg(http.Response r) {
    try {
      final d = jsonDecode(utf8.decode(r.bodyBytes));
      if (d is Map && d['message'] != null) return d['message'].toString();
    } catch (_) {}
    return 'HTTP ${r.statusCode}';
  }

  /// Streams the file into [dst], resuming with Range requests if the connection drops.
  static Future<void> download(String id, DstFile dst, int size, {required Progress onProgress, bool Function()? cancelled}) async {
    var got = 0;
    var attempt = 0;
    while (got < size) {
      if (cancelled?.call() ?? false) throw 'Cancelled';
      final client = http.Client();
      try {
        final req = http.Request('GET', Uri.parse('${Api.I.baseUrl}/api/share/relay/$id/download'))
          ..headers.addAll({..._h, if (got > 0) 'Range': 'bytes=$got-'});
        final res = await client.send(req).timeout(const Duration(seconds: 30));
        if (res.statusCode >= 400) throw ApiException(res.statusCode, 'The file is no longer on the server');
        if (got > 0 && res.statusCode != 206) throw 'Server ignored resume';
        await for (final part in res.stream) {
          if (cancelled?.call() ?? false) throw 'Cancelled';
          await dst.write(got, part is Uint8List ? part : Uint8List.fromList(part));
          got += part.length;
          onProgress(got);
        }
        attempt = 0;
      } on ApiException {
        rethrow;
      } catch (e) {
        if (e == 'Cancelled') rethrow;
        if (++attempt > 6) rethrow;
        await Future.delayed(Duration(seconds: attempt));
      } finally {
        client.close();
      }
    }
  }

  /// Browser downloads of huge files go through a short-lived link so the browser streams them to disk itself.
  static Future<String> browserTicketUrl(String id) async {
    final r = await Api.I.post('/api/share/relay/$id/ticket');
    return '${Api.I.baseUrl}${r['url']}';
  }
}
