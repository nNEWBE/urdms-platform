// Platform file access for sharing: picking, writing to Downloads, share sheet. Web has its own build.
export 'file_io_web.dart' if (dart.library.io) 'file_io_io.dart';
export 'file_types.dart';
