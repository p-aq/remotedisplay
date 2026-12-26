import AppKit
import SwiftUI

/// Main window: ALL the configuration and status, Settings-app style
/// (grouped Form). What's ready, what's missing, and how to connect.
struct MainWindowView: View {
    @Environment(ServerController.self) private var c
    @State private var showPasswordSheet = false
    @State private var currentPassword = ""
    @State private var newPassword = ""
    @State private var showNewPassword = false
    @State private var forgotPassword = false
    @State private var passwordMsg = ""
    @State private var passwordOK = false
    @State private var saving = false
    @State private var copied: String?
    @State private var confirmRemove = false
    @State private var showTwoFactorSheet = false
    @State private var twoFactorReplacing = false
    @State private var confirmTwoFactorOff = false
    @State private var twoFactorWorking = false
    @State private var twoFactorMsg = ""

    var body: some View {
        Form {
            statusSection
            setupSection
            if c.serviceRunning { connectSection }
            sessionsSection
            recentSection
            accessSection
            twoFactorSection
            powersSection
            sessionEndSection
            settingsSection
            aboutSection
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 700)
        .sheet(isPresented: $showPasswordSheet) { passwordSheet }
        .sheet(isPresented: $showTwoFactorSheet) {
            TwoFactorSheet(isPresented: $showTwoFactorSheet, replacing: twoFactorReplacing)
        }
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
            if !c.serviceRunning, c.screenOK || c.accessibilityOK {
                grantsNote
            }
        }
    }

    /// Where the service switch is: off stops the engine, but macOS keeps its permissions, and
    /// another program running as this user could start the engine again with them (decision
    /// 0044). Taking them back is the owner's choice, in System Settings.
    private var grantsNote: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Turning the service off doesn't take back Screen Recording or Accessibility. While the engine keeps them, another program running as you could start it again. To take them back, turn Remote Display MC Server off in both lists; turn them on again before the next session.",
                  systemImage: "info.circle")
            HStack(spacing: 8) {
                Button("Screen Recording…") { Permissions.openScreenRecordingSettings() }
                Button("Accessibility…") { Permissions.openAccessibilitySettings() }
            }
            .controlSize(.small)
        }
        .font(.system(size: 12.5)).foregroundStyle(.secondary)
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
                     detail: c.passwordNeedsUpgrade ? "Set · a longer one is safer: 12 characters or more"
                        : c.passwordSet ? "Set — clients use it to connect" : "Clients cannot connect without it",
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
        let other = c.otherMicrophoneFeeder.map {
            "Another program, \($0), is playing into Remote Display Microphone · apps using it hear that program"
        }
        let error = c.microphoneError
        let warning = error ?? other
        let button = Self.button(row, pastError: error, clear: { c.microphoneError = nil },
                                 // Quitting the other program clears its warning; no button goes with it.
                                 hidden: c.microphoneState == .installed && error == nil && other != nil)
        return optionalRow(title: "Microphone", detail: warning ?? row.detail,
                           ok: c.microphoneState == .installed && c.deviceForwardOn && warning == nil,
                           failed: warning != nil, cta: button.cta, action: button.action)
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
            } else if c.tailscaleOnly {
                Text("Direct, encrypted connection only — no relay or account. Tailscale only is on: devices connect through the Tailscale address; the local network one is refused. The first time a device connects, it shows this Mac's key: check that it matches the one above.")
            } else {
                Text("Direct, encrypted connection only — no relay or account. \(c.hostSwitch("enable-lan-discovery") ? "Clients on the same network discover this Mac automatically; otherwise enter the address above." : "Clients enter the address above.") The first time a device connects, it shows this Mac's key: check that it matches the one above.")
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
            if c.liveSessions.isEmpty && c.sessions.isEmpty {
                Text(c.serviceRunning ? "No one is connected" : "Service is off")
                    .foregroundStyle(.secondary)
            } else {
                // Logged in: who, from where, what they can do, since when, and End (0045).
                ForEach(c.liveSessions) { session in
                    HStack {
                        Image(systemName: session.kind == "control" ? "laptopcomputer.and.arrow.down" : "eye")
                            .foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.controllerName(session.address) ?? "Unnamed controller")
                                .font(.system(size: 13, weight: .medium))
                            Text("\(session.address) · \(session.kindLabel) · \(session.times)")
                                .font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("End") { c.endSession(session) }.controlSize(.small)
                    }
                }
                // Connected but not logged in: they see nothing of this Mac yet.
                ForEach(c.connectionsAtThePassword, id: \.self) { peer in
                    HStack {
                        Image(systemName: "lock").foregroundStyle(.secondary)
                        Text(peer).font(.system(size: 13, design: .monospaced))
                        Spacer()
                        Text("at the password").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                }
                Button("Disconnect all", role: .destructive) { c.disconnectAll() }
            }
            if c.notificationsDenied {
                HStack {
                    Text("Notifications are off for this app: sessions show only here and as the person in the menu bar icon.")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Notification Settings…") { SessionNotifier.openSettings() }.controlSize(.small)
                }
            }
        } header: {
            HStack {
                Text("Active sessions")
                Spacer()
                if !c.liveSessions.isEmpty { Text("\(c.liveSessions.count)").foregroundStyle(.secondary) }
            }
        } footer: {
            Text("End closes one session; the controller can connect again with the password, and a TCP tunnel does so by itself at its next connection. If you don't know who it was, change the password too, or turn TCP tunnels off.")
        }
    }

    /// The sessions that ended while this app ran (decision 0045): who was in while the owner
    /// was away, after the notifications are gone.
    @ViewBuilder private var recentSection: some View {
        if !c.recentSessions.isEmpty {
            Section("Recent sessions") {
                ForEach(c.recentSessions, id: \.key) { session in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ServerController.displayName(session.name) ?? "Unnamed controller")
                            .font(.system(size: 13))
                        Text("\(session.address) · \(session.kindLabel) · \(session.times)")
                            .font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    // MARK: - Settings

    private var settingsSection: some View {
        Section("Settings") {
            Toggle("Open at Login", isOn: Binding(
                get: { c.launchAtLogin }, set: { c.setLaunchAtLogin($0) }))
            if c.serviceRunning && !c.launchAtLogin {
                Text("The service starts at every login, but this app doesn't: after a restart nothing in the menu bar shows that this Mac accepts connections, or who is connected.")
                    .font(.system(size: 11.5)).foregroundStyle(.orange)
            }
            Toggle("Check for updates", isOn: Binding(
                get: { c.updateCheckEnabled }, set: { c.updateCheckEnabled = $0 }))
            Text("At launch and every 6 hours the app asks api.github.com for this fork's latest release, sending its version; GitHub sees this Mac's internet address. Nothing is downloaded or installed.")
                .font(.system(size: 11.5)).foregroundStyle(.secondary)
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

    // MARK: - Host settings (decision 0042)

    /// A switch for one of the engine's settings, as the engine reports it. Off and greyed
    /// until the first report.
    private func hostToggle(_ title: String, _ key: String) -> some View {
        Toggle(title, isOn: Binding(get: { c.hostSwitch(key) }, set: { c.setHostSwitch(key, $0) }))
            .disabled(c.hostOptions.isEmpty)
    }

    private var accessSection: some View {
        Section {
            HStack {
                Text("Permanent password")
                Spacer()
                Text(c.passwordSet ? "••••••••" : "Not set").foregroundStyle(.secondary)
                Button(c.passwordSet ? "Change…" : "Set…") { openPasswordSheet() }.controlSize(.small)
            }
            if c.passwordNeedsUpgrade {
                Label("This password was set before the 12-character minimum, or outside this app. It still works; a longer one is safer.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5)).foregroundStyle(.orange)
            }
            Toggle("Tailscale only", isOn: Binding(get: { c.tailscaleOnly }, set: { c.setTailscaleOnly($0) }))
                .disabled(c.hostOptions.isEmpty || c.customWhitelist != nil)
            if let custom = c.customWhitelist {
                HStack {
                    Text("IP whitelist")
                    Spacer()
                    Text(custom).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            hostToggle("Let devices on this network find this Mac", "enable-lan-discovery")
            if let logins = c.loginSummary {
                HStack {
                    Text("Logins")
                    Spacer()
                    Text(logins.text).foregroundStyle(logins.ok ? Color.secondary : Color.red)
                }
            }
        } header: {
            Text("Who can connect")
        } footer: {
            Text(c.customWhitelist != nil
                 ? "Only the addresses in the IP whitelist, which was written in the configuration by hand, can connect. To change it, turn the service off, then edit the configuration."
                 : "Tailscale only: a device can connect only from Tailscale's address ranges (100.64.0.0/10 and fd7a:115c:a1e0::/48); any other address is turned away before it learns anything, and gets no reply to discovery. A session already open stays open.")
        }
    }

    // MARK: - Two-factor login (decision 0048)

    private var twoFactorSection: some View {
        Section {
            HStack {
                Text("Two-factor login")
                Spacer()
                Text(c.twoFactor == nil ? "" : c.twoFactor == "unreadable" ? "Key unreadable"
                     : c.twoFactorOn ? "On" : "Off")
                    .foregroundStyle(c.twoFactor == "unreadable" ? Color.red : Color.secondary)
                if c.twoFactorOn {
                    Button("Turn Off…") { confirmTwoFactorOff = true }.controlSize(.small)
                        .disabled(twoFactorWorking)
                    Button("Set Up Again…") { openTwoFactorSheet(replacing: true) }.controlSize(.small)
                        .disabled(twoFactorWorking)
                } else {
                    Button("Set Up…") { openTwoFactorSheet(replacing: false) }.controlSize(.small)
                        .disabled(c.twoFactor == nil || twoFactorWorking)
                }
            }
            .confirmationDialog("Turn off two-factor login?", isPresented: $confirmTwoFactorOff,
                                titleVisibility: .visible) {
                Button("Turn Off", role: .destructive) { turnOffTwoFactor() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("macOS asks for Touch ID or this Mac's login password first. Devices then connect with the password alone, and trusted devices are forgotten.")
            }
            if c.twoFactor == "unreadable" {
                Label("The key in the login Keychain is gone or couldn't be read, so no code works and no device can log in. Set it up again, or turn it off.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5)).foregroundStyle(.red)
            }
            if c.twoFactorOn {
                hostToggle("Devices can be trusted for 90 days", "enable-trusted-devices")
                let trusted = c.trustedControllers
                if !trusted.isEmpty {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Trusted devices")
                        Spacer()
                        Text(trusted.joined(separator: ", ")).foregroundStyle(.secondary)
                            .lineLimit(2).multilineTextAlignment(.trailing)
                        Button("Forget All") { forgetTrustedControllers() }.controlSize(.small)
                            .disabled(twoFactorWorking)
                    }
                }
            }
            if twoFactorWorking {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(twoFactorMsg).font(.caption).foregroundStyle(.secondary)
                }
            } else if !twoFactorMsg.isEmpty {
                Text(twoFactorMsg).font(.caption).foregroundStyle(.red)
            }
        } header: {
            Text("Two-factor login")
        } footer: {
            Text(c.twoFactorOn
                 ? "A device that connects needs the password and the 6-digit code from your authenticator app. A trusted device skips the code for 90 days, until you forget it, or until the password or the key changes; it still needs the password."
                 : "Adds a 6-digit code from an authenticator app, such as the Passwords app on your iPhone, to the password: someone who learns the password still can't connect. The key stays in this Mac's login Keychain.")
        }
    }

    private func openTwoFactorSheet(replacing: Bool) {
        twoFactorMsg = ""
        twoFactorReplacing = replacing
        showTwoFactorSheet = true
    }

    private func turnOffTwoFactor() {
        twoFactorWorking = true
        twoFactorMsg = "Confirm with Touch ID or this Mac's login password…"
        c.turnOffTwoFactor { error in
            twoFactorWorking = false
            twoFactorMsg = error ?? ""
        }
    }

    private func forgetTrustedControllers() {
        twoFactorWorking = true
        twoFactorMsg = "Forgetting…"
        c.forgetTrustedControllers { error in
            twoFactorWorking = false
            twoFactorMsg = error ?? ""
        }
    }

    private var powersSection: some View {
        Section {
            Toggle("View only: no keyboard, mouse, clipboard or sound", isOn: Binding(
                get: { c.viewOnly }, set: { c.setViewOnly($0) }))
                .disabled(c.hostOptions.isEmpty)
            hostToggle("Privacy mode: black out this Mac's screen", "enable-privacy-mode")
            Toggle("Let controllers share their camera and microphone", isOn: Binding(
                get: { c.deviceForwardOn }, set: { c.setDeviceForward($0) }))
                .disabled(!c.serviceRunning)
            hostToggle("Terminal", "enable-terminal")
            hostToggle("File transfer", "enable-file-transfer")
            hostToggle("TCP tunnels", "enable-tunnel")
            hostToggle("Restart this Mac", "enable-remote-restart")
        } header: {
            Text("What a controller can do")
        } footer: {
            Text("Remote Display MC uses the screen, keyboard and mouse, clipboard, sound, privacy mode, and camera and microphone sharing. Terminal, file transfer, tunnels and restart are off unless you turn them on; they reach this Mac with no window on its screen. Privacy mode blacks out the screen and blocks this Mac's own keyboard and mouse until the session ends. Anyone who can control the screen can still open Terminal or Finder, and anyone who sees it can record it. A change applies to sessions that start afterwards; Disconnect all applies it now.")
        }
    }

    private var sessionEndSection: some View {
        Section {
            hostToggle("Lock this Mac when the last session ends", "rd-lock-after-last-session")
            hostToggle("Keep this Mac awake during a session", "keep-awake-during-incoming-sessions")
            let current = c.hostSwitch("allow-auto-disconnect") ? c.autoDisconnectMinutes : 0
            let choices = Array(Set([0, 10, 30, 60, 120, current])).sorted()
            Picker("Disconnect an idle session", selection: Binding(
                get: { current }, set: { c.setAutoDisconnect(minutes: $0 == 0 ? nil : $0) })) {
                ForEach(choices, id: \.self) { minutes in
                    Text(minutes == 0 ? "Never" : "After \(minutes) minutes").tag(minutes)
                }
            }
            .disabled(c.hostOptions.isEmpty)
        } header: {
            Text("Sessions")
        } footer: {
            Text("Idle means no keyboard or mouse from the controller: a call with a shared camera but no typing counts as idle. The lock applies to sessions that could control this Mac; Disconnect all and turning the service off end sessions without locking it.")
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
            // LGPL 2.1 §6: among the notices shown, FFmpeg's, and where its license is (#106).
            HStack {
                Text("Libraries")
                Spacer()
                Text("FFmpeg © the FFmpeg developers, LGPL 2.1 or later, and others")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text("Their licenses")
                Spacer()
                Link("THIRD-PARTY-LICENSES.txt",
                     destination: URL(string: "https://github.com/p-aq/remotedisplay/blob/HEAD/THIRD-PARTY-LICENSES.txt")!)
                    .controlSize(.small)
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
            HStack {
                Text("Uninstall")
                Spacer()
                Button("Uninstall Remote Display MC Server…") { c.uninstall() }.controlSize(.small)
            }
        }
    }

    // MARK: - Password sheet

    private func openPasswordSheet() {
        currentPassword = ""; newPassword = ""; showNewPassword = false; forgotPassword = false
        passwordMsg = ""; passwordOK = false; saving = false; showPasswordSheet = true
    }

    /// The engine asks for the current password while one is set, unless macOS confirms the
    /// owner instead ("Forgot it?").
    private var needsCurrentPassword: Bool { c.passwordSet && !forgotPassword }

    private var canSavePassword: Bool {
        !saving && newPassword.count >= ServerController.passwordMinimum
            && (!needsCurrentPassword || !currentPassword.isEmpty)
    }

    private func savePassword() {
        guard canSavePassword else { return }
        saving = true; passwordOK = false
        passwordMsg = forgotPassword ? "Confirm with Touch ID or this Mac's login password…" : ""
        c.changePassword(current: needsCurrentPassword ? currentPassword : nil, new: newPassword,
                         forgot: forgotPassword) { ok, msg in
            saving = false; passwordOK = ok; passwordMsg = msg
            if ok { DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { showPasswordSheet = false } }
        }
    }

    /// 20 random characters in four groups of five, from lowercase letters and digits
    /// without the ones that look alike (100 bits): easy to type on a phone, no Shift.
    private static func generatedPassword() -> String {
        let alphabet = Array("abcdefghijkmnpqrstuvwxyz23456789")
        var rng = SystemRandomNumberGenerator()
        return (0..<4).map { _ in
            String((0..<5).map { _ in alphabet.randomElement(using: &rng)! })
        }.joined(separator: "-")
    }

    private var passwordSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Permanent password").font(.headline)
            Text("Devices enter this password to connect to this Mac. Use \(ServerController.passwordMinimum) characters or more; a generated one is best, and each device can save it.")
                .font(.caption).foregroundStyle(.secondary)
                .frame(width: 320, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            if needsCurrentPassword {
                HStack {
                    SecureField("Current password", text: $currentPassword)
                        .textFieldStyle(.roundedBorder).frame(width: 220)
                    Button("Forgot it?") { forgotPassword = true; currentPassword = "" }
                        .buttonStyle(.link).font(.caption)
                }
                .disabled(saving)
            } else if forgotPassword {
                Text("macOS will ask for Touch ID or this Mac's login password to confirm it's you.")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(width: 320, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Group {
                    if showNewPassword {
                        TextField("New password", text: $newPassword)
                            .font(.system(size: 13, design: .monospaced))
                    } else {
                        SecureField("New password", text: $newPassword)
                    }
                }
                .textFieldStyle(.roundedBorder).frame(width: 220)
                .onSubmit { savePassword() }
                Button("Generate") { newPassword = Self.generatedPassword(); showNewPassword = true }
                    .controlSize(.small)
                if showNewPassword && !newPassword.isEmpty {
                    Button {
                        // Marked concealed for clipboard managers, and kept off Universal Clipboard.
                        let pasteboard = NSPasteboard.general
                        pasteboard.prepareForNewContents(with: .currentHostOnly)
                        let item = NSPasteboardItem()
                        item.setString(newPassword, forType: .string)
                        item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
                        pasteboard.writeObjects([item])
                    } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.plain).help("Copy")
                }
            }
            .disabled(saving)
            if !newPassword.isEmpty && newPassword.count < ServerController.passwordMinimum {
                Text("\(newPassword.count) of at least \(ServerController.passwordMinimum) characters")
                    .font(.caption).foregroundStyle(.orange)
            }
            if saving {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(passwordMsg.isEmpty ? "Saving…" : passwordMsg).font(.caption).foregroundStyle(.secondary)
                }
            } else if !passwordMsg.isEmpty {
                Text(passwordMsg).font(.caption)
                    .foregroundStyle(passwordOK ? Color.secondary : Color.red)
                    .frame(width: 320, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { showPasswordSheet = false }.keyboardShortcut(.cancelAction)
                    .disabled(saving)
                Button("Save") { savePassword() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSavePassword)
            }
        }
        .padding(20)
    }
}
