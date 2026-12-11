import 'dart:typed_data';

/// A file the user picked, readable in pieces so a 2 GB file never has to sit in memory (except on the web).
abstract class SrcFile {
  String get name;
  int get size;

  /// Real file path when there is one (not on the web); needed for the system share sheet.
  String? get path;
  Future<Uint8List> read(int start, int len);

  /// A fast whole-file SHA-256 when the platform has one (browser crypto, or a background isolate), else null.
  Future<String?> quickSha256();
  Future<void> close();
}

/// Where a received file is written. Chunks may arrive in any order and any number of times.
abstract class DstFile {
  String get name;
  Future<void> write(int offset, Uint8List data);

  /// SHA-256 (hex) of everything written so far, read back in order.
  Future<String> sha256Hex();

  /// Moves the finished file to its final place (Downloads) and returns a description of where it went.
  Future<String?> finish();
  Future<void> abort();
}

String humanSize(num b) {
  if (b < 1024) return '${b.toInt()} B';
  const u = ['KB', 'MB', 'GB', 'TB'];
  double v = b / 1024;
  var i = 0;
  while (v >= 1024 && i < u.length - 1) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(v >= 100 ? 0 : 1)} ${u[i]}';
}

String humanDuration(Duration d) {
  if (d.inSeconds < 60) return '${d.inSeconds}s';
  if (d.inMinutes < 60) return '${d.inMinutes}m ${d.inSeconds % 60}s';
  return '${d.inHours}h ${d.inMinutes % 60}m';
}

const riskyExtensions = {
  'exe', 'msi', 'bat', 'cmd', 'scr', 'com', 'pif', 'js', 'jse', 'vbs', 'vbe', 'wsf', 'ps1', 'jar', 'apk', 'dll', 'lnk', 'hta', 'reg', 'sh', 'dmg',
};

bool isRisky(String name) {
  final i = name.lastIndexOf('.');
  return i >= 0 && riskyExtensions.contains(name.substring(i + 1).toLowerCase());
}

String cleanName(String n) {
  var s = n.replaceAll('\\', '/');
  s = s.substring(s.lastIndexOf('/') + 1).replaceAll(RegExp(r'[\x00-\x1f<>:"|?*]'), '_').trim();
  if (s.isEmpty || s == '.' || s == '..') s = 'file';
  return s.length > 150 ? s.substring(s.length - 150) : s;
}
