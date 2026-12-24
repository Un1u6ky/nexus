# Документация Nexus / Nexus documentation

[Русский](#русский) · [English](#english)

## Русский

Здесь собраны документы о Rust-ядре Nexus, протоколе NXS1 и границах с приложениями. Сборка и установка приложений описаны в [README репозитория](../../README.md) и в README каждой системы.

| Документ | О чём |
| --- | --- |
| [Архитектура](architecture.md) | Крейты ядра, identity, сессия, камера и микрофон, сообщения фич, общий курсор, Nexus Web, виртуальный монитор и приложения. |
| [Каталог фич](features.md) | Статусы возможностей, разрешения, транспорт и поведение на каждой платформе. |
| [Протокол NXS1](protocol.md) | Кадр, подпись, сессия и сопряжение, объявления, файлы, буфер, сведения об устройстве, медиа, сообщения фич, типы, экран, общий курсор, звук поиска и совместимость версий. |
| [C ABI](ffi.md) | Память, потоки, вызовы из Swift и C#, сопряжение, Nexus Direct, общий курсор, камера и микрофон, сообщения фич, звук компьютера на телефоне, обновление и Nexus Web. |
| [Модель угроз](security.md) | Что Nexus защищает, как устроено доверие, что может доверенное устройство, посторонние в сети и рядом по Bluetooth, потеря устройства, разбор чужих байтов, обновления и чего Nexus не защищает. |

**Приложения:** [macOS](../../nexus-macos/README.md) · [Windows](../../nexus-windows/README.md) · [iPhone и iPad](../../nexus-ios/README.md) · [Android](../../nexus-android/README.md) · [Linux](../../nexus-linux/README.md).

**Проект:** [README](../../README.md) · [участие](../../CONTRIBUTING.md) · [безопасность](../../SECURITY.md) · [конфиденциальность](../../PRIVACY.md) · [изменения](../../CHANGELOG.md) · [Nexus Web](../../nexus-web/README.md).

## English

These documents cover the Nexus Rust core, the NXS1 protocol, and the boundaries with the apps. Building and installing the apps is described in the [repository README](../../README.md) and in each system's README.

| Document | What it covers |
| --- | --- |
| [Architecture](architecture.md) | Core crates, identity, session, camera and microphone, feature messages, shared pointer, Nexus Web, virtual display, and apps. |
| [Feature catalog](features.md) | Feature statuses, permissions, transport, and behavior on each platform. |
| [NXS1 protocol](protocol.md) | Frame, signature, session and pairing, announcements, files, clipboard, device info, media, feature messages, types, screen, shared pointer, find sound, and version compatibility. |
| [C ABI](ffi.md) | Memory, threads, Swift and C# calls, pairing, Nexus Direct, shared pointer, camera and microphone, feature messages, a computer's sound on a phone, update, and Nexus Web. |
| [Threat model](security.md) | What Nexus protects, how trust works, what a trusted device can do, strangers on the network and nearby over Bluetooth, a stolen device, parsing untrusted bytes, updates, and what Nexus does not protect against. |

**Apps:** [macOS](../../nexus-macos/README.md) · [Windows](../../nexus-windows/README.md) · [iPhone and iPad](../../nexus-ios/README.md) · [Android](../../nexus-android/README.md) · [Linux](../../nexus-linux/README.md).

**Project:** [README](../../README.md) · [contributing](../../CONTRIBUTING.md) · [security](../../SECURITY.md) · [privacy](../../PRIVACY.md) · [changelog](../../CHANGELOG.md) · [Nexus Web](../../nexus-web/README.md).
