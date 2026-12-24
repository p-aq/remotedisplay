import AppKit
import SwiftUI

/// Main window: ALL the configuration and status, Settings-app style
/// (grouped Form). What's ready, what's missing, and how to connect.
struct MainWindowView: View {
    @Environment(ServerController.self) private var c
    @State private var showPasswordSheet = false
    @State private var newPassword = ""
    @State private var passwordMsg = ""
    @State private var passwordOK = false
    @State private var saving = false
    @State private var copied: String?
    @State private var confirmRemove = false

    var body: some View {
        Form {
            statusSection
            setupSection
            if c.serviceRunning { connectSection }
            sessionsSection
            settingsSection
            aboutSection
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 700)
        .sheet(isPresented: $showPasswordSheet) { passwordSheet }
    }

    // MARK: - Status

    private var statusSection: some View {
        Section {
            HStack(spacing: 14) {
                RoundedRectangle(cornerRadius: 12)
                    .fill(LinearGradient(colors: [Color.accentColor, Color.accentColor.opacity(0.65)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 48, height: 48)
                    .overlay(Image(systemName: "display")
                        .font(.system(size: 22, weight: .semibold)).foregroundStyle(.white))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("Remote Display MC Server").font(.system(size: 17, weight: .semibold))
                        Text(c.versionLabel).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 6) {
                        Circle()
                            .fill(c.isReady ? .green : (c.serviceRunning ? .orange : .secondary))
                            .frame(width: 8, height: 8)
                        Text(c.statusLine).font(.system(size: 12.5)).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Toggle("", isOn: Binding(get: { c.serviceRunning }, set: { c.setServiceEnabled($0) }))
                    .toggleStyle(.switch).labelsHidden()
                    .help("Service Active")
                    .disabled(c.engineProblem != nil)
            }
            .padding(.vertical, 4)
            if let v = c.updateAvailable {
                HStack(spacing: 6) {
                    Label("Version \(v) is available.", systemImage: "arrow.down.circle.fill")
                    Link("Download", destination: ServerController.releasesPage)
                }
                .font(.system(size: 12.5)).foregroundStyle(.blue)
            }
            if let problem = c.engineProblem {
                Label(problem, systemImage: "exclamationmark.octagon.fill")
                    .font(.system(size: 12.5)).foregroundStyle(.red)
            } else if c.translocated {
                Label("Running from a temporary location. Move Remote Display MC Server to the Applications folder with the Finder and reopen it, or the service will not start after a restart.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12.5)).foregroundStyle(.orange)
            }
        }
    }

    // MARK: - Setup checklist

    private var setupSection: some View {
        Section {
            checkRow(ok: c.serviceRunning, title: "Service running",
                     detail: c.serviceRunning ? "Listening on port \(ServerController.port)" : "Turn the service on",
                     cta: c.serviceRunning ? nil : "Turn On") { c.setServiceEnabled(true) }
            checkRow(ok: c.screenOK, title: "Screen Recording",
                     detail: c.screenOK ? "Granted" : "Required to share this Mac's screen",
                     cta: c.screenOK ? nil : "Grant…") { c.grantScreenRecording() }
            checkRow(ok: c.accessibilityOK, title: "Accessibility",
                     detail: c.accessibilityOK ? "Granted" : "Required to control mouse and keyboard",
                     cta: c.accessibilityOK ? nil : "Grant…") { c.grantAccessibility() }
            checkRow(ok: c.passwordSet, title: "Permanent password",
                     detail: c.passwordSet ? "Set — clients use it to connect" : "Clients cannot connect without it",
                     cta: c.passwordSet ? "Change…" : "Set…") { openPasswordSheet() }
            // Optional, so not counted as to-do: what a controller's camera and microphone need here.
            cameraRow
            microphoneRow
        } header: {
            HStack {
                Text("Setup")
                Spacer()
                Text(c.missingCount == 0 ? "All set" : "\(c.missingCount) to do")
                    .foregroundStyle(c.missingCount == 0 ? .green : .orange)
            }
        } footer: {
            if !c.screenOK || !c.accessibilityOK {
                Text("Grant… asks macOS; choose “Open System Settings” in its dialog and turn on Remote Display MC Server. If no dialog appears, click Grant… again to open the Settings panel. Once it's granted, the engine restarts: anyone connected drops for a moment and reconnects.")
            }
        }
    }

    /// Remote Display Camera's state, with what to do next (spec, User experience).
    private var cameraRow: some View {
        let approval = ProcessInfo.processInfo.isOperatingSystemAtLeast(
            OperatingSystemVersion(majorVersion: 15, minorVersion: 0, patchVersion: 0))
            ? "General › Login Items & Extensions › Camera Extensions" : "Privacy & Security"
        let row: (detail: String, cta: String?, action: () -> Void) = switch c.cameraState {
        case .notBundled: ("Not available in this build", nil, {})
        case .notInApplications:
            ("Move Remote Display MC Server to the Applications folder to install it", nil, {})
        case .notInstalled: ("Lets a controller's camera appear here as Remote Display Camera",
                             "Install…", { c.installCamera() })
        case .working: ("Waiting for macOS…", nil, {})
        // In the live session the same approval also turned on OBS Virtual Camera, waiting in that list.
        case .awaitingApproval: ("An admin must turn on only Remote Display Camera in System Settings › \(approval)",
                                 "Open Settings…", { Permissions.openCameraExtensionSettings() })
        // Updated with the app: apps that were using it lost it (decision 0033, option A).
        case .installed where c.cameraUpdated:
            ("Updated · reopen apps that were using Remote Display Camera, such as FaceTime, Zoom or Photo Booth",
             "OK", { c.dismissCameraUpdated() })
        case .installed where !c.deviceForwardOn: sharingOffRow
        case .installed: ("Installed · choose Remote Display Camera in FaceTime, Zoom or any app", nil, {})
        case .removing: ("Removed · finishes when this Mac restarts", nil, {})
        }
        let other = c.otherCameraFeeder.map {
            "Another program, \($0), is feeding Remote Display Camera · quit it to free the camera"
        }
        let warning = c.cameraError ?? other
        let button = Self.button(row, pastError: c.cameraError, clear: { c.cameraError = nil },
                                 // Quitting the other program clears its warning; no button goes with it.
                                 hidden: c.cameraState == .installed && c.cameraError == nil && other != nil)
        return optionalRow(title: "Camera", detail: warning ?? row.detail,
                           ok: c.cameraState == .installed && c.deviceForwardOn && warning == nil,
                           failed: warning != nil, cta: button.cta, action: button.action)
    }

    /// Remote Display Microphone's state, with what to do next (spec, User experience).
    private var microphoneRow: some View {
        let row: (detail: String, cta: String?, action: () -> Void) = switch c.microphoneState {
        case .notBundled: ("Not available in this build", nil, {})
        case .notInstalled: ("Lets a controller's microphone appear here as Remote Display Microphone",
                             "Install…", { c.installMicrophone() })
        case .outdated: ("Another version is installed", "Update…", { c.installMicrophone() })
        case .working: ("Waiting for an admin…", nil, {})
        case .installed where !c.deviceForwardOn: sharingOffRow
        case .installed: ("Installed · choose Remote Display Microphone in FaceTime, Zoom or any app", nil, {})
        }
        let error = c.microphoneError
        let button = Self.button(row, pastError: error, clear: { c.microphoneError = nil }, hidden: false)
        return optionalRow(title: "Microphone", detail: error ?? row.detail,
                           ok: c.microphoneState == .installed && c.deviceForwardOn && error == nil,
                           failed: error != nil, cta: button.cta, action: button.action)
    }

    /// A row's button while it shows why a past request failed: the row's own button (OK,
    /// Turn On, Install…), which also clears the message, or OK to clear it when the row has
    /// none. The message would otherwise stay until the state changes, for the microphone
    /// until the next Install or Remove.
    private static func button(_ row: (detail: String, cta: String?, action: () -> Void),
                               pastError: String?, clear: @escaping () -> Void,
                               hidden: Bool) -> (cta: String?, action: () -> Void) {
        if hidden { return (nil, {}) }
        guard pastError != nil else { return (row.cta, row.action) }
        guard let cta = row.cta else { return ("OK", clear) }
        return (cta, { clear(); row.action() })
    }

    /// An installed camera or microphone gets nothing from controllers while the owner's
    /// switch is off (decision 0009), so the row says so and turns it on as Settings' switch
    /// does, which needs the service running.
    private var sharingOffRow: (detail: String, cta: String?, action: () -> Void) {
        ("Installed · turn on sharing to use it", c.serviceRunning ? "Turn On" : nil, { c.setDeviceForward(true) })
    }

    private func optionalRow(title: String, detail: String, ok: Bool = false, failed: Bool = false,
                             cta: String? = nil, action: @escaping () -> Void = {}) -> some View {
        HStack(spacing: 12) {
            Image(systemName: ok ? "checkmark.circle.fill" : "minus.circle")
                .font(.system(size: 18))
                .foregroundStyle(ok ? Color.green : Color.secondary.opacity(0.5))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 11.5)).foregroundStyle(failed ? .red : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if let cta {
                Button(cta, action: action).buttonStyle(.bordered).controlSize(.small)
            }
        }
        .padding(.vertical, 2)
    }

    private func checkRow(ok: Bool, title: String, detail: String,
                          cta: String?, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 18))
                .foregroundStyle(ok ? Color.green : Color.secondary.opacity(0.5))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            Spacer()
            if let cta {
                if ok {
                    Button(cta, action: action).buttonStyle(.bordered).controlSize(.small)
                } else {
                    Button(cta, action: action).buttonStyle(.borderedProminent).controlSize(.small)
                }
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Connect

    private var connectSection: some View {
        Section {
            if c.localNetworkOK == false { localNetworkRow }
            if let ip = c.lanIP { addrRow("Local network", "\(ip):\(ServerController.port)") }
            if let ts = c.tailscaleIP { addrRow("Tailscale", "\(ts):\(ServerController.port)") }
            if c.lanIP == nil && c.tailscaleIP == nil {
                Text("No network address detected").foregroundStyle(.secondary)
            }
            if !c.hostKeyFingerprint.isEmpty { addrRow("This Mac's key", c.hostKeyFingerprint) }
        } header: {
            Text("Connect from another device")
        } footer: {
            if c.localNetworkOK == false {
                Text("Allow… opens System Settings → Privacy & Security → Local Network; turn Remote Display MC Server on. Until then, connect by typing the address above.")
            } else {
                Text("Direct, encrypted connection only — no relay or account. Clients on the same network discover this Mac automatically; otherwise enter the address above. The first time a device connects, it shows this Mac's key: check that it matches the one above.")
            }
        }
    }

    /// Shown only when macOS' Local Network privacy control is blocking discovery. Not a
    /// blocking requirement: connecting by address still works, so it stays out of the
    /// Setup checklist and lives here, where discovery is explained.
    private var localNetworkRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 16))
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Local network access is off").font(.system(size: 13, weight: .medium))
                Text("Clients can't discover this Mac automatically. Connecting by the address below still works.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Allow…") { c.grantLocalNetwork() }
                .buttonStyle(.borderedProminent).controlSize(.small)
        }
        .padding(.vertical, 2)
    }

    private func addrRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).font(.system(size: 13, design: .monospaced)).textSelection(.enabled)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(value, forType: .string)
                copied = value
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { if copied == value { copied = nil } }
            } label: {
                Image(systemName: copied == value ? "checkmark" : "doc.on.doc")
                    .foregroundStyle(copied == value ? .green : .secondary)
            }.buttonStyle(.plain).help("Copy")
        }
    }

    // MARK: - Sessions

    private var sessionsSection: some View {
        Section {
            if c.sessions.isEmpty {
                Text(c.serviceRunning ? "No one is connected" : "Service is off")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(c.sessions, id: \.self) { peer in
                    HStack {
                        Image(systemName: "laptopcomputer.and.arrow.down").foregroundStyle(.green)
                        // A peer the engine hasn't named (still at the password, or an older
                        // engine) shows its address alone.
                        if let name = c.controllerName(peer) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(name).font(.system(size: 13, weight: .medium))
                                Text(peer).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.secondary)
                            }
                        } else {
                            Text(peer).font(.system(size: 13, design: .monospaced))
                        }
                        Spacer()
                        Text("connected").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                }
                Button("Disconnect all", role: .destructive) { c.disconnectAll() }
            }
        } header: {
            HStack {
                Text("Active sessions")
                Spacer()
                if !c.sessions.isEmpty { Text("\(c.sessions.count)").foregroundStyle(.secondary) }
            }
        }
    }

    // MARK: - Settings

    private var settingsSection: some View {
        Section("Settings") {
            Toggle("Open at Login", isOn: Binding(
                get: { c.launchAtLogin }, set: { c.setLaunchAtLogin($0) }))
            HStack {
                Text("Permanent password")
                Spacer()
                Text(c.passwordSet ? "••••••••" : "Not set").foregroundStyle(.secondary)
                Button(c.passwordSet ? "Change…" : "Set…") { openPasswordSheet() }.controlSize(.small)
            }
            HStack {
                Text("Access mode")
                Spacer()
                Text("Password only · direct IP · LAN discovery").foregroundStyle(.secondary)
            }
            Toggle("Let controllers share their camera and microphone", isOn: Binding(
                get: { c.deviceForwardOn }, set: { c.setDeviceForward($0) }))
                .disabled(!c.serviceRunning)
            let camera = [.installed, .awaitingApproval].contains(c.cameraState)
            let microphone = [.installed, .outdated].contains(c.microphoneState)
            if camera || microphone {
                let devices = camera && microphone ? "Remote Display Camera and Microphone"
                    : camera ? "Remote Display Camera" : "Remote Display Microphone"
                HStack {
                    Text(devices)
                    Spacer()
                    Button("Remove Camera and Microphone") { confirmRemove = true }.controlSize(.small)
                }
                .confirmationDialog("Remove \(devices)?", isPresented: $confirmRemove, titleVisibility: .visible) {
                    Button("Remove", role: .destructive) { c.removeCameraAndMicrophone() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    // A camera still waiting for approval isn't in any app yet, and macOS may
                    // remove it at once; an approved one may finish only at the next restart.
                    let inUse = c.cameraState == .installed
                    Text(camera && microphone
                         ? (inUse ? "Apps that use them, such as FaceTime or Zoom, lose them. The camera may finish uninstalling only when this Mac restarts."
                                  : "Apps that use the microphone, such as FaceTime or Zoom, lose it.")
                         : camera ? (inUse ? "Apps that use it, such as FaceTime or Zoom, lose it. It may finish uninstalling only when this Mac restarts."
                                           : "It's still waiting for approval, so no app uses it yet.")
                         : "Apps that use it, such as FaceTime or Zoom, lose it.")
                }
            }
            if let err = c.lastError {
                Text(err).font(.caption).foregroundStyle(.red)
            }
        }
    }

    // MARK: - About

    private var aboutSection: some View {
        Section("About") {
            HStack { Text("Version"); Spacer(); Text("Remote Display MC Server \(c.versionLabel)").foregroundStyle(.secondary) }
            HStack { Text("Engine"); Spacer(); Text("RustDesk \(c.engineVersion)").foregroundStyle(.secondary) }
            HStack {
                Text("License")
                Spacer()
                Text("AGPL-3.0 · built on RustDesk").foregroundStyle(.secondary)
            }
            // AGPL-3.0 §5(a): a modified version says so, with a date (decision 0036).
            HStack {
                Text("Modified")
                Spacer()
                Text("An independent fork of Remote Display (p-aq), since October 2026").foregroundStyle(.secondary)
            }
            // This version's source, not the original's (AGPL-3.0 §6 for the host's own user;
            // controller users get it from the controller's About, #92).
            HStack {
                Text("Source code")
                Spacer()
                Link("github.com/p-aq/remotedisplay",
                     destination: URL(string: "https://github.com/p-aq/remotedisplay")!)
                    .controlSize(.small)
            }
            // Questions and bugs go to this fork, not to the original project (#90).
            HStack {
                Text("Issues")
                Spacer()
                Link("github.com/p-aq/remotedisplay/issues",
                     destination: URL(string: "https://github.com/p-aq/remotedisplay/issues")!)
                    .controlSize(.small)
            }
            HStack {
                Text("Original project")
                Spacer()
                Link("Remote Display", destination: URL(string: "https://remotedisplay.app")!)
                    .controlSize(.small)
            }
            HStack {
                Text("Logs")
                Spacer()
                Button("Open Folder") { c.openLogs() }.controlSize(.small)
            }
            HStack {
                Text("Configuration")
                Spacer()
                Button("Reveal in Finder") { c.revealConfig() }.controlSize(.small)
            }
        }
    }

    // MARK: - Password sheet

    private func openPasswordSheet() {
        newPassword = ""; passwordMsg = ""; passwordOK = false; saving = false; showPasswordSheet = true
    }

    private func savePassword() {
        guard !saving, newPassword.count >= 6 else { return }
        saving = true; passwordOK = false; passwordMsg = ""
        c.changePassword(newPassword) { ok, msg in
            saving = false; passwordOK = ok; passwordMsg = msg
            if ok { DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { showPasswordSheet = false } }
        }
    }

    private var passwordSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Permanent password").font(.headline)
            Text("Clients enter this password to connect to this Mac.")
                .font(.caption).foregroundStyle(.secondary)
            SecureField("New password", text: $newPassword)
                .textFieldStyle(.roundedBorder).frame(width: 280)
                .disabled(saving)
                .onSubmit { savePassword() }
            if saving {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Saving…").font(.caption).foregroundStyle(.secondary)
                }
            } else if !passwordMsg.isEmpty {
                Text(passwordMsg).font(.caption)
                    .foregroundStyle(passwordOK ? Color.secondary : Color.red)
                    .frame(width: 280, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { showPasswordSheet = false }.keyboardShortcut(.cancelAction)
                Button("Save") { savePassword() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(newPassword.count < 6 || saving)
            }
        }
        .padding(20)
    }
}
