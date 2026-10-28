# Nexus for macOS

[Русский](#русский) · [English](#english)

Клиент macOS внутри [Nexus](../README.md). Это не AirDrop и не протокол Apple. Окно говорит с Rust-ядром по `NXS1`.

macOS client inside [Nexus](../README.md). This is not AirDrop and not an Apple protocol. The window talks to the Rust core over `NXS1`.

## Русский

Nexus ищет компьютеры и телефон рядом и в локальной сети, запоминает их по ключу, а не по имени, и передаёт файлы напрямую. Аккаунт, облако и сервер для этой передачи не нужны.

В одной локальной сети файл идёт напрямую: домашний Wi‑Fi или один роутер. Между разными сетями файл идёт по mesh-адресу, например Tailscale. Удалённый стол идёт на тот же адрес, включая Tailscale. Bluetooth только замечает, что устройство близко. Сами байты идут по TCP с TLS 1.3.

### Что есть в этом клиенте

- Окно и значок в строке меню. При входе в систему окно не открывается: Nexus остаётся в строке меню.
- Список устройств приходит из ядра: mDNS `_nexus._tcp`. Окно само Bonjour не запускает. Телефон в списке подписан Phone.
- Подтверждение Allow / Reject, список доверенных, Block и Remove.
- Отправка одного или нескольких файлов и папки, приём в Downloads или в выбранную папку.
- Буфер обмена с доверенным компьютером, с iPhone и с телефоном на Android: текст и фото.
- Удалённый стол и общий курсор с компьютером Windows. Телефоны в общий курсор не входят.
- Remote audio с доверенного iPhone или телефона на Android: шкала уровня и системный вход Nexus Microphone. Вход виден, только пока Nexus запущен. Звук в колонки не выводится. Удаление приложения снимает этот драйвер.
- Remote camera с доверенного iPhone или телефона на Android. В OBS картинка идёт источником Nexus Camera, 1920×1080, 60 кадров в секунду. Системной камеры для остальных программ нет: для неё нужен платный Apple Developer Program. Как поставить плагин: [README.md](../README.md#macos).
- Проверка размера и SHA-256, отмена, защита от имён вроде `../../file`.
- CLI для проверки с Windows без окна.

Пока не передаются: файлы по Bluetooth, уведомления и удалённое управление кроме уже сделанных стола и курсора. Эти возможности только обозначены в протоколе.

### Сборка

Нужны macOS, Rust и Swift из Command Line Tools. Полный Xcode не требуется. Сначала соберите статическую библиотеку ядра из корня `nexus`. `swift test` здесь не используется: в Command Line Tools нет XCTest.

```bash
cd ..
cargo build -p nexus-ffi --release
cd nexus-macos
swift run Nexus
swift run nexus-bridge-tests
swift build -c release
./Scripts/package-app.sh
open ./App/Nexus.app
```

При первом запуске macOS спросит локальную сеть и Bluetooth. Связка ключей «Вход» может спросить пароль входа в Mac: приложение читает свой ключ устройства. Это пароль пользователя, не отдельный ключ Nexus. «Разрешать всегда» запоминает разрешение.

Сборка без App Sandbox, с ad-hoc подписью. Так Bonjour и входящий TCP работают без платного профиля разработчика. Файл `App/Nexus-Sandboxed.entitlements` оставлен на будущее и в сборку не входит.

### Проверка без второго Mac

Второй стороной может быть окно Windows или `nexus-cli` из корня репозитория. Команды — в [README.md](../README.md).

Без окна, с автоматическим приёмом:

```bash
swift run nexus-cli listen --dir ~/Downloads
swift run nexus-cli send --host 127.0.0.1 --port <port> ~/some-file
```

В приложении то же самое делается кнопками Allow и Decline. Смотрите отпечаток ключа в диалоге, прежде чем разрешать устройство.

## English

Nexus finds computers and a phone nearby and on the local network, remembers them by key rather than by name, and transfers files directly. No account, cloud, or server is required for that transfer.

On one LAN the file goes directly: a home Wi‑Fi or the same router. Across different networks the file uses a mesh address, such as Tailscale. Remote desktop uses that same address, including Tailscale. Bluetooth only notices that a device is close. The bytes travel over TCP with TLS 1.3.

### What this client does

- A window and a menu-bar icon. A login launch stays in the menu bar and does not open the window.
- The device list comes from the core: mDNS `_nexus._tcp`. The window does not run Bonjour itself. A phone is labeled Phone.
- Allow / Reject, a trusted list, Block, and Remove.
- Sending one or more files and a folder, saving into Downloads or a chosen folder.
- Clipboard sync with a trusted computer, an iPhone, and an Android phone: text and a photo.
- Remote desktop and the shared pointer with a Windows computer. Phones are not in the pointer list.
- Remote audio from a trusted iPhone or Android phone: a level meter and the Nexus Microphone input. The input is listed only while Nexus is running. The sound is not played through the speakers. Deleting the app removes that driver.
- Remote camera from a trusted iPhone or Android phone. OBS receives it as the Nexus Camera source, 1920×1080 at 60 fps. There is no system camera for other apps: that needs a paid Apple Developer Program membership. Plugin install: [README.md](../README.md#macos).
- Size and SHA-256 checks, cancel, and rejection of names such as `../../file`.
- A CLI for checking a Windows peer without the window.

Not transferred yet: files over Bluetooth, notifications, and remote control beyond the desktop and pointer that already work. Those stay reserved in the protocol.

### Build

You need macOS, Rust, and Swift from the Command Line Tools. Full Xcode is not required. Build the core static library from the `nexus` root first. `swift test` is not the runner here: the Command Line Tools do not include XCTest.

```bash
cd ..
cargo build -p nexus-ffi --release
cd nexus-macos
swift run Nexus
swift run nexus-bridge-tests
swift build -c release
./Scripts/package-app.sh
open ./App/Nexus.app
```

On first launch macOS asks for Local Network and Bluetooth. The login keychain may ask for the Mac login password, because the app reads its own device key. That is the user password, not a separate Nexus secret. “Always Allow” remembers the choice.

The build is not sandboxed and is signed ad hoc. Bonjour and inbound TCP then work without a paid developer profile. `App/Nexus-Sandboxed.entitlements` is kept for later and is not used by this build.

### Checking without a second Mac

The other side can be the Windows window or `nexus-cli` from the repository root. Commands are in [README.md](../README.md).

Without the window, pairing and incoming files are accepted automatically:

```bash
swift run nexus-cli listen --dir ~/Downloads
swift run nexus-cli send --host 127.0.0.1 --port <port> ~/some-file
```

In the app the same step is Allow and Decline. Read the key fingerprint in the dialog before trusting a device.
