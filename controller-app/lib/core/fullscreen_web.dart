import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/foundation.dart';

JSObject get _document => globalContext['document'] as JSObject;

bool get _active => _document['fullscreenElement'] != null;

/// Browser Fullscreen API on the whole page. Must run from a click (a user gesture), which it
/// does: it is only called from the page's buttons and F11.
Future<void> setOsFullscreen(bool on) async {
  try {
    if (on && !_active) {
      final root = _document['documentElement'] as JSObject;
      await root.callMethod<JSPromise<JSAny?>>('requestFullscreen'.toJS).toDart;
    } else if (!on && _active) {
      await _document.callMethod<JSPromise<JSAny?>>('exitFullscreen'.toJS).toDart;
    }
  } catch (_) {}
}

/// The browser leaves full screen on Esc by itself; tell the page so its toolbars come back.
VoidCallback watchOsFullscreenExit(VoidCallback onExit) {
  final JSFunction listener = ((JSAny? _) {
    if (!_active) onExit();
  }).toJS;
  _document.callMethod<JSAny?>('addEventListener'.toJS, 'fullscreenchange'.toJS, listener);
  return () => _document.callMethod<JSAny?>('removeEventListener'.toJS, 'fullscreenchange'.toJS, listener);
}
