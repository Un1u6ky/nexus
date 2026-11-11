# Nexus для Linux · Nexus for Linux

[Русский](#русский) · [English](#english)

## Русский

### Что это

Приложение Nexus для Linux на C++ и Qt 6. Окно устроено как на Windows: меню выезжает слева, первая страница — Confirm devices. Сеть, доверие и файлы идут через Rust-ядро ([nexus-core](../nexus-core)) по `NXS1`. Проверено на Ubuntu 24.04 с GNOME на Wayland. Общее описание проекта: [README.md](../README.md).

### Что умеет

- **Устройства.** Страница Confirm devices: подтвердить, убрать или заблокировать устройство. Новое сопряжение подтверждается паролем пользователя через polkit.
- **Файлы** в обе стороны с компьютерами и телефонами: кнопками, перетаскиванием в окно и через Ctrl+V.
- **Буфер обмена** с Mac, Windows, iPhone и Android: текст и фото, с историей последних 10 копий. Скопированный файл как фото не уходит: только один файл-картинка отправляется как фото, остальные файлы идут через File transfer.
- **Удалённый стол** с Mac и Windows в обе стороны. Linux отдаёт экран в HEVC, 60 или 120 к/с, монитор выбирается из списка, и принимает мышь и клавиатуру. Подтверждённый компьютер подключается без вопроса.
- **Общий курсор и клавиатура** с Mac и Windows. Курсор уходит с левого или правого края основного монитора. Файл из Files можно унести курсором на другой компьютер. Файл, принесённый курсором с другого компьютера, сохраняется в папку загрузок, и Files открывается на нём.
- **Камера телефона.** Картинка с iPhone или Android в окне Nexus и в других программах как камера Nexus Camera.
- **Микрофон телефона** в других программах как источник Nexus Microphone, со шкалой уровня.
- **Найти устройство.** Linux пищит по команде с другого устройства и сам вызывает звук на другом. Команда идёт по Bluetooth и по сети.
- **Device info.** Модель, система и батарея этого компьютера и доверенных устройств рядом.

### Что нужно

- Linux с GNOME (Mutter) на Wayland: экран и ввод идут через Mutter. В других средах — через xdg-desktop-portal.
- Qt 6, CMake, компилятор C++ и пакеты из `Scripts/install-deps.sh`: FFmpeg, PipeWire, libei, OpenSSL, Avahi, v4l2loopback.
- Rust ([rustup](https://rustup.rs)).
- Для аппаратного HEVC: драйвер NVIDIA (NVENC) или Mesa с VA-API (AMD, Intel). Без них экран кодирует процессор (x265).

### Сборка

Один раз поставьте зависимости (спросит пароль sudo):

```bash
./nexus-linux/Scripts/install-deps.sh
```

Скрипт ставит пакеты, модуль камеры v4l2loopback, правило polkit для подтверждения сопряжения и увеличивает буфер UDP. При включённом Secure Boot Ubuntu попросит придумать пароль MOK: после перезагрузки на синем экране выберите Enroll MOK и введите его.

Потом ядро, из корня репозитория, и окно:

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

В настройках можно включить «Start with Linux»: Nexus будет открываться при входе.

### Тесты

```bash
ctest --test-dir build
```

У каждой возможности свой тест в `features/<имя>/Tests`. Им не нужен ни экран, ни Qt. Тесту общего курсора нужно собранное ядро.

### Первый запуск

- Если включён брандмауэр, разрешите входящий TCP для Nexus, mDNS (UDP 5353), UDP 47623 (удалённый стол) и UDP 47621 (общий курсор).
- При первом включении общего курсора GNOME спросит разрешение на захват ввода.
- Bluetooth должен быть включён, иначе Find device работает только по сети.

### Полезно знать

- Окно работает через XWayland: GNOME на Wayland не показывает чужие копии буфера фоновым программам, а через XWayland Nexus их видит.
- Super+Пробел GNOME забирает себе. Смена раскладки, пока окно удалённого стола впереди, переключает язык и на другом компьютере.
- На процессоре x265 даёт 20–40 к/с в 2560×1440. Для 60 к/с нужен NVENC или VA-API.
- Пока включён Share pointer, на левом и правом крае основного монитора стоит невидимая полоса шириной 1 пиксель: через неё Nexus узнаёт, какой файл уносят на другой компьютер.
- Файл с другого компьютера нельзя бросить прямо в приложение Linux: GNOME принимает такое перетаскивание, но сам файл не забирает. Поэтому он ложится в папку загрузок.
- Камера Nexus Camera — это `/dev/video42`. Микрофон Nexus Microphone есть, пока Nexus запущен.

## English

### What it is

The Nexus app for Linux, in C++ and Qt 6. The window works like the Windows one: the menu slides in from the left, and the first page is Confirm devices. The network, trust, and files go through the Rust core ([nexus-core](../nexus-core)) over `NXS1`. Tested on Ubuntu 24.04 with GNOME on Wayland. Project overview: [README.md](../README.md).

### What it does

- **Devices.** The Confirm devices page confirms, removes, or blocks a device. A new pairing is confirmed with the user's password through polkit.
- **Files** both ways with computers and phones: with buttons, by dropping onto the window, and with Ctrl+V.
- **Clipboard** with a Mac, Windows, an iPhone, and an Android phone: text and photos, with a history of the last 10 copies. A copied file is not sent as a photo: only a single picture file goes as a photo, and other files go through File transfer.
- **Remote desktop** with a Mac and Windows both ways. Linux shares its screen as HEVC at 60 or 120 fps, the monitor picked from a list, and takes the mouse and keyboard. A confirmed computer connects without a prompt.
- **Shared pointer and keyboard** with a Mac and Windows. The pointer leaves by the left or right edge of the primary monitor. A file from Files can be carried to the other computer with the pointer. A file brought over by the pointer from another computer is saved to the download folder, and Files opens on it.
- **Phone camera.** The picture from an iPhone or Android phone shows in the Nexus window and in other apps as the Nexus Camera.
- **Phone microphone** in other apps as the Nexus Microphone source, with a level meter.
- **Find device.** Linux beeps on another device's command and rings other devices. The command goes over Bluetooth and over the network.
- **Device info.** Model, system, and battery of this computer and of trusted devices nearby.

### Requirements

- Linux with GNOME (Mutter) on Wayland: the screen and input go through Mutter. Other desktops use xdg-desktop-portal.
- Qt 6, CMake, a C++ compiler, and the packages from `Scripts/install-deps.sh`: FFmpeg, PipeWire, libei, OpenSSL, Avahi, v4l2loopback.
- Rust ([rustup](https://rustup.rs)).
- For hardware HEVC: the NVIDIA driver (NVENC) or Mesa with VA-API (AMD, Intel). Without them the processor encodes the screen (x265).

### Build

Install the dependencies once (asks for the sudo password):

```bash
./nexus-linux/Scripts/install-deps.sh
```

The script installs the packages, the v4l2loopback camera module, the polkit rule for pairing approval, and raises the UDP buffer limit. With Secure Boot on, Ubuntu asks you to choose a MOK password: after the reboot pick Enroll MOK on the blue screen and enter it.

Then the core, from the repository root, and the window:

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

Settings has "Start with Linux": Nexus then opens when you sign in.

### Tests

```bash
ctest --test-dir build
```

Each feature has its own test in `features/<name>/Tests`. They need neither a screen nor Qt. The shared-pointer test needs the built core.

### First launch

- If a firewall is on, allow inbound TCP for Nexus, mDNS (UDP 5353), UDP 47623 (remote desktop), and UDP 47621 (shared pointer).
- The first time the shared pointer is turned on, GNOME asks to allow input capture.
- Bluetooth should be on, or Find device works only over the network.

### Good to know

- The window runs through XWayland: GNOME on Wayland hides other apps' clipboard copies from background programs, and through XWayland Nexus sees them.
- GNOME keeps Super+Space for itself. A layout change while the remote-desktop window is in front switches the language on the other computer too.
- On the processor x265 gives 20–40 fps at 2560×1440. 60 fps needs NVENC or VA-API.
- While Share pointer is on, an invisible one-pixel strip sits on the left and right edges of the primary monitor: that is how Nexus learns which file is being carried to the other computer.
- A file from another computer cannot be dropped straight into a Linux app: GNOME accepts such a drag but never reads the file. So it lands in the download folder.
- The Nexus Camera is `/dev/video42`. The Nexus Microphone exists while Nexus runs.
