# [AGENTS.md](http://AGENTS.md)

Nexus sends files between a person's own computers and can show one computer's screen to another on the same LAN. The shared behavior lives in Rust. Each operating system keeps its own screen. This is not AirDrop and not an Apple protocol.

Read this file before changing the repository. Platform notes: [README.md](README.md), [nexus-core/docs/architecture.md](nexus-core/docs/architecture.md), [nexus-core/docs/protocol.md](nexus-core/docs/protocol.md), [nexus-core/docs/ffi.md](nexus-core/docs/ffi.md).

## Project map

```text
nexus/
├── nexus-core/          Rust workspace. File identity, trust, session, discovery, TLS, transfer.
│   ├── crates/
│   │   ├── nexus-core/       Node, session, trust, identity, relay
│   │   ├── nexus-protocol/   NXS1 frames and messages
│   │   ├── nexus-transport/  TCP + TLS
│   │   ├── nexus-discovery/  mDNS _nexus._tcp
│   │   ├── nexus-transfer/   File bytes
│   │   └── nexus-ffi/        C ABI. staticlib + cdylib
│   ├── include/nexus.h
│   └── docs/
├── nexus-cli/           Rust command `nexus`, no window
├── nexus-macos/         SwiftUI app for Mac
│   ├── nexus-app/       Window, shared models, NexusFFI, CLI
│   ├── features/        One folder per feature
│   │   ├── file-transfer/   Transfer progress and incoming-file models
│   │   ├── clipboard-sync/  Text pasteboard sync
│   │   └── remote-desktop/  Screen capture, JPEG/HEVC, NXRD. Not linked to Rust
│   ├── Scripts/package-app.sh
│   └── App/Nexus.app    Built app. Gitignored
├── nexus-windows/       C# / WinUI 3
│   └── src/
│       ├── Nexus.App/
│       ├── Nexus.FileTransfer/
│       ├── Nexus.FFI/
│       ├── Nexus.RemoteDesktop/
│       └── Nexus.Cli/
├── nexus-ios/           SwiftUI app. Xcode project. Links the Rust core for files and clipboard
├── nexus-linux/         C++ / Qt 6 window stub. Core is not linked
├── nexus-android/       Kotlin screen stub. Android Studio project. Core is not linked
└── assets/
```

On Mac, `nexus-macos/nexus-app/Sources/NexusCore` is the window models for the device list. Transfer progress lives in `nexus-macos/features/file-transfer`. The running app sends files through `NexusFFI` into Rust. Do not put a second file protocol back into Swift.

## What belongs where

Rust owns identity, trust, pairing, the NXS1 session, LAN discovery for files, TLS, and file bytes. Mac and Windows call it through the C ABI in `include/nexus.h`.

Screen capture, windows, Metal, DXGI, VideoToolbox, and Media Foundation stay in Swift and C#. Do not move pixels, textures, or input events into Rust. A Rust type that owns the frame bytes would copy them across the FFI.

Remote desktop is a separate UDP channel. It does not use NXS1, TLS, or the file session.


|           | Files                    | Remote desktop                                      |
| --------- | ------------------------ | --------------------------------------------------- |
| Protocol  | NXS1                     | NXRD, magic `NXRD`, version 1, 28-byte header       |
| Discovery | mDNS `_nexus._tcp`       | `_nexusrd._udp`                                     |
| Transport | TCP + TLS                | UDP on the LAN, sealed with the device key          |
| Code      | `nexus-core`, `NexusFFI` | `nexus-macos/features/remote-desktop`, `Nexus.RemoteDesktop` |


The Windows host sends the shared screen as hardware HEVC. Capture writes one NV12 texture while the encoder reads the other, so a slow encoder does not stop the next capture. The picture flag stays clear on that path. VideoToolbox HEVC encode and the Windows HEVC decode path stay in the tree. A JPEG picture packet is still shown if one arrives. Each group of fragments has two parity packets, so one or two lost fragments can be rebuilt. The picture and the pointer packet are sealed with the two device keys. A keyframe is still sent about once an hour unless the viewer asks for one.

Out of scope unless a request says otherwise: audio, clipboard, more than the main display, iOS/Android/Linux clients that call the core, AWDL, STUN, TURN, and a cloud account.

## Working on the code

Change only what the request needs. Leave the Mac and Windows windows in place. Do not rename production namespaces or rename `features/file-transfer`. Do not add CPU architectures.

Match the surrounding file. UI strings are English. Do not add a second file protocol.

`cargo test` does not build the static library. From the repository root:

```bash
cargo build -p nexus-ffi --release
cargo build -p nexus-cli --release
```

The Mac app links `target/release/libnexus_ffi.a`. Package it from `nexus-macos` with `./Scripts/package-app.sh`. The bundle is `nexus-macos/App/Nexus.app`. Quit a running Nexus before opening the new bundle.

This Mac checkout has no .NET SDK and no Windows toolchain. Change Windows sources here, then say that `nexus-windows/Nexus.sln` has to be rebuilt on Windows. Do not claim the Windows app was run here.

iOS builds only in Xcode (`nexus-ios/Nexus.xcodeproj`) and links `libnexus_ffi.a`. Android builds in Android Studio (`nexus-android`). The Linux stub builds with CMake. Android and Linux do not link Rust.

Remote-desktop input on a Mac host needs Accessibility permission. Screen capture needs Screen Recording. A build that posts clicks or keys must keep prompting for Accessibility instead of silently dropping the events.

