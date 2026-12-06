// swift-tools-version: 6.0
import PackageDescription

// Platform-independent core of JARVIS: path safety, scanning, planning, journaling,
// undo and command parsing. Foundation only, so it compiles and is tested on Linux
// (cloud sessions) and macOS (CI). No UIKit / SwiftUI / Speech / FoundationModels here.
let package = Package(
    name: "JarvisCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "JarvisCore", targets: ["JarvisCore"]),
    ],
    targets: [
        .target(name: "JarvisCore"),
        .testTarget(name: "JarvisCoreTests", dependencies: ["JarvisCore"]),
    ],
    swiftLanguageModes: [.v6]
)
