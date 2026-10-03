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
// then refuses the release NearbyDropCore module ("built without -enable-testing").
let settings: [SwiftSetting] = [
    .swiftLanguageMode(.v5),
    .unsafeFlags(["-enable-testing"], .when(configuration: .release)),
]

let package = Package(
    name: "MacAirDrop",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Nexus", targets: ["NearbyDrop"]),
        .executable(name: "nearbydrop-cli", targets: ["nearbydrop-cli"]),
        .executable(name: "nearbydrop-tests", targets: ["nearbydrop-tests"]),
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
            name: "NearbyDropCore",
            path: "Sources/NearbyDropCore",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "NearbyDrop",
            dependencies: ["NearbyDropCore", "NexusFFI"],
            path: "Sources/NearbyDropApp",
            swiftSettings: settings,
            linkerSettings: linkNexus
        ),
        .executableTarget(
            name: "nearbydrop-cli",
            dependencies: ["NexusFFI"],
            path: "Sources/NearbyDropCLI",
            swiftSettings: settings,
            linkerSettings: linkNexus
        ),
        .executableTarget(
            name: "nearbydrop-tests",
            dependencies: ["NearbyDropCore"],
            path: "Tests/NearbyDropCoreTests",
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
