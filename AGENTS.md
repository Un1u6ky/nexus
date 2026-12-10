# [AGENTS.md](http://AGENTS.md)

Nexus sends files between a person's own computers, can show one computer's screen to another on the same LAN, and can take an iPhone or Android phone microphone and camera onto a Mac or Windows. The shared behavior lives in Rust. Each operating system keeps its own screen. This is not AirDrop and not an Apple protocol.

Read this file before changing the repository. Platform notes: [README.md](README.md), [nexus-core/docs/architecture.md](nexus-core/docs/architecture.md), [nexus-core/docs/protocol.md](nexus-core/docs/protocol.md), [nexus-core/docs/ffi.md](nexus-core/docs/ffi.md), [nexus-core/docs/security.md](nexus-core/docs/security.md) (threat model).

## Communication with the user (MANDATORY, takes priority)

## Communication with the user (MANDATORY, takes priority)

This rule concerns communication with the user: the language of responses and the format of questions, not the code itself. English-language artifacts (specifications, commits, comments, names within the code) are NOT subject to this rule.

Russian is the maintainer's preferred language. Contributors who communicate in another language or explicitly request one should receive responses in that language. Issues, pull requests, and review comments on GitHub may be in English or Russian.

- All communication addressed to the maintainer, including chat responses, progress updates, reports, explanations, and questions, must be in Russian unless explicitly requested otherwise.
- Internal reasoning and working notes are not subject to language restrictions.
- When user input is genuinely required, use the available structured user-input tool (such as `AskUserQuestion` or `request_user_input`). Present clear options and explain their trade-offs when relevant.
- If no structured user-input tool is available, ask a concise question directly in the chat.
- Do not ask unnecessary questions when the existing code, documentation, project conventions, or request provide enough context to make a reasonable decision independently.
- Ask for clarification when ambiguity materially affects architecture, security, compatibility, user experience, or the intended outcome.
- Do not end responses with unnecessary follow-up questions, generic offers of further assistance, or requests for confirmation.
- Keep communication concise, technically precise, and focused on relevant information.
- Report actual results, limitations, unresolved issues, and verification status honestly. Never claim that a build, test, or verification succeeded unless it was actually performed.

## Engineering judgment (MANDATORY)

- Understand the intent behind the request, not just its literal wording.
- Before making changes, inspect the relevant code, documentation, architecture, and existing conventions.
- Consider the project as a coherent product rather than a collection of independent files.
- Choose the most appropriate location, abstraction, and level of detail for every change.
- Follow established patterns unless there is a concrete technical reason to change them.
- Prefer root-cause solutions over workarounds, temporary fixes, and unnecessary complexity.
- Consider consistency across platforms, features, documentation, and user experience.
- Make reasonable decisions independently when the existing project context provides enough information.
- Do not expand the scope of the task unnecessarily.
- Before finishing, review the entire diff for correctness, consistency, maintainability, and unintended consequences. Correct discovered issues before reporting completion.

## Documentation (`nexus-core/docs/`, MANDATORY)

Whenever a feature is implemented or updated, the corresponding documentation in `nexus-core/docs/` must be updated accordingly, in both its Russian and its English section. If you implement something new or change the behavior of an existing feature, update the relevant document in `docs/` (e.g., `architecture.md`, `features.md`, `ffi.md`, or `protocol.md`) as part of the same task, so the documentation stays in sync with the code. A feature is not complete until its documentation is updated.

Before editing documentation, read the relevant document in full and understand its purpose, intended audience, section hierarchy, and existing level of detail.

- Place information according to its semantic purpose, not merely keyword similarity.
- Preserve the document's logical structure and narrative flow.
- Update existing descriptions instead of appending disconnected paragraphs.
- Keep product descriptions, feature descriptions, usage instructions, architectural decisions, protocol details, and implementation details at their appropriate levels.
- Avoid duplication between documents. Prefer references to the authoritative documentation when appropriate.
- Preserve the existing writing style, terminology, and formatting.
- Keep Russian and English sections semantically equivalent.
- After editing, reread the affected sections in context and verify that the changes belong there naturally.

## READMEs (MANDATORY)

The same applies to the READMEs: the main [README.md](README.md) and the one for each operating system (`nexus-macos/README.md`, `nexus-windows/README.md`, `nexus-ios/README.md`, `nexus-android/README.md`, `nexus-linux/README.md`). When a change affects what a README says, such as what an app can do, the requirements, the build, install, or test steps, or the first-launch permissions, update every README it touches in the same task. The main README describes what Nexus does and where each app builds. Each OS README keeps the same sections, in Russian and in English: what it is, what it does, requirements, build, install and run, tests, first launch, good to know.

README files are product-facing entry points, not exhaustive technical documentation.

- The main README introduces Nexus as a whole. Its introduction explains the product's purpose and value, not the implementation or behavior of individual features.
- Individual features belong in the relevant feature or capabilities section.
- Platform-specific capabilities and limitations belong in the corresponding platform README.
- Build, installation, permissions, and troubleshooting information belong in their respective sections.
- Detailed implementation and protocol information belongs in `nexus-core/docs/`, not in product introductions.
- Maintain a consistent level of detail between features. Do not disproportionately expand one feature simply because it was changed recently.
- Do not create new sections when an appropriate existing section already exists.
- Update a README only when the change affects information relevant to its intended audience.
- Review the README from the perspective of a first-time visitor before completing the task.

## Russian translations (MANDATORY)

Every user-visible string gets its Russian in the same change, without being asked. That covers new and changed UI text, status and error lines, notifications, tooltips, and texts that a library or a `ToString()` hands to the window.

- Shared text (Mac, iPhone, Windows, Android) goes into `assets/localization/ru.py`; Windows-only text into `assets/localization/ru_windows.py`; Android-only text (the phone wording, Android settings, Bluetooth and camera errors) into `assets/localization/ru_android.py`. Holes are `%@` and `%lld`. A key in `ru_windows.py` or `ru_android.py` overrides the same key in `ru.py` for that app.
- Then run `python3 assets/localization/localize.py` to write the Mac and iPhone `Localizable.strings`, Windows `ru.json`, Android `nexus-android/core/src/main/assets/ru.json`, and Linux `nexus-linux/nexus-app/ru.json`, and check with `--check`, `--check-windows`, `--check-android`, and `--check-linux`. None may list a string the change added. The checks only see literals in the usual places (`Text =`, `L.T(`, `Text("…")`, `L.t(`, `status =`…), so also look at the strings the change builds elsewhere. A C# line whose text never reaches the window, such as a command line, ends with `// not UI` so `--check-windows` skips it; a name that stays the same in Russian (Mac, iPhone) goes into the table as itself.
- Text has to pass through translation where it is shown: `L.T` / `L.F` on Windows (or a `Translate` hook set by the app in a library), `String(localized:)` for a Swift `String`, `L.t` / `L.f` on Android. Text a control draws on its own, such as a ComboBox item's `ToString()` or a binding, is not reached by the Windows window walk.
- Android (`nexus-android/core/.../L.kt`): keys are the English text. `L.t("Settings")` for fixed text, `L.f("Send to %@", name)` for text with values, never `L.t("Send to $name")`: `--check-android` lists a Kotlin template inside `L.t`. A status line, a detail, or a log line kept in the model stays English and goes through `L.t` where it is drawn (`Banner`, the cards, the connection log). Area and tab names such as `"File transfer"`, transfer states such as `"Transferring"`, and wire values stay English and untranslated: the code compares them. The language follows the system; Settings › Language picks System, English, or Русский, and the window draws again at once.
- Linux (`nexus-linux/nexus-app/L.hpp`): keys are the English text. Linux-only text goes into `assets/localization/ru_linux.py`; the Linux table is `ru.py`, then `ru_windows.py` (Linux says "This PC" too), then `ru_linux.py`. `localize.py` writes `nexus-linux/nexus-app/ru.json`, which `nexus.qrc` embeds, and `--check-linux` lists what is missing and what is drawn without `L`. The helpers of `nexus-app/ui/Ui.hpp` (`pageTitle`, `sectionTitle`, `noteLabel`, `label`, `button`, `accentButton`, `card`, `settingRow`, `emptyState`…) translate the text they are given, so a page passes English. Anything else goes through `L::t("Settings")` or `L::f("Send to %@", name)`, never `L::t("Send to " + name)`. A status kept in a model or in the Qt-free feature code stays English and goes through `L::t` where it is drawn. Page titles, groups, connection states such as `"Connected"`, and wire values stay English: the code compares them. The language follows the system; Settings › Language picks System, English, or Русский, and applies after Nexus restarts.
- Put no enum names, exception type names, or other English identifiers into a sentence; say what happened in words.
- Note in the final report which strings were added to the tables.

## Project map

```text
nexus/
├── nexus-core/          Rust workspace. File identity, trust, session, discovery, TLS, transfer.
│   ├── crates/
│   │   ├── nexus-core/       Node, session, trust, identity
│   │   ├── nexus-protocol/   NXS1 frames and messages
│   │   ├── nexus-transport/  TCP + TLS
│   │   ├── nexus-discovery/  mDNS _nexus._tcp
│   │   ├── nexus-transfer/   File bytes
│   │   ├── nexus-update/     Signed latest.json for Update in Settings › About
│   │   └── nexus-ffi/        C ABI. staticlib + cdylib
│   ├── include/nexus.h
│   └── docs/
├── nexus-cli/           Rust command `nexus`, no window
├── nexus-macos/         SwiftUI app for Mac
│   ├── nexus-app/       Window, shared models, NexusFFI, CLI
│   ├── features/        One folder per feature
│   │   ├── file-transfer/   Transfer progress and incoming-file models
│   │   ├── clipboard-sync/  Text and photo pasteboard sync
│   │   ├── remote-desktop/  Screen capture, HEVC, NXRD. Not linked to Rust
│   │   ├── remote-audio/    Phone microphone: level meter and Nexus Microphone
│   │   ├── remote-camera/   Phone camera. Hidden in the Mac menu
│   │   └── shared-pointer/  Pointer between Mac, Windows, and Linux computers
│   ├── Scripts/package-app.sh
│   └── App/Nexus.app    Built app. Gitignored
├── nexus-windows/       C# / WinUI 3
│   └── src/
│       ├── Nexus.App/
│       ├── Nexus.FileTransfer/
│       ├── Nexus.FFI/
│       ├── Nexus.RemoteDesktop/
│       ├── Nexus.Cli/
│       ├── Nexus.Battery/
│       ├── Nexus.DeviceContext/
│       ├── Nexus.SecureApproval/
│       ├── Nexus.FindDevice/
│       ├── Nexus.PhoneNotifications/  iPhone notifications over ANCS, and those shared over Nexus
│       ├── Nexus.ActivityHandoff/, Nexus.Calls/, Nexus.Messages/, Nexus.DeviceControl/, Nexus.MediaControl/
│       ├── Nexus.Presence/, Nexus.PhotoLibrary/, Nexus.Contacts/, Nexus.Calendar/, Nexus.MediaStreaming/
│       └── Nexus.Localization/  Russian for the window, ru.json from assets/localization
├── nexus-ios/           SwiftUI app. Xcode project. Links the Rust core
│   ├── Nexus.xcodeproj
│   ├── nexus-app/       Window, session, NexusFFI, device list
│   ├── features/        One folder per feature
│   │   ├── file-transfer/
│   │   ├── clipboard-sync/
│   │   ├── remote-camera/
│   │   ├── remote-audio/
│   │   ├── battery/
│   │   ├── device-context/
│   │   ├── find-device/
│   │   └── secure-approval/
│   └── NexusDeviceTests/
├── nexus-linux/         C++ / Qt 6. Links the Rust core. Same features as Windows
│   ├── nexus-app/       Window, drawer, session, Nexus FFI, Mutter/portal session, Avahi
│   ├── features/        One folder per feature, each with Tests/ registered in CTest
│   ├── Scripts/install-deps.sh  One-time packages, v4l2loopback camera, polkit rule
│   └── app/Nexus        Built binary. Gitignored
├── nexus-android/       Kotlin app. Android Studio project. Links the Rust core for files, clipboard, camera, microphone, feature messages, and sound
│   ├── nexus-app/       Window, session, FeatureHub for feature messages
│   ├── core/            JNI, FeatureWire, L (Russian from assets/ru.json)
│   ├── ui/              Shared Material 3 pieces: Page, Group, ItemRow, Banner
│   ├── features/        One folder per feature
│   └── app/             Built apk. Gitignored
└── assets/
```

On Mac, `nexus-macos/nexus-app/Sources/NexusCore` is the window models for the device list. Transfer progress lives in `nexus-macos/features/file-transfer`. The running app sends files through `NexusFFI` into Rust. Do not put a second file protocol back into Swift.

## What belongs where

Rust owns identity, trust, pairing, the NXS1 session, LAN discovery for files, TLS, and file bytes. Mac, Windows, iPhone, Android, and Linux call it through the C ABI in `include/nexus.h`.

Screen capture, windows, Metal, DXGI, VideoToolbox, Media Foundation, PipeWire, and FFmpeg stay in Swift, C#, and C++. Do not move pixels, textures, or input events into Rust. A Rust type that owns the frame bytes would copy them across the FFI.

Remote desktop is a separate UDP channel. It does not use NXS1, TLS, or the file session.


|           | Files                    | Remote desktop                                      |
| --------- | ------------------------ | --------------------------------------------------- |
| Protocol  | NXS1                     | NXRD, magic `NXRD`, version 2, 28-byte header       |
| Discovery | mDNS `_nexus._tcp`       | `_nexusrd._udp`                                     |
| Transport | TCP + TLS                | UDP on the LAN, sealed with a per-session key          |
| Code      | `nexus-core`, `NexusFFI` | `nexus-macos/features/remote-desktop`, `Nexus.RemoteDesktop`, `nexus-linux/features/remote-desktop` |


The Windows host sends the shared screen as hardware HEVC. Capture writes one NV12 texture while the encoder reads the other, so a slow encoder does not stop the next capture. VideoToolbox HEVC encode and the Windows HEVC decode path stay in the tree. The screen is HEVC only: there is no JPEG path, and NXRD flag `2` (the old JPEG picture flag) stays unused. Each group of fragments has two parity packets, so one or two lost fragments can be rebuilt. NXRD picture and input packets are sealed with a per-session key derived from the trusted devices’ shared key and the handshake nonces. A keyframe is still sent about once an hour unless the viewer asks for one.

Phone media is a second NXS1 TLS connection. It uses the same handshake and trust as files and does not replace the file channel. The receiving Mac, Windows PC, or Linux computer opens it. The iPhone and the Android phone send H.264 camera bytes and 48 kHz mono PCM. Rust splits those bytes into frames. On Mac, decode, the level meter, and the Nexus Microphone driver stay in Swift. Remote audio stays in the Mac menu: the Mac shows a level meter, writes the Nexus Microphone input, and does not play the microphone through the speakers. The input is listed only while the Nexus process is alive. The camera and the microphone share that one session. Starting or stopping one side leaves the other running. Capture starts only while the phone app is on screen, and the screen stays awake while either capture is live. On the iPhone the microphone keeps running after the app leaves the screen; the camera stops there. The Mac menu hides Remote camera. The camera extension is not registered: a system camera for other apps needs a paid Apple Developer Program membership. The camera code stays in the tree.

Out of scope unless a request says otherwise: more than one display at a time for remote desktop (Linux lets you pick which monitor is shared), AWDL, STUN, TURN, and a cloud account.

## Working on the code

Change only what the request needs. Leave the Mac and Windows windows in place. Do not rename production namespaces or rename `features/file-transfer`. Do not add CPU architectures. The Mac has two: Apple silicon (arm64), and a separate Intel build (x86_64) made with `NEXUS_ARCH=x86_64`, released as `Nexus-<version>-Intel.dmg` and `.pkg`; it is not a universal binary.

Match the surrounding file. UI strings are English. Do not add a second file protocol.

A feature that is added to `nexus-core/docs/features.md` gets its own folder, the same way the features already there do. On Mac that is `nexus-macos/features/<name>`. On Windows it is `nexus-windows/src/Nexus.<Name>`. On iPhone it is `nexus-ios/features/<name>`. On Android it is `nexus-android/features/<name>`. On Linux that is `nexus-linux/features/<name>`. The window project only calls into that folder. The same change adds a test for the feature: `features/<name>/Tests` on Mac and Linux, `nexus-windows/tests/Nexus.<Name>.Tests` on Windows, `NexusDeviceTests` on iPhone, and `features/<name>/src/test` on Android.

`cargo test` does not build the static library. From the repository root:

```bash
cargo build -p nexus-ffi --release
cargo build -p nexus-cli --release
```

The Mac app links `target/release/libnexus_ffi.a`. Package it from `nexus-macos` with `./Scripts/package-app.sh`. Always put the Apple silicon app in the existing `nexus-macos/App/Nexus.app`, including builds for testing a specific feature. Quit a running Nexus before opening the new bundle.

This Mac checkout has no .NET SDK and no Windows toolchain. Change Windows sources here, then say that `nexus-windows/Nexus.sln` has to be rebuilt on Windows. Do not claim the Windows app was run here.

iOS builds only in Xcode (`nexus-ios/Nexus.xcodeproj`) and links `libnexus_ffi.a`. Android builds in Android Studio (`nexus-android`) and links `libnexus_ffi.so`. The Linux app builds with CMake and links `target/release/libnexus_ffi.a`. The binary is `nexus-linux/app/Nexus`. It needs the packages from `nexus-linux/Scripts/install-deps.sh`. Do not claim the Linux window was run unless it was built on Linux.

Always build the Android APK for delivery with R8. Run `:nexus-app:assembleRelease` from `nexus-android` after any debug builds so that `nexus-android/app/Nexus.apk` contains the optimized release.

On Linux the screen and input go through Mutter's own D-Bus API (`org.gnome.Mutter.ScreenCast`, `org.gnome.Mutter.RemoteDesktop`), with xdg-desktop-portal as the fallback; the shared pointer captures input through the InputCapture portal and libei. HEVC goes through FFmpeg (NVENC, VA-API, then x265). The window is drawn on Wayland; the clipboard (read in the background) and the shared pointer's screen edges go through XWayland on a connection of their own (`nexus-app/XBridge.cpp`). Files dragged in from another computer with the pointer are saved to the download folder and shown in Files: GNOME accepts a drag started through Xwayland by a remote pointer but never reads the file.

Remote-desktop input on a Mac host needs Accessibility permission. Screen capture needs Screen Recording. A build that posts clicks or keys must keep prompting for Accessibility instead of silently dropping the events.

