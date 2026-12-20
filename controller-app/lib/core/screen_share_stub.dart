/// Web stand-in: a browser cannot run the bundled sender, so the web console only watches.
class ShareSender {
  ShareSender._();

  static bool get supported => false;

  static int? ownDeviceId(String server) => null;

  static Future<Map<String, dynamic>> listSources() async => const {'monitors': [], 'windows': []};

  static Future<ShareSender> launch(
    String server,
    String id,
    String key, {
    required double fps,
    required String source,
    required void Function(ShareSender, Map<String, dynamic>) onEvent,
  }) async => throw UnsupportedError('Sharing your screen needs the Windows app.');

  void send(String line) {}

  void stop() {}
}
