import AppKit
import Foundation
import UserNotifications

/// A logged-in session, as the engine writes it to rdmc-sessions.json (decision 0045).
struct LiveSession: Equatable, Identifiable {
    /// The engine's connection id: what `rdmcd --close-session` ends.
    let id: Int
    /// "192.168.1.245:37911", as `ServerController.peerAddress` writes lsof's peers.
    let address: String
    /// The name the controller sent: shown only through `ServerController.controllerName`.
    let name: String
    /// control, view, file-transfer, terminal, port-forward or view-camera.
    let kind: String
    let since: Date

    /// What the session can do, in the window's and the notification's words.
    var kindLabel: String {
        switch kind {
        case "control": "screen control"
        case "view": "screen, view only"
        case "file-transfer": "file transfer"
        case "terminal": "terminal"
        case "port-forward": "TCP tunnel"
        case "view-camera": "camera view"
        default: kind
        }
    }

    /// The address without the port, for the notification.
    var host: String {
        if address.hasPrefix("["), let close = address.firstIndex(of: "]") {
            return String(address[address.index(after: address.startIndex)..<close])
        }
        return address.split(separator: ":").first.map(String.init) ?? address
    }

    /// The file's entries, oldest first; an entry that isn't whole is left out.
    static func parse(_ data: Data) -> [LiveSession] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        return obj.compactMap { address, value -> LiveSession? in
            guard let entry = value as? [String: Any],
                  let id = (entry["id"] as? NSNumber)?.intValue,
                  let name = entry["name"] as? String,
                  let kind = entry["kind"] as? String,
                  let since = (entry["since"] as? NSNumber)?.doubleValue
            else { return nil }
            return LiveSession(id: id, address: address, name: name, kind: kind,
                               since: Date(timeIntervalSince1970: since))
        }
        .sorted { ($0.since, $0.id) < ($1.since, $1.id) }
    }
}

/// Posts a notification when a controller logs in (decision 0045). Permission is asked once,
/// when the service is first wanted; if the owner says no, the window and the menu bar icon
/// still show every session.
final class SessionNotifier: NSObject, UNUserNotificationCenterDelegate {
    /// Sessions already announced in this run, by id and login time (ids start over when the
    /// engine does).
    private var announced: Set<String> = []
    private var first = true
    /// Called on the main queue with whether notifications are off for this app.
    var onDenied: (Bool) -> Void = { _ in }

    /// UNUserNotificationCenter needs a real app bundle: `swift run` has none.
    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundlePath.hasSuffix(".app")
            ? UNUserNotificationCenter.current() : nil
    }

    func requestAuthorizationIfUndecided() {
        guard let center else { return }
        center.delegate = self
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else {
                self.report(settings.authorizationStatus)
                return
            }
            center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                NSLog("[remotedisplay] notifications %@", granted ? "allowed" : "not allowed")
                self.report(granted ? .authorized : .denied)
            }
        }
    }

    private func report(_ status: UNAuthorizationStatus) {
        DispatchQueue.main.async { self.onDenied(status == .denied) }
    }

    /// With the sessions the engine just wrote: a notification for each one not seen before.
    /// `name` gives the controller's name as the window shows it.
    func update(_ sessions: [LiveSession], name: (LiveSession) -> String?) {
        let keys = Set(sessions.map(Self.key))
        defer { announced = keys; first = false }
        guard let center else { return }
        center.delegate = self
        for session in sessions where !announced.contains(Self.key(session)) {
            // At the app's launch: sessions that were already open, which no one has been told
            // about, are announced too.
            let content = UNMutableNotificationContent()
            let who = name(session)
            content.title = who.map { "\($0) connected" } ?? "A controller connected"
            content.body = "From \(session.host) · \(session.kindLabel)"
                + (first ? " · since \(Self.time(session.since))" : "")
            content.sound = .default
            let request = UNNotificationRequest(identifier: "session-\(Self.key(session))",
                                                content: content, trigger: nil)
            center.add(request) { error in
                if let error { NSLog("[remotedisplay] notification not posted: %@", error.localizedDescription) }
            }
        }
        // Gone sessions leave Notification Center too: what it lists is who is in.
        let gone = announced.subtracting(keys).map { "session-\($0)" }
        if !gone.isEmpty { center.removeDeliveredNotifications(withIdentifiers: gone) }
    }

    private static func key(_ s: LiveSession) -> String { "\(s.id)-\(Int(s.since.timeIntervalSince1970))" }

    static func time(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateStyle = Calendar.current.isDateInToday(date) ? .none : .short
        f.timeStyle = .short
        return f.string(from: date)
    }

    // Shown while the app's window is in front too: someone connecting is always news.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    // A click opens the window, where each session can be ended.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        DispatchQueue.main.async {
            AppDelegate.shared?.showMainWindow()
            completionHandler()
        }
    }

    /// System Settings' Notifications page for this app.
    static func openSettings() {
        let id = Bundle.main.bundleIdentifier ?? ""
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") {
            NSWorkspace.shared.open(url)
        }
    }
}
