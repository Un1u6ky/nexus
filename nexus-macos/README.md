# Nexus для macOS · Nexus for macOS

[Русский](#русский) · [English](#english)

## Русский

### Что это

Приложение Nexus для Mac: окно на SwiftUI и значок в строке меню. Сеть, доверие и файлы идут через Rust-ядро ([nexus-core](../nexus-core)) по `NXS1`. Общее описание проекта: [README.md](../README.md).

### Что умеет

- **Устройства.** Список приходит из ядра (mDNS `_nexus._tcp`) и по Bluetooth. Страница Confirm devices: подтвердить, заблокировать или убрать устройство. Новое сопряжение подтверждается Touch ID или паролем Mac.
- **Файлы.** Один или несколько файлов и папка, в обе стороны. Приём в «Загрузки» или в выбранную папку. Проверка размера и SHA-256, отмена, защита от имён вроде `../../file`. У полученного файла кнопка Show in Finder открывает Finder с ним.
- **Буфер обмена** с доверенным компьютером, iPhone и Android: текст и фото.
- **Удалённый стол** с ПК на Windows и Linux в обе стороны: Mac показывает свой экран или смотрит экран другого компьютера. Картинка в HEVC, управление мышью и клавиатурой.
- **Виртуальный монитор** с ПК на Windows в обе стороны. Mac получает ещё один монитор, который ПК показывает на весь экран, или сам становится монитором ПК. Монитор делает частный `CGVirtualDisplay`, без драйвера. Размер — как экран зрителя, частота 60 или 120 Гц. Выйти из полного экрана: Control-Option-Shift-D.
- **Общий курсор** с ПК на Windows и Linux: мышь и клавиатура уходят за край экрана. Файл или папку можно перетащить курсором на другой компьютер и бросить в любое приложение под курсором. Можно и забрать файл с экрана ПК к себе.
- **Микрофон телефона.** С iPhone или Android: шкала уровня и системный вход Nexus Microphone для других программ. В колонки звук не идёт.
- **Камера телефона в OBS.** Источник Nexus Camera, 1920×1080, 60 кадров. Системной камеры для других программ нет: для неё нужен платный Apple Developer Program, поэтому пункт Remote camera в меню скрыт.
- **Найти устройство.** Mac пищит по команде с другого устройства и сам вызывает звук на другом. Команда идёт по Bluetooth и по сети.
- **Device.** Модель, система и батарея этого Mac и доверенных устройств рядом.

### Что нужно

- macOS 14 или новее.
- Swift из Command Line Tools (`xcode-select --install`). Полный Xcode не обязателен.
- Rust ([rustup](https://rustup.rs)).
- Для камеры: [OBS](https://obsproject.com) в `/Applications`.

### Сборка

Сначала библиотека ядра, из корня репозитория:

```bash
cargo build -p nexus-ffi --release
```

Потом приложение, из `nexus-macos`:

```bash
./Scripts/package-app.sh
```

Скрипт собирает release, кладёт бандл в `App/Nexus.app`, подписывает его ad-hoc и ставит плагин OBS, если OBS уже есть. Перед заменой он закрывает запущенный Nexus. Драйвер Nexus Microphone ставится, только когда изменился его код, потому что переустановка перезапускает звук системы. Переставить его принудительно: `NEXUS_MIC_REINSTALL=1 ./Scripts/package-app.sh`.

### Установка и запуск

```bash
open ./App/Nexus.app
```

Для разработки окно можно запустить без бандла: `swift run Nexus`. Плагин OBS отдельно, если OBS поставили позже: `./Scripts/install-obs-plugin.sh`.

Камера в OBS:

1. Полностью закройте OBS и откройте снова: Nexus Camera появляется только после перезапуска.
2. В Nexus выберите Remote camera, доверенный телефон и Start.
3. В OBS: «Настройки → Видео», базовое разрешение `1920×1080`, частота `60`.
4. В сцене: «Источники → + → Nexus Camera». Пока телефон не передаёт картинку, источник чёрный.

### Тесты

`swift test` здесь не работает: в Command Line Tools нет XCTest. Тесты — отдельные программы:

```bash
swift run nexus-bridge-tests      # мост к ядру
swift run nexus-file-tests
swift run nexus-pointer-tests
swift run nexus-rd-tests
swift run nexus-vd-tests        # виртуальный монитор
```

Все цели тестов перечислены в `Package.swift`: `nexus-*-tests`.

### Первый запуск

- macOS спросит доступ к локальной сети и Bluetooth.
- Связка ключей «Вход» может спросить пароль Mac: приложение читает свой ключ устройства. «Разрешать всегда» запоминает выбор.
- Удалённый стол и виртуальный монитор на этом Mac требуют «Запись экрана», управление этим Mac и общий курсор требуют «Универсальный доступ».
- Сборка без App Sandbox и с ad-hoc подписью: Bonjour и входящий TCP работают без платного профиля разработчика.

### Полезно знать

- Окно: слева боковая панель со страницами по группам, будущие функции свёрнуты в Coming later. В File transfer файлы можно бросить прямо на плитку устройства. Имя Mac, запуск при входе и папка для файлов — в окне Settings: шестерёнка справа вверху окна, Nexus → Settings… (⌘,) или меню значка в строке меню.
- При входе в систему окно не открывается, Nexus остаётся в строке меню.
- Вторая сторона для проверки — ПК на Windows или команда `nexus` из корня ([README.md](../README.md#ядро-и-cli)). Без окна есть и своя проверка: `swift run nexus-cli listen --dir ~/Downloads` и `swift run nexus-cli send --host 127.0.0.1 --port <port> ~/some-file`.
- Перетаскиваемые курсором файлы ждут в `~/Library/Application Support/Nexus/pointer-drop` и удаляются через час.
- Виртуальный монитор использует частный API macOS. Если в новой версии macOS его не станет, страница Virtual display скажет, что монитор добавить нельзя. Монитор живёт, пока его показывают: закрыли окно на другом компьютере — монитор пропал, окна вернулись на экраны Mac.

## English

### What it is

The Nexus app for Mac: a SwiftUI window and a menu-bar icon. The network, trust, and files go through the Rust core ([nexus-core](../nexus-core)) over `NXS1`. Project overview: [README.md](../README.md).

### What it does

- **Devices.** The list comes from the core (mDNS `_nexus._tcp`) and from Bluetooth. The Confirm devices page trusts, blocks, or removes a device. A new pairing is confirmed with Touch ID or the Mac password.
- **Files.** One or more files and a folder, both ways. Saves to Downloads or a chosen folder. Size and SHA-256 checks, cancel, and rejection of names such as `../../file`. A received file has Show in Finder, which opens Finder on it.
- **Clipboard** with a trusted computer, an iPhone, and an Android phone: text and photos.
- **Remote desktop** with a Windows PC or Linux both ways: the Mac shares its screen or views the other computer. HEVC picture, mouse and keyboard control.
- **Virtual display** with a Windows PC both ways. The Mac gets one more monitor that the PC shows full screen, or the Mac becomes the PC's monitor. The private `CGVirtualDisplay` makes the monitor, with no driver. It has the viewer's screen size and runs at 60 or 120 Hz. Press Control-Option-Shift-D to leave full screen.
- **Shared pointer** with a Windows PC or Linux: the mouse and keyboard move past the screen edge. A file or folder can be dragged to the other computer with the pointer and dropped into any app under it. A file on the PC's screen can be brought back too.
- **Phone microphone.** From an iPhone or Android phone: a level meter and the Nexus Microphone input for other apps. The sound is not played through the speakers.
- **Phone camera in OBS.** The Nexus Camera source, 1920×1080 at 60 fps. There is no system camera for other apps: that needs a paid Apple Developer Program membership, so the Remote camera item is hidden in the menu.
- **Find device.** The Mac beeps on another device's command and rings other devices. The command goes over Bluetooth and over the network.
- **Device.** Model, system, and battery of this Mac and of trusted devices nearby.

### Requirements

- macOS 14 or newer.
- Swift from the Command Line Tools (`xcode-select --install`). Full Xcode is optional.
- Rust ([rustup](https://rustup.rs)).
- For the camera: [OBS](https://obsproject.com) in `/Applications`.

### Build

First the core library, from the repository root:

```bash
cargo build -p nexus-ffi --release
```

Then the app, from `nexus-macos`:

```bash
./Scripts/package-app.sh
```

The script builds release, writes the bundle to `App/Nexus.app`, signs it ad hoc, and installs the OBS plugin when OBS is present. It quits a running Nexus before replacing it. The Nexus Microphone driver is reinstalled only when its code changed, because a reinstall restarts the system audio. To force it: `NEXUS_MIC_REINSTALL=1 ./Scripts/package-app.sh`.

### Install and run

```bash
open ./App/Nexus.app
```

During development the window can run without a bundle: `swift run Nexus`. The OBS plugin alone, when OBS came later: `./Scripts/install-obs-plugin.sh`.

The camera in OBS:

1. Quit OBS completely and open it again: Nexus Camera is listed only after the restart.
2. In Nexus choose Remote camera, a trusted phone, and Start.
3. In OBS: Settings → Video, base resolution `1920×1080`, frame rate `60`.
4. In the scene: Sources → + → Nexus Camera. The source stays black until the phone is sending video.

### Tests

`swift test` does not work here: the Command Line Tools have no XCTest. The tests are separate programs:

```bash
swift run nexus-bridge-tests      # the core bridge
swift run nexus-file-tests
swift run nexus-pointer-tests
swift run nexus-rd-tests
swift run nexus-vd-tests        # virtual display
```

`Package.swift` lists every test target: `nexus-*-tests`.

### First launch

- macOS asks for Local Network and Bluetooth.
- The login keychain may ask for the Mac password, because the app reads its own device key. "Always Allow" remembers the choice.
- Remote desktop and the virtual display on this Mac need Screen Recording; controlling this Mac and the shared pointer need Accessibility.
- The build is not sandboxed and is signed ad hoc: Bonjour and inbound TCP work without a paid developer profile.

### Good to know

- The window has a sidebar with the pages in groups; future features are folded into Coming later. In File transfer, files can be dropped straight on a device tile. The Mac name, launch at login, and the save folder are in the Settings window: the gear at the top right of the window, Nexus → Settings… (⌘,), or the menu-bar icon menu.
- A login launch does not open the window; Nexus stays in the menu bar.
- The other side for a check can be a Windows PC or the `nexus` command from the root ([README.md](../README.md#core-and-cli)). There is also a check without the window: `swift run nexus-cli listen --dir ~/Downloads` and `swift run nexus-cli send --host 127.0.0.1 --port <port> ~/some-file`.
- Files dragged with the pointer wait in `~/Library/Application Support/Nexus/pointer-drop` and are removed after an hour.
- The virtual display uses a private macOS API. If a later macOS drops it, the Virtual display page says a monitor cannot be added. The monitor lives while it is shown: when the window on the other computer closes, the monitor goes and windows move back to the Mac's screens.
