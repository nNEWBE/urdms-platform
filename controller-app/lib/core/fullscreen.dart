/// OS-level full screen for the remote-control page. The page also hides its own toolbars, so
/// on a platform without OS support (Linux) "full screen" still fills the whole window.
library;

export 'fullscreen_io.dart' if (dart.library.js_interop) 'fullscreen_web.dart';
