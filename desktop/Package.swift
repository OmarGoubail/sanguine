// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "SanguineDesktop",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Sanguine", targets: ["Sanguine"]),
        .executable(name: "sanguine-check", targets: ["sanguine-check"]),
    ],
    targets: [
        // Engine process, library store, EPUB metadata and server sync. No UI.
        .target(name: "SanguineCore"),
        // The AppKit/SwiftUI reader.
        .executableTarget(name: "Sanguine", dependencies: ["SanguineCore"]),
        // Headless checks of the core against a desk executable and, optionally, a test server.
        .executableTarget(name: "sanguine-check", dependencies: ["SanguineCore"]),
    ]
)
