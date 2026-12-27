import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Setting up two-factor login (decision 0048): the engine makes a key, this sheet shows it
/// once as a QR code and as text for the owner's authenticator app, and the first code from
/// the app turns it on. Closing the sheet before that leaves things as they were.
struct TwoFactorSheet: View {
    @Environment(ServerController.self) private var c
    @Binding var isPresented: Bool
    /// A key is on already: macOS's owner check comes first, and the new key replaces it.
    let replacing: Bool

    @State private var key: ServerController.TwoFactorKey?
    @State private var qr: NSImage?
    @State private var code = ""
    @State private var working = true
    @State private var message = ""
    @State private var failed = false
    @State private var done = false
    /// The pasteboard's change count after *Copy*: the key is cleared from it when the sheet
    /// closes, or after a minute, if nothing was copied since.
    @State private var copied: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(replacing ? "Set up two-factor login again" : "Set up two-factor login").font(.headline)
            if let key {
                Text("Scan this with an authenticator app: the Passwords app on an iPhone or Mac, or another one. Then type the code it shows.")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(width: 340, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .top, spacing: 14) {
                    if let qr {
                        Image(nsImage: qr).interpolation(.none).resizable()
                            .frame(width: 160, height: 160)
                            .accessibilityLabel("QR code of the key")
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Or enter the key by hand:").font(.caption).foregroundStyle(.secondary)
                        HStack(alignment: .top) {
                            Text(Self.grouped(key.secret))
                                .font(.system(size: 12, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(width: 140, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Button { copy(key.secret) } label: { Image(systemName: "doc.on.doc") }
                                .buttonStyle(.plain)
                                .help("Copy (cleared from the clipboard when this closes, or after a minute)")
                        }
                        Text("\(key.issuer) · \(key.account)\nTime-based, 6 digits, every 30 seconds")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack {
                    TextField("6-digit code", text: $code)
                        .font(.system(size: 15, design: .monospaced))
                        .textFieldStyle(.roundedBorder).frame(width: 120)
                        .onChange(of: code) { _, new in
                            let digits = String(new.filter(\.isNumber).prefix(6))
                            if digits != new { code = digits }
                        }
                        .onSubmit { confirm() }
                        .disabled(working || done)
                }
            }
            if working {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
            } else if !message.isEmpty {
                Text(message).font(.caption)
                    .foregroundStyle(failed ? Color.red : Color.secondary)
                    .frame(width: 340, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(done ? "Close" : "Cancel") { close() }.keyboardShortcut(.cancelAction)
                    .disabled(working && key != nil)
                if !done {
                    Button("Turn On") { confirm() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(working || key == nil || code.count != 6)
                }
            }
        }
        .padding(20)
        .frame(minWidth: 380)
        .onAppear(perform: begin)
        .onDisappear(perform: clearCopied)
    }

    private func begin() {
        working = true; failed = false
        message = replacing ? "Confirm with Touch ID or this Mac's login password…" : "Making a key…"
        c.beginTwoFactor { newKey, error in
            working = false
            guard let newKey else {
                failed = true
                message = error ?? "Could not make a key."
                return
            }
            key = newKey
            qr = Self.qrImage(newKey.url)
            message = replacing
                ? "Until the new key's first code, logins still need codes from the old one."
                : ""
        }
    }

    private func confirm() {
        guard !working, !done, key != nil, code.count == 6 else { return }
        working = true; failed = false; message = "Checking…"
        c.confirmTwoFactor(code: code) { error in
            working = false
            if let error {
                failed = true
                message = error
                code = ""
                if error.contains("start") { key = nil; qr = nil }
            } else {
                done = true
                // The QR code and the key stay off the screen, and the clipboard, from now on.
                key = nil; qr = nil; code = ""
                clearCopied()
                message = "Two-factor login is on. Devices that connect now need the password and a code from your authenticator app."
            }
        }
    }

    private func close() {
        key = nil; qr = nil; code = ""
        clearCopied()
        isPresented = false
    }

    private func copy(_ secret: String) {
        let count = Self.copyConcealed(secret)
        copied = count
        // A session with clipboard sharing on sends the clipboard to its controller: keep the
        // key there no longer than it takes to paste it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { Self.clear(ifStill: count) }
    }

    private func clearCopied() {
        if let copied { Self.clear(ifStill: copied) }
        copied = nil
    }

    /// Empties the clipboard if it still holds what *Copy* put there.
    private static func clear(ifStill count: Int) {
        let pasteboard = NSPasteboard.general
        if pasteboard.changeCount == count { pasteboard.clearContents() }
    }

    /// "ABCD EFGH …": easier to type.
    private static func grouped(_ secret: String) -> String {
        stride(from: 0, to: secret.count, by: 4).map { start -> String in
            let from = secret.index(secret.startIndex, offsetBy: start)
            let to = secret.index(from, offsetBy: 4, limitedBy: secret.endIndex) ?? secret.endIndex
            return String(secret[from..<to])
        }.joined(separator: " ")
    }

    /// Marked concealed for clipboard managers, and kept off Universal Clipboard, as the
    /// password sheet does.
    private static func copyConcealed(_ text: String) -> Int {
        let pasteboard = NSPasteboard.general
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        pasteboard.writeObjects([item])
        return pasteboard.changeCount
    }

    /// The otpauth:// URL as a QR code, made here (CoreImage), never by a web service.
    private static func qrImage(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let rep = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}
