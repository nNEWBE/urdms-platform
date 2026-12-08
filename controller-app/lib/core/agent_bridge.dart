import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'api.dart';

/// Device mode: this phone as a managed device. Talks to the native agent (com.urdms.agent) bundled in
/// the Android build. Its pairing and device token are separate from the operator login in [Api].
class AgentStatus {
  final bool paired, touchControl, keepAccess, accessApproved;
  final String? server, lab, sharingWith;
  final int deviceId;
  final String state; // stopped, connecting, connected, disconnected, rejected
  const AgentStatus({
    this.paired = false,
    this.touchControl = false,
    this.keepAccess = true,
    this.accessApproved = false,
    this.server,
    this.lab,
    this.sharingWith,
    this.deviceId = 0,
    this.state = 'stopped',
  });

  bool get running => state != 'stopped';

  factory AgentStatus.from(Object? raw) {
    final m = Map<String, dynamic>.from(raw as Map);
    return AgentStatus(
      paired: m['paired'] == true,
      touchControl: m['touchControl'] == true,
      keepAccess: m['keepAccess'] != false,
      accessApproved: m['accessApproved'] == true,
      server: m['server'] as String?,
      lab: (m['lab'] as String?)?.trim().isEmpty == true ? null : m['lab'] as String?,
      sharingWith: m['sharingWith'] as String?,
      deviceId: (m['deviceId'] as num?)?.toInt() ?? 0,
      state: m['state'] as String? ?? 'stopped',
    );
  }
}

/// Server and code from a urdms://pair link (console "Add mobile device" QR code).
class PairLink {
  final String server, code;
  const PairLink(this.server, this.code);

  static PairLink? parse(String? link) {
    final u = link == null ? null : Uri.tryParse(link);
    if (u == null || u.scheme != 'urdms' || u.host != 'pair') return null;
    return PairLink(u.queryParameters['server'] ?? '', u.queryParameters['code'] ?? '');
  }
}

class AgentBridge {
  AgentBridge._();

  static const _methods = MethodChannel('urdms/agent');
  static const _events = EventChannel('urdms/agent/status');

  static bool get supported => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static Stream<AgentStatus> get status => _events.receiveBroadcastStream().map(AgentStatus.from);

  /// Calls [onLink] for the link that launched the app and for every link that arrives later.
  static Future<void> listenForLinks(void Function(PairLink) onLink) async {
    if (!supported) return;
    _methods.setMethodCallHandler((call) async {
      final l = call.method == 'link' ? PairLink.parse(call.arguments as String?) : null;
      if (l != null) onLink(l);
    });
    final first = PairLink.parse(await _methods.invokeMethod<String>('takeLink'));
    if (first != null) onLink(first);
  }

  static Future<AgentStatus> pair(String server, String code) => _call('pair', {'server': server, 'code': code});
  static Future<AgentStatus> start() => _call('start');
  static Future<AgentStatus> stop() => _call('stop');
  static Future<AgentStatus> unpair() => _call('unpair');
  static Future<AgentStatus> setKeepAccess(bool on) => _call('setKeepAccess', {'on': on});
  static Future<AgentStatus> revokeAccess() => _call('revokeAccess');
  static Future<void> openAccessibility() => _methods.invokeMethod('openAccessibility');

  static Future<AgentStatus> _call(String method, [Map<String, Object?>? args]) async {
    try {
      return AgentStatus.from(await _methods.invokeMethod(method, args));
    } on PlatformException catch (e) {
      throw ApiException(0, e.message ?? e.code);
    }
  }
}
