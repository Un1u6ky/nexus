// swift-tools-version: 6.0
import Foundation
import PackageDescription

// Packaging links the universal archive. Development builds use the native Cargo output.
let nexusLibrary = ProcessInfo.processInfo.environment["NEXUS_FFI_ARCHIVE"] ?? URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appendingPathComponent("target/release/libnexus_ffi.a")
    .path

// The static archive by its path: with `-lnexus_ffi` the linker takes libnexus_ffi.dylib from the same
// folder, and the app then loads the core from target/release instead of carrying it in the bundle.
let linkNexus: [LinkerSetting] = [
    .linkedLibrary("iconv"),
    .linkedFramework("Security"),
    .linkedFramework("CoreFoundation"),
    .unsafeFlags([nexusLibrary]),
]

let settings: [SwiftSetting] = [
    .swiftLanguageMode(.v5),
]

let package = Package(
    name: "Nexus",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Nexus", targets: ["Nexus"]),
        .executable(name: "NexusHeadset", targets: ["NexusHeadset"]),
        .executable(name: "nexus-cli", targets: ["nexus-cli"]),
        .executable(name: "nexus-bridge-tests", targets: ["nexus-bridge-tests"]),
        .executable(name: "nexus-rd-tests", targets: ["nexus-rd-tests"]),
        .executable(name: "nexus-clipboard-tests", targets: ["nexus-clipboard-tests"]),
        .executable(name: "nexus-file-tests", targets: ["nexus-file-tests"]),
        .executable(name: "nexus-feature-tests", targets: ["nexus-feature-tests"]),
        .executable(name: "nexus-pointer-tests", targets: ["nexus-pointer-tests"]),
        .executable(name: "nexus-camera-tests", targets: ["nexus-camera-tests"]),
        .executable(name: "nexus-audio-tests", targets: ["nexus-audio-tests"]),
        .executable(name: "nexus-battery-tests", targets: ["nexus-battery-tests"]),
        .executable(name: "nexus-device-context-tests", targets: ["nexus-device-context-tests"]),
        .executable(name: "nexus-approval-tests", targets: ["nexus-approval-tests"]),
        .executable(name: "nexus-direct-tests", targets: ["nexus-direct-tests"]),
        .executable(name: "nexus-find-tests", targets: ["nexus-find-tests"]),
        .executable(name: "nexus-vd-tests", targets: ["nexus-vd-tests"]),
        .executable(name: "nexus-handoff-tests", targets: ["nexus-handoff-tests"]),
        .executable(name: "nexus-notifications-tests", targets: ["nexus-notifications-tests"]),
        .executable(name: "nexus-calls-tests", targets: ["nexus-calls-tests"]),
        .executable(name: "nexus-headset-tests", targets: ["nexus-headset-tests"]),
        .executable(name: "nexus-messages-tests", targets: ["nexus-messages-tests"]),
        .executable(name: "nexus-device-control-tests", targets: ["nexus-device-control-tests"]),
        .executable(name: "nexus-media-control-tests", targets: ["nexus-media-control-tests"]),
        .executable(name: "nexus-presence-tests", targets: ["nexus-presence-tests"]),
        .executable(name: "nexus-photos-tests", targets: ["nexus-photos-tests"]),
        .executable(name: "nexus-contacts-tests", targets: ["nexus-contacts-tests"]),
        .executable(name: "nexus-calendar-tests", targets: ["nexus-calendar-tests"]),
        .executable(name: "nexus-streaming-tests", targets: ["nexus-streaming-tests"]),
        .executable(name: "nexus-update-tests", targets: ["nexus-update-tests"]),
        .executable(name: "nexus-web-tests", targets: ["nexus-web-tests"]),
        .executable(name: "nexus-uninstall-tests", targets: ["nexus-uninstall-tests"]),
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
            dependencies: ["NexusCore"],
            path: "features/file-transfer/Sources/NexusFileTransfer",
            swiftSettings: settings,
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
            ]
        ),
        .target(
            name: "NexusClipboardSync",
            dependencies: ["NexusCore"],
            path: "features/clipboard-sync/Sources/NexusClipboardSync",
            swiftSettings: settings,
            linkerSettings: [.linkedFramework("AppKit")]
        ),
        .target(name: "NexusActivityHandoff", dependencies: ["NexusCore"], path: "features/activity-handoff/Sources/NexusActivityHandoff", swiftSettings: settings, linkerSettings: [.linkedFramework("AppKit")]),
        .target(
            name: "NexusRemoteCamera",
            dependencies: ["NexusCore"],
            path: "features/remote-camera/Sources/NexusRemoteCamera",
            swiftSettings: settings,
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("VideoToolbox"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("CoreImage"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
            ]
        ),
        .target(
            name: "NexusUninstall",
            path: "features/uninstall/Sources/NexusUninstall",
            swiftSettings: settings,
            linkerSettings: [.linkedFramework("ServiceManagement")]
        ),
        .target(
            name: "NexusRemoteAudio",
            dependencies: ["NexusCore", "NexusUninstall"],
            path: "features/remote-audio/Sources/NexusRemoteAudio",
            swiftSettings: settings,
            linkerSettings: [.linkedFramework("AVFoundation")]
        ),
        .target(
            name: "CVirtualDisplay",
            path: "features/virtual-display/Sources/CVirtualDisplay",
            cSettings: [.unsafeFlags(["-fobjc-arc"])],
            linkerSettings: [.linkedFramework("CoreGraphics"), .linkedFramework("Foundation")]
        ),
        .target(
            name: "NexusVirtualDisplay",
            dependencies: ["CVirtualDisplay", "NexusRemoteDesktop"],
            path: "features/virtual-display/Sources/NexusVirtualDisplay",
            swiftSettings: settings,
            linkerSettings: [.linkedFramework("ScreenCaptureKit"), .linkedFramework("AppKit")]
        ),
        .target(name: "NexusMediaStreaming", dependencies: ["NexusCore", "NexusDeviceControl"], path: "features/media-streaming/Sources/NexusMediaStreaming", swiftSettings: settings, linkerSettings: [.linkedFramework("ScreenCaptureKit"), .linkedFramework("CoreMedia"), .linkedFramework("AVFoundation")]),
        .target(name: "NexusNotifications", dependencies: ["NexusCore"], path: "features/notifications/Sources/NexusNotifications", swiftSettings: settings, linkerSettings: [.linkedFramework("UserNotifications")]),
        .target(name: "NexusCalls", dependencies: ["NexusCore"], path: "features/calls/Sources/NexusCalls", swiftSettings: settings),
        .target(name: "HeadsetWire", path: "features/calls/Sources/HeadsetWire", swiftSettings: settings),
        .target(name: "HeadsetLaunch", path: "features/calls/Sources/HeadsetLaunch", publicHeadersPath: "."),
        .target(
            name: "NexusPhoneHeadset", dependencies: ["HeadsetWire"],
            path: "features/calls/Sources/NexusPhoneHeadset", swiftSettings: settings,
            linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("CoreBluetooth")]
        ),
        .executableTarget(
            name: "NexusHeadset", dependencies: ["HeadsetWire"],
            path: "features/calls/Sources/NexusHeadset", swiftSettings: settings,
            linkerSettings: [.linkedFramework("IOBluetooth")]
        ),
        .target(name: "NexusMessages", dependencies: ["NexusCore"], path: "features/messages/Sources/NexusMessages", swiftSettings: settings),
        .target(
            name: "NexusDeviceContext",
            dependencies: ["NexusBattery", "NexusCore"],
            path: "features/device-context/Sources/NexusDeviceContext",
            swiftSettings: settings
        ),
        .target(
            name: "NexusSecureApproval",
            path: "features/secure-approval/Sources/NexusSecureApproval",
            swiftSettings: settings,
            linkerSettings: [.linkedFramework("LocalAuthentication")]
        ),
        .target(name: "NexusRemoteInput", dependencies: ["NexusCore", "NexusRemoteDesktop"], path: "features/remote-input/Sources/NexusRemoteInput", swiftSettings: settings),
        .testTarget(name: "RemoteInputTests", dependencies: ["NexusRemoteInput"], path: "features/remote-input/Tests"),
        .target(name: "NexusDeviceControl", dependencies: ["NexusCore"], path: "features/device-control/Sources/NexusDeviceControl", swiftSettings: settings, linkerSettings: [.linkedFramework("CoreAudio"), .linkedFramework("AudioToolbox"), .linkedFramework("ApplicationServices"), .linkedFramework("AppKit")]),
        .target(name: "NexusQuietMode", dependencies: ["NexusCore"], path: "features/quiet-mode/Sources/NexusQuietMode", swiftSettings: settings),
        .testTarget(name: "QuietModeTests", dependencies: ["NexusQuietMode"], path: "features/quiet-mode/Tests"),
        .target(name: "NexusPresence", dependencies: ["NexusCore"], path: "features/presence/Sources/NexusPresence", swiftSettings: settings, linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("CoreGraphics")]),
        .target(
            name: "NexusAppUpdate",
            dependencies: ["NexusFFI"],
            path: "features/app-update/Sources/NexusAppUpdate",
            swiftSettings: settings,
            linkerSettings: [.linkedFramework("Security")]
        ),
        .target(
            name: "NexusBattery",
            path: "features/battery/Sources/NexusBattery",
            swiftSettings: settings,
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        .target(name: "NexusPhotoLibrary", dependencies: ["NexusCore"], path: "features/photo-library/Sources/NexusPhotoLibrary", swiftSettings: settings, linkerSettings: [.linkedFramework("AppKit")]),
        .target(name: "NexusContacts", dependencies: ["NexusCore"], path: "features/contacts/Sources/NexusContacts", swiftSettings: settings),
        .target(name: "NexusCalendar", dependencies: ["NexusCore"], path: "features/calendar/Sources/NexusCalendar", swiftSettings: settings),
        .target(name: "NexusMediaControl", dependencies: ["NexusCore"], path: "features/media-control/Sources/NexusMediaControl", swiftSettings: settings, linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("ApplicationServices")]),
        .target(
            name: "NexusWeb",
            dependencies: ["NexusFFI", "NexusCore", "NexusRemoteDesktop", "NexusRemoteAudio", "NexusRemoteCamera", "NexusMediaStreaming", "NexusVirtualDisplay"],
            path: "features/web/Sources/NexusWeb",
            swiftSettings: settings,
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreImage"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("VideoToolbox"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ApplicationServices"),
            ]
        ),
        .testTarget(
            name: "WebTests",
            dependencies: ["NexusWeb", "NexusFFI"],
            path: "features/web/Tests",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "nexus-web-tests",
            dependencies: ["NexusWeb", "NexusFFI", "NexusCore"],
            path: "features/web/TestsRuntime",
            swiftSettings: settings,
            linkerSettings: linkNexus
        ),
        .target(
            name: "NexusDirect",
            dependencies: ["NexusFFI"],
            path: "features/direct/Sources/NexusDirect",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "nexus-direct-tests",
            dependencies: ["NexusDirect", "NexusFFI"],
            path: "features/direct/Tests/DirectTests",
            swiftSettings: settings
        ),
        .target(
            name: "NexusFindDevice",
            dependencies: ["NexusCore"],
            path: "features/find-device/Sources/NexusFindDevice",
            swiftSettings: settings,
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
            ]
        ),
        .target(
            name: "NexusSharedPointer",
            dependencies: ["NexusCore"],
            path: "features/shared-pointer/Sources/NexusSharedPointer",
            swiftSettings: settings,
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ApplicationServices"),
            ] + linkNexus
        ),
        .target(
            name: "NexusFeatureMenu",
            dependencies: ["NexusCore"],
            path: "nexus-app/Sources/NexusFeatureMenu",
            swiftSettings: settings
        ),
        .target(
            name: "NexusRemoteDesktop",
            path: "features/remote-desktop/Sources/NexusRemoteDesktop",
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
            dependencies: ["HeadsetLaunch", "HeadsetWire", "NexusPhoneHeadset", "NexusCore", "NexusBattery", "NexusFFI", "NexusDirect", "NexusFileTransfer", "NexusRemoteDesktop", "NexusClipboardSync", "NexusSharedPointer", "NexusFeatureMenu", "NexusRemoteCamera", "NexusRemoteAudio", "NexusFindDevice", "NexusDeviceContext", "NexusSecureApproval", "NexusVirtualDisplay", "NexusActivityHandoff", "NexusMediaStreaming", "NexusNotifications", "NexusCalls", "NexusMessages", "NexusDeviceControl", "NexusQuietMode", "NexusPresence", "NexusPhotoLibrary", "NexusContacts", "NexusCalendar", "NexusMediaControl", "NexusAppUpdate", "NexusUninstall", "NexusRemoteInput", "NexusWeb"],
            path: "nexus-app/Sources/NexusApp",
            swiftSettings: settings,
            linkerSettings: linkNexus + [
                .linkedFramework("CoreBluetooth"),
            ]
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
            path: "features/remote-desktop/Tests/FrameAssemblerTests",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "nexus-clipboard-tests",
            dependencies: ["NexusClipboardSync"],
            path: "features/clipboard-sync/Tests/ClipboardSyncTests",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "nexus-file-tests",
            dependencies: ["NexusFileTransfer", "NexusCore"],
            path: "features/file-transfer/Tests/FileTransferTests",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "nexus-pointer-tests",
            dependencies: ["NexusSharedPointer"],
            path: "features/shared-pointer/Tests/PointerTests",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "nexus-camera-tests",
            dependencies: ["NexusRemoteCamera"],
            path: "features/remote-camera/Tests/CameraTests",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "nexus-audio-tests",
            dependencies: ["NexusRemoteAudio"],
            path: "features/remote-audio/Tests/AudioTests",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "nexus-feature-tests",
            dependencies: ["NexusFeatureMenu"],
            path: "nexus-app/Tests/FeatureListTests",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "nexus-update-tests",
            dependencies: ["NexusAppUpdate"],
            path: "features/app-update/Tests/AppUpdateTests",
            swiftSettings: settings,
            linkerSettings: linkNexus
        ),
        .executableTarget(
            name: "nexus-uninstall-tests",
            dependencies: ["NexusUninstall", "NexusRemoteAudio"],
            path: "features/uninstall/Tests/UninstallTests",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "nexus-battery-tests",
            dependencies: ["NexusBattery"],
            path: "features/battery/Tests/BatteryTests",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "nexus-device-context-tests",
            dependencies: ["NexusDeviceContext"],
            path: "features/device-context/Tests/DeviceContextTests",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "nexus-approval-tests",
            dependencies: ["NexusSecureApproval"],
            path: "features/secure-approval/Tests/ApprovalTests",
            swiftSettings: settings,
            linkerSettings: [.linkedFramework("LocalAuthentication")]
        ),
        .executableTarget(
            name: "nexus-vd-tests",
            dependencies: ["NexusVirtualDisplay", "NexusRemoteDesktop"],
            path: "features/virtual-display/Tests/VirtualDisplayTests",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "nexus-find-tests",
            dependencies: ["NexusFindDevice"],
            path: "features/find-device/Tests/FindDeviceTests",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "nexus-handoff-tests",
            dependencies: ["NexusActivityHandoff", "NexusCore"],
            path: "features/activity-handoff/Tests/HandoffTests",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "nexus-notifications-tests",
            dependencies: ["NexusNotifications", "NexusCore"],
            path: "features/notifications/Tests/NotificationsTests",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "nexus-calls-tests",
            dependencies: ["NexusCalls", "NexusCore"],
            path: "features/calls/Tests/CallsTests",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "nexus-headset-tests",
            dependencies: ["NexusPhoneHeadset", "HeadsetWire"],
            path: "features/calls/Tests/HeadsetTests",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "nexus-messages-tests",
            dependencies: ["NexusMessages", "NexusCore"],
            path: "features/messages/Tests/MessagesTests",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "nexus-device-control-tests",
            dependencies: ["NexusDeviceControl", "NexusCore"],
            path: "features/device-control/Tests/DeviceControlTests",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "nexus-media-control-tests",
            dependencies: ["NexusMediaControl", "NexusCore"],
            path: "features/media-control/Tests/MediaControlTests",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "nexus-presence-tests",
            dependencies: ["NexusPresence", "NexusCore"],
            path: "features/presence/Tests/PresenceTests",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "nexus-photos-tests",
            dependencies: ["NexusPhotoLibrary", "NexusCore"],
            path: "features/photo-library/Tests/PhotoLibraryTests",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "nexus-contacts-tests",
            dependencies: ["NexusContacts", "NexusCore"],
            path: "features/contacts/Tests/ContactsTests",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "nexus-calendar-tests",
            dependencies: ["NexusCalendar", "NexusCore"],
            path: "features/calendar/Tests/CalendarTests",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "nexus-streaming-tests",
            dependencies: ["NexusMediaStreaming", "NexusCore"],
            path: "features/media-streaming/Tests/MediaStreamingTests",
            swiftSettings: settings
        ),
    ]
)
