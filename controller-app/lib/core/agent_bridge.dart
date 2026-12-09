import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'api.dart';
import 'windows_agent_stub.dart' if (dart.library.io) 'windows_agent.dart';

/// Device mode: this device as a managed device as well as a console. On Android that is the Kotlin
/// agent compiled into the same APK; on Windows it is the Java agent bundled in the app folder (see
/// [WindowsAgent]). Its pairing and device token are separate from the operator login in [Api].
class AgentStatus {
  final bool paired, touchControl, keepAccess, accessApproved, usageAccess, batteryUnrestricted, storageAccess, cameraPermission;
  final String? server, lab, sharingWith;
  /// STANDARD, DEVICE_ADMIN or DEVICE_OWNER (Android only).
  final String managementMode;
  final int deviceId;
  final String state; // stopped, connecting, connected, disconnected, rejected
  const AgentStatus({
    this.paired = false,
    this.touchControl = false,
    this.keepAccess = true,
    this.accessApproved = false,
    this.usageAccess = false,
    this.batteryUnrestricted = false,
    this.storageAccess = false,
    this.cameraPermission = false,
    this.managementMode = 'STANDARD',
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
      usageAccess: m['usageAccess'] == true,
      batteryUnrestricted: m['batteryUnrestricted'] == true,
      storageAccess: m['storageAccess'] == true,
      cameraPermission: m['cameraPermission'] == true,
      managementMode: m['managementMode'] as String? ?? 'STANDARD',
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

  /// Android: the agent is in this APK. Windows: it is bundled next to the .exe.
  static bool get onAndroid => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// A browser tab cannot be a managed device (no input injection, no process or app control, and
  /// screen capture needs a picker every time), so Device mode is never offered on the web build.
  static bool get onWindows => !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  static bool get supported => onAndroid || onWindows;

  /// False when a Windows build was made without the agent dist, so Device mode can say so.
  static bool get agentInstalled => !onWindows || WindowsAgent.I.installed;

  static Stream<AgentStatus> get status =>
      onWindows ? WindowsAgent.I.watch() : _events.receiveBroadcastStream().map(AgentStatus.from);

  /// Calls [onLink] for the link that launched the app and for every link that arrives later.
  static Future<void> listenForLinks(void Function(PairLink) onLink) async {
    if (!onAndroid) return;
    _methods.setMethodCallHandler((call) async {
      final l = call.method == 'link' ? PairLink.parse(call.arguments as String?) : null;
      if (l != null) onLink(l);
    });
    final first = PairLink.parse(await _methods.invokeMethod<String>('takeLink'));
    if (first != null) onLink(first);
  }

  static Future<AgentStatus> pair(String server, String code) =>
      onWindows ? WindowsAgent.I.pair(server, code) : _call('pair', {'server': server, 'code': code});
  static Future<AgentStatus> start() => onWindows ? WindowsAgent.I.start() : _call('start');
  static Future<AgentStatus> stop() => onWindows ? WindowsAgent.I.stop() : _call('stop');
  static Future<AgentStatus> unpair() => onWindows ? WindowsAgent.I.unpair() : _call('unpair');
  static Future<AgentStatus> setKeepAccess(bool on) => _call('setKeepAccess', {'on': on});
  static Future<AgentStatus> revokeAccess() => _call('revokeAccess');
  static Future<void> openAccessibility() => _methods.invokeMethod('openAccessibility');
  static Future<void> activateAdmin() => _methods.invokeMethod('activateAdmin');
  static Future<void> openUsageAccess() => _methods.invokeMethod('openUsageAccess');
  static Future<void> requestBatteryUnrestricted() => _methods.invokeMethod('requestBatteryUnrestricted');
  static Future<void> openStorageAccess() => _methods.invokeMethod('openStorageAccess');
  static Future<void> requestCameraPermission() => _methods.invokeMethod('requestCameraPermission');

  static Future<AgentStatus> _call(String method, [Map<String, Object?>? args]) async {
    try {
      return AgentStatus.from(await _methods.invokeMethod(method, args));
    } on PlatformException catch (e) {
      throw ApiException(0, e.message ?? e.code);
    }
  }
}
