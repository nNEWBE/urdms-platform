/// Web / mobile stand-in for the Windows-only built-in server.
class LocalServer {
  LocalServer._();

  static final LocalServer I = LocalServer._();

  static const url = 'http://127.0.0.1:8080';

  bool get available => false;

  Future<bool> healthy() async => false;
  Future<void> ensureRunning({void Function(String)? onStatus}) async => throw UnsupportedError('The built-in server is only available in the Windows app.');
  Future<void> signIn() async => throw UnsupportedError('The built-in server is only available in the Windows app.');
  Future<void> stop() async {}
}
