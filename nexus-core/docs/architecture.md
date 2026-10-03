# Архитектура Nexus

Nexus — общее ядро экосистемы устройств. Rust-ядро и C ABI лежат в `nexus-core`. `nexus-cli` проверяет ядро без окна. `nexus-macos` уже вызывает это ядро через FFI и говорит `NXS1`. `nexus-windows` пока на своём протоколе `NX01` и к ядру не подключён.

```mermaid
flowchart TD
  cli[nexus_cli]
  ffi[nexus_ffi]
  core[nexus_core]
  disc[nexus_discovery]
  xfer[nexus_transfer]
  proto[nexus_protocol]
  transport[nexus_transport]
  cli --> core
  ffi --> core
  core --> disc
  core --> xfer
  xfer --> transport
  transport --> proto
  disc --> proto
```

Границы проведены модулями, а не десятком пустых крейтов.

| Крейт | Роль |
| --- | --- |
| `nexus-protocol` | Кадры `NXS1`, JSON-тела, канонические подписи |
| `nexus-core` | Identity, capabilities, events, permissions, pairing, сессия, фичи |
| `nexus-transport` | Trait `Transport`. Реализован TCP + TLS 1.3. Bluetooth, P2P и relay возвращают `Unsupported` |
| `nexus-discovery` | Trait `DiscoveryProvider`, слияние по `DeviceId`, mDNS `_nexus._tcp`. BLE — тот же trait без реализации |
| `nexus-transfer` | Поток файла: хеш, прогресс, санитизация имени, частичный файл |
| `nexus-ffi` | Стабильный C ABI |
| `nexus-cli` | Команды `nexus` для проверки ядра без GUI |

Фича не знает, что под ней TCP. Сессия в `nexus-core` говорит с `TlsLink`.

## Identity

`DeviceId` — случайный UUID, записанный в каталог данных. Он не выводится из IP, MAC, hostname или Bluetooth-адреса. Приватный ключ — ECDSA P-256, в сообщения не входит. На диске это `identity.json` с правами `0600` на Unix. Keychain, DPAPI, Linux secret storage, Android Keystore и iOS Keychain — адаптеры платформы. Ядро их не имитирует.

## Что ядро умеет сейчас

Реализованы сессия, обнаружение по LAN, pairing, trust и передача файлов. Остальные фичи из каталога — trait, состояние и `NotImplemented` или `Unsupported`. Успех не подделывается.

Платформа показывает диалоги разрешений сама. Ядро возвращает `PermissionRequired { feature, permission }`.
