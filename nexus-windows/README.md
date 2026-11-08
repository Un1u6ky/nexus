# Nexus для Windows · Nexus for Windows

[Русский](#русский) · [English](#english)

## Русский

### Что это

Приложение Nexus для Windows на C# и WinUI 3. Сеть, доверие и файлы идут через Rust-ядро ([nexus-core](../nexus-core)) по `NXS1`, так же как на Mac. Общее описание проекта: [README.md](../README.md).

### Что умеет

- **Устройства.** Поиск через mDNS `_nexus._tcp` в ядре и по Bluetooth LE. Страница Confirm devices: подтвердить, заблокировать или убрать устройство. Файлы, удалённый стол и курсор работают только с подтверждёнными. Новое сопряжение подтверждается Windows Hello: PIN, отпечатком или лицом.
- **Файлы.** Отправка кнопкой, перетаскиванием в окно, через Ctrl+V и через пункт Nexus в контекстном меню Проводника. Приём в обе стороны с прогрессом, проверкой SHA-256 и отменой. У полученного файла кнопка Show in Explorer открывает Проводник с ним.
- **Буфер обмена** с Mac, Linux, iPhone и Android: текст и фото.
- **Удалённый стол** с Mac и Linux в обе стороны. ПК отдаёт экран аппаратным HEVC и принимает мышь и клавиатуру.
- **Виртуальный монитор** с Mac в обе стороны. ПК получает ещё один монитор, который Mac показывает на весь экран, или сам становится монитором Mac. Монитор добавляет свой драйвер Nexus Display: кнопка Install driver на странице Virtual display ставит его после одного запроса администратора. Монитор есть только пока его показывают, так что курсор не уходит на пустой экран. Размер — как экран зрителя, частота 60 или 120 Гц. Выйти из полного экрана: Ctrl+Alt+Shift+D.
- **Общий курсор** с Mac и Linux. Файл или папку можно перетащить курсором на Mac и бросить в любое приложение. Можно и забрать файл с экрана Mac к себе.
- **Камера телефона.** Картинка с iPhone или Android в окне Nexus. Пока Nexus запущен, те же кадры видны другим программам как камера Nexus Camera, без драйвера ядра. Превью в окне выключено, пока его не включат кнопкой Show preview.
- **Микрофон телефона.** Звук телефона уходит в уже установленный виртуальный микрофон, например [Virtual Audio Cable](https://vb-audio.com/Cable/): другие программы выбирают его запись как микрофон. Своего драйвера микрофона на Windows у Nexus нет: Windows ставит звуковой драйвер, только если он подписан через платную подписку (EV-сертификат и подпись Microsoft). Без виртуального микрофона звук играет в динамики.
- **Найти устройство.** ПК пищит по команде с другого устройства, и пока пищит, в окне видна полоса «This PC is playing a sound.» с кнопкой Stop. Сам ПК тоже может вызвать звук на другом устройстве. Команда идёт по Bluetooth и по сети.
- **Device.** Модель, система и батарея этого ПК и доверенных устройств рядом.
- **Уведомления iPhone.** Страница Notifications в группе Phone показывает системные уведомления iPhone (всех приложений) списком и уведомлениями Windows. Они идут по Bluetooth LE через ANCS — открытый протокол Apple для аксессуаров, как у Phone Link; Nexus на iPhone не нужен. Кнопки ANCS работают в списке и в уведомлении: ответить или отклонить звонок, убрать уведомление с iPhone.

### Что нужно

- Windows 11 x64.
- .NET SDK 10. Окно использует установленный Windows App Runtime.
- Rust ([rustup](https://rustup.rs)) с инструментами сборки MSVC: только для `nexus_ffi.dll`. ПК, где окно лишь запускают, Rust не нужен.
- Для микрофона телефона в других программах: виртуальный микрофон, например [Virtual Audio Cable](https://vb-audio.com/Cable/).
- Для уведомлений iPhone: Bluetooth 4.0 (LE) на ПК.
- Для сборки драйвера виртуального монитора: Visual Studio с C++ (v143) и [Windows Driver Kit](https://learn.microsoft.com/windows-hardware/drivers/download-the-wdk). Без WDK сборка идёт дальше с предупреждением, а у Nexus нет драйвера монитора.

### Сборка

Сначала библиотека ядра, из корня репозитория:

```powershell
cargo build -p nexus-ffi --release --target x86_64-pc-windows-msvc
```

Потом приложение, из `nexus-windows`. Сборка сама кладёт `nexus_ffi.dll` рядом с программой, если находит её в `target\x86_64-pc-windows-msvc\release\` или в `nexus-windows\native\`.

```powershell
dotnet build src\Nexus.App\Nexus.App.csproj
```

Программа появляется в `nexus-windows\app\`, драйвер монитора — в `app\NexusDisplay\`. Его собирает и подписывает `Scripts\build-display-driver.ps1`: при первом запуске скрипт создаёт в хранилище текущего пользователя самоподписанный сертификат «Nexus Display Driver», и пакет работает на тех ПК, которые доверяют этому сертификату. Пока Nexus запущен, сборка не может заменить файлы: сначала закройте его.

На Mac приложение Windows не собирается: там нет .NET SDK и инструментов Windows.

### Установка и запуск

```powershell
dotnet run --project src\Nexus.App\Nexus.App.csproj
```

Один файл, чтобы отдать на другой ПК вместе с пунктом меню Проводника:

```powershell
.\Scripts\package-portable.ps1
```

Скрипт пишет `dist\Nexus.App.exe` и печатает его размер.

### Тесты

```powershell
dotnet test Nexus.sln
```

Тесты каждой возможности лежат в `tests\Nexus.<Name>.Tests`.

### Первый запуск

- Брандмауэр Windows не выключайте. При первом входящем подключении Windows сама спросит разрешение: разрешите Nexus. mDNS (UDP 5353) обычно уже разрешён.
- Права администратора не нужны: в `app.manifest` указан `asInvoker`. Исключение — установка драйвера Nexus Display для виртуального монитора: Windows один раз спросит администратора. Установка добавляет самоподписанный сертификат драйвера в доверенные (`Root` и `TrustedPublisher` компьютера); антивирус может об этом предупредить. Удалить: `NexusDisplay\NexusDisplaySetup.exe uninstall <папка NexusDisplay>` от администратора.
- Nexus слушает случайный TCP-порт и публикует его в записи `_nexus._tcp`, поле `port`.
- Уведомления iPhone: на странице Notifications включите Show iPhone notifications и выберите iPhone. Если его нет в списке, откройте на iPhone «Настройки › Bluetooth» или Nexus, нажмите Search, затем Pair и подтвердите сопряжение на iPhone. iPhone один раз спросит, давать ли уведомления этому ПК: разрешите. Если не спросил, на iPhone в «Настройки › Bluetooth» нажмите ⓘ у ПК и включите Share System Notifications.

### Полезно знать

- Разделы — в панели слева, сгруппированы как на Mac: Devices, Share и Phone, с цветными иконками. У Confirm devices стоит число устройств, ждущих подтверждения. Имя ПК, запуск с Windows и папка для файлов — в Settings внизу панели. Окно на Mica и следует теме системы.
- Команда без окна, для проверки с Mac:

  ```powershell
  dotnet run --project src\Nexus.Cli -- listen --port 8765 --dir $env:USERPROFILE\Downloads
  dotnet run --project src\Nexus.Cli -- send --host <ip> --port 8765 C:\path\to\file
  ```

  Без окна сопряжение и файлы принимаются сами. Сверьте отпечаток ключа в журнале.
- Bluetooth на ПК сканирует коротко, раз в минуту. Пока он сканирует, его служба Bluetooth не отвечает, поэтому звук «найти устройство» с телефона и Mac доходит примерно за секунду, а не сразу во время сканирования.
- Перетаскиваемые курсором файлы ждут в `%LOCALAPPDATA%\Nexus\pointer-drop` и удаляются через час.
- Приватные ключи в журнал не пишутся.
- Уведомления iPhone приходят, пока Nexus запущен (и в трее). Соединение держит Windows и восстанавливает само, когда iPhone снова рядом; тогда список собирается заново, а уведомления, бывшие на iPhone раньше, всплывающими не показываются. Выбор iPhone и переключатели лежат в `%LOCALAPPDATA%\Nexus\phone-notifications.json`.
- Пока идёт камера или микрофон телефона, Nexus выключает фоновое сканирование Wi-Fi: оно на доли секунды останавливало кадры. После остановки Windows возвращает его сама.
- Nexus Camera отдаёт программам каждый кадр телефона в его ритме. Источник камеры живёт в службе Windows Camera Frame Server: после обновления Nexus новый `NexusCamera.dll` подхватывается, когда служба перезапустится (или после перезагрузки).
- Виртуальный монитор появляется, когда Mac начинает его показывать, и пропадает, когда окно на Mac закрыто. Если Nexus закрыть или он упадёт, монитор тоже пропадёт. Прежний Virtual Display Driver больше не нужен, его можно удалить через winget.

## English

### What it is

The Nexus app for Windows, in C# and WinUI 3. The network, trust, and files go through the Rust core ([nexus-core](../nexus-core)) over `NXS1`, the same as on Mac. Project overview: [README.md](../README.md).

### What it does

- **Devices.** Discovery over mDNS `_nexus._tcp` in the core and over Bluetooth LE. The Confirm devices page trusts, blocks, or removes a device. Files, remote desktop, and the pointer work only with confirmed devices. A new pairing is confirmed with Windows Hello: a PIN, fingerprint, or face.
- **Files.** Send with a button, by dropping onto the window, with Ctrl+V, and from the Nexus item in the Explorer context menu. Both ways, with progress, SHA-256 checks, and cancel. A received file has Show in Explorer, which opens Explorer on it.
- **Clipboard** with a Mac, Linux, an iPhone, and an Android phone: text and photos.
- **Remote desktop** with a Mac and Linux both ways. The PC shares its screen as hardware HEVC and takes the mouse and keyboard.
- **Virtual display** with a Mac both ways. The PC gets one more monitor that the Mac shows full screen, or the PC becomes the Mac's monitor. Nexus's own Nexus Display driver adds the monitor: Install driver on the Virtual display page installs it after one administrator prompt. The monitor exists only while it is shown, so the pointer does not go onto an empty screen. It has the viewer's screen size and runs at 60 or 120 Hz. Press Ctrl+Alt+Shift+D to leave full screen.
- **Shared pointer** with a Mac and Linux. A file or folder can be dragged to the Mac with the pointer and dropped into any app. A file on the Mac's screen can be brought back too.
- **Phone camera.** The picture from an iPhone or Android phone shows in the Nexus window. While Nexus runs, other apps see the same frames as the Nexus Camera, with no kernel driver. The preview in the window stays off until Show preview turns it on.
- **Phone microphone.** The phone sound goes to an already installed virtual microphone, such as [Virtual Audio Cable](https://vb-audio.com/Cable/), so other apps can pick its recording side as a microphone. Nexus has no microphone driver of its own on Windows: Windows installs an audio driver only when it is signed through a paid subscription (an EV certificate and Microsoft signing). Without a virtual microphone, the sound plays through the speakers.
- **Find device.** The PC beeps on another device's command, and while it plays the window shows a "This PC is playing a sound." bar with Stop. The PC can ring other devices too. The command goes over Bluetooth and over the network.
- **Device.** Model, system, and battery of this PC and of trusted devices nearby.
- **iPhone notifications.** The Notifications page in the Phone group shows an iPhone's system notifications (of every app) as a list and as Windows notifications. They come over Bluetooth LE through ANCS, Apple's open protocol for accessories, as with Phone Link; Nexus on the iPhone is not needed. The ANCS buttons work in the list and in the notification: answer or decline a call, clear a notification from the iPhone.

### Requirements

- Windows 11 x64.
- .NET SDK 10. The window uses the installed Windows App Runtime.
- Rust ([rustup](https://rustup.rs)) with the MSVC build tools, only for `nexus_ffi.dll`. A PC that only runs the window does not need Rust.
- For the phone microphone in other apps: a virtual microphone, such as [Virtual Audio Cable](https://vb-audio.com/Cable/).
- For iPhone notifications: Bluetooth 4.0 (LE) on the PC.
- To build the virtual display driver: Visual Studio with C++ (v143) and the [Windows Driver Kit](https://learn.microsoft.com/windows-hardware/drivers/download-the-wdk). Without the WDK the build goes on with a warning, and Nexus has no display driver.

### Build

First the core library, from the repository root:

```powershell
cargo build -p nexus-ffi --release --target x86_64-pc-windows-msvc
```

Then the app, from `nexus-windows`. The build copies `nexus_ffi.dll` next to the program when it finds it in `target\x86_64-pc-windows-msvc\release\` or `nexus-windows\native\`.

```powershell
dotnet build src\Nexus.App\Nexus.App.csproj
```

The program lands in `nexus-windows\app\`, the display driver in `app\NexusDisplay\`. `Scripts\build-display-driver.ps1` builds and signs it: on its first run the script makes a self-signed "Nexus Display Driver" certificate in the current user's store, and the package works on PCs that trust that certificate. While Nexus runs, the build cannot replace its files: quit it first.

The Windows app does not build on a Mac: there is no .NET SDK or Windows toolchain there.

### Install and run

```powershell
dotnet run --project src\Nexus.App\Nexus.App.csproj
```

One file to hand to another PC, together with the Explorer menu item:

```powershell
.\Scripts\package-portable.ps1
```

The script writes `dist\Nexus.App.exe` and prints its size.

### Tests

```powershell
dotnet test Nexus.sln
```

Each feature's tests live in `tests\Nexus.<Name>.Tests`.

### First launch

- Keep Windows Firewall on. On the first inbound connection Windows asks on its own: allow Nexus. mDNS (UDP 5353) is usually allowed already.
- Administrator rights are not needed: `app.manifest` requests `asInvoker`. The one exception is installing the Nexus Display driver for the virtual display: Windows asks for an administrator once. The install trusts the driver's self-signed certificate (the machine's `Root` and `TrustedPublisher` stores); an antivirus may warn about it. To remove it, run `NexusDisplay\NexusDisplaySetup.exe uninstall <NexusDisplay folder>` as an administrator.
- Nexus listens on a random TCP port and publishes it in the `_nexus._tcp` record, field `port`.
- iPhone notifications: on the Notifications page turn on Show iPhone notifications and pick the iPhone. If it is not listed, open Settings › Bluetooth or Nexus on the iPhone, press Search, then Pair, and confirm pairing on the iPhone. The iPhone asks once whether to share notifications with this PC: allow it. If it did not ask, tap ⓘ next to the PC in Settings › Bluetooth on the iPhone and turn on Share System Notifications.

### Good to know

- The pages are in the pane on the left, grouped as on the Mac into Devices, Share, and Phone, with coloured icons. Confirm devices shows how many devices wait for confirmation. The PC name, Start with Windows, and the save folder are in Settings at the bottom of the pane. The window uses Mica and follows the system theme.
- A command without the window, for a check with a Mac:

  ```powershell
  dotnet run --project src\Nexus.Cli -- listen --port 8765 --dir $env:USERPROFILE\Downloads
  dotnet run --project src\Nexus.Cli -- send --host <ip> --port 8765 C:\path\to\file
  ```

  Without the window, pairing and files are accepted on their own. Check the key fingerprint in the log.
- Bluetooth on the PC scans briefly once a minute. While it scans, its Bluetooth service does not answer, so a Find device sound from a phone or a Mac arrives in about a second rather than instantly during a scan.
- Files dragged with the pointer wait in `%LOCALAPPDATA%\Nexus\pointer-drop` and are removed after an hour.
- Private keys are never written to the log.
- iPhone notifications arrive while Nexus runs (in the tray too). Windows keeps the connection and restores it by itself when the iPhone is near again; the list is then built again, and notifications that were on the iPhone before do not pop up. The chosen iPhone and the switches are kept in `%LOCALAPPDATA%\Nexus\phone-notifications.json`.
- While the phone camera or microphone runs, Nexus turns off background Wi-Fi scanning: it stalled frames for a fraction of a second. Windows turns it back on by itself after the stream stops.
- Nexus Camera gives apps every phone frame at the phone's own pace. The camera source lives in the Windows Camera Frame Server service: after a Nexus update the new `NexusCamera.dll` is picked up once that service restarts (or after a reboot).
- The virtual monitor appears when the Mac starts showing it and goes away when the Mac window closes. It also goes away when Nexus quits or crashes. The earlier Virtual Display Driver is no longer needed and can be removed with winget.
