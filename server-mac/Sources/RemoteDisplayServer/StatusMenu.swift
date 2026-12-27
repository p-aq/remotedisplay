import AppKit
import SwiftUI

/// Menu bar icon menu: ONLY what's needed in the background. The
/// full configuration lives in the main window.
struct StatusMenu: View {
    @Environment(ServerController.self) private var c

    var body: some View {
        Text(c.statusLine)
        if c.serviceRunning, let ip = c.lanIP {
            Text("LAN  \(ip):\(String(ServerController.port))")
        }
        if c.serviceRunning, let ts = c.tailscaleIP {
            Text("Tailscale  \(ts):\(String(ServerController.port))")
        }
        if c.serviceRunning, let line = c.sessionsLine {
            Text(line)
        }
        if let sender = c.cameraSender {
            Label("Camera from \(sender)", systemImage: "video.fill")
        }
        if c.cameraUpdated && c.cameraState == .installed {
            // Opens Setup, where the Camera row says the same and OK dismisses it.
            Button("Remote Display Camera was updated: reopen apps that use it…") {
                AppDelegate.shared?.showMainWindow()
            }
        }
        if let other = c.otherCameraFeeder {
            Label("Another program, \(other), is feeding Remote Display Camera · quit it to free the camera",
                  systemImage: "exclamationmark.triangle.fill")
        }
        if let sender = c.microphoneSender {
            Label("Microphone from \(sender)", systemImage: "mic.fill")
        }
        if let other = c.otherMicrophoneFeeder {
            Label("Another program, \(other), is playing into Remote Display Microphone",
                  systemImage: "exclamationmark.triangle.fill")
        }
        Divider()
        Button("Open Remote Display MC Server…") { AppDelegate.shared?.showMainWindow() }
            .keyboardShortcut("o")
        Divider()
        Toggle("Service Active", isOn: Binding(
            get: { c.serviceRunning }, set: { c.setServiceEnabled($0) }))
        Toggle("Open at Login", isOn: Binding(
            get: { c.launchAtLogin }, set: { c.setLaunchAtLogin($0) }))
        Divider()
        Button("Uninstall Remote Display MC Server…") { AppDelegate.shared?.controller.uninstall() }
        Button("Quit Remote Display MC Server") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
        Divider()
        Text("Remote Display MC Server \(c.versionLabel)")
    }
}
