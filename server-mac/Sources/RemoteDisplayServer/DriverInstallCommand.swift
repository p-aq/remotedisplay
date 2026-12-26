import Foundation
import Security

/// The shell command that installs Remote Display Microphone as root (decision 0027).
/// The app's bundle belongs to the user, so anything running as the user can change the
/// driver inside it, and root would install that for every user. So root copies the
/// driver to a folder only root can write, checks the copy there, and only then swaps it
/// in. A copy that fails leaves the installed driver as it was.
enum DriverInstallCommand {
    static func quoted(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// This app's team, from its own signature; nil when it's ad-hoc signed.
    static let ownTeam: String? = {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation),
                                            &info) == errSecSuccess
        else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }()

    /// What the driver's signature must say: its identifier and, in a build signed by a
    /// team, that team (the Makefile signs the driver with the app's identity). An ad hoc build
    /// has no team to pin, so there it must be the very driver this build ships: one of the
    /// code directory hashes (one per architecture) the Makefile wrote into the app's Info.plist
    /// (decision 0045). With neither, nil: nothing is installed.
    static func requirement(identifier: String, team: String?, cdhashes: [String]?) -> String? {
        let id = "=identifier \"\(identifier)\""
        if let team {
            return id + " and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
        }
        guard let cdhashes, !cdhashes.isEmpty,
              cdhashes.allSatisfy({ $0.count == 40 && $0.allSatisfy(\.isHexDigit) })
        else { return nil }
        return id + " and (" + cdhashes.map { "cdhash H\"\($0)\"" }.joined(separator: " or ") + ")"
    }

    /// The Info.plist key the Makefile writes in an ad hoc build.
    static let driverPinKey = "RDMicrophoneDriverCDHashes"

    /// In an ad hoc build, the driver's code directory hashes from this app's Info.plist, read
    /// at launch and only if the bundle on disk is still the code that is running: its seal
    /// covers Info.plist, so a bundle changed since launch, or changed and launched without its
    /// signature, gives nil. A whole bundle replaced and re-signed before launch is new code,
    /// with none of this one's privacy permissions; nothing in a bundle the user can write
    /// guards against that (decision 0045).
    static let adHocDriverPin: [String]? = {
        guard ownTeam == nil, let hashes = Bundle.main.object(forInfoDictionaryKey: driverPinKey) as? [String],
              bundleIsRunningCode() else { return nil }
        return hashes.map { $0.lowercased() }
    }()

    /// The app bundle on disk is whole and is the code running now.
    private static func bundleIsRunningCode() -> Bool {
        var me: SecCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
              SecCodeCopySigningInformation(unsafeBitCast(me, to: SecStaticCode.self), [], &info) == errSecSuccess,
              let unique = (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data
        else { return false }
        let hex = unique.map { String(format: "%02x", $0) }.joined()
        var onDisk: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &onDisk) == errSecSuccess, let onDisk,
              SecRequirementCreateWithString("cdhash H\"\(hex)\"" as CFString, [], &requirement) == errSecSuccess
        else { return false }
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode)
        return SecStaticCodeCheckValidity(onDisk, flags, requirement) == errSecSuccess
    }

    /// `staging` is a folder on `destination`'s volume that only root can write, outside
    /// the folder coreaudiod loads from. `restartAudio` is off in tests, and so is `owner`,
    /// as they don't run as root.
    static func install(source: String, destination: String, staging: String, requirement: String,
                        restartAudio: Bool = true, owner: String? = "root:wheel") -> String {
        var lines = [
            "set -e",
            "umask 022",
            "T=$(mktemp -d \(quoted(staging + "/.rd-mic.XXXXXX")))",
            "trap 'rm -rf \"$T\"' EXIT",
            "cp -RX \(quoted(source)) \"$T/driver\"",
            "if find \"$T\" -type l | grep -q .; then echo \"The driver inside this app contains links, so it wasn't installed.\" >&2; exit 1; fi",
        ]
        // The copy's modes would come from the bundle's and from the umask the app was
        // started with, and the user sets both: neither may make root's driver writable.
        if let owner { lines.append("chown -R \(quoted(owner)) \"$T/driver\"") }
        lines += [
            "chmod -R u=rwX,go=rX \"$T/driver\"",
            "codesign --verify --strict -R \(quoted(requirement)) \"$T/driver\" || { echo \"The driver inside this app isn't the one it was built with, so it wasn't installed.\" >&2; exit 1; }",
            "rm -rf \(quoted(destination))",
            "mv \"$T/driver\" \(quoted(destination))",
        ]
        // coreaudiod loads plug-ins only when it starts; `launchctl kickstart` is refused
        // while SIP is on (decision 0013).
        if restartAudio { lines.append("(killall coreaudiod || true)") }
        return lines.joined(separator: "\n")
    }
}
