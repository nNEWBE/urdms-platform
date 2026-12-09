import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class ApiException implements Exception {
  final int status;
  final String message;
  ApiException(this.status, this.message);
  @override
  String toString() => message;
}

/// REST client for the URDMS Core Server. Singleton; holds the login session.
class Api extends ChangeNotifier {
  Api._();
  static final Api I = Api._();

  String baseUrl = '';
  String aiUrl = '';
  String? token;
  String? username;
  String? role;

  bool get loggedIn => token != null;
  bool get isAdmin => role == 'ADMIN';
  bool get isOperator => role == 'ADMIN' || role == 'OPERATOR';

  /// Web build served by the server itself: the page origin. Android/Windows: empty until the user
  /// enters an address once; after that the last-used address is restored from saved preferences.
  static String defaultServer() {
    if (kIsWeb) {
      final o = Uri.base;
      if (o.scheme.startsWith('http') && o.port != 0) return o.origin;
    }
    return '';
  }

  static String defaultAi(String server) {
    final u = Uri.tryParse(server);
    if (u == null || u.host.isEmpty) return 'http://localhost:8090';
    // HTTPS deployments (Caddy) expose the AI service on the same origin under /ai.
    if (u.scheme == 'https') return '${u.origin}/ai';
    return u.replace(port: 8090, path: '').toString().replaceAll(RegExp(r'/$'), '');
  }

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    baseUrl = p.getString('baseUrl') ?? defaultServer();
    aiUrl = p.getString('aiUrl') ?? defaultAi(baseUrl);
    token = p.getString('token');
    username = p.getString('username');
    role = p.getString('role');
    if (token != null) {
      try {
        await get('/api/me');
      } catch (_) {
        await logout(silent: true);
      }
    }
  }

  Future<void> saveUrls(String server, String ai) async {
    baseUrl = _clean(server);
    aiUrl = _clean(ai);
    final p = await SharedPreferences.getInstance();
    await p.setString('baseUrl', baseUrl);
    await p.setString('aiUrl', aiUrl);
    notifyListeners();
  }

  static String _clean(String s) {
    var v = s.trim().replaceAll(RegExp(r'/+$'), '');
    if (!v.startsWith('http://') && !v.startsWith('https://')) v = 'http://$v';
    return v;
  }

  Future<void> login(String server, String user, String pass) async {
    baseUrl = _clean(server);
    // Remember the address even if the login fails (typo in the password), so it need not be retyped.
    await (await SharedPreferences.getInstance()).setString('baseUrl', baseUrl);
    final r = await post('/api/auth/login', {'username': user, 'password': pass});
    token = r['token'];
    username = r['username'];
    role = r['role'];
    final p = await SharedPreferences.getInstance();
    await p.setString('baseUrl', baseUrl);
    await p.setString('token', token!);
    await p.setString('username', username!);
    await p.setString('role', role!);
    if (!p.containsKey('aiUrl')) aiUrl = defaultAi(baseUrl);
    notifyListeners();
  }

  Future<void> logout({bool silent = false}) async {
    token = null;
    username = null;
    role = null;
    final p = await SharedPreferences.getInstance();
    await p.remove('token');
    await p.remove('username');
    await p.remove('role');
    if (!silent) notifyListeners();
  }

  Map<String, String> get headers => {
        'Content-Type': 'application/json',
        if (token != null) 'Authorization': 'Bearer $token',
      };

  String wsUrl(String path) {
    final b = baseUrl.replaceFirst(RegExp(r'^http'), 'ws');
    return '$b$path?token=${Uri.encodeQueryComponent(token ?? '')}';
  }

  Future<dynamic> get(String path) => _send('GET', path);
  Future<dynamic> post(String path, [Object? body]) => _send('POST', path, body);
  Future<dynamic> put(String path, [Object? body]) => _send('PUT', path, body);
  Future<dynamic> delete(String path) => _send('DELETE', path);

  /// Uploads bytes as multipart/form-data (used to publish an agent build to the server).
  Future<dynamic> upload(String path, String filename, List<int> bytes, [Map<String, String>? fields]) async {
    final req = http.MultipartRequest('POST', Uri.parse('$baseUrl$path'))
      ..headers.addAll({if (token != null) 'Authorization': 'Bearer $token'})
      ..fields.addAll(fields ?? const {})
      ..files.add(http.MultipartFile.fromBytes('file', bytes, filename: filename));
    http.Response r;
    try {
      r = await http.Response.fromStream(await req.send().timeout(const Duration(minutes: 10)));
    } catch (e) {
      throw ApiException(0, 'Cannot reach server at $baseUrl ($e)');
    }
    dynamic data;
    if (r.body.isNotEmpty) {
      try {
        data = jsonDecode(utf8.decode(r.bodyBytes));
      } catch (_) {
        data = r.body;
      }
    }
    if (r.statusCode >= 200 && r.statusCode < 300) return data;
    throw ApiException(r.statusCode, data is Map && data['message'] != null ? data['message'].toString() : 'HTTP ${r.statusCode}');
  }

  /// Downloads raw bytes from an authenticated endpoint.
  Future<Uint8List> downloadBytes(String path) async {
    http.Response r;
    try {
      r = await http.get(
        Uri.parse('$baseUrl$path'),
        headers: {if (token != null) 'Authorization': 'Bearer $token'},
      ).timeout(const Duration(minutes: 5));
    } catch (e) {
      throw ApiException(0, 'Cannot reach server at $baseUrl ($e)');
    }
    if (r.statusCode >= 200 && r.statusCode < 300) return r.bodyBytes;
    String msg = 'HTTP ${r.statusCode}';
    if (r.body.isNotEmpty) {
      try {
        final d = jsonDecode(utf8.decode(r.bodyBytes));
        if (d is Map && d['message'] != null) msg = d['message'].toString();
      } catch (_) {}
    }
    throw ApiException(r.statusCode, msg);
  }

  Future<dynamic> _send(String method, String path, [Object? body]) async {
    final uri = Uri.parse('$baseUrl$path');
    http.Response r;
    try {
      final req = http.Request(method, uri)..headers.addAll(headers);
      if (body != null) req.body = jsonEncode(body);
      r = await http.Response.fromStream(await http.Client().send(req).timeout(const Duration(seconds: 90)));
    } catch (e) {
      throw ApiException(0, 'Cannot reach server at $baseUrl ($e)');
    }
    dynamic data;
    if (r.body.isNotEmpty) {
      try {
        data = jsonDecode(utf8.decode(r.bodyBytes));
      } catch (_) {
        data = r.body;
      }
    }
    if (r.statusCode >= 200 && r.statusCode < 300) return data;
    final msg = data is Map && data['message'] != null ? data['message'].toString() : 'HTTP ${r.statusCode}';
    if (r.statusCode == 401 && token != null && path != '/api/auth/login') {
      await logout();
    }
    throw ApiException(r.statusCode, msg);
  }

  /// Sends a command and waits (up to [wait] s) for the device's result.
  Future<Map<String, dynamic>> command(int deviceId, String action, [Map<String, dynamic>? args, int wait = 30]) async {
    final r = await post('/api/devices/$deviceId/commands?wait=$wait', {'action': action, 'args': args ?? {}});
    return Map<String, dynamic>.from(r);
  }

  Future<List<dynamic>> activityLogs(int deviceId, {String? category, int limit = 100}) async {
    final q = category != null && category.isNotEmpty ? '&category=$category' : '';
    final r = await get('/api/devices/$deviceId/activity-logs?limit=$limit$q');
    return List<dynamic>.from(r as List);
  }

  Future<Map<String, dynamic>> purgeActivityLogs(int deviceId) async {
    final r = await delete('/api/devices/$deviceId/activity-logs');
    return Map<String, dynamic>.from(r as Map);
  }

  Future<Map<String, dynamic>> monitoringPolicy() async {
    final r = await get('/api/monitoring/policy');
    return Map<String, dynamic>.from(r as Map);
  }

  Future<Map<String, dynamic>> updateMonitoringPolicy(Map<String, dynamic> body) async {
    final r = await put('/api/monitoring/policy', body);
    return Map<String, dynamic>.from(r as Map);
  }
}
