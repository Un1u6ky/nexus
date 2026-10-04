# Nexus for Windows

[Русский](#русский) · [English](#english)

Windows-клиент внутри [Nexus](../README.md). Окно WinUI прежнее. Сеть, доверие и файлы идут через Rust-ядро и `NXS1`, как на Mac.

Windows client inside [Nexus](../README.md). The WinUI window is unchanged. The network, trust, and files go through the Rust core and `NXS1`, the same as on Mac.

## Русский

Nexus ищет компьютеры рядом и в локальной сети, запоминает их по ключу, а не по имени, и передаёт файлы напрямую.

В одной локальной сети файл идёт напрямую. Bluetooth только замечает, что устройство близко, и байты по нему не идут. Если адреса в сети нет, оба компьютера подключаются к одному `nexus relay`: внутри туннеля остаётся TCP и взаимный TLS 1.3.

### Что есть в этом клиенте

- Окно WinUI 3: устройства рядом, отправка, перетаскивание файлов, прогресс, Allow / Reject, Accept / Decline, список доверенных, Block и Remove.
- Поиск по Bluetooth LE (радио Windows) и по mDNS `_nexus._tcp` в ядре.
- Пара по идентификатору устройства и отпечатку ключа. Источник истины — ядро. Смена имени не создаёт новое устройство, смена ключа создаёт.
- Отправитель подключается, получатель слушает. Чтение потока не считает один `Receive` одним сообщением.
- Передача в обе стороны потоком, SHA-256 по ходу записи, отмена и отказ от имён вроде `../../file.exe`.
- CLI для проверки с Mac без окна.

Пока нет: Android, iOS, Linux, буфер обмена, уведомления, удалённый ввод, облако и аккаунты. Старый код `NX01` в сборке остаётся только для прежних тестов и из окна не вызывается. По Bluetooth байты файла не идут.

### Сборка

Нужны Windows 11 x64 и .NET SDK 8. На этой машине уже стоит Windows App Runtime 2.5, окно использует его. Сборка не просит права администратора: в `app.manifest` указан `asInvoker`. Самодостаточная сборка `win-x64` здесь блокируется Smart App Control, поэтому приложение зависит от установленного runtime.

```powershell
dotnet test Nexus.sln
dotnet build src\Nexus.App\Nexus.App.csproj
dotnet build src\Nexus.Cli\Nexus.Cli.csproj
```

### Запуск

```powershell
dotnet run --project src\Nexus.App\Nexus.App.csproj
```

Значок окна — `Nexus.ico` из `assets/windows`. Тот же рисунок стоит в шапке окна.

### Проверка с Mac

Оба компьютера должны быть в одной локальной сети. На этой машине это Ethernet `192.168.2.36/24`. Wi‑Fi адаптер есть, но при написании клиента он был отключён. Профиль сети — Public.

Брандмауэр Windows остаётся включённым. Входящий TCP закрыт, пока система сама не спросит разрешение: в этом окне нужно разрешить Nexus. mDNS UDP 5353 уже разрешён на Public и Private. Брандмауэр не выключается.

Приложение слушает случайный TCP-порт и публикует его в TXT-записи `_nexus._tcp`, поле `port`.

Окно и CLI говорят на `NXS1` и видят `nexus-macos`. Рядом с exe должна лежать `nexus_ffi.dll`. На Windows её даёт `cargo build -p nexus-ffi --release --target x86_64-pc-windows-msvc`. Адрес реле: `NEXUS_RELAY` или `%LOCALAPPDATA%\Nexus\relay.txt`. Само реле: `nexus relay --port 7878`.

Без окна pairing и входящие файлы принимаются автоматически. Смотрите отпечаток ключа в журнале, прежде чем доверять этому режиму.

```powershell
dotnet run --project src\Nexus.Cli -- listen --port 8765 --dir $env:USERPROFILE\Downloads
dotnet run --project src\Nexus.Cli -- send --host <ip> --port 8765 C:\path\to\file
```

В окне те же шаги: Allow, Send files и Accept. Полученный файл сам не открывается.

### Журнал

```
[DISCOVERY] Found MacBook Pro
[DISCOVERY] LAN endpoint: 192.168.1.20:53512
[PAIRING] Pair request received
[PAIRING] Device trusted
[TRANSFER] Starting file transfer
[TRANSFER] 250 MB / 1 GB
[TRANSFER] Completed
```

Приватные ключи в журнал не пишутся.

## English

Nexus finds computers nearby and on the local network, remembers them by key rather than by name, and transfers files directly.

On one LAN the file goes directly. Bluetooth only notices that a device is close and never carries the bytes. Without a LAN address both computers connect to the same `nexus relay`; TCP and mutual TLS 1.3 stay inside that tunnel.

### What this client does

- WinUI 3 window: nearby devices, send, drag and drop, progress, Allow / Reject, Accept / Decline, trusted list, block, remove.
- Discovery over Bluetooth LE (the Windows radio) and mDNS `_nexus._tcp` inside the core.
- Pairing by device id and key fingerprint. The core is the source of truth. A new name is the same device. A new key is a new device.
- TCP with mutual TLS 1.3. The sender connects. The receiver listens.
- Streaming file transfer both ways, SHA-256 while writing, cancel, and rejection of names such as `../../file.exe`.
- CLI for a Mac check without the window.

Not in this version: Android, iOS, Linux, clipboard, notifications, remote input, cloud, and accounts. The old `NX01` sources stay only so the previous tests still compile. The window does not call them. Bluetooth never carries file bytes.

### Build

Windows 11 x64, .NET SDK 8. This PC already has Windows App Runtime 2.5, and the window uses it. The build does not ask for Administrator: `app.manifest` requests `asInvoker`. A self-contained `win-x64` build is blocked here by Smart App Control, so the app stays framework-dependent.

```powershell
dotnet test Nexus.sln
dotnet build src\Nexus.App\Nexus.App.csproj
dotnet build src\Nexus.Cli\Nexus.Cli.csproj
```

### Run

```powershell
dotnet run --project src\Nexus.App\Nexus.App.csproj
```

The window icon is `Nexus.ico`, copied from `assets/windows`. The same picture is shown in the header.

### Try it with a Mac

Both computers need to be on the same LAN. On this machine that is Ethernet `192.168.2.36/24`. Wi-Fi is present but was disconnected when the client was written. The network profile here is Public.

Windows Firewall stays enabled. Inbound TCP is blocked until Windows shows its own prompt; allow Nexus. mDNS UDP 5353 is already allowed on Public and Private. Do not turn the firewall off.

The app listens on an ephemeral TCP port and publishes it in the `_nexus._tcp` TXT `port` record.

The window and the CLI speak `NXS1` and can see `nexus-macos`. `nexus_ffi.dll` has to sit next to the exe. On Windows, `cargo build -p nexus-ffi --release --target x86_64-pc-windows-msvc` produces it. Relay address: `NEXUS_RELAY` or `%LOCALAPPDATA%\Nexus\relay.txt`. The relay itself: `nexus relay --port 7878`.

Without the window, pairing and incoming files are accepted automatically. Read the fingerprint in the log before trusting that peer.

```powershell
dotnet run --project src\Nexus.Cli -- listen --port 8765 --dir $env:USERPROFILE\Downloads
dotnet run --project src\Nexus.Cli -- send --host <ip> --port 8765 C:\path\to\file
```

In the window the same steps are Allow, Send files, and Accept. Received files are not opened.

### Logs

```
[DISCOVERY] Found MacBook Pro
[DISCOVERY] LAN endpoint: 192.168.1.20:53512
[PAIRING] Pair request received
[PAIRING] Device trusted
[TRANSFER] Starting file transfer
[TRANSFER] 250 MB / 1 GB
[TRANSFER] Completed
```

Private keys are not written to the log.
