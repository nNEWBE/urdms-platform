import 'agent_bridge.dart';

/// Web stand-in for [WindowsAgent]: the real one needs dart:io. Device mode is never offered on the
/// web build, so nothing here is ever called.
class WindowsAgent {
  WindowsAgent._();

  static final WindowsAgent I = WindowsAgent._();

  bool get installed => false;

  Future<({List<int> bytes, String label})?> bundledAgent() async => null;

  Never _no() => throw UnsupportedError('Device mode is not available in the browser.');

  Stream<AgentStatus> watch() => const Stream.empty();
  Future<AgentStatus> pair(String server, String code) async => _no();
  Future<AgentStatus> enroll(String? server) async => _no();
  void cancelEnroll() {}
  Future<AgentStatus> start() async => _no();
  Future<AgentStatus> stop({String? password, bool strict = false}) async => _no();
  Future<AgentStatus> unpair({String? password, bool strict = false}) async => _no();
  Future<AgentStatus> setAutoStart(bool on, {String? password, bool strict = false}) async => _no();
  Future<bool> firewallAllowed() async => true;
  Future<bool> isTamperProtected() async => false;
}
