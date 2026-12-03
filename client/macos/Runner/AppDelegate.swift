import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
    var launched = false;
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
      dummy_method_to_enforce_bundling()
    // https://github.com/leanflutter/window_manager/issues/214
    return false
  }
    
    override func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        if (launched) {
            handle_applicationShouldOpenUntitledFile();
        }
        return true
    }
    
    override func applicationDidFinishLaunching(_ aNotification: Notification) {
        launched = true;
        NSApplication.shared.activate(ignoringOtherApps: true);
        showForkVersionInAbout()
    }

    // The standard About panel reads CFBundleShortVersionString, where Flutter puts
    // Apple's numbers-only form of the version, "1.0.16.1". The menu's About item shows
    // the fork's own, "1.0.16-paq.1", as the app's footer does (decision 0035).
    private func showForkVersionInAbout() {
        let about = #selector(NSApplication.orderFrontStandardAboutPanel(_:))
        for item in NSApp.mainMenu?.items ?? [] {
            for entry in item.submenu?.items ?? [] where entry.action == about {
                entry.target = self
                entry.action = #selector(showAbout(_:))
            }
        }
    }

    @objc private func showAbout(_ sender: Any?) {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        NSApp.orderFrontStandardAboutPanel(options: [.applicationVersion: Self.displayVersion(version)])
    }

    /// "1.0.16.1" is shown as "1.0.16-paq.1"; any other version as it is.
    static func displayVersion(_ version: String) -> String {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4,
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { ("0"..."9").contains($0) } })
        else { return version }
        return "\(parts[0]).\(parts[1]).\(parts[2])-paq.\(parts[3])"
    }
}
