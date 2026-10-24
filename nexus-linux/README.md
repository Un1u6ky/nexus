# nexus-linux

Окно на C++ и Qt 6 со стилем Fusion. Ядро подключено: передача файлов работает. В меню те же пункты, что на Windows. Remote desktop, Clipboard sync, Shared pointer, Remote camera, Remote audio, Device и Find device только показывают, что экран есть.

A C++ and Qt 6 window in the Fusion style. The core is linked and file transfer works. The menu has the same items as Windows. Remote desktop, Clipboard sync, Shared pointer, Remote camera, Remote audio, Device, and Find device only show that the screen exists.

Нужны Rust, CMake и Qt 6 Widgets (`qt6-base-dev` в Debian и Ubuntu). Сначала соберите статическую библиотеку ядра из корня репозитория, затем окно. Бинарник — `nexus-linux/app/Nexus`.

Rust, CMake, and Qt 6 Widgets are required (`qt6-base-dev` on Debian and Ubuntu). Build the static core library from the repository root first, then the window. The binary is `nexus-linux/app/Nexus`.

```bash
cargo build -p nexus-ffi --release
cd nexus-linux
cmake -S . -B build
cmake --build build
./app/Nexus
```

Тест списка передачи не требует Qt и ядра:

The file-transfer list test does not need Qt or the core:

```bash
cd nexus-linux
cmake -S . -B build
cmake --build build --target NexusFileTransferTests
./build/NexusFileTransferTests
```
