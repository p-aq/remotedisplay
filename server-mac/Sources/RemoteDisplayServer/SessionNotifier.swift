import AppKit
import Foundation
import UserNotifications

/// A session as the engine writes it to rdmc-sessions.json (decision 0045): logged in now, or
/// one of the last that ended (`ended` set).
struct LiveSession: Equatable, Identifiable {
    /// The engine's connection id: what `rdmcd --close-session` ends.
    let id: Int
    /// "192.168.1.245:37911", as `ServerController.peerAddress` writes lsof's peers.
    let address: String
    /// The name the controller sent: shown only through `ServerController.displayName`.
    let name: String
    /// control, view, file-transfer, terminal, port-forward or view-camera.
    let kind: String
    let since: Date
    /// When it ended; nil while it is logged in.
    let ended: Date?

    /// One session in this app's run: ids start over when the engine does, login times don't.
    var key: String { "\(id)-\(Int(since.timeIntervalSince1970))" }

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

    /// "10:02–10:07", or "since 10:02" while logged in.
    var times: String {
        guard let ended else { return "since \(SessionNotifier.time(since))" }
        return "\(SessionNotifier.time(since))–\(SessionNotifier.time(ended))"
    }

    /// The file's two lists, each oldest first; an entry that isn't whole is left out. nil when
    /// the file isn't the engine's.
    static func parse(_ data: Data) -> (live: [LiveSession], ended: [LiveSession])? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let live = obj["sessions"] as? [Any], let ended = obj["ended"] as? [Any]
        else { return nil }
        func entries(_ list: [Any], ended wantEnded: Bool) -> [LiveSession] {
            list.compactMap { value -> LiveSession? in
                guard let entry = value as? [String: Any],
                      let id = (entry["id"] as? NSNumber)?.intValue,
                      let address = entry["address"] as? String,
                      let name = entry["name"] as? String,
                      let kind = entry["kind"] as? String,
                      let since = (entry["since"] as? NSNumber)?.doubleValue
                else { return nil }
                let ended = (entry["ended"] as? NSNumber)?.doubleValue
                guard (ended != nil) == wantEnded else { return nil }
                return LiveSession(id: id, address: address, name: name, kind: kind,
                                   since: Date(timeIntervalSince1970: since),
                                   ended: ended.map { Date(timeIntervalSince1970: $0) })
            }
            .sorted { ($0.since, $0.id) < ($1.since, $1.id) }
        }
        return (entries(live, ended: false), entries(ended, ended: true))
    }
}

extension LiveSession {
    func ending(at date: Date) -> LiveSession {
        LiveSession(id: id, address: address, name: name, kind: kind, since: since, ended: date)
    }
}

/// Follows the engine's two lists from one read to the next (decision 0045): which sessions
/// started, which ended (in the engine's list, or gone with an engine that stopped or restarted
/// in between, as of the last read that had them), which came and went between two reads, and
/// which had ended before the app started. Pure, so tests can drive it.
struct SessionTracker {
    /// When this app started: what ended before is no news to tell.
    let appStart: Date

    init(appStart: Date = Date()) { self.appStart = appStart }

    struct Changes: Equatable {
        /// Logged in since the last read; at the first read, every open session.
        var started: [LiveSession] = []
        /// Seen logged in before, ended now.
        var ended: [LiveSession] = []
        /// Ended before any read saw them logged in.
        var cameAndWent: [LiveSession] = []
        /// Ended before this app started. For the window only: an app started again would
        /// otherwise repeat what it told the last time.
        var before: [LiveSession] = []
        var isEmpty: Bool { started.isEmpty && ended.isEmpty && cameAndWent.isEmpty && before.isEmpty }
    }

    /// The last read's logged-in sessions, by key, with when they were last seen.
    private var live: [String: (session: LiveSession, seen: Date)] = [:]
    /// Ended sessions already reported, by key (an ended session stays in the engine's list
    /// for 20 more ends).
    private var reported: Set<String> = []

    /// With a read of the engine's file. Only a read that worked: a failed one must not end
    /// the open sessions.
    mutating func read(live nowLive: [LiveSession], ended nowEnded: [LiveSession], at now: Date) -> Changes {
        var changes = Changes()
        let liveKeys = Set(nowLive.map(\.key))
        let endedKeys = Set(nowEnded.map(\.key))
        for session in nowEnded where !reported.contains(session.key) {
            if live[session.key] != nil {
                changes.ended.append(session)
            } else if let ended = session.ended, ended < appStart.addingTimeInterval(-1) {
                changes.before.append(session)
            } else {
                changes.cameAndWent.append(session)
            }
        }
        // Gone from both lists: the engine stopped or restarted, and with it the session.
        for (key, last) in live where !liveKeys.contains(key) && !endedKeys.contains(key) {
            changes.ended.append(last.session.ending(at: last.seen))
        }
        changes.ended.sort { ($0.since, $0.id) < ($1.since, $1.id) }
        changes.started = nowLive.filter { live[$0.key] == nil }
        reported = endedKeys
        live = Dictionary(nowLive.map { ($0.key, ($0, now)) }, uniquingKeysWith: { a, _ in a })
        return changes
    }

    /// The service was turned off or the app quits: whatever was open ended now.
    mutating func stopped(at now: Date) -> Changes {
        var changes = Changes()
        changes.ended = live.values.map { $0.session.ending(at: now) }
            .sorted { ($0.since, $0.id) < ($1.since, $1.id) }
        live = [:]
        reported = []
        return changes
    }
}

/// Tells the owner about each session (decision 0045): a notification when it starts, the same
/// notification changed to "was connected" with its times when it ends, and one for a session
/// that started and ended between two reads. They stay in Notification Center, so an owner who
/// was away finds them. Permission is asked once, when the service is first wanted; if the
/// owner says no, the window and the menu bar icon still show every session.
final class SessionNotifier: NSObject, UNUserNotificationCenterDelegate {
    /// macOS's answer for this app, read again every 10 s: the owner can change it in System
    /// Settings at any time. nil until known.
    private var status: UNAuthorizationStatus?
    private var statusReadAt: Date?
    /// What happened before macOS answered, told once it has (at most the last 20).
    private var waiting: [SessionTracker.Changes] = []
    /// When the app started: a session open since before says since when.
    var appStart = Date()
    /// Called on the main queue with whether notifications are off for this app.
    var onDenied: (Bool) -> Void = { _ in }
    /// The controller's name as the window shows it.
    var name: (LiveSession) -> String? = { _ in nil }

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

    /// On the main queue, at each read of the engine's file.
    func readStatusIfDue() {
        guard let center, statusReadAt.map({ Date().timeIntervalSince($0) > 10 }) ?? true else { return }
        statusReadAt = Date()
        center.getNotificationSettings { settings in self.report(settings.authorizationStatus) }
    }

    private func report(_ status: UNAuthorizationStatus) {
        DispatchQueue.main.async {
            self.status = status
            self.onDenied(status == .denied)
            if status != .notDetermined {
                let waiting = self.waiting
                self.waiting = []
                for changes in waiting { self.tell(changes) }
            }
        }
    }

    /// Notifications for what the tracker found.
    func tell(_ changes: SessionTracker.Changes) {
        guard let center, !(changes.started + changes.ended + changes.cameAndWent).isEmpty else { return }
        center.delegate = self
        guard let status, status != .notDetermined else {
            waiting = Array((waiting + [changes]).suffix(20))
            return
        }
        guard [.authorized, .provisional].contains(status) else { return }
        // Open since before the app started: no one has been told, so since when.
        for session in changes.started { post(session, sound: true, showTimes: session.since < appStart) }
        // The same notification, quietly, with its end.
        for session in changes.ended { post(session, sound: false, showTimes: true) }
        let news = changes.cameAndWent
        if news.count <= 3 {
            for session in news { post(session, sound: true, showTimes: true) }
        } else {
            // A burst (a tunnel opens a session per connection): one notification for it.
            let content = UNMutableNotificationContent()
            let names = Set(news.compactMap(name)).sorted()
            content.title = "\(news.count) sessions came and went"
            content.body = (names.isEmpty ? "" : names.joined(separator: ", ") + " · ")
                + "from " + Set(news.map(\.host)).sorted().joined(separator: ", ")
                + " · \(Self.time(news[0].since))–\(Self.time(news.compactMap(\.ended).max() ?? news[0].since))"
            content.sound = .default
            add(UNNotificationRequest(identifier: "burst-\(news[0].key)", content: content, trigger: nil))
        }
    }

    private func post(_ session: LiveSession, sound: Bool, showTimes: Bool) {
        let content = UNMutableNotificationContent()
        let who = name(session)
        if session.ended == nil {
            content.title = who.map { "\($0) connected" } ?? "A controller connected"
            content.body = "From \(session.host) · \(session.kindLabel)" + (showTimes ? " · \(session.times)" : "")
        } else {
            content.title = who.map { "\($0) was connected" } ?? "A controller was connected"
            content.body = "From \(session.host) · \(session.kindLabel) · \(session.times)"
        }
        if sound { content.sound = .default }
        // The same identifier: the end replaces the start in Notification Center.
        add(UNNotificationRequest(identifier: "session-\(session.key)", content: content, trigger: nil))
    }

    private func add(_ request: UNNotificationRequest) {
        center?.add(request) { error in
            if let error { NSLog("[remotedisplay] notification not posted: %@", error.localizedDescription) }
        }
    }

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
