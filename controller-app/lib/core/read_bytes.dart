// Reads a recording produced by the `record` package:
// a blob: URL on the web, a file path on every other platform.
export 'read_bytes_web.dart' if (dart.library.io) 'read_bytes_io.dart';
