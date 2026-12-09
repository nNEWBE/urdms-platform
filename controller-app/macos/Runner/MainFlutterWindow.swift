import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    // "urdms/window": lets the remote-control page use macOS full screen.
    let channel = FlutterMethodChannel(
      name: "urdms/window", binaryMessenger: flutterViewController.engine.binaryMessenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "setFullScreen", let on = call.arguments as? Bool, let window = self else {
        result(FlutterMethodNotImplemented)
        return
      }
      if window.styleMask.contains(.fullScreen) != on { window.toggleFullScreen(nil) }
      result(nil)
    }

    super.awakeFromNib()
  }
}
