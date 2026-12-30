// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "SanguineMobile",
    platforms: [.iOS("17.4")],
    products: [.library(name: "SanguineMobile", targets: ["SanguineMobile"])],
    targets: [
        .binaryTarget(name: "CSanguine", path: "CSanguine.xcframework"),
        .target(name: "SanguineMobile", dependencies: ["CSanguine"]),
    ]
)
