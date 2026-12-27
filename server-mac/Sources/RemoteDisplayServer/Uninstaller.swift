import AppKit
import ServiceManagement

/// The app's Uninstall (decision 0045): the parts only the app can do (the camera extension, the
/// microphone driver with macOS's administrator prompt, the login item, its own settings), and
/// the bundled tools/mac/uninstall.sh for the rest, then what is left for the owner.
extension ServerController {
    static var uninstallScript: String { Bundle.main.bundlePath + "/Contents/Resources/uninstall.sh" }

    /// What the script would remove and leave, one line each ("would remove: …").
    private func uninstallPlan() -> ServerController.ProcessResult {
        Self.runProcess("/bin/bash", [Self.uninstallScript, "--server", "--from-app", "--dry-run",
                                      "--app", Bundle.main.bundlePath], timeout: 20, mergeStderr: true)
    }

    func uninstall() {
        guard FileManager.default.fileExists(atPath: Self.uninstallScript) else {
            lastError = "This build has no uninstall script (Contents/Resources/uninstall.sh)."
            return
        }
        let plan = uninstallPlan()
        let lines = plan.output.split(separator: "\n").map(String.init)
        let removes = lines.filter { $0.hasPrefix("would ") }.map { "• " + $0.dropFirst("would ".count) }
        let camera = [.installed, .awaitingApproval].contains(cameraState)
        let microphone = [.installed, .outdated].contains(microphoneState)
        NSApp.activate(ignoringOtherApps: true)
        let ask = NSAlert()
        ask.alertStyle = .warning
        ask.messageText = "Uninstall Remote Display MC Server?"
        var text = "This stops the service, so no one can connect, and removes this app's files and settings:\n\n"
            + removes.joined(separator: "\n")
        if camera || microphone {
            text += "\n\nFirst, Remote Display Camera and Microphone are removed"
                + (microphone ? "; macOS asks for an administrator's password for the microphone." : ".")
        }
        if plan.status != 0 { text += "\n\n" + plan.output }
        ask.informativeText = text
        ask.addButton(withTitle: "Uninstall").hasDestructiveAction = true
        ask.addButton(withTitle: "Cancel")
        guard ask.runModal() == .alertFirstButtonReturn else { return }
        trace("uninstall: confirmed")
        if camera || microphone {
            removeCameraAndMicrophone()
            waitForDevices(deadline: Date().addingTimeInterval(600))
        } else {
            finishUninstall()
        }
    }

    /// The microphone's removal waits for the administrator prompt; the camera's for macOS.
    private func waitForDevices(deadline: Date) {
        let busy = microphoneState == .working || cameraState == .working
        if busy && Date() < deadline {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.waitForDevices(deadline: deadline)
            }
            return
        }
        finishUninstall()
    }

    private func finishUninstall() {
        setServiceEnabled(false)
        if SMAppService.mainApp.status == .enabled { try? SMAppService.mainApp.unregister() }
        let r = Self.runProcess("/bin/bash", [Self.uninstallScript, "--server", "--from-app",
                                              "--app", Bundle.main.bundlePath],
                                timeout: 60, mergeStderr: true)
        trace("uninstall: script exit \(r.status.map(String.init) ?? "-")")
        // From here on the app writes nothing back: no trace, no defaults, no engine restart.
        uninstalled = true
        if let domain = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: domain)
        }
        let lines = r.output.split(separator: "\n").map(String.init)
        // The app itself is the checkbox below.
        var left = lines.filter { $0.hasPrefix("left for you: ") && !$0.hasPrefix("left for you: the app itself") }
            .map { "• " + $0.dropFirst("left for you: ".count) }
        if [.installed, .outdated].contains(microphoneState) {
            left.insert("• Remote Display Microphone is still installed: \(microphoneError ?? "its removal was cancelled")", at: 0)
        }
        let failed = lines.filter { $0.hasPrefix("NOT removed") }
        let done = NSAlert()
        done.messageText = failed.isEmpty ? "Remote Display MC Server is uninstalled"
            : "Remote Display MC Server is uninstalled, except for some files"
        done.informativeText = (failed.isEmpty ? "" : failed.joined(separator: "\n") + "\n\n")
            + "Left for you:\n" + left.joined(separator: "\n")
            + "\n\nRemove Remote Display MC Server from Screen Recording and Accessibility: those permissions outlast the app."
        done.addButton(withTitle: "Open Privacy & Security and Quit")
        done.addButton(withTitle: "Quit")
        done.showsSuppressionButton = true
        done.suppressionButton?.title = "Move Remote Display MC Server to the Trash"
        done.suppressionButton?.state = .on
        let answer = done.runModal()
        if answer == .alertFirstButtonReturn { Permissions.openScreenRecordingSettings() }
        if done.suppressionButton?.state == .on {
            // Finder's Trash: macOS also removes the app's camera extension then.
            NSWorkspace.shared.recycle([Bundle.main.bundleURL]) { _, error in
                if let error { NSLog("[remotedisplay] uninstall: not moved to the Trash: %@", error.localizedDescription) }
                DispatchQueue.main.async { NSApp.terminate(nil) }
            }
        } else {
            NSApp.terminate(nil)
        }
    }
}
