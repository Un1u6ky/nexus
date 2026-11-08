# Архитектура Nexus

Nexus — общее ядро экосистемы устройств. Rust-ядро и C ABI лежат в `nexus-core`. `nexus-cli` проверяет ядро без окна. `nexus-macos`, `nexus-windows`, `nexus-ios` и `nexus-android` вызывают это ядро через FFI и говорят `NXS1`.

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
| `nexus-transport` | Trait `Transport`. Реализован TCP + TLS 1.3. Bluetooth и P2P возвращают `Unsupported` |
| `nexus-discovery` | Trait `DiscoveryProvider`, слияние по `DeviceId`, mDNS `_nexus._tcp`, UDP-пробы присутствия. Ядро само раз в секунду отвечает на пробы и шлёт свои, даже если приложение не спрашивает список: иначе телефон в фоне через несколько секунд выглядел бы офлайн. BLE — тот же trait без реализации |
| `nexus-transfer` | Поток файла: хеш, прогресс, санитизация имени, частичный файл |
| `nexus-ffi` | Стабильный C ABI. Там же формула общего курсора, без пикселей и ввода |
| `nexus-cli` | Команды `nexus` для проверки ядра без GUI |

Фича не знает, что под ней TCP. Сессия в `nexus-core` говорит с `TlsLink`.

## Identity

`DeviceId` — случайный UUID, записанный в каталог данных. Он не выводится из IP, MAC, hostname или Bluetooth-адреса. Приватный ключ — ECDSA P-256, в сообщения не входит. В `identity.json` его нет открытым текстом: на Windows байты ключа закрыты DPAPI (`privateKeyProtected`), на Mac ключ лежит в связке ключей, а в файле только `privateKeyStore: "keychain"`. Уже записанный открытый ключ перекладывается при следующей загрузке. На Linux отдельного хранилища нет, файл остаётся с правами `0600`.

## Сессия

Одно TLS-соединение сессии несёт файлы и буфер. Текст буфера и ping проходят сразу. Фото и файл идут по очереди пачками по 1 МиБ: ни одно не ждёт, пока второе закончится целиком. Кадр буфера посередине файла не обрывает передачу. Второе фото или второй файл ждут свободный слот. Сторона, которая сама открыла соединение, шлёт файл по отдельному TLS-соединению.

Буфер требует `clipboard` в пересечении возможностей. Текст длиннее одного кадра управления режется на части и собирается у получателя; весь текст не длиннее 200 МиБ. Фото — PNG не больше 200 МиБ, кусками по 64 КиБ.

## Камера и микрофон

Камера и микрофон не идут по файловому соединению. Mac, Windows или Linux открывает второе TLS с тем же рукопожатием. После него сразу уходит `MEDIA_OPEN`, и iPhone или телефон на Android забирает сокет в медиапетлю. В процессе одна такая сессия: новое открытие заменяет старое. Ядро режет кадр и блок PCM на куски и собирает их обратно. Пиксели, H.264, шкала уровня и системный микрофон остаются в приложении, не в ядре. На Mac звук в колонки не выводится: он пишется во вход Nexus Microphone. На Linux звук идёт в источник PipeWire «Nexus Microphone», а кадры — в v4l2loopback «Nexus Camera». Пока на телефоне жив захват, экран не гаснет. Уход приложения в фон захват останавливает.

## Сообщения фич и звук компьютера

Handoff, уведомления, звонки и сообщения, пульт (device-control и media-control), присутствие, фото, контакты и календарь идут одним кадром `FEATURE_MESSAGE` (`0x0401`) по той же сессии, что файлы и буфер. Тело — JSON, его схему проверяет `nexus-protocol/src/feature.rs` перед отправкой и при приёме. Ядро отдаёт кадр только доверенному устройству, которое объявило фичу, и только если эта сторона тоже её объявила. Приложение получает событие `NEXUS_EVENT_FEATURE` с JSON и само делает системную часть: EventKit, Contacts, PhotoKit, Core Audio, медиаклавиши, локальные уведомления. Оригиналы фото идут обычной передачей файлов.

Звук компьютера на телефоне — третье TLS-соединение (`STREAM_OPEN`, `STREAM_AUDIO`, `STREAM_STOP`) с тем же рукопожатием и доверием. Компьютер открывает его и шлёт PCM. Телефон получает блоки через callback медиа и играет их сам. Снятие звука (ScreenCaptureKit) и проигрывание (AVAudioEngine) остаются в Swift. Обратно, с iPhone на Mac, поток открывает расширение трансляции ReplayKit `NexusBroadcast` (`nexus-ios/features/media-streaming/broadcast`). Это отдельный процесс со своим `NexusCore`, но с той же identity: папка данных лежит в App Group, а ключ — в связке ключей группы (`nexus_set_keychain_group`). Listener и discovery расширение не запускает, оно открывает только один исходящий поток на адрес, который приложение записало в App Group.

Четыре новые возможности (`photos`, `contacts`, `calendar`, `media-control`) не входят в подписанные биты HELLO, чтобы старое ядро на Windows, Android и Linux не отклоняло рукопожатие.

## Общий курсор

Курсор не идёт через NXS1. Это UDP-пакет `NXSP` на порту 47621 и запись mDNS `_nexusptr._udp`. Формула перехода за край и сборка пакета живут в `nexus-ffi` (`nexus_pointer_step`, `nexus_pointer_encode`, `nexus_pointer_decode`). Захват мыши и постановка курсора остаются в Swift, C# и C++ (на Linux — портал InputCapture и libei для захвата, Mutter RemoteDesktop для ввода). Пока переключатель включён, каждая сторона читает `_nexusptr._udp` и шлёт приветствие на адрес из этой записи. Файлы, перетащенные через край, идут обычной передачей NXS1 с полем `dragId` (`nexus_send_drag`). Rust кладёт их в `pointer-drop/<dragId>/` и сообщает пути, а системное перетаскивание под курсором (AppKit, OLE) начинает платформа. Linux такие файлы кладёт в папку загрузок и открывает на них Files: GNOME на Wayland не забирает файл у перетаскивания, начатого чужим курсором через Xwayland.

## Виртуальный монитор

Виртуальный монитор не идёт через ядро. Это тот же канал NXRD, что у удалённого стола, только хост сначала создаёт новый монитор размером с экран зрителя, а потом захватывает его. На Mac монитор делает `CGVirtualDisplay` (`nexus-macos/features/virtual-display`, цель `CVirtualDisplay` находит частные классы по имени во время работы). На Windows монитор добавляет Virtual Display Driver, а `src/Nexus.VirtualDisplay` пишет его `vdd_settings.xml`, шлёт команду в канал `MTTVirtualDisplayPipe` и ищет новый выход через `EnumDisplayDevices`. Захват, HEVC, полноэкранное окно и ввод — те же классы remote desktop, со своим `DesktopController` в режиме дисплея.

## Что ядро умеет сейчас

Реализованы сессия, обнаружение по LAN, pairing, trust, передача файлов и буфер между Mac, Windows, Linux, iPhone и Android, а также вторая TLS-сессия камеры и микрофона с iPhone и Android на Mac, Windows и Linux. Формула общего курсора тоже в ядре, пиксели и ввод — нет. Декодирование кадра и запись в Nexus Microphone — тоже не в ядре. Остальные фичи из каталога — trait, состояние и `NotImplemented` или `Unsupported`. Успех не подделывается.

Платформа показывает диалоги разрешений сама. Ядро возвращает `PermissionRequired { feature, permission }`.

## Приложения

Mac, Windows, Linux, iPhone и Android вызывают ядро через FFI. Окно и список устройств остаются в приложении. Код фичи из каталога лежит в своей папке, а не в окне. Тест пишется вместе с фичей.

| Приложение | Окно | Папка фичи | Тест |
| --- | --- | --- | --- |
| `nexus-macos` | `nexus-app` | `features/<имя>` | `features/<имя>/Tests` |
| `nexus-windows` | `src/Nexus.App` | `src/Nexus.<Имя>` | `tests/Nexus.<Имя>.Tests` |
| `nexus-ios` | `nexus-app` | `features/<имя>` | `NexusDeviceTests` |
| `nexus-android` | `nexus-app` | `features/<имя>` | `features/<имя>/src/test` |
| `nexus-linux` | `nexus-app` | `features/<имя>` | `features/<имя>/Tests` (CTest) |

`nexus-ios` — приложение SwiftUI. Проект `Nexus.xcodeproj` линкует `libnexus_ffi.a`. Окно, сессия и вызов ядра лежат в `nexus-app`: `NexusApp` держит экран, `NexusFFI` говорит с C ABI, `NexusCore` держит список устройств. Рядом папки фич: передача файлов, буфер, камера, микрофон, батарея, сведения об устройстве, подтверждение пары и поиск. На iPhone пять вкладок: Devices, Share (файлы, буфер, ссылки), Media (камера и микрофон для компьютера, звук Mac), Remote (пульт компьютера) и Inbox (что прислали компьютеры). Фото, контакты и календарь iPhone отдаёт Mac из `features/photo-library`, `features/contacts` и `features/calendar`. Удалённого стола и общего курсора на iPhone нет. Камера и микрофон снимаются, только пока Nexus на экране, и уходят на доверенный компьютер вторым TLS-соединением. `NexusDeviceTests` проверяет эти фичи без отдельного протокола.
