// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "RemoteDisplayServer",
    // macOS 15, as the engine it bundles (decision 0038). A string: .v15 needs tools 6.0.
    platforms: [.macOS("15.0")],
    targets: [
        .executableTarget(
            name: "RemoteDisplayServer",
            path: "Sources/RemoteDisplayServer",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("SystemExtensions"),
            ]
        )
    ]
)
