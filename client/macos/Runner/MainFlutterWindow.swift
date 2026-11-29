import Cocoa
import AVFoundation
import FlutterMacOS
import Network
import desktop_multi_window
// import bitsdojo_window_macos

import desktop_drop
import device_info_plus
import flutter_custom_cursor
import package_info_plus
import path_provider_foundation
import screen_retriever
import sqflite
// import tray_manager
import uni_links_desktop
import url_launcher_macos
import wakelock_plus
import window_manager
import window_size
import texture_rgba_renderer

// Global state for relative mouse mode
// All properties and methods must be accessed on the main thread since they
// interact with NSEvent monitors, CoreGraphics APIs, and Flutter channels.
// Note: We avoid @MainActor to maintain macOS 10.14 compatibility.
class RelativeMouseState {
    static let shared = RelativeMouseState()

    var enabled = false
    var eventMonitor: Any?
    var deltaChannel: FlutterMethodChannel?
    var accumulatedDeltaX: CGFloat = 0
    var accumulatedDeltaY: CGFloat = 0

    private init() {}
}

class MainFlutterWindow: NSWindow {
    override func awakeFromNib() {
        // remotedisplay: the engine is a dylib here, so nothing ignores SIGPIPE
        // for us (a Rust *binary* does it before main; a cdylib inside a Flutter
        // app does not). A write to a peer that already went away, e.g. during
        // LAN discovery or an IPC probe, then kills the whole app silently with
        // exit code 141. Ignore it before the first line of Rust runs.
        signal(SIGPIPE, SIG_IGN)
        // remotedisplay: controller-ONLY client — without this, core_main
        // starts a full host (2111x listeners + responds to LAN discovery)
        // when it doesn't find a server already running (engine patch 15).
        setenv("REMOTEDISPLAY_NO_SERVER", "1", 1)
        rustdesk_core_main();
        let flutterViewController = FlutterViewController.init()
        let windowFrame = self.frame
        self.contentViewController = flutterViewController
        self.setFrame(windowFrame, display: true)
        // register self method handler
        let registrar = flutterViewController.registrar(forPlugin: "RustDeskPlugin")
        setMethodHandler(registrar: registrar)
        // remotedisplay: the home asks whether macOS lets the app on the local
        // network. This window only: the home lives here, and sessions open in
        // other windows with their own engines.
        setLocalNetworkHandler(messenger: flutterViewController.engine.binaryMessenger)

        RegisterGeneratedPlugins(registry: flutterViewController)

        FlutterMultiWindowPlugin.setOnWindowCreatedCallback { controller in
            // Register the plugin which you want access from other isolate.
            // DesktopLifecyclePlugin.register(with: controller.registrar(forPlugin: "DesktopLifecyclePlugin"))
            // Note: copy below from above RegisterGeneratedPlugins
            self.setMethodHandler(registrar: controller.registrar(forPlugin: "RustDeskPlugin"))
            DesktopDropPlugin.register(with: controller.registrar(forPlugin: "DesktopDropPlugin"))
            DeviceInfoPlusMacosPlugin.register(with: controller.registrar(forPlugin: "DeviceInfoPlusMacosPlugin"))
            FlutterCustomCursorPlugin.register(with: controller.registrar(forPlugin: "FlutterCustomCursorPlugin"))
            FPPPackageInfoPlusPlugin.register(with: controller.registrar(forPlugin: "FPPPackageInfoPlusPlugin"))
            PathProviderPlugin.register(with: controller.registrar(forPlugin: "PathProviderPlugin"))
            SqflitePlugin.register(with: controller.registrar(forPlugin: "SqflitePlugin"))
            // TrayManagerPlugin.register(with: controller.registrar(forPlugin: "TrayManagerPlugin"))
            UniLinksDesktopPlugin.register(with: controller.registrar(forPlugin: "UniLinksDesktopPlugin"))
            UrlLauncherPlugin.register(with: controller.registrar(forPlugin: "UrlLauncherPlugin"))
            WakelockPlusMacosPlugin.register(with: controller.registrar(forPlugin: "WakelockPlusMacosPlugin"))
            WindowSizePlugin.register(with: controller.registrar(forPlugin: "WindowSizePlugin"))
            TextureRgbaRendererPlugin.register(with: controller.registrar(forPlugin: "TextureRgbaRendererPlugin"))
            MainFlutterWindow.syncAppState(controller.engine)
        }

        super.awakeFromNib()
        // remotedisplay: the home window keeps the native traffic lights and
        // nothing else; it is not maximizable (fixed layout), so the zoom
        // button is disabled and full screen is off. Session windows are
        // separate NSWindows (desktop_multi_window) and are not affected.
        self.standardWindowButton(.zoomButton)?.isEnabled = false
        self.collectionBehavior.insert(.fullScreenNone)
    }

    override public func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        super.order(place, relativeTo: otherWin)
        hiddenWindowAtLaunch()
    }

    /// remotedisplay: tells a session window's new engine whether the app is on screen
    /// and active (#97). Flutter 3.24's engine starts out taking the app for hidden, and
    /// learns otherwise only when the app's occlusion changes, which a window opened while
    /// the app is on screen never sees. So the first time the app loses focus without
    /// being covered, as at macOS's camera or microphone prompt, that engine reports
    /// `hidden`, and Dart stops drawing the window. Becoming active again reports `hidden`
    /// too, so it stays that way: the Devices menu stayed on screen as it was before the
    /// tap. Later Flutter versions resume on becoming active (flutter/flutter#188772), but
    /// still report `hidden` while the prompt is up. The engine isn't running yet here,
    /// so it logs that it couldn't send these two states; it keeps them for the next
    /// change of focus.
    static func syncAppState(_ engine: FlutterAppLifecycleDelegate) {
        engine.handleDidChangeOcclusionState?(
            Notification(name: NSApplication.didChangeOcclusionStateNotification, object: NSApp))
        if NSApp.isActive {
            engine.handleWillBecomeActive?(
                Notification(name: NSApplication.willBecomeActiveNotification, object: NSApp))
        }
    }

    /// remotedisplay: the probe answering the home, while one runs. Each check
    /// gets its own, so the timeout of one that answered early can't end the next.
    private var localNetworkProbe: LocalNetworkProbe?

    /// remotedisplay: `remotedisplay/localnetwork` answers `check` with "allowed"
    /// or "denied": whether System Settings › Privacy & Security › Local Network
    /// lets this app on the local network. Without it, discovery and the port
    /// probes find nothing there, and the home would only say there are no
    /// computers. The control exists on macOS 15 and later; before, the answer is
    /// "allowed". nil while a check is already running (the home never asks twice
    /// at once).
    private func setLocalNetworkHandler(messenger: FlutterBinaryMessenger) {
        let channel = FlutterMethodChannel(name: "remotedisplay/localnetwork", binaryMessenger: messenger)
        channel.setMethodCallHandler { [weak self] call, result in
            guard call.method == "check" else {
                result(FlutterMethodNotImplemented)
                return
            }
            guard #available(macOS 15, *) else {
                result("allowed")
                return
            }
            guard let self, self.localNetworkProbe == nil else {
                result(nil)
                return
            }
            let probe = LocalNetworkProbe()
            self.localNetworkProbe = probe
            probe.check { [weak self] allowed in
                self?.localNetworkProbe = nil
                result(allowed ? "allowed" : "denied")
            }
        }
    }

    /// Override window theme.
    public func setWindowInterfaceMode(window: NSWindow, themeName: String) {
        window.appearance = NSAppearance(named: themeName == "light" ? .aqua : .darkAqua)
    }

    private func enableNativeRelativeMouseMode(channel: FlutterMethodChannel) -> Bool {
        assert(Thread.isMainThread, "enableNativeRelativeMouseMode must be called on the main thread")
        let state = RelativeMouseState.shared
        if state.enabled {
            // Already enabled: update the channel so this caller receives deltas.
            state.deltaChannel = channel
            return true
        }

        // Dissociate mouse from cursor position - this locks the cursor in place
        // Do this FIRST before setting any state
        let result = CGAssociateMouseAndMouseCursorPosition(0)
        if result != CGError.success {
            NSLog("[RustDesk] Failed to dissociate mouse from cursor position: %d", result.rawValue)
            return false
        }

        // Only set state after CG call succeeds
        state.deltaChannel = channel
        state.accumulatedDeltaX = 0
        state.accumulatedDeltaY = 0

        // Add local event monitor to capture mouse delta.
        // Note: Local event monitors are always called on the main thread,
        // so accessing main-thread-only state is safe here.
        state.eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]) { [weak state] event in
            guard let state = state else { return event }
            // Guard against race: mode may be disabled between weak capture and this check.
            guard state.enabled else { return event }
            let deltaX = event.deltaX
            let deltaY = event.deltaY

            if deltaX != 0 || deltaY != 0 {
                // Accumulate delta (main thread only - NSEvent local monitors always run on main thread)
                state.accumulatedDeltaX += deltaX
                state.accumulatedDeltaY += deltaY

                // Only send if we have integer movement
                let intX = Int(state.accumulatedDeltaX)
                let intY = Int(state.accumulatedDeltaY)

                if intX != 0 || intY != 0 {
                    state.accumulatedDeltaX -= CGFloat(intX)
                    state.accumulatedDeltaY -= CGFloat(intY)

                    // Send delta to Flutter (already on main thread)
                    state.deltaChannel?.invokeMethod("onMouseDelta", arguments: ["dx": intX, "dy": intY])
                }
            }

            return event
        }

        // Check if monitor was created successfully
        if state.eventMonitor == nil {
            NSLog("[RustDesk] Failed to create event monitor for relative mouse mode")
            // Re-associate mouse since we failed
            CGAssociateMouseAndMouseCursorPosition(1)
            state.deltaChannel = nil
            return false
        }

        // Set enabled LAST after everything succeeds
        state.enabled = true
        return true
    }

    private func disableNativeRelativeMouseMode() {
        assert(Thread.isMainThread, "disableNativeRelativeMouseMode must be called on the main thread")
        let state = RelativeMouseState.shared
        if !state.enabled { return }

        state.enabled = false

        // Remove event monitor
        if let monitor = state.eventMonitor {
            NSEvent.removeMonitor(monitor)
            state.eventMonitor = nil
        }

        state.deltaChannel = nil
        state.accumulatedDeltaX = 0
        state.accumulatedDeltaY = 0

        // Re-associate mouse with cursor position (non-blocking with async retry)
        let result = CGAssociateMouseAndMouseCursorPosition(1)
        if result != CGError.success {
            NSLog("[RustDesk] Failed to re-associate mouse with cursor position: %d, scheduling retry...", result.rawValue)
            // Non-blocking retry after 50ms
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                let retryResult = CGAssociateMouseAndMouseCursorPosition(1)
                if retryResult != CGError.success {
                    NSLog("[RustDesk] Retry failed to re-associate mouse: %d. Cursor may remain locked.", retryResult.rawValue)
                }
            }
        }
    }

    public func setMethodHandler(registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(name: "org.rustdesk.rustdesk/host", binaryMessenger: registrar.messenger)
        channel.setMethodCallHandler({
            (call, result) -> Void in
                switch call.method {
                case "setWindowTheme":
                    let arg = call.arguments as! [String: Any]
                    let themeName = arg["themeName"] as? String
                    guard let window = registrar.view?.window else {
                        result(nil)
                        return
                    }
                    self.setWindowInterfaceMode(window: window,themeName: themeName ?? "light")
                    result(nil)
                    break;
                case "terminate":
                    NSApplication.shared.terminate(self)
                    result(nil)
                case "canRecordAudio":
                    switch AVCaptureDevice.authorizationStatus(for: .audio) {
                    case .authorized:
                        result(1)
                        break
                    case .notDetermined:
                        result(0)
                        break
                    default:
                        result(-1)
                        break
                    }
                case "requestRecordAudio":
                    AVCaptureDevice.requestAccess(for: .audio, completionHandler: { granted in
                        DispatchQueue.main.async {
                            result(granted)
                        }
                    })
                    break
                case "bumpMouse":
                    var dx = 0
                    var dy = 0

                    if let argMap = call.arguments as? [String: Any] {
                        dx = (argMap["dx"] as? Int) ?? 0
                        dy = (argMap["dy"] as? Int) ?? 0
                    }
                    else if let argList = call.arguments as? [Any] {
                        dx = argList.count >= 1 ? (argList[0] as? Int) ?? 0 : 0
                        dy = argList.count >= 2 ? (argList[1] as? Int) ?? 0 : 0
                    }

                    var mouseLoc: CGPoint

                    if let dummyEvent = CGEvent(source: nil) { // can this ever fail?
                        mouseLoc = dummyEvent.location
                    }
                    else if let screenFrame = NSScreen.screens.first?.frame {
                        // NeXTStep: Origin is lower-left of primary screen, positive is up
                        // Cocoa Core Graphics: Origin is upper-left of primary screen, positive is down
                        let nsMouseLoc = NSEvent.mouseLocation

                        mouseLoc = CGPoint(
                            x: nsMouseLoc.x,
                            y: NSHeight(screenFrame) - nsMouseLoc.y)
                    }
                    else {
                        result(false)
                        break
                    }

                    let newLoc = CGPoint(x: mouseLoc.x + CGFloat(dx), y: mouseLoc.y + CGFloat(dy))

                    CGDisplayMoveCursorToPoint(0, newLoc)

                    // By default, Cocoa suppresses mouse events briefly after a call to warp the
                    // cursor to a new location. This is good if you want to draw the user's
                    // attention to the fact that the mouse is now in a particular location, but
                    // it's bad in this case; we get called as part of the handling of edge
                    // scrolling, which means the mouse is typically still in motion, and we want
                    // the cursor to keep moving smoothly uninterrupted.
                    //
                    // This function's main action is to toggle whether the mouse cursor is
                    // associated with the mouse position, but setting it to true when it's
                    // already true has the side-effect of cancelling this motion suppression.
                    //
                    // However, we must NOT call this when relative mouse mode is active,
                    // as it would break the pointer lock established by enableNativeRelativeMouseMode.
                    if !RelativeMouseState.shared.enabled {
                        CGAssociateMouseAndMouseCursorPosition(1 /* true */)
                    }

                    result(true)

                case "enableNativeRelativeMouseMode":
                    let success = self.enableNativeRelativeMouseMode(channel: channel)
                    result(success)

                case "disableNativeRelativeMouseMode":
                    self.disableNativeRelativeMouseMode()
                    result(true)

                default:
                    result(FlutterMethodNotImplemented)
                }
        })
    }
}

/// remotedisplay: the server app's probe (server-mac/Sources/RemoteDisplayServer/
/// Permissions.swift), the same code; keep the two alike. Info.plist lists its
/// service type under NSBonjourServices, as the server app's does.
///
/// Tells whether this app can actually use the local network — the macOS 15+ "Local
/// Network" privacy control. There is no status API for it, so we advertise a throwaway
/// Bonjour service and try to browse it back: it comes back only when access is allowed.
/// When access is undetermined, starting this is what makes macOS show the prompt
/// (attributed to the app); denied or pending → it times out. The engine's discovery uses
/// UDP broadcast and a port scan, not Bonjour, but they need the same permission, so this
/// is a faithful proxy that needs no computers on the network to test.
final class LocalNetworkProbe {
    private let type = "_rdprobe._udp"
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var completion: ((Bool) -> Void)?
    private var done = false

    /// `allowed` is delivered once, on the main thread.
    func check(timeout: TimeInterval = 4, completion: @escaping (_ allowed: Bool) -> Void) {
        self.completion = completion
        self.done = false
        let name = "rdprobe-\(UInt32.random(in: 0 ..< .max))"

        do {
            let l = try NWListener(using: .udp)
            l.service = NWListener.Service(name: name, type: type)
            l.newConnectionHandler = { $0.cancel() }
            l.start(queue: .global(qos: .utility))
            listener = l
        } catch {
            finish(false)
            return
        }

        let b = NWBrowser(for: .bonjour(type: type, domain: nil), using: NWParameters())
        b.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            let seen = results.contains { r in
                if case let .service(n, t, _, _) = r.endpoint { return n == name && t == self.type }
                return false
            }
            if seen { self.finish(true) }
        }
        b.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.finish(false) }
        }
        b.start(queue: .global(qos: .utility))
        browser = b

        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) { [weak self] in
            self?.finish(false)
        }
    }

    private func finish(_ allowed: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.done else { return }
            self.done = true
            self.listener?.cancel(); self.listener = nil
            self.browser?.cancel(); self.browser = nil
            let c = self.completion; self.completion = nil
            c?(allowed)
        }
    }
}
