// swift-tools-version: 6.0
import Foundation
import PackageDescription

let nexusLibrary = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appendingPathComponent("target/release")
    .path

let linkNexus: [LinkerSetting] = [
    .linkedLibrary("iconv"),
    .unsafeFlags(["-L", nexusLibrary, "-lnexus_ffi"]),
]

// Release builds of this package turn on -enable-testing for every target.
// Command Line Tools otherwise compiles the check runner with testability and
// then refuses the release NexusCore module ("built without -enable-testing").
let settings: [SwiftSetting] = [
    .swiftLanguageMode(.v5),
    .unsafeFlags(["-enable-testing"], .when(configuration: .release)),
]

let package = Package(
    name: "Nexus",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Nexus", targets: ["Nexus"]),
        .executable(name: "nexus-cli", targets: ["nexus-cli"]),
        .executable(name: "nexus-tests", targets: ["nexus-tests"]),
        .executable(name: "nexus-bridge-tests", targets: ["nexus-bridge-tests"]),
    ],
    targets: [
        .systemLibrary(name: "CNexus", path: "Sources/CNexus"),
        .target(
            name: "NexusFFI",
            dependencies: ["CNexus"],
            path: "Sources/NexusFFI",
            swiftSettings: settings,
            linkerSettings: linkNexus
        ),
        .target(
            name: "NexusCore",
            path: "Sources/NexusCore",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "Nexus",
            dependencies: ["NexusCore", "NexusFFI"],
            path: "Sources/NexusApp",
            swiftSettings: settings,
            linkerSettings: linkNexus + [.linkedFramework("CoreBluetooth")]
        ),
        .executableTarget(
            name: "nexus-cli",
            dependencies: ["NexusFFI"],
            path: "Sources/NexusCLI",
            swiftSettings: settings,
            linkerSettings: linkNexus
        ),
        .executableTarget(
            name: "nexus-tests",
            dependencies: ["NexusCore"],
            path: "Tests/NexusCoreTests",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "nexus-bridge-tests",
            dependencies: ["NexusFFI"],
            path: "Tests/NexusBridgeTests",
            swiftSettings: settings,
            linkerSettings: linkNexus
        ),
    ]
)
