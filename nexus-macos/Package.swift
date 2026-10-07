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

let settings: [SwiftSetting] = [
    .swiftLanguageMode(.v5),
]

let package = Package(
    name: "Nexus",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Nexus", targets: ["Nexus"]),
        .executable(name: "nexus-cli", targets: ["nexus-cli"]),
        .executable(name: "nexus-bridge-tests", targets: ["nexus-bridge-tests"]),
        .executable(name: "nexus-rd-tests", targets: ["nexus-rd-tests"]),
        .executable(name: "nexus-clipboard-tests", targets: ["nexus-clipboard-tests"]),
        .executable(name: "nexus-file-tests", targets: ["nexus-file-tests"]),
    ],
    targets: [
        .systemLibrary(name: "CNexus", path: "nexus-app/Sources/CNexus"),
        .target(
            name: "NexusFFI",
            dependencies: ["CNexus"],
            path: "nexus-app/Sources/NexusFFI",
            swiftSettings: settings,
            linkerSettings: linkNexus
        ),
        .target(
            name: "NexusCore",
            path: "nexus-app/Sources/NexusCore",
            swiftSettings: settings
        ),
        .target(
            name: "NexusFileTransfer",
            path: "file-transfer/Sources/NexusFileTransfer",
            swiftSettings: settings
        ),
        .target(
            name: "NexusClipboardSync",
            path: "clipboard-sync/Sources/NexusClipboardSync",
            swiftSettings: settings,
            linkerSettings: [.linkedFramework("AppKit")]
        ),
        .target(
            name: "NexusRemoteDesktop",
            path: "remote-desktop/Sources/NexusRemoteDesktop",
            swiftSettings: settings,
            linkerSettings: [
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("VideoToolbox"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("AppKit"),
                .linkedFramework("CoreGraphics"),
            ]
        ),
        .executableTarget(
            name: "Nexus",
            dependencies: ["NexusCore", "NexusFFI", "NexusFileTransfer", "NexusRemoteDesktop", "NexusClipboardSync"],
            path: "nexus-app/Sources/NexusApp",
            swiftSettings: settings,
            linkerSettings: linkNexus + [.linkedFramework("CoreBluetooth")]
        ),
        .executableTarget(
            name: "nexus-cli",
            dependencies: ["NexusFFI"],
            path: "nexus-app/Sources/NexusCLI",
            swiftSettings: settings,
            linkerSettings: linkNexus
        ),
        .executableTarget(
            name: "nexus-bridge-tests",
            dependencies: ["NexusFFI"],
            path: "nexus-app/Tests/NexusBridgeTests",
            swiftSettings: settings,
            linkerSettings: linkNexus
        ),
        .executableTarget(
            name: "nexus-rd-tests",
            dependencies: ["NexusRemoteDesktop"],
            path: "remote-desktop/Tests/FrameAssemblerTests",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "nexus-clipboard-tests",
            dependencies: ["NexusClipboardSync"],
            path: "clipboard-sync/Tests/ClipboardSyncTests",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "nexus-file-tests",
            dependencies: ["NexusFileTransfer"],
            path: "file-transfer/Tests/FileTransferTests",
            swiftSettings: settings
        ),
    ]
)
