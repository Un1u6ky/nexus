# Nexus

[Русский](#русский) · [English](#english)

```text
nexus/
├── nexus-core      # Rust
├── nexus-cli       # Rust
├── nexus-macos     # SwiftUI
├── nexus-windows   # C#/WinUI
├── nexus-ios       # SwiftUI
├── nexus-android   # Kotlin
└── nexus-linux     # C++/Qt, file transfer
```

## Русский

Один проект для передачи файлов между своими устройствами, экрана между компьютерами и микрофона с камерой с iPhone и телефона на Android на Mac и Windows. Общие вещи — личность устройства, поиск, доверие, сессия и передача файла — живут в Rust-ядре. У каждой системы свой экран.

`nexus-macos`, `nexus-windows`, `nexus-ios`, `nexus-android` и `nexus-linux` ходят в одно ядро через C ABI и говорят на `NXS1` (mDNS `_nexus._tcp`). Bluetooth только показывает, что устройство рядом. Файл идёт по Wi-Fi, Ethernet или mesh-сети вроде Tailscale. На Linux работает передача файлов. Остальные экраны есть, но ещё не подключены.


| Каталог         | Что внутри                                                                                                 |
| --------------- | ---------------------------------------------------------------------------------------------------------- |
| `nexus-core`    | Протокол `NXS1`, identity, mDNS, TCP+TLS, файлы, буфер, камера и микрофон, C-заголовок `include/nexus.h`   |
| `nexus-cli`     | Команда `nexus` без окна                                                                                   |
| `nexus-macos`   | Существующее окно SwiftUI                                                                                  |
| `nexus-windows` | Существующее окно WinUI 3                                                                                  |
| `nexus-ios`     | Существующее окно SwiftUI. Как поставить на iPhone: [nexus-ios/README.md](nexus-ios/README.md)             |
| `nexus-linux`   | Окно на C++ и Qt. Ядро подключено: передача файлов. Сборка: [nexus-linux/README.md](nexus-linux/README.md) |
| `nexus-android` | Существующее окно на Kotlin. Как поставить на Android: [nexus-android/README.md](nexus-android/README.md)  |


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

Мост к ядру:

```bash
swift run nexus-bridge-tests
```

Окно в `.app`:

```bash
swift build -c release
./Scripts/package-app.sh
open ./App/Nexus.app
```

При первом запуске разрешите локальную сеть. Файлы по умолчанию сохраняются в «Загрузки». Подробности: [nexus-macos/README.md](nexus-macos/README.md).

Камера телефона в OBS, 1920×1080 и 60 кадров в секунду. Это источник OBS, не системная камера: другие программы её не видят.

Поставьте [OBS](https://obsproject.com) в `/Applications`. Сборка Mac ставит плагин сама, если OBS уже есть:

```bash
cd nexus-macos
./Scripts/package-app.sh
```

Если OBS поставили позже, плагин ставится отдельно:

```bash
cd nexus-macos
./Scripts/install-obs-plugin.sh
```

Дальше:

1. Полностью закройте OBS и откройте снова. Пункт **Nexus Camera** появляется только после этого.
2. Запустите `App/Nexus.app`. В меню выберите **Remote camera**, доверенный iPhone или Android и **Start**.
3. В OBS откройте **Настройки → Видео**. Базовое разрешение `1920×1080`, частота кадров `60`.
4. В сцене нажмите **Источники → + → Nexus Camera**.

Плагин лежит в `~/Library/Application Support/obs-studio/plugins/nexus-camera.plugin`. Пока телефон не передаёт картинку, источник чёрный.

### Windows

Нужны Windows 11 x64, .NET SDK 8 и `nexus_ffi.dll` рядом с программой. На самой Windows:

```powershell
cargo build -p nexus-ffi --release --target x86_64-pc-windows-msvc
```

Сборка кладёт DLL в вывод, если она уже лежит в `target\x86_64-pc-windows-msvc\release\` или в `nexus-windows\native\`. Rust на компьютере, где только запускают окно, не нужен.

```powershell
cd nexus-windows
dotnet test Nexus.sln
dotnet build src\Nexus.App\Nexus.App.csproj
dotnet run --project src\Nexus.App\Nexus.App.csproj
```

Подробности, брандмауэр и CLI: [nexus-windows/README.md](nexus-windows/README.md).

### iOS

Приложение лежит в `nexus-ios` и открывается в Xcode. На телефон его ставит Run, отдельный IPA для своего iPhone не нужен. Ядро подключено: передача файлов, буфер обмена, камера и микрофон на Mac. Шаги: [nexus-ios/README.md](nexus-ios/README.md).

### Linux

Окно на C++ и Qt 6. Ядро подключено: передача файлов. Нужны Rust, CMake и Qt 6 Widgets. Сборка: [nexus-linux/README.md](nexus-linux/README.md).

```bash
cargo build -p nexus-ffi --release
cd nexus-linux
cmake -S . -B build
cmake --build build
./app/Nexus
```

### Android

Приложение лежит в `nexus-android` и открывается в Android Studio. Ядро подключено: передача файлов, буфер обмена, камера, микрофон, поиск устройства, карточка Device и подтверждение сопряжения. Готовый APK — `nexus-android/app/Nexus.apk`.

Собрать его на Windows можно без кнопки Run. Нужны JDK 17 или новее, Android SDK Platform 37, NDK, Rust и Gradle 9.3.1. В `nexus-android/local.properties` одна строка `sdk.dir` с путём к SDK. Подробности: [nexus-android/README.md](nexus-android/README.md).

```powershell
cd nexus-android
$env:JAVA_HOME = "C:\Program Files\Android\Android Studio\jbr"
$env:ANDROID_HOME = "$env:LOCALAPPDATA\Android\Sdk"
gradle :nexus-app:assembleDebug
```

## English

One project for sending files between your own devices, a screen between computers, and an iPhone or Android phone microphone and camera to a Mac or Windows. Identity, discovery, trust, the session, and the file transfer live in the Rust core. Each system keeps its own screen.

`nexus-macos`, `nexus-windows`, `nexus-ios`, `nexus-android`, and `nexus-linux` call the same core through the C ABI and speak `NXS1` (mDNS `_nexus._tcp`). Bluetooth only reports that a device is nearby. A file travels over Wi-Fi, Ethernet, or a mesh network such as Tailscale. On Linux, file transfer works. The other screens are present and are not connected yet.


| Directory       | What it holds                                                                                                    |
| --------------- | ---------------------------------------------------------------------------------------------------------------- |
| `nexus-core`    | The `NXS1` protocol, identity, mDNS, TCP+TLS, files, clipboard, camera and microphone, and `include/nexus.h`     |
| `nexus-cli`     | The `nexus` command, with no window                                                                              |
| `nexus-macos`   | The existing SwiftUI window                                                                                      |
| `nexus-windows` | The existing WinUI 3 window                                                                                      |
| `nexus-ios`     | The existing SwiftUI window. Install notes: [nexus-ios/README.md](nexus-ios/README.md)                           |
| `nexus-linux`   | A C++ and Qt window. The core is linked for file transfer. Build: [nexus-linux/README.md](nexus-linux/README.md) |
| `nexus-android` | The existing Kotlin window. Install notes: [nexus-android/README.md](nexus-android/README.md)                    |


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

The core bridge:

```bash
swift run nexus-bridge-tests
```

A `.app` bundle:

```bash
swift build -c release
./Scripts/package-app.sh
open ./App/Nexus.app
```

Allow Local Network on first launch. Files go to Downloads unless you pick another folder. Details: [nexus-macos/README.md](nexus-macos/README.md).

Phone camera in OBS, 1920×1080 at 60 fps. This is an OBS source, not a system camera, so other apps do not see it.

Install [OBS](https://obsproject.com) into `/Applications`. The Mac build installs the plugin when OBS is already there:

```bash
cd nexus-macos
./Scripts/package-app.sh
```

If OBS is installed later, install the plugin on its own:

```bash
cd nexus-macos
./Scripts/install-obs-plugin.sh
```

Then:

1. Quit OBS completely and open it again. **Nexus Camera** is listed only after that restart.
2. Open `App/Nexus.app`. Choose **Remote camera**, a trusted iPhone or Android phone, and **Start**.
3. In OBS open **Settings → Video**. Set the base resolution to `1920×1080` and the frame rate to `60`.
4. In the scene choose **Sources → + → Nexus Camera**.

The plugin is `~/Library/Application Support/obs-studio/plugins/nexus-camera.plugin`. The source stays black until the phone is sending video.

### Windows

Windows 11 x64, the .NET SDK 8, and `nexus_ffi.dll` next to the program. On Windows:

```powershell
cargo build -p nexus-ffi --release --target x86_64-pc-windows-msvc
```

The build copies the DLL when it is already in `target\x86_64-pc-windows-msvc\release\` or `nexus-windows\native\`. A machine that only runs the window does not need Rust.

```powershell
cd nexus-windows
dotnet test Nexus.sln
dotnet build src\Nexus.App\Nexus.App.csproj
dotnet run --project src\Nexus.App\Nexus.App.csproj
```

Firewall notes and the CLI: [nexus-windows/README.md](nexus-windows/README.md).

### iOS

The app is in `nexus-ios` and opens in Xcode. Run installs it on a phone; a separate IPA is not required for your own iPhone. The core is linked for file transfer, clipboard sync, and the phone camera and microphone on a Mac. Steps: [nexus-ios/README.md](nexus-ios/README.md).

### Linux

A C++ and Qt 6 window. The core is linked for file transfer. Rust, CMake, and Qt 6 Widgets are required. Build notes: [nexus-linux/README.md](nexus-linux/README.md).

```bash
cargo build -p nexus-ffi --release
cd nexus-linux
cmake -S . -B build
cmake --build build
./app/Nexus
```

### Android

The app is in `nexus-android` and opens in Android Studio. The core is linked for file transfer, clipboard sync, the camera, the microphone, Find device, the Device card, and pairing confirmation. The built APK is `nexus-android/app/Nexus.apk`.

On Windows you can build it without pressing Run. JDK 17 or newer, Android SDK Platform 37, the NDK, Rust, and Gradle 9.3.1 are required. `nexus-android/local.properties` is one `sdk.dir` line with the SDK path. Details: [nexus-android/README.md](nexus-android/README.md).

```powershell
cd nexus-android
$env:JAVA_HOME = "C:\Program Files\Android\Android Studio\jbr"
$env:ANDROID_HOME = "$env:LOCALAPPDATA\Android\Sdk"
gradle :nexus-app:assembleDebug
```

