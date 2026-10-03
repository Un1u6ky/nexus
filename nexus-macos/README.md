# Nexus for macOS

[Русский](#русский) · [English](#english)

Клиент macOS внутри [Nexus](../README.md). Это не AirDrop и не протокол Apple. Окно говорит с Rust-ядром по `NXS1`. Старый контракт `NX01` лежит в [Protocol/PROTOCOL.md](Protocol/PROTOCOL.md) и остаётся только для прежних тестов.

macOS client inside [Nexus](../README.md). This is not AirDrop and not an Apple protocol. The window talks to the Rust core over `NXS1`. The old `NX01` contract is in [Protocol/PROTOCOL.md](Protocol/PROTOCOL.md) and is kept only for the existing tests.

## Русский

Nearby Drop ищет компьютеры рядом и в локальной сети, запоминает их по ключу, а не по имени, и передаёт файлы напрямую. Аккаунт, облако и сервер для этой передачи не нужны.

Файл уходит только если оба компьютера в одной сети: домашний Wi‑Fi или один роутер. Через интернет и из другой сети передача не работает. Bluetooth только замечает, что устройство близко. Сами байты идут по TCP с TLS 1.3.

### Что есть в этом клиенте

- Окно и значок в строке меню.
- Список устройств приходит из ядра: mDNS `_nexus._tcp`. Окно само Bonjour не запускает.
- Подтверждение Allow / Reject, список доверенных, Block и Remove.
- Отправка одного или нескольких файлов, приём в Downloads или в выбранную папку.
- Проверка размера и SHA-256, отмена, защита от имён вроде `../../file`.
- CLI для проверки с Windows без окна.

Пока не передаются: файлы по Bluetooth, папки, интернет, буфер обмена, уведомления и удалённое управление. Эти возможности только обозначены в протоколе.

### Сборка

Нужны macOS, Rust и Swift из Command Line Tools. Полный Xcode не требуется. Сначала соберите статическую библиотеку ядра из корня `nexus`. `swift test` здесь не используется: в Command Line Tools нет XCTest.

```bash
cd ..
cargo build -p nexus-ffi --release
cd nexus-macos
swift run Nexus
swift run nearbydrop-tests
swift run nexus-bridge-tests
swift build -c release
./Scripts/package-app.sh
open ./dist/Nexus.app
```

При первом запуске macOS спросит локальную сеть и Bluetooth. Связка ключей «Вход» может спросить пароль входа в Mac: приложение читает свой ключ устройства. Это пароль пользователя, не отдельный ключ Nearby Drop. «Разрешать всегда» запоминает разрешение.

Сборка без App Sandbox, с ad-hoc подписью. Так Bonjour и входящий TCP работают без платного профиля разработчика. Файл `App/NearbyDrop-Sandboxed.entitlements` оставлен на будущее и в сборку не входит.

### Проверка без второго Mac

`nexus-windows` всё ещё говорит на `NX01` и это окно не увидит. Второй стороной может быть `nexus-cli` из корня репозитория. Команды — в [README.md](../README.md).

Без окна, с автоматическим приёмом:

```bash
swift run nearbydrop-cli listen --dir ~/Downloads
swift run nearbydrop-cli send --host 127.0.0.1 --port <port> ~/some-file
```

В приложении то же самое делается кнопками Allow и Decline. Смотрите отпечаток ключа в диалоге, прежде чем разрешать устройство.

## English

Nearby Drop finds computers nearby and on the local network, remembers them by key rather than by name, and transfers files directly. No account, cloud, or server is required for that transfer.

A file moves only when both computers share one network: a home Wi‑Fi or the same router. It does not cross the internet or another network. Bluetooth only notices that a device is close. The bytes travel over TCP with TLS 1.3.

### What this client does

- A window and a menu-bar icon.
- The device list comes from the core: mDNS `_nexus._tcp`. The window does not run Bonjour itself.
- Allow / Reject, a trusted list, Block, and Remove.
- Sending one or more files, saving into Downloads or a chosen folder.
- Size and SHA-256 checks, cancel, and rejection of names such as `../../file`.
- A CLI for checking a Windows peer without the window.

Not transferred yet: files over Bluetooth, folders, the internet, clipboard, notifications, and remote control. Those stay reserved in the protocol.

### Build

You need macOS, Rust, and Swift from the Command Line Tools. Full Xcode is not required. Build the core static library from the `nexus` root first. `swift test` is not the runner here: the Command Line Tools do not include XCTest.

```bash
cd ..
cargo build -p nexus-ffi --release
cd nexus-macos
swift run Nexus
swift run nearbydrop-tests
swift run nexus-bridge-tests
swift build -c release
./Scripts/package-app.sh
open ./dist/Nexus.app
```

On first launch macOS asks for Local Network and Bluetooth. The login keychain may ask for the Mac login password, because the app reads its own device key. That is the user password, not a separate Nearby Drop secret. “Always Allow” remembers the choice.

The build is not sandboxed and is signed ad hoc. Bonjour and inbound TCP then work without a paid developer profile. `App/NearbyDrop-Sandboxed.entitlements` is kept for later and is not used by this build.

### Checking without a second Mac

`nexus-windows` still speaks `NX01` and will not see this window. The other side can be `nexus-cli` from the repository root. Commands are in [README.md](../README.md).

Without the window, pairing and incoming files are accepted automatically:

```bash
swift run nearbydrop-cli listen --dir ~/Downloads
swift run nearbydrop-cli send --host 127.0.0.1 --port <port> ~/some-file
```

In the app the same step is Allow and Decline. Read the key fingerprint in the dialog before trusting a device.
