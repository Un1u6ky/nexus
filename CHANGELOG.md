# Изменения / Changelog

[Русский](#русский) · [English](#english)

## Русский

Здесь записано, что меняется от версии к версии. Новые записи — сверху. Номера версий: `основная.дополнительная`, например 1.0, 1.1, 2.0.

### 1.0 — 1 декабря 2026

Первая публичная версия. Приложения для macOS, Windows, iPhone, Android и Linux на общем ядре на Rust.

- **Передача файлов и папок** между всеми пятью системами, с проверкой SHA-256 и кнопкой, которая ведёт к полученному файлу.
- **Буфер обмена**: текст и картинки между всеми пятью системами.
- **Удалённый стол**: экран и управление между Mac, Windows и Linux, видео HEVC, в одной сети и по mesh-сети вроде Tailscale.
- **Виртуальный монитор**: экран другого компьютера как второй монитор, 60 или 120 Гц, на Mac, Windows (свой драйвер Nexus Display) и Linux (GNOME на Wayland).
- **Общий курсор и клавиатура** между Mac, Windows и Linux, с переносом файлов курсором.
- **Камера и микрофон телефона** (iPhone и Android) на компьютере: Nexus Camera и Nexus Microphone.
- **Звук компьютера на телефоне и звук телефона на компьютере.**
- **Телефон как пульт**: медиаклавиши, громкость, блокировка и сон компьютера.
- **Фото, контакты и календарь телефона** на компьютере.
- **Уведомления телефона на компьютере**, включая уведомления iPhone по Bluetooth (ANCS) на Windows и Linux.
- **Звонок и SMS через телефон**, ссылки и текст на другом устройстве (handoff).
- **Найти устройство** звуком, по сети и по Bluetooth.
- **Сведения об устройстве**: модель, система, заряд батареи.
- **Присутствие** и блокировка компьютера, когда телефон ушёл; одинаковый режим «Не беспокоить» на Linux и Android.
- **Доверие по ключу**: сопряжение подтверждается биометрией или паролем, а оба устройства показывают один и тот же шестизначный код из обоих ключей; все соединения зашифрованы. В объявлениях по сети и Bluetooth вместо постоянного идентификатора сменяемый. Ключ устройства хранится в системном хранилище на всех пяти системах: связка ключей, DPAPI, Android Keystore, Secret Service.
- **Русский язык** во всех приложениях.
- **Обратная связь** в настройках: письмо на nexus_app_feedback@proton.me; внизу настроек — версия приложения. На Mac настройки — страница в боковом списке.
- Лицензия GPL-3.0-or-later.

## English

This file records what changes from version to version. New entries go on top. Version numbers are `major.minor`, for example 1.0, 1.1, 2.0.

### 1.0 — December 1, 2026

The first public version. Apps for macOS, Windows, iPhone, Android, and Linux on a shared Rust core.

- **File and folder transfer** between all five systems, with a SHA-256 check and a button that leads to the received file.
- **Clipboard**: text and pictures between all five systems.
- **Remote desktop**: screen and control between Mac, Windows, and Linux, HEVC video, on one network and over a mesh network such as Tailscale.
- **Virtual display**: another computer's screen as a second monitor, 60 or 120 Hz, on Mac, Windows (Nexus's own Nexus Display driver), and Linux (GNOME on Wayland).
- **Shared pointer and keyboard** between Mac, Windows, and Linux, with dragging files across.
- **The phone's camera and microphone** (iPhone and Android) on a computer: Nexus Camera and Nexus Microphone.
- **A computer's sound on a phone and a phone's sound on a computer.**
- **The phone as a remote**: media keys, volume, locking the computer and putting it to sleep.
- **The phone's photos, contacts, and calendar** on a computer.
- **The phone's notifications on a computer**, including iPhone notifications over Bluetooth (ANCS) on Windows and Linux.
- **Calls and SMS through the phone**, links and text on another device (handoff).
- **Find a device** by sound, over the network and over Bluetooth.
- **Device info**: model, system, battery charge.
- **Presence** and locking the computer when the phone goes away; the same Do Not Disturb mode on Linux and Android.
- **Trust by key**: pairing is confirmed with biometrics or a password, and both devices show the same six-digit code made from both keys; every connection is encrypted. Announcements on the network and over Bluetooth carry a rotating identifier in place of a permanent one. The device key lives in the system store on all five systems: the keychain, DPAPI, Android Keystore, the Secret Service.
- **Russian** in every app.
- **Feedback** in Settings: a mail to nexus_app_feedback@proton.me; the app version at the bottom of Settings. On the Mac, Settings is a page in the sidebar.
- Licensed under GPL-3.0-or-later.
