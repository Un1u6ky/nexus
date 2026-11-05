# Nexus для Linux · Nexus for Linux

[Русский](#русский) · [English](#english)

## Русский

### Что это

Приложение Nexus для Linux: окно на C++ и Qt 6 в стиле Fusion. Сеть, доверие и файлы идут через Rust-ядро ([nexus-core](../nexus-core)) по `NXS1`. Общее описание проекта: [README.md](../README.md).

### Что умеет

- **Устройства.** Список приходит из ядра (mDNS `_nexus._tcp`).
- **Файлы** в обе стороны с компьютерами и телефонами, с проверкой SHA-256.

В меню те же пункты, что на Windows. Работает только передача файлов.

### Что нужно

- Linux с Qt 6 Widgets (`qt6-base-dev` в Debian и Ubuntu).
- CMake и компилятор C++.
- Rust ([rustup](https://rustup.rs)).

### Сборка

Сначала библиотека ядра, из корня репозитория, потом окно:

```bash
cargo build -p nexus-ffi --release
cd nexus-linux
cmake -S . -B build
cmake --build build
```

Окно линкует `target/release/libnexus_ffi.a`. Программа — `nexus-linux/app/Nexus`. Собирается только на Linux.

### Установка и запуск

```bash
./app/Nexus
```

### Тесты

Тест списка передачи не требует ни Qt, ни ядра:

```bash
cmake --build build --target NexusFileTransferTests
./build/NexusFileTransferTests
```

Или всё через CTest: `ctest --test-dir build`.

### Первый запуск

Если включён брандмауэр, разрешите входящий TCP для Nexus и mDNS (UDP 5353), иначе другие устройства не увидят этот компьютер.

### Полезно знать

Экраны лежат по одной папке на возможность в `features/`, как на остальных системах. Окно только вызывает эти папки.

## English

### What it is

The Nexus app for Linux: a C++ and Qt 6 window in the Fusion style. The network, trust, and files go through the Rust core ([nexus-core](../nexus-core)) over `NXS1`. Project overview: [README.md](../README.md).

### What it does

- **Devices.** The list comes from the core (mDNS `_nexus._tcp`).
- **Files** both ways with computers and phones, with SHA-256 checks.

The menu has the same items as Windows. Only file transfer works.

### Requirements

- Linux with Qt 6 Widgets (`qt6-base-dev` on Debian and Ubuntu).
- CMake and a C++ compiler.
- Rust ([rustup](https://rustup.rs)).

### Build

First the core library, from the repository root, then the window:

```bash
cargo build -p nexus-ffi --release
cd nexus-linux
cmake -S . -B build
cmake --build build
```

The window links `target/release/libnexus_ffi.a`. The program is `nexus-linux/app/Nexus`. It builds only on Linux.

### Install and run

```bash
./app/Nexus
```

### Tests

The file-transfer list test needs neither Qt nor the core:

```bash
cmake --build build --target NexusFileTransferTests
./build/NexusFileTransferTests
```

Or everything through CTest: `ctest --test-dir build`.

### First launch

If a firewall is on, allow inbound TCP for Nexus and mDNS (UDP 5353), or other devices will not see this computer.

### Good to know

The screens live one folder per feature in `features/`, as on the other systems. The window only calls into those folders.
