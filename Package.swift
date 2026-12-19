// swift-tools-version: 5.10
import PackageDescription
import Foundation

// Some stand-alone macOS toolchains ship Testing macros outside SwiftPM's default search path.
let testingPlugins = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
let testSettings: [SwiftSetting] = FileManager.default.fileExists(atPath: testingPlugins + "/libTestingMacros.dylib")
    ? [.unsafeFlags(["-plugin-path", testingPlugins])] : []

let package = Package(
    name: "AI4Paper",
    platforms: [.macOS("15.0")],
    targets: [
        .executableTarget(name: "AI4Paper"),
        .testTarget(name: "AI4PaperTests", dependencies: ["AI4Paper"], swiftSettings: testSettings)
    ]
)
