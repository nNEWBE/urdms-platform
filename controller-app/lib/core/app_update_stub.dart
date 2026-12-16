import 'package:url_launcher/url_launcher.dart';

/// Web / unsupported platforms: nothing to install in place. The web console always loads the newest build.
bool get canInstallInPlace => false;

Future<void> installWindows(String url, String sha256, int size, void Function(double) progress) async =>
    throw UnsupportedError('In-place install is only available in the Windows app.');

Future<void> openExternal(String url) async {
  await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
}

String updateLogPath() => '';
