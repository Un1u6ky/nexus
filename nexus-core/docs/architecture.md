# Архитектура Nexus

Nexus — общее ядро экосистемы устройств. Rust-ядро и C ABI лежат в `nexus-core`. `nexus-cli` проверяет ядро без окна. `nexus-macos` и `nexus-windows` вызывают это ядро через FFI и говорят `NXS1`.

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
| `nexus-ffi` | Стабильный C ABI. Там же формула общего курсора, без пикселей и ввода |
| `nexus-cli` | Команды `nexus` для проверки ядра без GUI |

Фича не знает, что под ней TCP. Сессия в `nexus-core` говорит с `TlsLink`.

## Identity

`DeviceId` — случайный UUID, записанный в каталог данных. Он не выводится из IP, MAC, hostname или Bluetooth-адреса. Приватный ключ — ECDSA P-256, в сообщения не входит. В `identity.json` его нет открытым текстом: на Windows байты ключа закрыты DPAPI (`privateKeyProtected`), на Mac ключ лежит в связке ключей, а в файле только `privateKeyStore: "keychain"`. Уже записанный открытый ключ перекладывается при следующей загрузке. На Linux отдельного хранилища нет, файл остаётся с правами `0600`.

## Сессия

Одно TLS-соединение сессии несёт файлы и буфер. Текст буфера и ping проходят сразу. Фото и файл идут по очереди пачками по 1 МиБ: ни одно не ждёт, пока второе закончится целиком. Кадр буфера посередине файла не обрывает передачу. Второе фото или второй файл ждут свободный слот. Сторона, которая сама открыла соединение, шлёт файл по отдельному TLS-соединению.

Буфер требует `clipboard` в пересечении возможностей. Текст длиннее одного кадра управления режется на части и собирается у получателя; весь текст не длиннее 200 МиБ. Фото — PNG не больше 200 МиБ, кусками по 64 КиБ.

## Общий курсор

Курсор не идёт через NXS1. Это UDP-пакет `NXSP` на порту 47621 и запись mDNS `_nexusptr._udp`. Формула перехода за край и сборка пакета живут в `nexus-ffi` (`nexus_pointer_step`, `nexus_pointer_encode`, `nexus_pointer_decode`). Захват мыши и постановка курсора остаются в Swift и C#. Пока переключатель включён, каждая сторона читает `_nexusptr._udp` и шлёт приветствие на адрес из этой записи.

## Что ядро умеет сейчас

Реализованы сессия, обнаружение по LAN, pairing, trust, передача файлов и буфер между Mac и Windows. Формула общего курсора тоже в ядре, пиксели и ввод — нет. Остальные фичи из каталога — trait, состояние и `NotImplemented` или `Unsupported`. Успех не подделывается.

Платформа показывает диалоги разрешений сама. Ядро возвращает `PermissionRequired { feature, permission }`.
