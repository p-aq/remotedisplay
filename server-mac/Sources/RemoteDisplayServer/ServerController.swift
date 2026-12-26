import AppKit
import Foundation
import Observation
import ServiceManagement

/// Controls the Remote Display engine (`rdmcd`), running it as an INDEPENDENT
/// PROCESS via LaunchAgent — NOT as a child of this app.
///
/// Why LaunchAgent and not a child process: when the engine runs as a child of the
/// app, macOS does NOT let it inject events (CGEventPost) even if AXIsProcessTrusted
/// says true (the child's "responsible process" breaks TCC attribution for
/// injection). As an independent process, the engine is its own TCC subject with the
/// `io.github.p-aq.rdmc.server` identity (the same as the app, signed with a stable cert)
/// → a single permission that ALSO actually works for control.
@Observable
final class ServerController {
    static let agentLabel = "io.github.p-aq.rdmc.server"
    static let port: UInt16 = 21118

    var serviceRunning = false
    var launchAtLogin = false
    var screenOK = false
    var accessibilityOK = false
    var lanIP: String?
    var tailscaleIP: String?
    /// Local-network privacy access (macOS 15+): true = works, false = blocked or pending,
    /// nil = not checked yet. Only affects automatic discovery, not connections by address.
    var localNetworkOK: Bool?
    var lastError: String?
    /// Peers currently connected ("ip:port" remote), via the engine's lsof.
    var sessions: [String] = []
    /// The controller's name for each peer that has logged in, from
    /// rdmc-sessions.json, which the engine rewrites every 2 s (decision 0009).
    /// Empty when the service is off. `sessions` stays the list: this only names its peers.
    var sessionNames: [String: String] = [:]
    /// Each logged-in session, from the same file: who, from where, what kind and since when,
    /// with the id `rdmcd --close-session` ends it by (decision 0045). Empty when the service is
    /// off.
    var liveSessions: [LiveSession] = []
    /// The sessions that ended while this app ran, newest first, at most 20: the engine lists
    /// its last ones, and the app keeps them when the engine stops (decision 0045).
    var recentSessions: [LiveSession] = []
    /// A notification for each new logged-in session (decision 0045); the window and the menu
    /// bar icon show the sessions whether or not the owner allows notifications.
    @ObservationIgnored let notifier = SessionNotifier()
    /// What started and ended from one read of the engine's file to the next (decision 0045).
    @ObservationIgnored private var tracker = SessionTracker()
    /// The owner turned notifications off for this app (System Settings), or said no.
    var notificationsDenied = false
    /// Whether a permanent password is set, from the engine's report (`rd-password-set`): the
    /// engine keeps the password in the login Keychain, not in a file this app reads
    /// (decision 0044).
    var passwordSet = false
    /// The stored password wasn't set through the engine's own check with the 12-character
    /// minimum (decision 0042): set before 1.0.16-paq.2, or by another route. It keeps working;
    /// the window suggests a longer one.
    var passwordNeedsUpgrade = false
    static let passwordMinimum = 12
    /// How long a change may wait for macOS's owner check (Touch ID or the login password),
    /// which the engine shows for a change that weakens this Mac (decision 0044): its own
    /// two minutes, and a little more.
    static let ownerCheckTimeout: TimeInterval = 140
    /// The engine's settings in effect, from `rdmcd --host-options` (decision 0042): the
    /// switches and powers as "Y" or "N", the IP whitelist, the access mode and the held
    /// security keys. Empty until first read.
    var hostOptions: [String: String] = [:]
    /// What the owner just chose, shown until the engine's report agrees, like
    /// `pendingDeviceForward`.
    private var pendingHostOptions: [String: (value: String, until: Date)] = [:]
    @ObservationIgnored private var hostOptionsReadAt: Date?
    @ObservationIgnored private var hostOptionsConfigDate: Date?
    @ObservationIgnored private var hostOptionsReading = false
    /// What the "Tailscale only" switch writes into the IP whitelist.
    static let tailscaleOnly = "100.64.0.0/10,fd7a:115c:a1e0::/48"
    /// One setting change at a time: each `rdmcd --set-…` reads the engine's whole option
    /// set and writes it back, so two at once could undo each other.
    @ObservationIgnored private let settingsQueue = DispatchQueue(label: "io.github.p-aq.rdmc.server.settings")
    @ObservationIgnored private let microphoneQueue = DispatchQueue(label: "io.github.p-aq.rdmc.server.microphone-feeder")
    @ObservationIgnored private var microphoneProbing = false
    @ObservationIgnored private var settingQueues: [String: DispatchQueue] = [:]

    /// The queue for one server app setting (on the main thread).
    private func settingQueue(_ key: String) -> DispatchQueue {
        if let queue = settingQueues[key] { return queue }
        let queue = DispatchQueue(label: "io.github.p-aq.rdmc.server.setting.\(key)")
        settingQueues[key] = queue
        return queue
    }
    /// The owner's switch for camera and microphone forwarding, as the engine reports it
    /// in rdmc-perms.json (decision 0009). Off by default.
    var deviceForwardOn = false
    /// What the owner just chose, shown until the engine's file (rewritten every 2 s)
    /// agrees, so the toggle doesn't flick back. After `until` the engine's value wins.
    private var pendingDeviceForward: (value: Bool, until: Date)?
    /// The controller sending its camera, from rdmc-forwarding.json, which the
    /// engine rewrites every 2 s (decision 0009). Nil when no one is, or the service is off.
    var cameraSender: String?
    /// The same for the microphone.
    var microphoneSender: String?
    /// Remote Display Camera, the camera extension: bundled only in builds signed with its
    /// provisioning profiles (decision 0019). Setup's Camera row shows its state.
    var cameraState: CameraExtension.State = CameraExtension.bundled ? .notInstalled : .notBundled
    /// Why the last install or removal failed, until the next one.
    var cameraError: String?
    /// The app replaced the camera extension with its own version (an app update): apps that
    /// were using Remote Display Camera have to be reopened to see it again, so Setup's Camera
    /// row and the menu say so until the owner dismisses it. Kept across launches.
    var cameraUpdated = UserDefaults.standard.bool(forKey: ServerController.cameraUpdatedKey)
    static let cameraUpdatedKey = "cameraExtensionUpdated"
    /// The program feeding Remote Display Camera when it isn't the engine: where the kernel
    /// can't tell the extension who feeds it, it lets any program, one at a time (decisions
    /// 0033 and 0047). Nil otherwise.
    var otherCameraFeeder: String?
    /// A program other than the engine playing into Remote Display Microphone: its driver
    /// lets any program (decision 0047). Nil otherwise.
    var otherMicrophoneFeeder: String?
    /// When Remote Display Camera last became installed in this launch. The app leaves
    /// CoreMediaIO alone until it has been for a few seconds, so its first lookup sees the
    /// device: a process already using CoreMediaIO may never get one that appears later
    /// (camera session, 2026-11-21).
    @ObservationIgnored private var cameraInstalledAt: Date?
    @ObservationIgnored private let cameraExtension = CameraExtension()
    /// Remote Display Microphone, the virtual mic's driver, which every build bundles
    /// (decision 0027). Setup's Microphone row shows its state.
    var microphoneState: MicrophoneDriver.State = .notInstalled
    /// Why the last install or removal failed, until the next one.
    var microphoneError: String?
    @ObservationIgnored private let microphoneDriver = MicrophoneDriver()
    var engineVersion = "—"
    /// This Mac's host key, as the controller shows it at a first connection for the owner
    /// to compare (decision 0041); empty until the service has made the key.
    var hostKeyFingerprint = ""
    private var hostKeyCheckedAt: Date?
    /// Newer release published on GitHub (e.g. "1.0.3"), or nil. Checked at launch and
    /// every 6 hours; the update itself stays manual (the link opens the releases page).
    /// This fork's releases: the original project's don't have the camera and microphone.
    var updateAvailable: String?
    /// The owner's switch for the update check (decision 0045): on unless turned off in the
    /// window. Off, the app asks GitHub nothing.
    var updateCheckEnabled = UserDefaults.standard.object(forKey: ServerController.updateCheckKey) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(updateCheckEnabled, forKey: Self.updateCheckKey)
            if updateCheckEnabled { checkForUpdate() } else { updateAvailable = nil }
        }
    }
    static let updateCheckKey = "updateCheckEnabled"
    static let releasesPage = URL(string: "https://github.com/p-aq/remotedisplay/releases/latest")!
    private static let releasesAPI = URL(string: "https://api.github.com/repos/p-aq/remotedisplay/releases/latest")!
    private var updateTimer: Timer?
    var appVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }
    var appBuild: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "" }
    /// "1.0.16-paq.1 (18)": the app's own build, shown in the window and the menu so a
    /// screenshot always tells which version is running (the engine's "1.4.9" is RustDesk's
    /// number).
    var versionLabel: String {
        let version = Self.displayVersion(appVersion)
        return appBuild.isEmpty ? version : "\(version) (\(appBuild))"
    }

    /// The fork's version as people see it, "1.0.16-paq.1" (decision 0035). Info.plist holds
    /// Apple's numbers-only form, "1.0.16.1".
    static func displayVersion(_ version: String) -> String {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4,
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { ("0"..."9").contains($0) } })
        else { return version }
        return "\(parts[0]).\(parts[1]).\(parts[2])-paq.\(parts[3])"
    }
    /// Reason the engine CANNOT run on this Mac (architecture,
    /// file permissions, missing binary). While not nil, nothing works.
    var engineProblem: String?
    /// The app is running from App Translocation (copied without the Finder / opened
    /// straight from the DMG): the bundle path is temporary and the LaunchAgent will stop starting.
    var translocated: Bool { Bundle.main.bundlePath.contains("/AppTranslocation/") }

    /// Another program that listens on the service port, by name, while the engine runs;
    /// nil when none does. The engine no longer shares its port (decision 0041): while
    /// another program holds it, the engine can't listen and tries again every few seconds.
    /// The original Remote Display Server, whose service no longer stops this one's, also
    /// listens on 21118 (decision 0036).
    var portSharedWith: String?

    /// How many more engines (`rdmcd --server`) of this user run besides the first. A program
    /// can take the engine's socket away and start one of its own next to it, with settings of
    /// its own and this app's grants (decision 0044); the app can only point it out.
    var extraEngines = 0

    var isReady: Bool {
        serviceRunning && screenOK && accessibilityOK && portSharedWith == nil && extraEngines == 0
    }
    var missingCount: Int {
        (serviceRunning ? 0 : 1) + (screenOK ? 0 : 1) + (accessibilityOK ? 0 : 1) + (passwordSet ? 0 : 1)
    }
    var statusLine: String {
        if engineProblem != nil { return "Cannot run on this Mac" }
        if !serviceRunning { return "Stopped" }
        if let other = portSharedWith {
            return "Running · \(other) holds port \(Self.port): turn its service off"
        }
        if extraEngines > 0 {
            return "Running · another copy of the engine runs as this user: restart this Mac if you didn't start it"
        }
        let perms = (screenOK ? 0 : 1) + (accessibilityOK ? 0 : 1)
        if perms > 0 { return "Running · \(perms) permission\(perms == 1 ? "" : "s") missing" }
        if !passwordSet { return "Running · no password set" }
        if let ip = lanIP { return "Ready · \(ip):\(Self.port)" }
        return "Ready"
    }

    /// The name of the controller at `peer`, on one line; nil until it logs in, or when the
    /// engine doesn't write the sessions file.
    func controllerName(_ peer: String) -> String? {
        sessionNames[peer].flatMap(Self.displayName)
    }

    /// A name the controller chose, as this app shows it: no control or format characters (a
    /// right-to-left override would reorder the menu's line, zero-width ones would show
    /// nothing), except the joiner inside emoji; whitespace becomes single spaces. nil when
    /// nothing visible is left.
    static func displayName(_ raw: String) -> String? {
        let visible = raw.unicodeScalars.filter {
            $0.properties.isWhitespace || $0 == "\u{200D}"
                || ![.control, .format].contains($0.properties.generalCategory)
        }
        let name = String(String.UnicodeScalarView(visible))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return name.unicodeScalars.contains(where: { $0 != "\u{200D}" && $0 != " " }) ? name : nil
    }

    /// The menu's line for the sessions: who is connected, plus the number of sessions when
    /// the names don't account for them all; only the number while no one is named.
    var sessionsLine: String? {
        guard !sessions.isEmpty else { return nil }
        var names: [String] = []
        for name in sessions.compactMap(controllerName) where !names.contains(name) { names.append(name) }
        guard let first = names.first else {
            return "\(sessions.count) active session\(sessions.count == 1 ? "" : "s")"
        }
        let who = switch names.count {
        case 1: "\(first) is connected"
        case 2: "\(first) and \(names[1]) are connected"
        default: "\(first) and \(names.count - 1) others are connected"
        }
        return sessions.count > names.count ? "\(who) · \(sessions.count) sessions" : who
    }

    private var timer: Timer?
    /// User-desired state (persisted): if the engine dies or fails to
    /// start (no KeepAlive on the LaunchAgent, on purpose), the app brings
    /// it back up; if the user turned it off, it doesn't.
    private var serviceDesired: Bool {
        get { UserDefaults.standard.object(forKey: "serviceDesired") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "serviceDesired") }
    }
    private var lastAutoStart = Date.distantPast
    private var prevScreen = false
    private var prevAccessibility = false
    private var firstRefresh = true
    @ObservationIgnored private let localNetProbe = LocalNetworkProbe()
    @ObservationIgnored private var lastLocalNetProbe = Date.distantPast
    @ObservationIgnored private var localNetProbing = false
    /// A menu (the menu-bar one) is being tracked. SwiftUI's MenuBarExtra rebuilds its NSMenu
    /// when observable state it shows changes; doing that while the menu is open made AppKit
    /// throw from -[NSWindow _postWindowNeedsLayout] during a display cycle and abort the app
    /// (1.0.7 crash: the icon vanished while the engine kept running). While a menu is open no
    /// observable state is touched; updates are deferred until it closes.
    @ObservationIgnored private var menuOpenSince: Date?
    @ObservationIgnored private var deferredWhileMenuOpen: [() -> Void] = []
    private var menuOpen: Bool {
        guard let t = menuOpenSince else { return false }
        return Date().timeIntervalSince(t) < 120 // safety net: never stall updates for good
    }
    /// Runs `block` now, or right after the open menu closes.
    private func whenMenuClosed(_ block: @escaping () -> Void) {
        if menuOpen { deferredWhileMenuOpen.append(block) } else { block() }
    }

    private var enginePath: String { Bundle.main.bundlePath + "/Contents/MacOS/rdmcd" }
    private var agentPlistPath: String { NSHomeDirectory() + "/Library/LaunchAgents/\(Self.agentLabel).plist" }
    private var logDir: String { NSHomeDirectory() + "/Library/Logs/RemoteDisplayMCServer" }
    private var configDir: String { NSHomeDirectory() + "/Library/Preferences/RemoteDisplayMC" }
    private var configPath: String { configDir + "/RemoteDisplayMC2.toml" }
    private var permsPath: String { NSHomeDirectory() + "/Library/Application Support/rdmc-perms.json" }
    private var forwardingPath: String {
        NSHomeDirectory() + "/Library/Application Support/rdmc-forwarding.json"
    }
    private var sessionsPath: String {
        NSHomeDirectory() + "/Library/Application Support/rdmc-sessions.json"
    }
    private var guiDomain: String { "gui/\(getuid())" }

    /// A fresh install's configuration. An existing file is left alone: the engine puts the
    /// security keys back at every start and keeps the owner's (decision 0042).
    private let serverlessConfig = """
    rendezvous_server = '127.0.0.1'
    nat_type = 0
    serial = 0

    [options]
    custom-rendezvous-server = '127.0.0.1'
    relay-server = ''
    api-server = ''
    key = ''
    direct-server = 'Y'
    direct-access-port = '21118'
    enable-check-update = 'N'
    enable-lan-discovery = 'Y'
    approve-mode = 'password'
    verification-method = 'use-permanent-password'
    """

    // MARK: - Lifecycle

    func start() {
        Self.rotateIfBig(logDir + "/app.log")
        // Read at launch, while the file on disk is still the one running: root's driver check pins this team.
        NSLog("[remotedisplay] own team: %@", DriverInstallCommand.ownTeam ?? "none (ad hoc)")
        // And, in an ad hoc build, the driver this build ships (decision 0045).
        NSLog("[remotedisplay] driver pin: %@", DriverInstallCommand.adHocDriverPin.map { $0.joined(separator: " ") } ?? "none")
        notifier.name = { Self.displayName($0.name) }
        notifier.appStart = tracker.appStart
        notifier.onDenied = { [weak self] denied in
            self?.whenMenuClosed {
                guard let self, self.notificationsDenied != denied else { return }
                self.notificationsDenied = denied
            }
        }
        engineProblem = Self.checkEngine(at: enginePath)
        if let problem = engineProblem { NSLog("[remotedisplay] engine problem: %@", problem) }
        engineVersion = readEngineVersion()
        cameraExtension.onChange = { [weak self] state, error in
            // macOS answers whenever it likes, possibly while the menu is open (menuOpenSince).
            self?.whenMenuClosed {
                guard let self else { return }
                if let error {
                    self.cameraError = error
                } else if self.cameraState != state, state != .working {
                    // macOS moved on from the failure, as when an admin allows it later.
                    self.cameraError = nil
                }
                // Allowed by an admin while the engine ran: a new device, as after an update.
                if self.cameraState == .awaitingApproval && state == .installed {
                    self.restartEngineForNewCamera("allowed")
                }
                if state == .installed, self.cameraState != .installed { self.cameraInstalledAt = Date() }
                if state != .installed { self.cameraInstalledAt = nil }
                if self.cameraState != state { self.cameraState = state }
            }
        }
        cameraExtension.onFailure = { [weak self] line in
            DispatchQueue.main.async { self?.trace(line) }
        }
        cameraExtension.onReplaced = { [weak self] in
            self?.whenMenuClosed {
                guard let self else { return }
                self.cameraUpdated = true
                UserDefaults.standard.set(true, forKey: Self.cameraUpdatedKey)
                self.restartEngineForNewCamera("updated")
            }
        }
        microphoneDriver.onChange = { [weak self] state, error in
            self?.whenMenuClosed {
                guard let self else { return }
                if self.microphoneState != state { self.microphoneState = state }
                if let error { self.microphoneError = error }
            }
        }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            self?.menuOpenSince = Date()
            self?.trace("menu opened: updates on hold")
        }
        NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.menuOpenSince = nil
            let blocks = self.deferredWhileMenuOpen
            self.deferredWhileMenuOpen.removeAll()
            self.trace("menu closed: \(blocks.count) deferred update(s) resume")
            // Let the menu window finish closing before the state (and the menu) changes.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { blocks.forEach { $0() } }
        }
        checkForUpdate()
        updateTimer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            self?.checkForUpdate()
        }
        // Asked once, the first time the service is wanted: the owner is setting it up then,
        // rather than when someone connects (decision 0045).
        if serviceDesired { notifier.requestAuthorizationIfUndecided() }
        // Only start the engine if it isn't already up. Calling setServiceEnabled
        // unconditionally would bootout+bootstrap the LaunchAgent on every app
        // launch, killing any in-progress remote session.
        if !serviceRunning && serviceDesired {
            lastAutoStart = Date() // so ensureDesiredState() does not bootstrap it again 2 s later
            setServiceEnabled(true)
        }
    }

    /// If the user wants the service active and the engine isn't up, relaunch it
    /// (with a minimum of 10 s between attempts).
    private func ensureDesiredState() {
        guard !quitting, !uninstalled, serviceDesired, !serviceRunning, !firstRefresh else { return }
        guard Date().timeIntervalSince(lastAutoStart) > 10 else { return }
        lastAutoStart = Date()
        NSLog("[remotedisplay] engine not running but desired → starting")
        setServiceEnabled(true)
    }

    func refresh() {
        // Uninstalled: nothing is read or written again (decision 0045); `--host-options` would
        // make the engine's settings file anew.
        guard !uninstalled else { return }
        // Nothing changes while the menu-bar menu is open (see menuOpenSince); the next
        // tick, 2 s later, catches up. Only the notifications go on: they change nothing here.
        if menuOpen {
            if serviceRunning, let list = readSessionList() { track(list) }
            return
        }
        // Use pgrep (passive) to detect the engine. Do NOT probe the port with a
        // real connect(): on macOS every accepted connection spawns `caffeinate`,
        // so a 2s connect-probe kept the Mac awake forever and churned the engine's
        // connection handler (`Input thread exited` every 2s).
        serviceRunning = processRunning()
        portSharedWith = serviceRunning ? otherListener() : nil
        extraEngines = max(0, enginePids(Self.anyEnginePattern).count - 1)
        // Again every 30 s: the key is made anew if the engine's config is deleted.
        if serviceRunning, hostKeyCheckedAt.map({ Date().timeIntervalSince($0) > 30 }) ?? true {
            hostKeyCheckedAt = Date()
            hostKeyFingerprint = run(enginePath, ["--host-key-fingerprint"])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let (s, a, f) = readEnginePerms() {
            screenOK = s
            accessibilityOK = a
            if let p = pendingDeviceForward, p.value != f, Date() < p.until {
                deviceForwardOn = p.value
            } else {
                pendingDeviceForward = nil
                deviceForwardOn = f
            }
        } else {
            screenOK = Permissions.screenRecording()
            accessibilityOK = Permissions.accessibility()
        }
        // A file left behind by a stopped engine names no one.
        let forwarding = serviceRunning ? readForwarding() : [:]
        // The controller chose its name: shown as the sessions list shows it (decision 0047).
        cameraSender = forwarding["camera"].map { Self.displayName($0) ?? "a controller" }
        microphoneSender = forwarding["microphone"].map { Self.displayName($0) ?? "a controller" }
        // TCC caches Screen Recording per process: neither the already-running engine
        // nor this app sees a permission just granted. While something's missing, ask a
        // FRESH process (`rdmcd --check-perms`); if it's already granted,
        // restart the engine so it picks it up and show the truth right away.
        if serviceRunning && (!screenOK || !accessibilityOK), let fresh = probePerms() {
            let newlyGranted = (fresh.screen && !screenOK) || (fresh.accessibility && !accessibilityOK)
            if newlyGranted {
                NSLog("[remotedisplay] permission granted (fresh probe) → restarting engine")
                restartEngine()
                screenOK = fresh.screen
                accessibilityOK = fresh.accessibility
            }
        }
        lanIP = NetworkInfo.primaryLAN()
        tailscaleIP = NetworkInfo.tailscale()
        launchAtLogin = SMAppService.mainApp.status == .enabled
        readHostOptionsIfDue()
        sessions = serviceRunning ? readSessions() : []
        // Like the forwarding file: a file left behind by a stopped engine names no one.
        let list = serviceRunning ? readSessionList() : nil
        let live = list?.live ?? []
        if live != liveSessions { liveSessions = live }
        sessionNames = Dictionary(live.map { ($0.address, $0.name) }, uniquingKeysWith: { first, _ in first })
        // Only from a read that worked: a failed one doesn't end the open sessions.
        if let list { track(list) }
        cameraExtension.refresh()
        microphoneDriver.refresh()
        refreshCameraFeeder()
        refreshMicrophoneFeeder()

        // If a permission flipped from NO to YES, restart the engine so it starts with
        // the permission already in effect.
        let justGranted = (accessibilityOK && !prevAccessibility) || (screenOK && !prevScreen)
        prevScreen = screenOK
        prevAccessibility = accessibilityOK
        forgetPromptsForGrantedPermissions()
        if justGranted && serviceRunning && !firstRefresh {
            restartEngine()
        }
        checkLocalNetwork()
        ensureDesiredState()
        firstRefresh = false
    }

    /// Asks Remote Display Camera who feeds it, once it has been installed for 5 s
    /// (CoreMediaIO is left alone before that, see `cameraInstalledAt`), and names the
    /// program when it isn't the engine.
    private func refreshCameraFeeder() {
        var other: String?
        if cameraState == .installed, let since = cameraInstalledAt, Date().timeIntervalSince(since) >= 5,
           let pid = CameraFeeder.pid(), pid != enginePid() {
            other = Self.displayName(CameraFeeder.programName(pid)) ?? "pid \(pid)"
        }
        if other != otherCameraFeeder {
            NSLog("[remotedisplay] camera feeder other than the engine: %@", other ?? "none")
            otherCameraFeeder = other
        }
    }

    /// Asks Core Audio who plays into Remote Display Microphone's feeder, once it is installed,
    /// and names the first program that isn't the engine. Off the main thread: a stuck
    /// coreaudiod would hold up the app (decision 0047).
    private func refreshMicrophoneFeeder() {
        guard microphoneState == .installed else {
            setOtherMicrophoneFeeder(nil)
            return
        }
        guard !microphoneProbing else { return }
        microphoneProbing = true
        let engine = enginePid()
        microphoneQueue.async { [weak self] in
            let other = MicrophoneFeeder.pids().first(where: { $0 != engine }).map { pid in
                Self.displayName(CameraFeeder.programName(pid)) ?? "pid \(pid)"
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.microphoneProbing = false
                self.setOtherMicrophoneFeeder(other)
            }
        }
    }

    private func setOtherMicrophoneFeeder(_ other: String?) {
        guard other != otherMicrophoneFeeder else { return }
        NSLog("[remotedisplay] microphone feeder other than the engine: %@", other ?? "none")
        otherMicrophoneFeeder = other
    }

    /// Local-network access is only meaningful while the engine is up (it does the
    /// discovery). Re-checked every 15 s while blocked/unknown, every 60 s once it works;
    /// the result updates `localNetworkOK` on the main thread.
    private func checkLocalNetwork() {
        guard serviceRunning else {
            if localNetworkOK != nil { localNetworkOK = nil }
            return
        }
        guard !localNetProbing else { return }
        let interval: TimeInterval = (localNetworkOK == true) ? 60 : 15
        guard Date().timeIntervalSince(lastLocalNetProbe) > interval else { return }
        lastLocalNetProbe = Date()
        localNetProbing = true
        localNetProbe.check { [weak self] allowed in
            guard let self else { return }
            self.localNetProbing = false
            self.whenMenuClosed { [weak self] in
                guard let self else { return }
                if self.localNetworkOK != allowed { self.localNetworkOK = allowed }
            }
        }
    }

    private func readEnginePerms() -> (screen: Bool, accessibility: Bool, deviceForward: Bool)? {
        guard let data = FileManager.default.contents(atPath: permsPath),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Bool]
        else { return nil }
        return (obj["screen"] ?? false, obj["accessibility"] ?? false, obj["device_forward"] ?? false)
    }

    /// Who sends which device: {"camera": "<controller>", "microphone": "<controller>"};
    /// strings, unlike the perms file.
    private func readForwarding() -> [String: String] {
        guard let data = FileManager.default.contents(atPath: forwardingPath),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: String]
        else { return [:] }
        return obj
    }

    /// Who is logged in, and the last sessions that ended: {"sessions": [{"id": 3, "address":
    /// "192.168.1.245:37911", "name": "<controller>", "kind": "control", "since": 1766650000}],
    /// "ended": [{…, "ended": 1766650100}]}, addresses as `peerAddress` writes lsof's peers.
    /// nil when there is no file or it can't be read.
    private func readSessionList() -> (live: [LiveSession], ended: [LiveSession])? {
        guard let data = FileManager.default.contents(atPath: sessionsPath) else { return nil }
        return LiveSession.parse(data)
    }

    /// The sessions lsof sees that haven't logged in: at the password, or about to.
    var connectionsAtThePassword: [String] {
        let named = Set(liveSessions.map(\.address))
        return sessions.filter { !named.contains($0) }
    }

    /// Ends one session (decision 0045): the engine closes it as RustDesk's own Disconnect
    /// would, if that session is still the one with this id (its login time goes too). The
    /// controller can connect again with the password.
    func endSession(_ session: LiveSession) {
        if let problem = engineProblem {
            lastError = problem
            return
        }
        let path = enginePath
        settingsQueue.async {
            let since = String(Int(session.since.timeIntervalSince1970))
            let r = Self.runProcess(path, ["--close-session", String(session.id), since], timeout: 10, mergeStderr: true)
            DispatchQueue.main.async {
                if r.output.contains("Done!") {
                    self.lastError = nil
                } else {
                    let detail = r.output.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.lastError = r.failure ?? (detail.isEmpty ? "Could not end the session." : detail)
                }
                self.refresh()
            }
        }
    }

    private func processRunning() -> Bool { enginePid() != nil }

    /// The engine as launchd runs it: this bundle's binary with exactly `--server`.
    /// Anchored so that shells or scripts merely mentioning the name do not match.
    private var enginePattern: String { enginePathPattern + " --server$" }
    /// Any engine, extra arguments or not, for counting them.
    private static let anyEnginePattern = "/MacOS/rdmcd --server"

    private func enginePid() -> Int32? { enginePids(enginePattern).first }

    /// This user's processes only: another account's engine is no concern of this app's.
    private func enginePids(_ pattern: String) -> [Int32] {
        let out = run("/usr/bin/pgrep", ["-U", "\(getuid())", "-f", pattern])
        return out.split(separator: "\n").compactMap { Int32($0.trimmingCharacters(in: .whitespaces)) }
    }

    /// The first process other than the engine that listens on the service port, by name
    /// (lsof -F pc prints a "p<pid>" line, then a "c<command>" line, per process). lsof
    /// sees only this user's processes, which is where another server's engine runs.
    private func otherListener() -> String? {
        guard let own = enginePid() else { return nil }
        let out = run("/usr/sbin/lsof", ["-nP", "-iTCP:\(Self.port)", "-sTCP:LISTEN", "-F", "pc"])
        var pid: Int32?
        for line in out.split(separator: "\n") {
            if line.hasPrefix("p") {
                pid = Int32(line.dropFirst())
            } else if line.hasPrefix("c"), let p = pid, p != own {
                let command = String(line.dropFirst())
                return command == "remotedisplayd" ? "Remote Display Server" : command
            }
        }
        return nil
    }

    /// Established TCP connections of the engine on the service port → peers.
    private func readSessions() -> [String] {
        guard let pid = enginePid() else { return [] }
        let out = run("/usr/sbin/lsof", ["-nP", "-a", "-p", "\(pid)", "-iTCP", "-sTCP:ESTABLISHED", "-F", "n"])
        var peers: [String] = []
        for line in out.split(separator: "\n") where line.hasPrefix("n") {
            // n[::ffff:192.168.1.117]:21118->[::ffff:192.168.1.245]:37911  or  n192.168.1.117:21118->192.168.1.245:37911
            let s = String(line.dropFirst())
            guard let arrow = s.range(of: "->") else { continue }
            let local = s[..<arrow.lowerBound]
            guard local.hasSuffix(":\(Self.port)") else { continue }
            let peer = Self.peerAddress(String(s[arrow.upperBound...]))
            if !peers.contains(peer) { peers.append(peer) }
        }
        return peers
    }

    /// A peer as lsof prints it, in the form the engine's rdmc-sessions.json names
    /// it: "192.168.1.245:37911" for IPv4 and IPv4-mapped IPv6 (as the engine's
    /// `try_into_v4`), "[fd7a:115c:a1e0::5]:41000" for other IPv6. Link-local addresses lose
    /// the scope macOS embeds in them: lsof prints fe80::1 on interface 4 as fe80:4::1.
    static func peerAddress(_ peer: String) -> String {
        guard peer.hasPrefix("["), let close = peer.lastIndex(of: "]") else { return peer }
        let port = peer[peer.index(after: close)...]
        var raw = in6_addr()
        guard inet_pton(AF_INET6, String(peer[peer.index(after: peer.startIndex)..<close]), &raw) == 1
        else { return peer }
        var b = withUnsafeBytes(of: raw) { Array($0) }
        let loopback = b == [UInt8](repeating: 0, count: 15) + [1]
        if !loopback, b[..<10].allSatisfy({ $0 == 0 }), b[10] == b[11], b[10] == 0 || b[10] == 0xff {
            return "\(b[12]).\(b[13]).\(b[14]).\(b[15])\(port)"
        }
        if b[0] == 0xfe, b[1] & 0xc0 == 0x80 { b[2] = 0; b[3] = 0 }
        var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, b, &text, socklen_t(text.count)) != nil else { return peer }
        return "[\(String(cString: text))]\(port)"
    }

    /// nil without the file or the line.
    // MARK: - Host settings (decision 0042)

    /// Every 30 s, and as soon as the engine's configuration file changes: the engine
    /// rewrites it whenever a setting changes, whoever changed it.
    private func readHostOptionsIfDue(force: Bool = false) {
        guard !uninstalled else { return }
        guard engineProblem == nil, !hostOptionsReading else { return }
        let modified = (try? FileManager.default.attributesOfItem(atPath: configPath))?[.modificationDate] as? Date
        let due = force || hostOptionsReadAt.map { Date().timeIntervalSince($0) > 30 } ?? true
            || modified != hostOptionsConfigDate
        guard due else { return }
        hostOptionsReading = true
        hostOptionsReadAt = Date()
        hostOptionsConfigDate = modified
        let path = enginePath
        DispatchQueue.global(qos: .utility).async {
            let out = Self.runProcess(path, ["--host-options"], timeout: 5).output
            let parsed = (try? JSONSerialization.jsonObject(with: Data(out.utf8))) as? [String: String]
            DispatchQueue.main.async {
                self.hostOptionsReading = false
                guard let parsed else { return }
                self.whenMenuClosed { self.applyHostOptions(parsed) }
            }
        }
    }

    private func applyHostOptions(_ read: [String: String]) {
        var options = read
        for (key, pending) in pendingHostOptions {
            if read[key] == pending.value || Date() >= pending.until {
                pendingHostOptions[key] = nil
            } else {
                options[key] = pending.value
            }
        }
        if options != hostOptions { hostOptions = options }
        passwordSet = hostOptions["rd-password-set"] == "Y"
        passwordNeedsUpgrade = passwordSet && hostOptions["rd-password-strong"] != "Y"
    }

    /// A switch is on ("Y" in the engine's report).
    func hostSwitch(_ key: String) -> Bool { hostOptions[key] == "Y" }

    /// The IP whitelist's entries, trimmed as the engine reads them.
    private var whitelistEntries: Set<String> {
        Set((hostOptions["whitelist"] ?? "").split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
    }
    var tailscaleOnly: Bool {
        whitelistEntries == Set(Self.tailscaleOnly.split(separator: ",").map(String.init))
    }
    /// A whitelist the owner wrote by hand: shown, not changed by the switch.
    /// A whitelist written by hand that limits who connects: one with "0.0.0.0" or a /0 range
    /// admits every address, as the engine reads it, so it counts as none.
    var customWhitelist: String? {
        let entries = whitelistEntries
        let admitsAll = entries.contains { $0 == "0.0.0.0" || $0.hasSuffix("/0") }
        return entries.isEmpty || tailscaleOnly || admitsAll ? nil : (hostOptions["whitelist"] ?? "")
    }
    var viewOnly: Bool { hostOptions["access-mode"] == "view" }
    var autoDisconnectMinutes: Int { Int(hostOptions["auto-disconnect-timeout"] ?? "") ?? 10 }

    /// The held security keys as the engine reports them: what the Settings window says
    /// about logins, instead of fixed text.
    var loginSummary: (text: String, ok: Bool)? {
        guard !hostOptions.isEmpty else { return nil }
        var problems: [String] = []
        if hostOptions["approve-mode"] != "password" || hostOptions["verification-method"] != "use-permanent-password" {
            problems.append("logins aren't password-only")
        }
        let rendezvous = hostOptions["custom-rendezvous-server"] ?? ""
        if !["", "127.0.0.1"].contains(rendezvous) || !(hostOptions["relay-server"] ?? "").isEmpty
            || !(hostOptions["api-server"] ?? "").isEmpty {
            problems.append("an outside server is configured")
        }
        if !problems.isEmpty {
            let text = problems.joined(separator: "; ")
            return (text.prefix(1).uppercased() + text.dropFirst(), false)
        }
        let who = tailscaleOnly ? "Tailscale only" : customWhitelist != nil ? "listed addresses only" : "any address"
        let what = twoFactorOn ? "Permanent password and code" : "Permanent password"
        return ("\(what) · no server · \(who)", true)
    }

    /// One of the server app's settings, through `rdmcd --set-host-option` (the running engine
    /// over IPC, or its file while the service is off). `shown` is the value the engine will
    /// report, kept on screen until it does.
    func setHostOption(_ key: String, _ value: String, shown: String? = nil) {
        if let problem = engineProblem {
            lastError = problem
            return
        }
        let display = shown ?? value
        // On screen while the command runs (it can wait for the owner), then until the engine
        // reports it.
        pendingHostOptions[key] = (display, .distantFuture)
        hostOptions[key] = display
        let path = enginePath
        // One queue per setting: a change waiting for the owner holds up only later changes of
        // the same setting, not a restriction made meanwhile.
        settingQueue(key).async {
            // A change that weakens this Mac waits for the owner check the engine shows.
            let r = Self.runProcess(path, ["--set-host-option", key, value],
                                    timeout: Self.ownerCheckTimeout, mergeStderr: true)
            DispatchQueue.main.async {
                if r.output.contains("Done!") {
                    self.lastError = nil
                    if self.pendingHostOptions[key]?.value == display {
                        self.pendingHostOptions[key] = (display, Date().addingTimeInterval(10))
                    }
                } else {
                    self.pendingHostOptions[key] = nil
                    let detail = r.output.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.lastError = r.failure ?? (detail.isEmpty ? "Could not change the setting." : detail)
                }
                self.readHostOptionsIfDue(force: true)
            }
        }
    }

    func setHostSwitch(_ key: String, _ on: Bool) { setHostOption(key, on ? "Y" : "N") }

    func setTailscaleOnly(_ on: Bool) {
        setHostOption("whitelist", on ? "tailscale" : "", shown: on ? Self.tailscaleOnly : "")
    }

    func setViewOnly(_ on: Bool) { setHostOption("access-mode", on ? "view" : "") }

    /// Auto-disconnect: nil turns it off, otherwise after that many idle minutes.
    func setAutoDisconnect(minutes: Int?) {
        if let minutes {
            setHostOption("auto-disconnect-timeout", String(minutes))
            setHostOption("allow-auto-disconnect", "Y")
        } else {
            setHostOption("allow-auto-disconnect", "N")
        }
    }

    /// Permissions as seen by a fresh engine process (`--check-perms`).
    private func probePerms() -> (screen: Bool, accessibility: Bool)? {
        let out = run(enginePath, ["--check-perms"])
        guard let data = out.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Bool]
        else { return nil }
        return (obj["screen"] ?? false, obj["accessibility"] ?? false)
    }

    private func readEngineVersion() -> String {
        let out = run(enginePath, ["--version"]).trimmingCharacters(in: .whitespacesAndNewlines)
        return out.isEmpty ? "—" : out
    }

    /// Runs and returns stdout (synchronous, short-lived processes). Never blocks more
    /// than a few seconds: if the process doesn't start or doesn't finish, returns "".
    private func run(_ path: String, _ args: [String]) -> String {
        Self.runProcess(path, args, timeout: 5).output
    }

    /// Result of a short-lived process.
    struct ProcessResult {
        var output = ""
        /// Exit code; nil if it never ran or didn't finish in time.
        var status: Int32?
        /// Human-readable reason when it couldn't run or complete.
        var failure: String?
    }

    /// Runs a process with a timeout. Reads stdout (and stderr if `mergeStderr`) on a
    /// separate thread BEFORE waiting for exit: waiting first leaves the pipe with no
    /// reader (deadlock if the child writes a lot), and if `run()` fails, reading until EOF
    /// never finishes because nobody closes the write end — exactly the
    /// "Saving…" hang seen when setting the password with an engine that
    /// can't run (e.g. an arm64 binary on an Intel Mac).
    static func runProcess(_ path: String, _ args: [String], timeout: TimeInterval, mergeStderr: Bool = false, stdin: String? = nil) -> ProcessResult {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = mergeStderr ? out : Pipe()
        let inPipe = stdin == nil ? nil : Pipe()
        if let inPipe = inPipe { p.standardInput = inPipe }
        let exited = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in exited.signal() }
        do {
            try p.run()
        } catch {
            return ProcessResult(output: "", status: nil, failure: describeLaunchError(error, path: path))
        }
        if let inPipe = inPipe, let text = stdin {
            inPipe.fileHandleForWriting.write(text.data(using: .utf8) ?? Data())
            try? inPipe.fileHandleForWriting.close()
        }
        var data = Data()
        let readDone = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            data = out.fileHandleForReading.readDataToEndOfFile()
            readDone.signal()
        }
        var result = ProcessResult()
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            p.terminate()
            if exited.wait(timeout: .now() + 1) == .timedOut { kill(p.processIdentifier, SIGKILL) }
            result.failure = "\(URL(fileURLWithPath: path).lastPathComponent) did not finish in \(Int(timeout)) s"
        } else {
            result.status = p.terminationStatus
        }
        if readDone.wait(timeout: .now() + 1) == .success {
            result.output = String(data: data, encoding: .utf8) ?? ""
        }
        return result
    }

    private static func describeLaunchError(_ error: Error, path: String) -> String {
        let name = URL(fileURLWithPath: path).lastPathComponent
        if let arch = checkEngine(at: path) { return arch }
        return "Could not start \(name): \(error.localizedDescription)"
    }

    /// nil if the engine binary exists, is executable, and contains this Mac's
    /// architecture; otherwise, the reason. Reads the Mach-O header (thin or fat).
    static func checkEngine(at path: String) -> String? {
        let name = URL(fileURLWithPath: path).lastPathComponent
        guard FileManager.default.fileExists(atPath: path) else {
            return "The engine (\(name)) is missing from the app bundle."
        }
        guard FileManager.default.isExecutableFile(atPath: path) else {
            return "The engine (\(name)) is not executable. Reinstall the app from the DMG."
        }
        guard let fh = FileHandle(forReadingAtPath: path), let head = try? fh.read(upToCount: 4096), head.count >= 8 else {
            return nil
        }
        try? fh.close()
        func be32(_ o: Int) -> UInt32 { head.subdata(in: o..<o+4).withUnsafeBytes { UInt32(bigEndian: $0.load(as: UInt32.self)) } }
        func le32(_ o: Int) -> UInt32 { head.subdata(in: o..<o+4).withUnsafeBytes { UInt32(littleEndian: $0.load(as: UInt32.self)) } }
        let cpuArm64: UInt32 = 0x0100000C, cpuX86_64: UInt32 = 0x01000007
        var archs: [UInt32] = []
        switch be32(0) {
        case 0xCAFEBABE: // fat, big-endian
            let n = Int(be32(4))
            for i in 0..<min(n, 8) { archs.append(be32(8 + i * 20)) }
        case 0xCFFAEDFE: archs.append(le32(4))   // MH_MAGIC_64 little-endian on disk
        case 0xFEEDFACF: archs.append(be32(4))
        default: return nil                        // not Mach-O we understand: let exec decide
        }
        #if arch(arm64)
        let want = cpuArm64, wantName = "Apple silicon", other = "Intel"
        #else
        let want = cpuX86_64, wantName = "Intel", other = "Apple silicon"
        #endif
        if archs.contains(want) { return nil }
        if archs.contains(want == cpuArm64 ? cpuX86_64 : cpuArm64) {
            return "This build of Remote Display MC Server only runs on \(other) Macs; this Mac is \(wantName)."
        }
        return "The engine (\(name)) is built for another CPU architecture."
    }

    /// Cuts all sessions by restarting the engine (clients reconnect manually).
    func disconnectAll() {
        restartEngine()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.refresh() }
    }

    func openLogs() {
        try? FileManager.default.createDirectory(atPath: logDir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(URL(fileURLWithPath: logDir))
    }

    func revealConfig() {
        NSWorkspace.shared.selectFile(configPath, inFileViewerRootedAtPath: configDir)
    }

    // MARK: - Service (LaunchAgent)

    func setServiceEnabled(_ on: Bool) {
        serviceDesired = on
        trace("service \(on ? "on" : "off") requested")
        if on {
            if let problem = engineProblem {
                NSLog("[remotedisplay] not starting the service: %@", problem)
                return
            }
            ensureConfig()
            writeAgentPlist()
            offerOpenAtLoginOnce()
            notifier.requestAuthorizationIfUndecided()
            // Avoid a double bind of port 21118 / the IPC socket with the legacy
            // headless path (install-host.sh, label io.github.p-aq.rdmc.engine).
            runLaunchctl(["bootout", "\(guiDomain)/io.github.p-aq.rdmc.engine"])
            runLaunchctl(["bootout", "\(guiDomain)/\(Self.agentLabel)"])
            let rc = runLaunchctl(["bootstrap", guiDomain, agentPlistPath])
            if rc != 0 { runLaunchctl(["load", "-w", agentPlistPath]) }
        } else {
            runLaunchctl(["bootout", "\(guiDomain)/\(Self.agentLabel)"])
            pkillEngine() // engine (if launchd did not have it) and its helpers
            try? FileManager.default.removeItem(atPath: agentPlistPath)
            forgetSessions()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.refresh() }
    }

    /// Quit (⌘Q or the menu bar item): stop the engine too, so nothing of the bundle
    /// stays in use (replacing the app in /Applications failed with "in use" while the
    /// engine kept running) and the Mac's displays are put back by the engine's SIGTERM
    /// handler. The service is NOT turned off: the agent plist stays registered, so the
    /// engine comes back at the next login, and the app starts it again when reopened.
    func stopEngineForQuit() {
        // No more refresh() while we quit: ensureDesiredState() would bring the
        // engine right back after the bootout (seen in the test VM).
        quitting = true
        timer?.invalidate(); timer = nil
        guard processRunning() else { trace("quit: engine not running"); return }
        trace("quit: stopping the engine (bootout)")
        let rc = runLaunchctl(["bootout", "\(guiDomain)/\(Self.agentLabel)"])
        trace("quit: bootout rc=\(rc)")
        // bootout returns as soon as launchd has signalled the job; the engine's
        // display restore takes a few seconds. Fall back to a plain SIGTERM if the
        // job was not under launchd.
        var waited = 0
        while processRunning() && waited < 60 { usleep(250_000); waited += 1 }
        if processRunning() {
            trace("quit: engine still running after \(waited / 4) s, pkill")
            pkillEngine()
            waited = 0
            while processRunning() && waited < 40 { usleep(250_000); waited += 1 }
        }
        pkillHelpers()
        trace("quit: engine \(processRunning() ? "STILL RUNNING" : "stopped") after \(waited / 4) s")
        if !processRunning() { forgetSessions() }
    }

    /// Who was connected stays in the engine's last rdmc-sessions.json once it
    /// stops; a stopped engine has no sessions, so the file goes with it.
    private func forgetSessions() {
        // Its last word first, then whatever was still open ended now.
        if let list = readSessionList() { track(list) }
        report(tracker.stopped(at: Date()))
        try? FileManager.default.removeItem(atPath: sessionsPath)
    }

    /// A read of the engine's file: notifications, and the window's Recent list.
    private func track(_ list: (live: [LiveSession], ended: [LiveSession])) {
        notifier.readStatusIfDue()
        report(tracker.read(live: list.live, ended: list.ended, at: Date()))
    }

    private func report(_ changes: SessionTracker.Changes) {
        notifier.tell(changes)
        let ended = changes.before + changes.cameAndWent + changes.ended
        guard !ended.isEmpty else { return }
        // Newest first. Observed state, so not while the menu is open.
        whenMenuClosed { [weak self] in
            guard let self else { return }
            let known = Set(self.recentSessions.map(\.key))
            let new = ended.filter { !known.contains($0.key) }
                .sorted { ($0.ended ?? $0.since) > ($1.ended ?? $1.since) }
            if !new.isEmpty { self.recentSessions = Array((new + self.recentSessions).prefix(20)) }
        }
    }

    private var quitting = false
    /// Set by the uninstaller: from then on the app writes no file or default back.
    var uninstalled = false

    /// Plain-text trace for the quit/service paths: NSLog output is not reachable
    /// with `log show` over ssh, and the user can send this file with a bug report.
    func trace(_ line: String) {
        NSLog("[remotedisplay] %@", line)
        // Once uninstalled, nothing is written back (decision 0045).
        guard !uninstalled else { return }
        try? FileManager.default.createDirectory(atPath: logDir, withIntermediateDirectories: true)
        let path = logDir + "/app.log"
        // At launch and as it grows: the app can run for months (decision 0045).
        Self.rotateIfBig(path)
        let stamp = ISO8601DateFormatter().string(from: Date())
        if let h = FileHandle(forWritingAtPath: path) ?? { FileManager.default.createFile(atPath: path, contents: nil); return FileHandle(forWritingAtPath: path) }() {
            h.seekToEndOfFile(); h.write("\(stamp) \(line)\n".data(using: .utf8)!); h.closeFile()
        }
    }

    private func restartEngine() {
        // Not `kickstart -k`: that kills the running instance outright and the engine
        // never gets to put the displays back. bootout (SIGTERM, reset, exit) + bootstrap.
        trace("restarting the engine")
        runLaunchctl(["bootout", "\(guiDomain)/\(Self.agentLabel)"])
        var waited = 0
        while processRunning() && waited < 60 { usleep(250_000); waited += 1 }
        if processRunning() { pkillEngine() }
        runLaunchctl(["bootstrap", guiDomain, agentPlistPath])
    }

    /// AssociatedBundleIdentifiers: macOS's background-item notification and Login Items
    /// name the app, Remote Display MC Server, instead of "rdmcd".
    private func writeAgentPlist() {
        try? FileManager.default.createDirectory(atPath: NSHomeDirectory() + "/Library/LaunchAgents", withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(atPath: logDir, withIntermediateDirectories: true)
        // Serialized, not text with the paths pasted in: a path with & or < stays a path
        // (decision 0045).
        guard let data = try? PropertyListSerialization.data(
            fromPropertyList: Self.agentPlist(enginePath: enginePath, logDir: logDir),
            format: .xml, options: 0)
        else { return }
        try? data.write(to: URL(fileURLWithPath: agentPlistPath), options: .atomic)
    }

    static func agentPlist(enginePath: String, logDir: String) -> [String: Any] {
        [
            "Label": agentLabel,
            "AssociatedBundleIdentifiers": ["io.github.p-aq.rdmc.server"],
            "ProgramArguments": [enginePath, "--server"],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua",
            "StandardOutPath": logDir + "/engine.log",
            "StandardErrorPath": logDir + "/engine.log",
        ]
    }

    /// A log file past 1 MiB becomes `<name>.1` (one older copy), at each launch (0045).
    static func rotateIfBig(_ path: String, max: Int = 1 << 20) {
        let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int ?? 0
        guard size > max else { return }
        let older = path + ".1"
        try? FileManager.default.removeItem(atPath: older)
        try? FileManager.default.moveItem(atPath: path, toPath: older)
    }

    /// Only a missing or empty file gets the template. Rewriting a file that didn't match a
    /// fixed text dropped the owner's whitelist and switches; the engine now puts the
    /// security keys back itself, with its own TOML parser, at every start (decision 0042).
    private func ensureConfig() {
        try? FileManager.default.createDirectory(atPath: configDir, withIntermediateDirectories: true)
        let current = (try? String(contentsOfFile: configPath, encoding: .utf8)) ?? ""
        if current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try? serverlessConfig.write(toFile: configPath, atomically: true, encoding: .utf8)
        }
    }

    private func pkillEngine() {
        pkill(enginePathPattern + " --server$")
        pkillHelpers()
    }

    /// This bundle's engine and nothing else: its full path, as a pattern (decision 0045). The
    /// path of another copy of the app, or a process that only mentions the name, doesn't match.
    private var enginePathPattern: String { "^" + Self.posixEscaped(enginePath) }

    /// `text` as a POSIX extended regex that matches only itself, for pgrep and pkill.
    static func posixEscaped(_ text: String) -> String {
        var out = ""
        for ch in text {
            if "\\.[]()*+?{}|^$".contains(ch) { out.append("\\") }
            out.append(ch)
        }
        return out
    }

    // The engine spawns helper processes from the same bundle (`rdmcd
    // --cm-no-ui`, the connection manager, once a client has connected) that outlive it
    // when the service is stopped or the app quits. Left behind, they keep the bundle
    // "in use" (Finder refuses to replace the app) and hold the old version's code.

    private func pkillHelpers() {
        // The connection manager ignores SIGTERM (a 1.0.7 one survived two of them on
        // Sam's Mac); it has nothing to clean up, so SIGKILL it.
        pkill(enginePathPattern + " --(cm|cm-no-ui)( |$)", signal: "-KILL")
    }

    /// This user's processes only (decision 0045).
    private func pkill(_ pattern: String, signal: String? = nil) {
        let k = Process()
        k.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        k.arguments = (signal.map { [$0] } ?? []) + ["-U", "\(getuid())", "-f", pattern]
        k.standardError = Pipe()
        try? k.run(); k.waitUntilExit()
    }

    @discardableResult
    private func runLaunchctl(_ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        p.standardOutput = Pipe(); p.standardError = Pipe()
        try? p.run(); p.waitUntilExit()
        return p.terminationStatus
    }

    // MARK: - Update check

    /// One GET of this fork's latest release from api.github.com, with the app's version in
    /// the User-Agent and nothing else of this Mac; GitHub sees the address it comes from. It
    /// downloads and installs nothing. Off with the switch in the window (decision 0045).
    func checkForUpdate() {
        guard updateCheckEnabled, !uninstalled else { return }
        var req = URLRequest(url: Self.releasesAPI)
        req.timeoutInterval = 10
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("RemoteDisplayMCServer/\(appVersion)", forHTTPHeaderField: "User-Agent")
        let current = appVersion
        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  var tag = json["tag_name"] as? String else { return }
            if tag.hasPrefix("v") { tag.removeFirst() }
            let newer = Self.isNewer(tag, than: current)
            DispatchQueue.main.async {
                guard let self, self.updateCheckEnabled else { return }
                self.updateAvailable = newer ? tag : nil
            }
        }.resume()
    }

    /// "1.0.3" is newer than "1.0.2"; compares up to four numeric parts, the fourth being the
    /// fork's release (decision 0035): 1.0.16 < 1.0.16-paq.1 (Info.plist's 1.0.16.1) <
    /// 1.0.16-paq.2 < 1.0.17.
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        func parts(_ v: String) -> [Int] {
            v.split(separator: "+").first.map(String.init)?.split(separator: ".").map { Int($0.filter(\.isNumber)) ?? 0 } ?? []
        }
        let a = parts(candidate), b = parts(current)
        for i in 0..<4 {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    // MARK: - Permissions

    // The first tap asks macOS, whose own dialog offers "Open System Settings" and
    // adds the app to the permission's list. Opening Settings at the same time put
    // two things on screen for one action. macOS shows that dialog once and never
    // again after it was answered (not even in a later launch), so once we have
    // asked, a tap while the permission is still missing opens the exact Settings
    // panel instead. The flag is cleared when the permission shows up as granted.
    private static let screenPromptedKey = "screenRecordingPrompted"
    private static let accessibilityPromptedKey = "accessibilityPrompted"

    func grantScreenRecording() {
        let prompted = UserDefaults.standard.bool(forKey: Self.screenPromptedKey)
        NSLog("[remotedisplay] grantScreenRecording tapped (prompted before: %d)", prompted ? 1 : 0)
        if prompted {
            Permissions.openScreenRecordingSettings()
        } else {
            UserDefaults.standard.set(true, forKey: Self.screenPromptedKey)
            Permissions.requestScreenRecording()
        }
    }

    func grantLocalNetwork() {
        // No request API for Local Network: the prompt only comes from real network use
        // (the engine already triggers it). The button opens the exact Settings panel.
        Permissions.openLocalNetworkSettings()
    }

    func grantAccessibility() {
        let prompted = UserDefaults.standard.bool(forKey: Self.accessibilityPromptedKey)
        NSLog("[remotedisplay] grantAccessibility tapped (prompted before: %d)", prompted ? 1 : 0)
        if prompted {
            Permissions.openAccessibilitySettings()
        } else {
            UserDefaults.standard.set(true, forKey: Self.accessibilityPromptedKey)
            Permissions.requestAccessibility()
        }
    }

    private func forgetPromptsForGrantedPermissions() {
        if screenOK { UserDefaults.standard.removeObject(forKey: Self.screenPromptedKey) }
        if accessibilityOK { UserDefaults.standard.removeObject(forKey: Self.accessibilityPromptedKey) }
    }

    // MARK: - Open at login

    /// The LaunchAgent starts the engine at every login, whether or not this app opens then;
    /// without the app no icon shows that the service listens or who is connected. So the
    /// first time the service is turned on the app opens at login too, once: an owner who
    /// turns that off later keeps it off, and the window then says what it means (0045).
    private func offerOpenAtLoginOnce() {
        let key = "openAtLoginOffered"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        guard SMAppService.mainApp.status == .notRegistered else { return }
        do {
            try SMAppService.mainApp.register()
            trace("open at login turned on with the service")
        } catch {
            trace("open at login not turned on: \(error.localizedDescription)")
        }
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            lastError = nil
        } catch {
            lastError = "Login item: \(error.localizedDescription)"
        }
        refresh()
    }

    // MARK: - Password

    /// Sets the permanent password. `--set-lan-password` talks IPC to the running
    /// engine, so it requires the service to be on. Never leaves the UI hanging:
    /// fails with a clear message if the engine doesn't start or doesn't respond.
    /// While one is set the engine wants the current one too, or, with `forgot`, macOS's own
    /// check of the Mac's owner (Touch ID or the login password), which waits up to 2 minutes
    /// for an answer (decision 0042).
    func changePassword(current: String?, new password: String, forgot: Bool = false,
                        completion: @escaping (Bool, String) -> Void) {
        if let problem = engineProblem {
            completion(false, problem)
            return
        }
        guard serviceRunning else {
            completion(false, "Turn the service on first: the running engine stores the password.")
            return
        }
        let path = enginePath
        let args = forgot ? ["--set-lan-password", "--forgot"] : ["--set-lan-password"]
        let input = (forgot ? [] : current.map { [$0] } ?? []) + [password]
        DispatchQueue.global().async {
            // Over stdin, not argv: an argument is visible to every user in `ps`.
            // Without the current password (none yet, or forgotten), the engine asks macOS to
            // confirm the owner first (decision 0044).
            let r = Self.runProcess(path, args,
                                    timeout: forgot || current == nil ? Self.ownerCheckTimeout : 15,
                                    mergeStderr: true, stdin: input.map { $0 + "\n" }.joined())
            let ok = r.output.contains("Done!")
            let msg: String
            if ok {
                msg = "Password updated"
            } else if let failure = r.failure {
                msg = failure
            } else {
                let detail = r.output.trimmingCharacters(in: .whitespacesAndNewlines)
                if detail.contains("no usable password") {
                    msg = "This Mac has no usable password: use “Forgot it?” to set one."
                } else {
                    msg = detail.isEmpty
                        ? "The engine did not accept the password (exit status \(r.status ?? -1))."
                        : detail.replacingOccurrences(of: "set-lan-password failed: ", with: "Could not set the password: ")
                }
            }
            DispatchQueue.main.async {
                self.refresh()
                self.readHostOptionsIfDue(force: true)
                completion(ok, msg)
            }
        }
    }

    // MARK: - Two-factor login (decision 0048)

    /// "Y" on, "N" off, "unreadable" (a key the engine can't read: logins need a code no one
    /// has): from `--host-options`; nil until read.
    var twoFactor: String? { hostOptions["rd-2fa"] }
    var twoFactorOn: Bool { twoFactor == "Y" || twoFactor == "unreadable" }
    /// The controllers that may skip the code, by name; known while the service runs.
    var trustedControllers: [String] {
        (hostOptions["rd-2fa-trusted"] ?? "").split(separator: "\n").map(String.init)
    }

    /// A new key, for the owner's authenticator app: shown once, during set-up.
    struct TwoFactorKey {
        let url: String
        let secret: String
        let issuer: String
        let account: String
    }

    /// `rdmcd --two-factor …`, run by the running engine, which keeps the key. `begin`, `off`
    /// and a new key while one is on can wait for macOS's owner check.
    private func runTwoFactor(_ command: String, stdin: String? = nil,
                           completion: @escaping (_ output: String?, _ error: String?) -> Void) {
        if let problem = engineProblem {
            completion(nil, problem)
            return
        }
        guard serviceRunning else {
            completion(nil, "Turn the service on first: the running engine keeps the key.")
            return
        }
        let path = enginePath
        settingQueue("rd-2fa").async {
            let r = Self.runProcess(path, ["--two-factor", command], timeout: Self.ownerCheckTimeout,
                                    stdin: stdin)
            let lines = r.output.split(separator: "\n").map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            let failed = lines.first { $0.hasPrefix("two-factor failed: ") }
                .map { String($0.dropFirst("two-factor failed: ".count)) }
            let answer = command == "begin" ? lines.last { $0.hasPrefix("{") }
                : lines.contains("Done!") ? "" : nil
            DispatchQueue.main.async {
                self.readHostOptionsIfDue(force: true)
                if let answer, failed == nil {
                    completion(answer, nil)
                } else {
                    let message = failed.map { $0.prefix(1).uppercased() + $0.dropFirst() }
                    completion(nil, message ?? r.failure ?? "The engine didn't answer (exit status \(r.status ?? -1)).")
                }
            }
        }
    }

    /// Makes a new key (the current one stays in use until a code from the new one turns it on).
    func beginTwoFactor(completion: @escaping (TwoFactorKey?, String?) -> Void) {
        runTwoFactor("begin") { output, error in
            guard let output,
                  let json = (try? JSONSerialization.jsonObject(with: Data(output.utf8))) as? [String: String],
                  let url = json["url"], let secret = json["secret"] else {
                completion(nil, error ?? "The engine's answer had no key.")
                return
            }
            completion(TwoFactorKey(url: url, secret: secret, issuer: json["issuer"] ?? "",
                                    account: json["account"] ?? ""), nil)
        }
    }

    /// The first code from the new key: turns it on.
    func confirmTwoFactor(code: String, completion: @escaping (String?) -> Void) {
        runTwoFactor("confirm", stdin: code + "\n") { _, error in completion(error) }
    }

    func turnOffTwoFactor(completion: @escaping (String?) -> Void) {
        runTwoFactor("off") { _, error in completion(error) }
    }

    /// Every trusted controller needs a code again at its next login.
    func forgetTrustedControllers(completion: @escaping (String?) -> Void) {
        runTwoFactor("forget-devices") { _, error in completion(error) }
    }

    // MARK: - Camera and microphone sharing

    /// The owner's switch (decision 0009). `--set-device-forward` talks IPC to the
    /// running engine, like the password; the engine reports the result back through
    /// rdmc-perms.json.
    func setDeviceForward(_ on: Bool) {
        if let problem = engineProblem {
            lastError = problem
            return
        }
        guard serviceRunning else {
            lastError = "Turn the service on first: the running engine keeps this setting."
            return
        }
        pendingDeviceForward = (on, Date().addingTimeInterval(10))
        deviceForwardOn = on
        let path = enginePath
        settingsQueue.async {
            let r = Self.runProcess(path, ["--set-device-forward", on ? "on" : "off"], timeout: 15, mergeStderr: true)
            DispatchQueue.main.async {
                if !r.output.contains("Done!") {
                    self.pendingDeviceForward = nil
                    self.lastError = r.failure ?? "Could not change camera and microphone sharing."
                }
                self.refresh()
            }
        }
    }

    /// Setup's Install… for Camera. macOS then wants an admin to allow it in System Settings.
    func installCamera() {
        cameraError = nil
        cameraExtension.install()
    }

    /// The owner has read that the camera was updated (Setup's OK).
    func dismissCameraUpdated() {
        cameraUpdated = false
        UserDefaults.standard.removeObject(forKey: Self.cameraUpdatedKey)
    }

    /// CoreMediaIO doesn't reliably tell a process that already uses it about a camera that
    /// appears later: after an extension update the running engine, Photo Booth and Safari
    /// all lost Remote Display Camera, while a fresh process saw it (camera session,
    /// 2026-11-21; decision 0033, option A). So once the device is new, the engine starts
    /// over, a few seconds later, when macOS has published it. A controller reconnects by
    /// itself; any camera forward had already stopped with the old device.
    private func restartEngineForNewCamera(_ why: String) {
        // One restart for an update that an admin also allowed.
        guard !cameraRestartScheduled else { return }
        cameraRestartScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            // restartEngine() blocks the main thread while the engine puts the displays
            // back, so not while the menu is open; and asks for the engine afresh, as
            // `serviceRunning` isn't updated while the menu is open.
            self?.whenMenuClosed {
                guard let self else { return }
                self.cameraRestartScheduled = false
                guard !self.quitting, self.processRunning() else { return }
                self.trace("camera extension \(why): restarting the engine")
                self.restartEngine()
            }
        }
    }
    @ObservationIgnored private var cameraRestartScheduled = false

    /// Setup's Install… for Microphone: one admin prompt, then the device is there.
    func installMicrophone() {
        microphoneError = nil
        microphoneDriver.install()
    }

    /// Remove camera and microphone (spec, Packaging): deactivates the camera extension
    /// and deletes the microphone's driver, whichever of them is there.
    func removeCameraAndMicrophone() {
        if [.installed, .awaitingApproval].contains(cameraState) {
            cameraError = nil
            dismissCameraUpdated()  // a later install isn't an update
            cameraExtension.remove()
        }
        if [.installed, .outdated].contains(microphoneState) {
            microphoneError = nil
            microphoneDriver.remove()
        }
    }

}
