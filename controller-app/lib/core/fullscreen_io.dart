import 'dart:io';

import 'package:flutter/services.dart';

/// Implemented by the app's own runner (windows/runner/flutter_window.cpp,
/// macos/Runner/MainFlutterWindow.swift) - no plugin needed.
const _window = MethodChannel('urdms/window');

/// Covers the whole screen (true) or restores the normal window and system bars (false).
/// Failures are ignored: the page's in-app full screen works regardless.
Future<void> setOsFullscreen(bool on) async {
  try {
    if (Platform.isAndroid || Platform.isIOS) {
      // Sticky immersive: system bars stay hidden; a swipe from the edge shows them briefly.
      await SystemChrome.setEnabledSystemUIMode(
        on ? SystemUiMode.immersiveSticky : SystemUiMode.manual,
        overlays: on ? null : SystemUiOverlay.values,
      );
    } else if (Platform.isWindows || Platform.isMacOS) {
      await _window.invokeMethod('setFullScreen', on);
    }
  } catch (_) {}
}

/// Calls [onExit] when the system leaves full screen by itself. Only browsers do that (Esc);
/// on native platforms full screen ends only through the page. Returns a function that stops
/// watching.
VoidCallback watchOsFullscreenExit(VoidCallback onExit) => () {};
