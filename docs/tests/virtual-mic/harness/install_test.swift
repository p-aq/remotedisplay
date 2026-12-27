// rd-mic-install-test: the command Remote Display Server runs as root to install Remote
// Display Microphone (server-mac/Sources/RemoteDisplayServer/DriverInstallCommand.swift),
// run here without root on scratch folders, with the audio restart left out. Needs no
// admin, driver or permission: `make install-test`.

import Foundation

@main
enum InstallTest {
    static var failures = 0
    static let fm = FileManager.default
    static let root = NSTemporaryDirectory() + "rd-mic-install-test-\(getpid())"
    static let id = "app.remotedisplay.test.mic"

    static func run(_ path: String, _ args: [String]) -> (status: Int32, output: String) {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = pipe
        p.standardError = pipe
        try! p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    /// A driver-shaped bundle holding `marker`, signed ad hoc as `identifier`.
    static func makeDriver(_ name: String, marker: String, identifier: String = id) -> String {
        let bundle = root + "/" + name
        try! fm.createDirectory(atPath: bundle + "/Contents/MacOS", withIntermediateDirectories: true)
        try! fm.copyItem(atPath: "/usr/bin/true", toPath: bundle + "/Contents/MacOS/driver")
        let plist = ["CFBundleIdentifier": identifier, "CFBundleExecutable": "driver", "CFBundleVersion": marker,
                     "CFBundlePackageType": "BNDL"]
        (plist as NSDictionary).write(toFile: bundle + "/Contents/Info.plist", atomically: true)
        let signed = run("/usr/bin/codesign", ["--sign", "-", "--identifier", identifier, "--force", bundle])
        precondition(signed.status == 0, signed.output)
        return bundle
    }

    /// The bundle's code directory hash for each architecture, as the server's Makefile pins
    /// them in an ad hoc build (`codesign --verify` checks every one).
    static func cdhashes(_ bundle: String) -> [String] {
        let archs = run("/usr/bin/lipo", ["-archs", bundle + "/Contents/MacOS/driver"]).output
            .split(whereSeparator: \.isWhitespace).map(String.init)
        return archs.compactMap { arch in
            run("/usr/bin/codesign", ["-d", "-vvv", "--arch", arch, bundle]).output
                .split(separator: "\n").first { $0.hasPrefix("CDHash=") }
                .map { String($0.dropFirst("CDHash=".count)) }
        }
    }

    /// The requirement an ad hoc build gives root: the identifier and the bundle's own hashes.
    static func pin(_ bundle: String) -> String {
        DriverInstallCommand.requirement(identifier: id, team: nil, cdhashes: cdhashes(bundle))!
    }

    static func installed(_ destination: String) -> String {
        (NSDictionary(contentsOfFile: destination + "/Contents/Info.plist")?["CFBundleVersion"] as? String) ?? "nothing"
    }

    /// Installs `source` over a driver marked "old", reports what is there afterwards and
    /// returns where it is.
    @discardableResult
    static func check(_ name: String, source: String, requirement: String? = nil, expect: String, saying: String = "") -> String {
        let hal = root + "/hal-" + name.replacingOccurrences(of: " ", with: "-"), staging = hal + "-staging"
        try! fm.createDirectory(atPath: staging, withIntermediateDirectories: true)
        try! fm.createDirectory(atPath: hal, withIntermediateDirectories: true)
        let destination = hal + "/RemoteDisplayMicrophone.driver"
        try! fm.copyItem(atPath: makeDriver("old-" + name.replacingOccurrences(of: " ", with: "-"), marker: "old"), toPath: destination)
        let command = DriverInstallCommand.install(
            source: source, destination: destination, staging: staging,
            requirement: requirement ?? pin(source), restartAudio: false,
            owner: nil)
        let r = run("/bin/sh", ["-c", command])
        let now = installed(destination)
        let left = (try? fm.contentsOfDirectory(atPath: staging)) ?? []
        let pass = now == expect && (r.status == 0) == (expect == "new") && left.isEmpty && (saying.isEmpty || r.output.contains(saying))
        print(name.padding(toLength: 30, withPad: " ", startingAt: 0) + " " + (pass ? "PASS" : "FAIL")
            + "  installed: \(now)" + (r.status == 0 ? "" : "; refused") + (left.isEmpty ? "" : "; staging not empty"))
        if !pass {
            failures += 1
            print(r.output)
        }
        return destination
    }

    static func main() {
        try! fm.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: root) }

        check("a whole driver", source: makeDriver("good", marker: "new"), expect: "new")
        check("a path with quotes and spaces", source: makeDriver("it's a \"good\" one", marker: "new"), expect: "new")

        // Pinned as the build pins it, then changed.
        let changed = makeDriver("changed", marker: "new")
        let changedPin = pin(changed)
        try! Data("payload".utf8).write(to: URL(fileURLWithPath: changed + "/Contents/MacOS/driver"))
        check("code changed after signing", source: changed, requirement: changedPin, expect: "old",
              saying: "isn't the one it was built with")

        let linked = makeDriver("linked", marker: "new")
        let linkedPin = pin(linked)
        try! fm.removeItem(atPath: linked + "/Contents/MacOS/driver")
        try! fm.createSymbolicLink(atPath: linked + "/Contents/MacOS/driver", withDestinationPath: "/usr/bin/true")
        check("code replaced by a link", source: linked, requirement: linkedPin, expect: "old", saying: "contains links")

        check("another program's signature", source: makeDriver("other", marker: "new", identifier: "com.example.other"),
              expect: "old", saying: "isn't the one it was built with")
        check("no team where one is required", source: makeDriver("adhoc", marker: "new"),
              requirement: DriverInstallCommand.requirement(identifier: id, team: "ABCDE12345", cdhashes: nil)!, expect: "old",
              saying: "isn't the one it was built with")
        check("the app's driver is missing", source: root + "/nowhere.driver",
              requirement: pin(makeDriver("pinned", marker: "new")), expect: "old")

        // Ad hoc (decision 0045): only the driver this build pinned.
        let rebuilt = makeDriver("rebuilt", marker: "new")
        let pinnedBefore = pin(rebuilt)
        let plist = NSMutableDictionary(contentsOfFile: rebuilt + "/Contents/Info.plist")!
        plist["CFBundleGetInfoString"] = "changed and signed again"
        plist.write(toFile: rebuilt + "/Contents/Info.plist", atomically: true)
        precondition(run("/usr/bin/codesign", ["--sign", "-", "--identifier", id, "--force", rebuilt]).status == 0)
        check("signed again after the build", source: rebuilt, requirement: pinnedBefore, expect: "old",
              saying: "isn't the one it was built with")
        check("another build's pin", source: makeDriver("unpinned", marker: "new"),
              requirement: pin(makeDriver("pinned-elsewhere", marker: "other")), expect: "old",
              saying: "isn't the one it was built with")
        let twoArchs = makeDriver("two-archs", marker: "new")
        check("a pin among others", source: twoArchs,
              requirement: DriverInstallCommand.requirement(identifier: id, team: nil,
                                                            cdhashes: [String(repeating: "0", count: 40)] + cdhashes(twoArchs)),
              expect: "new")
        let noPin = [nil, [], ["not-a-hash"], [String(repeating: "g", count: 40)]].allSatisfy {
            DriverInstallCommand.requirement(identifier: id, team: nil, cdhashes: $0) == nil
        }
        print("no pin, no requirement".padding(toLength: 30, withPad: " ", startingAt: 0) + " " + (noPin ? "PASS" : "FAIL"))
        if !noPin { failures += 1 }

        // Whatever started the app chose its umask; under 0 the bundle's files are writable by all.
        let mask = umask(0)
        let driver = check("under a umask of 0", source: makeDriver("loose", marker: "new"), expect: "new")
        umask(mask)
        let writable = ([driver] + (fm.subpaths(atPath: driver) ?? []).map { driver + "/" + $0 }).filter { path in
            let mode = (try? fm.attributesOfItem(atPath: path)[.posixPermissions] as? Int) ?? 0o777
            return mode & 0o022 != 0
        }
        print("only its owner can write it".padding(toLength: 30, withPad: " ", startingAt: 0) + " " + (writable.isEmpty ? "PASS" : "FAIL"))
        if !writable.isEmpty {
            failures += 1
            print(writable.joined(separator: "\n"))
        }

        let pinned = DriverInstallCommand.requirement(identifier: "app.remotedisplay.server.mic", team: "ABCDE12345", cdhashes: nil)
        let expected = "=identifier \"app.remotedisplay.server.mic\" and anchor apple generic and certificate leaf[subject.OU] = \"ABCDE12345\""
        print("the requirement for a team".padding(toLength: 30, withPad: " ", startingAt: 0) + " " + (pinned == expected ? "PASS" : "FAIL"))
        if pinned != expected { failures += 1 }

        print(failures == 0 ? "All checks passed." : "\(failures) check(s) failed.")
        exit(failures == 0 ? 0 : 1)
    }
}
