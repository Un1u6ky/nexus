# Nearby Drop for Windows

[Русский](#русский) · [English](#english)

Windows-клиент внутри [Nexus](../README.md). Файлы идут напрямую по локальной сети. Аккаунта, облака и relay в этой версии нет. Этот клиент всё ещё говорит на `NX01` и не подключён к Rust-ядру, поэтому текущее окно `nexus-macos` его не видит.

Windows client inside [Nexus](../README.md). Files move directly over the local network. There is no account, cloud, or relay in this version. This client still speaks `NX01` and is not linked to the Rust core, so the current `nexus-macos` window will not see it.

Контракт `NX01`: [Protocol/PROTOCOL.md](../nexus-macos/Protocol/PROTOCOL.md). Это не протокол Apple.

## Русский

Nearby Drop ищет компьютеры рядом и в локальной сети, запоминает их по ключу, а не по имени, и передаёт файлы напрямую.

Файл уходит только если оба компьютера в одной сети: домашний Wi‑Fi или один роутер. Через интернет передача не работает. Bluetooth только замечает, что устройство близко. Сами байты идут по TCP с взаимным TLS 1.3.

### Что есть в этом клиенте

- Окно WinUI 3: устройства рядом, отправка, перетаскивание файлов, прогресс, Allow / Reject, Accept / Decline, список доверенных, Block и Remove.
- Поиск по Bluetooth LE и по DNS-SD (`_nearbydrop._tcp`) через Windows `dnsapi`.
- Пара по `(deviceId, SHA-256 открытого ключа P-256)`. Приватный ключ лежит в Credential Manager и перед записью закрыт DPAPI.
- Отправитель подключается, получатель слушает. Чтение потока не считает один `Receive` одним сообщением.
- Передача в обе стороны потоком, SHA-256 по ходу записи, отмена и отказ от имён вроде `../../file.exe`.
- CLI для проверки с Mac без окна.

Пока нет: Android, iOS, Linux, буфер обмена, уведомления, удалённый ввод, облако, аккаунты и интернет-relay. `InternetP2PTransport` и `RelayTransport` только отказываются соединяться. По Bluetooth байты файла не идут.

### Сборка

Нужны Windows 11 x64 и .NET SDK 8. На этой машине уже стоит Windows App Runtime 2.5, окно использует его. Сборка не просит права администратора: в `app.manifest` указан `asInvoker`. Самодостаточная сборка `win-x64` здесь блокируется Smart App Control, поэтому приложение зависит от установленного runtime.

```powershell
dotnet test NearbyDrop.sln
dotnet build src\NearbyDrop.App\NearbyDrop.App.csproj
dotnet build src\NearbyDrop.Cli\NearbyDrop.Cli.csproj
```

### Запуск

```powershell
dotnet run --project src\NearbyDrop.App\NearbyDrop.App.csproj
```

Значок окна — `NearbyDrop.ico` из `assets/windows`. Тот же рисунок стоит в шапке окна.

### Проверка с Mac

Оба компьютера должны быть в одной локальной сети. На этой машине это Ethernet `192.168.2.36/24`. Wi‑Fi адаптер есть, но при написании клиента он был отключён. Профиль сети — Public.

Брандмауэр Windows остаётся включённым. Входящий TCP закрыт, пока система сама не спросит разрешение: в этом окне нужно разрешить Nearby Drop. mDNS UDP 5353 уже разрешён на Public и Private. Брандмауэр не выключается.

Приложение слушает случайный TCP-порт и публикует его в TXT-записи `_nearbydrop._tcp`, поле `port`.

Текущий `nexus-macos` и его `nearbydrop-cli` говорят на `NXS1`. С этим окном они не соединяются. Пока Windows не переведён на ядро, клиент проверяется своим CLI.

Без окна pairing и входящие файлы принимаются автоматически. Смотрите отпечаток ключа в журнале, прежде чем доверять этому режиму.

```powershell
dotnet run --project src\NearbyDrop.Cli -- listen --port 8765 --dir $env:USERPROFILE\Downloads
dotnet run --project src\NearbyDrop.Cli -- send --host <ip> --port 8765 C:\path\to\file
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

Nearby Drop finds computers nearby and on the local network, remembers them by key rather than by name, and transfers files directly.

A file moves only when both computers share one network. It does not cross the internet. Bluetooth only notices that a device is close. The bytes travel over TCP with mutual TLS 1.3.

### What this client does

- WinUI 3 window: nearby devices, send, drag and drop, progress, Allow / Reject, Accept / Decline, trusted list, block, remove.
- Discovery over Bluetooth LE and DNS-SD (`_nearbydrop._tcp`) through the Windows `dnsapi` APIs.
- Pairing by device id and SHA-256 of the P-256 public key. The private key stays in Credential Manager, wrapped with DPAPI.
- TCP with mutual TLS 1.3. The sender connects. The receiver listens.
- Streaming file transfer both ways, SHA-256 while writing, cancel, and rejection of names such as `../../file.exe`.
- CLI for a Mac check without the window.

Not in this version: Android, iOS, Linux, clipboard, notifications, remote input, cloud, accounts, internet relay. `InternetP2PTransport` and `RelayTransport` exist only as extension points and refuse to connect. Bluetooth never carries file bytes.

### Build

Windows 11 x64, .NET SDK 8. This PC already has Windows App Runtime 2.5, and the window uses it. The build does not ask for Administrator: `app.manifest` requests `asInvoker`. A self-contained `win-x64` build is blocked here by Smart App Control, so the app stays framework-dependent.

```powershell
dotnet test NearbyDrop.sln
dotnet build src\NearbyDrop.App\NearbyDrop.App.csproj
dotnet build src\NearbyDrop.Cli\NearbyDrop.Cli.csproj
```

### Run

```powershell
dotnet run --project src\NearbyDrop.App\NearbyDrop.App.csproj
```

The window icon is `NearbyDrop.ico`, copied from `assets/windows`. The same picture is shown in the header.

### Try it with a Mac

Both computers need to be on the same LAN. On this machine that is Ethernet `192.168.2.36/24`. Wi-Fi is present but was disconnected when the client was written. The network profile here is Public.

Windows Firewall stays enabled. Inbound TCP is blocked until Windows shows its own prompt; allow Nearby Drop. mDNS UDP 5353 is already allowed on Public and Private. Do not turn the firewall off.

The app listens on an ephemeral TCP port and publishes it in the `_nearbydrop._tcp` TXT `port` record.

The current `nexus-macos` app and its `nearbydrop-cli` speak `NXS1`. They will not connect to this window. Until Windows uses the core, check this client with its own CLI.

Without the window, pairing and incoming files are accepted automatically. Read the fingerprint in the log before trusting that peer.

```powershell
dotnet run --project src\NearbyDrop.Cli -- listen --port 8765 --dir $env:USERPROFILE\Downloads
dotnet run --project src\NearbyDrop.Cli -- send --host <ip> --port 8765 C:\path\to\file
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
