// The harness app's window: the home's engine, then, once the app is on screen, a
// second window with its own engine, as desktop_multi_window opens a session
// window. With RD_SYNC=1 the second engine goes through the client's syncAppState,
// which run.sh pastes in below from client/macos/Runner/MainFlutterWindow.swift.
import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  var second: NSWindow?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)
    super.awakeFromNib()
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
      let project = FlutterDartProject()
      project.dartEntrypointArguments = ["second"]
      let controller = FlutterViewController(project: project)
      let window = NSWindow(
        contentRect: NSRect(x: 200, y: 200, width: 320, height: 200),
        styleMask: [.titled, .closable], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentViewController = controller
      if ProcessInfo.processInfo.environment["RD_SYNC"] == "1" {
        Client.syncAppState(controller.engine)
      }
      window.makeKeyAndOrderFront(nil)
      self.second = window
    }
  }
}

enum Client {
// SYNC_APP_STATE
}
