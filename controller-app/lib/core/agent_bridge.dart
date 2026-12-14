import 'package:flutter/foundation.dart';

import 'windows_agent_stub.dart' if (dart.library.io) 'windows_agent.dart';

/// Device mode: this Windows PC as a managed device as well as a console, through the Java agent
/// bundled in the app folder (see [WindowsAgent]). Its pairing and device token are separate from the
/// operator login in [Api].
class AgentStatus {
  final bool paired, touchControl, autoStart, tamperProtected;
  final String? server;
  final int deviceId;
  final String state; // stopped, connecting, connected, disconnected, rejected
  const AgentStatus({
    this.paired = false,
    this.touchControl = false,
    this.autoStart = true,
    this.tamperProtected = false,
    this.server,
    this.deviceId = 0,
    this.state = 'stopped',
  });

  bool get running => state != 'stopped';
}

class AgentBridge {
  AgentBridge._();

  /// Only the Windows app can be a managed device. A browser tab cannot (no input injection, no process
  /// or app control, and screen capture needs a picker every time), and phones are not supported.
  static bool get onWindows => !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  static bool get supported => onWindows;

  /// False when a Windows build was made without the agent dist, so Device mode can say so.
  static bool get agentInstalled => !onWindows || WindowsAgent.I.installed;

  static Future<bool> firewallAllowed() => onWindows ? WindowsAgent.I.firewallAllowed() : Future.value(true);

  static Future<bool> isTamperProtected() => onWindows ? WindowsAgent.I.isTamperProtected() : Future.value(false);

  static Stream<AgentStatus> get status => WindowsAgent.I.watch();

  static Future<AgentStatus> pair(String server, String code) => WindowsAgent.I.pair(server, code);
  /// Join a server on the local network and wait for an admin to approve this PC (no pairing code).
  static Future<AgentStatus> enroll(String? server) => WindowsAgent.I.enroll(server);
  static void cancelEnroll() => WindowsAgent.I.cancelEnroll();
  static Future<AgentStatus> start() => WindowsAgent.I.start();
  static Future<AgentStatus> stop({String? password, bool strict = false}) => WindowsAgent.I.stop(password: password, strict: strict);
  static Future<AgentStatus> unpair({String? password, bool strict = false}) => WindowsAgent.I.unpair(password: password, strict: strict);
  /// Start the agent at logon after a restart.
  static Future<AgentStatus> setAutoStart(bool on, {String? password, bool strict = false}) =>
      WindowsAgent.I.setAutoStart(on, password: password, strict: strict);
}
