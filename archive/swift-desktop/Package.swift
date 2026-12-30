// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "SanguineDesktop",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Sanguine", targets: ["Sanguine"]),
        .executable(name: "sanguine-check", targets: ["sanguine-check"]),
        .executable(name: "sanguine-access-check", targets: ["sanguine-access-check"]),
        .executable(name: "sanguine-agent-check", targets: ["sanguine-agent-check"]),
    ],
    targets: [
        // Engine process, library store, EPUB metadata and server sync. No UI.
        .target(name: "SanguineCore"),
        // The AppKit/SwiftUI reader.
        .executableTarget(name: "Sanguine", dependencies: ["SanguineCore"]),
        // Headless checks of the core against a desk executable and, optionally, a test server.
        .executableTarget(name: "sanguine-check", dependencies: ["SanguineCore"]),
        // Journal storage and export: no engine, no server.
        .testTarget(name: "SanguineCoreTests", dependencies: ["SanguineCore"]),
        // Headless checks of device pairing and agent grants. Offline, or against a disposable loopback server.
        .executableTarget(name: "sanguine-access-check", dependencies: ["SanguineCore"]),
        // Headless checks of owner review for agent drafts against a desk executable and, optionally, a test server.
        .executableTarget(name: "sanguine-agent-check", dependencies: ["SanguineCore"]),
    ]
)
