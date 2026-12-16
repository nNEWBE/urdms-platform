/// Web stand-in: a browser cannot run the bundled sender, so the web console only watches.
class ShareSender {
  ShareSender._();

  static bool get supported => false;

  static Future<ShareSender> launch(String server, String id, String key,
          {required double fps, required void Function(Map<String, dynamic>) onEvent}) async =>
      throw UnsupportedError('Sharing your screen needs the Windows app.');

  void stop() {}
}
