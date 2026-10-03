# Nexus

[Русский](#русский) · [English](#english)

```text
nexus/
├── nexus-core      # Rust
├── nexus-cli       # Rust
├── nexus-macos     # SwiftUI
├── nexus-windows   # C#/WinUI
├── nexus-ios       # future
├── nexus-android   # future
└── nexus-linux     # future
```

## Русский

Один проект для передачи файлов между своими устройствами. Это не AirDrop и не протокол Apple. Общие вещи — личность устройства, поиск, доверие, сессия и передача файла — живут в Rust-ядре. У каждой системы свой экран.

`nexus-macos` уже ходит в ядро через C ABI и говорит на `NXS1` (mDNS `_nexus._tcp`). `nexus-windows` пока на старом протоколе `NX01` и ядро не вызывает, поэтому текущие Mac и Windows друг друга не видят. iOS, Android и Linux ещё не начаты.

| Каталог | Что внутри |
| --- | --- |
| `nexus-core` | Протокол `NXS1`, identity, mDNS, TCP+TLS, передача файлов, C-заголовок `include/nexus.h` |
| `nexus-cli` | Команда `nexus` без окна |
| `nexus-macos` | Существующее окно SwiftUI |
| `nexus-windows` | Существующее окно WinUI 3 |
| `nexus-ios`, `nexus-android`, `nexus-linux` | Место под будущие клиенты того же ядра |

Подробности ядра: [nexus-core/docs/architecture.md](nexus-core/docs/architecture.md), [protocol.md](nexus-core/docs/protocol.md), [ffi.md](nexus-core/docs/ffi.md).

### Ядро и CLI

Нужен Rust (rustup). Команды из корня `nexus`.

```bash
cargo test --workspace
cargo build -p nexus-ffi --release
cargo build -p nexus-cli --release
./target/release/nexus --help
```

Слушать файлы и напечатать порт:

```bash
./target/release/nexus \
  --data-dir /tmp/nexus-peer \
  --save-dir ~/Downloads \
  --name "Nexus" \
  receive --auto-accept --auto-files
```

Отправить файл на `host:port`:

```bash
./target/release/nexus \
  --data-dir /tmp/nexus-sender \
  --name "Nexus Send" \
  send 127.0.0.1:PORT ~/some-file
```

Статическая библиотека для macOS появляется здесь: `target/release/libnexus_ffi.a`. Без этой сборки `nexus-macos` не линкуется.

### macOS

Нужны macOS 14+ и Swift из Command Line Tools. Полный Xcode не обязателен. Сначала соберите `libnexus_ffi.a`, как выше.

```bash
cd nexus-macos
swift run Nexus
```

Тесты ядра протокола `NX01`, которые остались в клиенте, и мост к ядру:

```bash
swift run nearbydrop-tests
swift run nexus-bridge-tests
```

Окно в `.app`:

```bash
swift build -c release
./Scripts/package-app.sh
open ./dist/Nexus.app
```

При первом запуске разрешите локальную сеть. Файлы по умолчанию сохраняются в «Загрузки». Подробности: [nexus-macos/README.md](nexus-macos/README.md).

### Windows

Нужны Windows 11 x64 и .NET SDK 8. Клиент зависит от установленного Windows App Runtime и не просит права администратора. Он ещё не использует `nexus-core`.

```powershell
cd nexus-windows
dotnet test NearbyDrop.sln
dotnet build src\NearbyDrop.App\NearbyDrop.App.csproj
dotnet run --project src\NearbyDrop.App\NearbyDrop.App.csproj
```

Подробности, брандмауэр и CLI: [nexus-windows/README.md](nexus-windows/README.md).

### iOS, Android, Linux

Клиентов нет. Сборка для этих систем не запускается. Когда они появятся, они будут вызывать то же ядро, а не копировать протокол в Swift, Kotlin или C#.

## English

One project for sending files between your own devices. This is not AirDrop and not an Apple protocol. Identity, discovery, trust, the session, and the file transfer live in the Rust core. Each system keeps its own screen.

`nexus-macos` already calls the core through the C ABI and speaks `NXS1` (mDNS `_nexus._tcp`). `nexus-windows` is still on the older `NX01` protocol and does not call the core, so the current Mac and Windows apps do not see each other. iOS, Android, and Linux have not been started.

| Directory | What it holds |
| --- | --- |
| `nexus-core` | The `NXS1` protocol, identity, mDNS, TCP+TLS, file transfer, and the C header `include/nexus.h` |
| `nexus-cli` | The `nexus` command, with no window |
| `nexus-macos` | The existing SwiftUI window |
| `nexus-windows` | The existing WinUI 3 window |
| `nexus-ios`, `nexus-android`, `nexus-linux` | Room for future clients of the same core |

Core notes: [nexus-core/docs/architecture.md](nexus-core/docs/architecture.md), [protocol.md](nexus-core/docs/protocol.md), [ffi.md](nexus-core/docs/ffi.md).

### Core and CLI

Rust (rustup) is required. Run these from the `nexus` root.

```bash
cargo test --workspace
cargo build -p nexus-ffi --release
cargo build -p nexus-cli --release
./target/release/nexus --help
```

Listen for files and print the port:

```bash
./target/release/nexus \
  --data-dir /tmp/nexus-peer \
  --save-dir ~/Downloads \
  --name "Nexus" \
  receive --auto-accept --auto-files
```

Send a file to `host:port`:

```bash
./target/release/nexus \
  --data-dir /tmp/nexus-sender \
  --name "Nexus Send" \
  send 127.0.0.1:PORT ~/some-file
```

The macOS static library is `target/release/libnexus_ffi.a`. `nexus-macos` does not link without that build.

### macOS

macOS 14+ and Swift from the Command Line Tools. Full Xcode is optional. Build `libnexus_ffi.a` first, as above.

```bash
cd nexus-macos
swift run Nexus
```

The leftover `NX01` protocol tests and the core bridge:

```bash
swift run nearbydrop-tests
swift run nexus-bridge-tests
```

A `.app` bundle:

```bash
swift build -c release
./Scripts/package-app.sh
open ./dist/Nexus.app
```

Allow Local Network on first launch. Files go to Downloads unless you pick another folder. Details: [nexus-macos/README.md](nexus-macos/README.md).

### Windows

Windows 11 x64 and the .NET SDK 8. The client uses the installed Windows App Runtime and does not ask for Administrator. It does not use `nexus-core` yet.

```powershell
cd nexus-windows
dotnet test NearbyDrop.sln
dotnet build src\NearbyDrop.App\NearbyDrop.App.csproj
dotnet run --project src\NearbyDrop.App\NearbyDrop.App.csproj
```

Firewall notes and the CLI: [nexus-windows/README.md](nexus-windows/README.md).

### iOS, Android, Linux

There is no client and no build for these systems. When they exist, they will call this core instead of copying the protocol into Swift, Kotlin, or C#.
