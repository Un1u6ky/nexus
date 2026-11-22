# Архитектура Nexus / Nexus architecture

[Русский](#русский) · [English](#english)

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

## Русский

Nexus — общее ядро экосистемы устройств. Rust-ядро и C ABI лежат в `nexus-core`. `nexus-cli` проверяет ядро без окна. `nexus-macos`, `nexus-windows`, `nexus-ios` и `nexus-android` вызывают это ядро через FFI и говорят `NXS1`.

Границы проведены модулями, а не десятком пустых крейтов.

| Крейт | Роль |
| --- | --- |
| `nexus-protocol` | Кадры `NXS1`, JSON-тела, канонические подписи |
| `nexus-core` | Identity, capabilities, events, permissions, pairing, сессия, фичи |
| `nexus-transport` | Trait `Transport`. Реализован TCP + TLS 1.3. Bluetooth и P2P возвращают `Unsupported` |
| `nexus-discovery` | Trait `DiscoveryProvider`, слияние по `DeviceId`, mDNS `_nexus._tcp`, UDP-пробы присутствия. В объявлениях вместо `DeviceId` сменяемый идентификатор (раз в 15 минут и при смене адресов); `nexus-core` узнаёт в нём доверенное устройство по ключу присутствия. Ядро само раз в секунду отвечает на пробы и шлёт свои, даже если приложение не спрашивает список: иначе телефон в фоне через несколько секунд выглядел бы офлайн. Отвечает оно только частным и mesh-адресам и не чаще 4 раз в секунду на адрес; пиров Tailscale спрашивает раз в 45 с и при смене адресов. BLE — тот же trait без реализации |
| `nexus-transfer` | Поток файла: хеш, прогресс, санитизация имени, частичный файл |
| `nexus-ffi` | Стабильный C ABI. Там же формула общего курсора, без пикселей и ввода |
| `nexus-cli` | Команды `nexus` для проверки ядра без GUI |

Фича не знает, что под ней TCP. Сессия в `nexus-core` говорит с `TlsLink`.

### Identity

`DeviceId` — случайный UUID, записанный в каталог данных. Он не выводится из IP, MAC, hostname или Bluetooth-адреса. Приватный ключ — ECDSA P-256, в сообщения не входит. В `identity.json` его нет открытым текстом: на Windows байты ключа закрыты DPAPI (`privateKeyProtected`), на Mac ключ лежит в связке ключей, а в файле только `privateKeyStore: "keychain"`. На Android и Linux у Rust своего хранилища нет, поэтому приложение регистрирует его через `nexus_set_key_store`: Android шифрует ключ AES-ключом из Android Keystore (`privateKeyStore: "android-keystore"`, шифротекст в `privateKeySealed`), Linux кладёт ключ в Secret Service (`privateKeyStore: "secret-service"`). Если связка ключей заблокирована (автовход), Linux-приложение не создаёт ядро, а просит Secret Service её открыть и создаёт ядро после разблокировки. Уже записанный открытый ключ перекладывается при следующей загрузке. Если хранилище не ответило, ключ остаётся в файле с правами `0600`.

### Сессия

Одно TLS-соединение сессии несёт файлы и буфер. Текст буфера и ping проходят сразу. Фото и файл идут по очереди пачками по 1 МиБ: ни одно не ждёт, пока второе закончится целиком. Кадр буфера посередине файла не обрывает передачу. Второе фото или второй файл ждут свободный слот. Сторона, которая сама открыла соединение, шлёт файл по отдельному TLS-соединению.

Буфер требует `clipboard` в пересечении возможностей. Текст длиннее одного кадра управления режется на части и собирается у получателя; весь текст не длиннее 200 МиБ. Фото — PNG не больше 200 МиБ, кусками по 64 КиБ.

Мёртвое соединение замечает система: у каждого сокета включён TCP keepalive (15 с тишины, затем 3 вопроса раз в 5 с), а запись, которая 30 с не уходит, закрывает соединение. Хеширование и чтение файлов идут вне рабочих потоков tokio, поэтому большая передача не задерживает другие сессии и камеру. Всё, что копится в памяти по воле другой стороны, ограничено: очередь камеры и звука — 4 МиБ, кадр — 64 куска, одно незавершённое фото буфера на устройство, описания файлов — по 1 КиБ на имя, увиденные устройства — 512 записей на 2 минуты, числа сопряжения — 4096 на 10 минут.

### Камера и микрофон

Камера и микрофон не идут по файловому соединению. Mac, Windows или Linux открывает второе TLS с тем же рукопожатием. После него сразу уходит `MEDIA_OPEN`, и iPhone или телефон на Android забирает сокет в медиапетлю. В процессе одна такая сессия: новое открытие заменяет старое. Ядро режет кадр и блок PCM на куски и собирает их обратно. Пиксели, H.264, шкала уровня и системный микрофон остаются в приложении, не в ядре. На Mac звук в колонки не выводится: он пишется во вход Nexus Microphone. На Linux звук идёт в источник PipeWire «Nexus Microphone», а кадры — в v4l2loopback «Nexus Camera». Пока на телефоне жив захват, экран не гаснет. Уход приложения в фон захват останавливает.

На Windows кадр декодирует Media Foundation на GPU. Аппаратный декодер пишет все кадры в один массив текстур (на RTX 3070 их 9), поэтому кадр берётся из своего слоя по `IMFDXGIBuffer::GetSubresourceIndex`: слой 0 давал старые и повторённые кадры. Поток декода ничего не ждёт: для Nexus Camera он только ставит копию кадра в один из трёх staging-слотов, а отдельный поток забирает её с `D3D11_MAP_FLAG_DO_NOT_WAIT`, когда GPU закончил, и пишет в общую память. Nexus Camera предлагает программам два формата: 1080×1920 и 1920×1080. Nexus публикует каждый кадр в том виде, как держат телефон: вертикальный в 1080×1920, лежащий на боку в 1920×1080; кадр других пропорций вписывается в свой формат видеопроцессором, с чёрными полями. Первым в списке форматов стоит тот, что совпадает с положением телефона, поэтому программа, берущая первый формат, получает кадр без полей. Frame Server читает список форматов один раз, когда камера создаётся, и отдаёт программе кадры выбранного ею размера всё время, пока она держит камеру; смену формата, объявленную потоком (`MEStreamFormatChanged`), он программе не передаёт и растягивает новые кадры в старый размер. Поэтому, когда телефон повернули и он пробыл в новом положении 0,7 с, Nexus удаляет камеру и сразу создаёт её заново; какой формат поставить первым, источник узнаёт по именованному событию `Global\Nexus.Camera.Sideways.3`, которое приложение держит, пока телефон лежит на боку. Программа, которая в этот момент показывает камеру, на мгновение её теряет и открывает снова уже в новом формате, без полей; программа, которая сама камеру заново не открывает, покажет ошибку, и камеру в ней надо выбрать ещё раз. Размер кадра записан в общей памяти у каждого слота (версия секции — 3). Превью копирует каждый кадр в свою текстуру, потому что декодер переиспользует свои, как только отпущен sample. Общую память `Global\Nexus.Camera.Frames.2` создаёт источник камеры внутри Frame Server (служба Local Service вправе создавать Global-объекты), а Nexus её открывает; до этого кадры идут через `C:\ProgramData\Nexus\frames.bin`. В заголовке номер кадра и время публикации. Источник не отвечает на запрос кадра сразу: запрос ждёт события `Global\Nexus.Camera.Ready.2`, которое Nexus ставит после каждого кадра, так что программы получают каждый кадр телефона один раз и в его ритме. Без нового кадра 200 мс источник повторяет последний. Превью держит задержку 40 мс за временем съёмки и до 120 мс после опоздавших кадров; после более долгой паузы телефона расписание начинается заново 40 мс за новым кадром, иначе ждущих кадров становится больше, чем вмещает очередь, и картинка стоит секундами. Пока идёт камера или микрофон телефона, Windows-приложение через `WlanSetInterface` выключает фоновое сканирование Wi-Fi и включает media streaming mode: сканирование уводило радио с канала и задерживало кадры на 100–900 мс. Ядро перечисляет сетевые интерфейсы для поиска устройств не чаще раза в две секунды: на iPhone один тик поиска перечислял их четыре раза и занимал 40–80 мс.

### Сообщения фич и звук компьютера

Handoff, уведомления, звонки и сообщения, пульт (device-control и media-control), присутствие, фото, контакты и календарь идут одним кадром `FEATURE_MESSAGE` (`0x0401`) по той же сессии, что файлы и буфер. Тело — JSON, его схему проверяет `nexus-protocol/src/feature.rs` перед отправкой и при приёме. Ядро отдаёт кадр только доверенному устройству, которое объявило фичу, и только если эта сторона тоже её объявила. Приложение получает событие `NEXUS_EVENT_FEATURE` с JSON и само делает системную часть: EventKit, Contacts, PhotoKit, Core Audio, медиаклавиши, локальные уведомления. На Windows это C#: схема повторена в `nexus-windows/src/Nexus.FileTransfer/Protocol/FeatureWire.cs`, маршрутизирует `FeatureHub` в `Nexus.App`, а системная часть — в проектах фич (`LockWorkStation`, громкость конечной точки Core Audio, медиаклавиши, UI Automation для вкладки браузера, всплывающие уведомления Windows). Оригиналы фото идут обычной передачей файлов. На Android схема повторена в `nexus-android/core/src/main/java/nexus/android/core/FeatureWire.kt`, маршрутизирует `FeatureHub` в `nexus-app`, а системная часть — в модулях `nexus-android/features/*`: MediaStore, ContactsContract, CalendarContract, `NotificationListenerService`, `MediaSession`, `ACTION_DIAL` и `ACTION_SENDTO`. Android только отправляет свои уведомления на компьютеры и не показывает уведомления компьютера. Ядро меряет пределы длины в байтах UTF-8, поэтому Android режет строки по байтам (`FeatureWire.cut`), и русский текст не выходит за предел.

Звук компьютера на телефоне — третье TLS-соединение (`STREAM_OPEN`, `STREAM_AUDIO`, `STREAM_STOP`) с тем же рукопожатием и доверием. Компьютер открывает его и шлёт PCM. Телефон получает блоки через callback медиа и играет их сам. Снятие звука (ScreenCaptureKit) и проигрывание (AVAudioEngine) остаются в Swift. На Windows звук снимает WASAPI (захват процессов без Nexus в Windows 11, весь микс в Windows 10), а звук телефона играет AudioGraph, оба в `nexus-windows/src/Nexus.MediaStreaming`. Обратно, с iPhone на Mac, поток открывает расширение трансляции ReplayKit `NexusBroadcast` (`nexus-ios/features/media-streaming/broadcast`). Это отдельный процесс со своим `NexusCore`, но с той же identity: папка данных лежит в App Group, а ключ — в связке ключей группы (`nexus_set_keychain_group`). Listener и discovery расширение не запускает, оно открывает только один исходящий поток на адрес, который приложение записало в App Group. Android играет звук компьютера через `AudioTrack` с буфером 120–450 мс (`nexus-android/features/media-streaming`) и показывает кнопки медиа через `MediaSession`; свой звук он шлёт на компьютер из того же процесса: `AudioPlaybackCaptureConfiguration` после согласия MediaProjection, служба переднего плана с типом `mediaProjection`, 48 кГц стерео, блоки по 20 мс.

Новые возможности (`photos`, `contacts`, `calendar`, `media-control`, `quiet-mode`) не входят в подписанные биты HELLO, чтобы старое ядро на Windows, Android и Linux не отклоняло рукопожатие.

### Общий курсор

Курсор не идёт через NXS1. Это UDP-пакет `NXSP` на порту 47621 и запись mDNS `_nexusptr._udp`. Формула перехода за край и сборка пакета живут в `nexus-ffi` (`nexus_pointer_step`, `nexus_pointer_encode`, `nexus_pointer_decode`). Захват мыши и постановка курсора остаются в Swift, C# и C++ (на Linux — портал InputCapture и libei для захвата, Mutter RemoteDesktop для ввода). Пока переключатель включён, каждая сторона читает `_nexusptr._udp` и шлёт приветствие на адрес из этой записи. Файлы, перетащенные через край, идут обычной передачей NXS1 с полем `dragId` (`nexus_send_drag`). Rust кладёт их в `pointer-drop/<dragId>/` и сообщает пути, а системное перетаскивание под курсором (AppKit, OLE) начинает платформа. Linux такие файлы кладёт в папку загрузок и открывает на них Files: GNOME на Wayland не забирает файл у перетаскивания, начатого чужим курсором через Xwayland.

### Виртуальный монитор

Виртуальный монитор не идёт через ядро. Это тот же канал NXRD, что у удалённого стола, только хост сначала создаёт новый монитор размером с экран зрителя, а потом захватывает его. На Mac монитор делает `CGVirtualDisplay` (`nexus-macos/features/virtual-display`, цель `CVirtualDisplay` находит частные классы по имени во время работы). На Windows монитор добавляет свой драйвер Nexus Display (`src/Nexus.VirtualDisplay/Driver`): косвенный драйвер дисплея IddCx на UMDF 2, в пользовательском режиме, без подписи Microsoft. Он создаёт адаптер `Root\NexusDisplay` без монитора. `DisplayDriver` открывает его интерфейс устройства (`GUID_NEXUS_DISPLAY_INTERFACE`) и шлёт `IOCTL_NEXUS_DISPLAY_ADD` с размером и частотой зрителя: драйвер подключает один монитор с EDID `NXS` «Nexus Display» и этим режимом первым. `IOCTL_NEXUS_DISPLAY_REMOVE` отключает его. Nexus держит дескриптор открытым, пока монитор нужен, и драйвер сам отключает монитор, когда дескриптор закрывается, в том числе если Nexus упал. Выход находится через `EnumDisplayDevices`. Кадры драйвер только принимает и отпускает, захват идёт как с обычного экрана. `Scripts/build-display-driver.ps1` собирает пакет без подписи и без сертификата. `NexusDisplaySetup.exe` после одного запроса администратора подписывает его на этом ПК: создаёт самоподписанный сертификат «Nexus Display Driver (this PC)», подписывает `NexusDisplay.dll`, собирает каталог `NexusDisplay.cat` через CDF API wintrust (как `makecat`, SHA-256) и подписывает его, добавляет открытую часть сертификата в `Root` и `TrustedPublisher` компьютера и удаляет закрытый ключ. Потом убирает из хранилища драйверов прежние пакеты Nexus Display (Windows узнаёт пакет по INF и иначе взяла бы старый каталог), создаёт устройство и ставит драйвер. `uninstall` убирает устройство, все пакеты Nexus Display и сертификат, в том числе сертификат сборочного ПК, который ставили прежние версии. Захват, HEVC, полноэкранное окно и ввод — те же классы remote desktop, со своим `DesktopController` в режиме дисплея.

### Что ядро умеет сейчас

Реализованы сессия, обнаружение по LAN, pairing, trust, передача файлов и буфер между Mac, Windows, Linux, iPhone и Android, а также вторая TLS-сессия камеры и микрофона с iPhone и Android на Mac, Windows и Linux. Формула общего курсора тоже в ядре, пиксели и ввод — нет. Декодирование кадра и запись в Nexus Microphone — тоже не в ядре. Остальные фичи из каталога — trait, состояние и `NotImplemented` или `Unsupported`. Успех не подделывается.

Платформа показывает диалоги разрешений сама. Ядро возвращает `PermissionRequired { feature, permission }`.

### Приложения

Mac, Windows, Linux, iPhone и Android вызывают ядро через FFI. Окно и список устройств остаются в приложении. Код фичи из каталога лежит в своей папке, а не в окне. Тест пишется вместе с фичей.

| Приложение | Окно | Папка фичи | Тест |
| --- | --- | --- | --- |
| `nexus-macos` | `nexus-app` | `features/<имя>` | `features/<имя>/Tests` |
| `nexus-windows` | `src/Nexus.App` | `src/Nexus.<Имя>` | `tests/Nexus.<Имя>.Tests` |
| `nexus-ios` | `nexus-app` | `features/<имя>` | `NexusDeviceTests` |
| `nexus-android` | `nexus-app` | `features/<имя>` | `features/<имя>/src/test` |
| `nexus-linux` | `nexus-app` | `features/<имя>` | `features/<имя>/Tests` (CTest) |

`nexus-ios` — приложение SwiftUI. Проект `Nexus.xcodeproj` линкует `libnexus_ffi.a`. Окно, сессия и вызов ядра лежат в `nexus-app`: `NexusApp` держит экран, `NexusFFI` говорит с C ABI, `NexusCore` держит список устройств. Рядом папки фич: передача файлов, буфер, камера, микрофон, батарея, сведения об устройстве, подтверждение пары и поиск. На iPhone четыре вкладки: Devices, Share (файлы, буфер, ссылки; страницы перелистываются свайпом или переключателем сверху), Media (камера и микрофон для компьютера, звук Mac) и Remote (пульт компьютера). То, что прислал компьютер, открывается историей устройства по долгому нажатию на Devices. Фото, контакты и календарь iPhone отдаёт Mac из `features/photo-library`, `features/contacts` и `features/calendar`. Удалённого стола и общего курсора на iPhone нет. Камера и микрофон снимаются, только пока Nexus на экране, и уходят на доверенный компьютер вторым TLS-соединением. `NexusDeviceTests` проверяет эти фичи без отдельного протокола.

## English

Nexus is the shared core of a device ecosystem. The Rust core and the C ABI live in `nexus-core`. `nexus-cli` checks the core without a window. `nexus-macos`, `nexus-windows`, `nexus-ios`, and `nexus-android` call this core through the FFI and speak `NXS1`.

The boundaries are drawn by modules, not by a dozen empty crates.

| Crate | Role |
| --- | --- |
| `nexus-protocol` | `NXS1` frames, JSON bodies, canonical signatures |
| `nexus-core` | Identity, capabilities, events, permissions, pairing, the session, features |
| `nexus-transport` | The `Transport` trait. TCP + TLS 1.3 is implemented. Bluetooth and P2P return `Unsupported` |
| `nexus-discovery` | The `DiscoveryProvider` trait, merging by `DeviceId`, mDNS `_nexus._tcp`, UDP presence probes. Announcements carry a rotating identifier in place of the `DeviceId` (every 15 minutes and when the addresses change); `nexus-core` recognizes a trusted device in it by its presence key. The core itself answers probes and sends its own once a second, even if the app does not ask for the list: otherwise a phone in the background would look offline after a few seconds. It answers only private and mesh addresses, at most 4 times a second per address, and asks for the Tailscale peers every 45 s and when the addresses change. BLE is the same trait without an implementation |
| `nexus-transfer` | The file stream: hash, progress, name sanitizing, the partial file |
| `nexus-ffi` | The stable C ABI. It also holds the shared-pointer formula, without pixels or input |
| `nexus-cli` | The `nexus` commands that check the core without a GUI |

A feature does not know that TCP is underneath. The session in `nexus-core` talks to a `TlsLink`.

### Identity

`DeviceId` is a random UUID written to the data folder. It is not derived from the IP, MAC, hostname, or Bluetooth address. The private key is ECDSA P-256 and is not part of any message. `identity.json` does not hold it in the clear: on Windows the key bytes are sealed with DPAPI (`privateKeyProtected`), on the Mac the key lives in the keychain and the file holds only `privateKeyStore: "keychain"`. On Android and Linux Rust has no store of its own, so the app registers one through `nexus_set_key_store`: Android encrypts the key with an AES key from Android Keystore (`privateKeyStore: "android-keystore"`, the ciphertext in `privateKeySealed`), Linux puts the key into the Secret Service (`privateKeyStore: "secret-service"`). If the keyring is locked (automatic login), the Linux app does not create the core yet: it asks the Secret Service to open the keyring and creates the core once it is unlocked. A key that was already written in the clear is moved at the next load. If the store does not answer, the key stays in the file with `0600` permissions.

### Session

One session TLS connection carries files and the clipboard. Clipboard text and ping pass at once. A photo and a file take turns in 1 MiB batches: neither waits until the other is completely done. A clipboard frame in the middle of a file does not break the transfer. A second photo or a second file waits for a free slot. The side that opened the connection itself sends a file over a separate TLS connection.

The clipboard needs `clipboard` in the capability intersection. Text longer than one control frame is cut into parts and put together at the receiver; the whole text is at most 200 MiB. A picture is a PNG of at most 200 MiB, in 64 KiB pieces.

The system notices a dead connection: every socket has TCP keepalive on (15 s of silence, then 3 questions every 5 s), and a write that does not go out for 30 s closes the connection. Hashing and reading files run off the tokio worker threads, so a large transfer does not hold up the other sessions or the camera. Everything that builds up in memory at the other side's will is bounded: the camera and sound queue at 4 MiB, a frame at 64 pieces, one unfinished clipboard photo per device, file descriptions at 1 KiB per name, devices seen at 512 entries for 2 minutes, pairing numbers at 4096 for 10 minutes.

### Camera and microphone

The camera and microphone do not use the file connection. The Mac, Windows, or Linux opens a second TLS connection with the same handshake. Right after it `MEDIA_OPEN` goes out, and the iPhone or the Android phone takes the socket into its media loop. There is one such session per process: a new opening replaces the old one. The core cuts a frame and a PCM block into pieces and puts them back together. Pixels, H.264, the level meter, and the system microphone stay in the app, not in the core. On the Mac the sound does not go to the speakers: it is written into the Nexus Microphone input. On Linux the sound goes to the PipeWire source "Nexus Microphone", and the frames to the v4l2loopback device "Nexus Camera". While capture runs on the phone, its screen stays on. Moving the app to the background stops capture.

On Windows, Media Foundation decodes the frame on the GPU. The hardware decoder writes all frames into one texture array (9 of them on an RTX 3070), so a frame is taken from its own layer by `IMFDXGIBuffer::GetSubresourceIndex`: layer 0 gave old and repeated frames. The decode thread waits for nothing: for Nexus Camera it only puts a copy of the frame into one of three staging slots, and a separate thread picks it up with `D3D11_MAP_FLAG_DO_NOT_WAIT` once the GPU is done and writes it to shared memory. Nexus Camera offers programs two formats: 1080×1920 and 1920×1080. Nexus publishes every frame the way the phone is held: upright in 1080×1920, on its side in 1920×1080; a frame of other proportions is fitted into its format by the video processor, with black bars. The format that matches the phone's position comes first in the list, so a program that takes the first format gets a frame without bars. Frame Server reads the format list once, when the camera is created, and hands a program frames of the size it chose for as long as it holds the camera; it does not pass a format change announced by the stream (`MEStreamFormatChanged`) to the program and stretches new frames into the old size. That is why, when the phone has been turned and stayed in the new position for 0.7 s, Nexus removes the camera and creates it again at once; the source learns which format to put first from the named event `Global\Nexus.Camera.Sideways.3`, which the app holds while the phone lies on its side. A program that shows the camera at that moment loses it for an instant and opens it again in the new format, without bars; a program that does not reopen the camera itself shows an error, and the camera has to be picked in it again. The frame size is written in shared memory for each slot (section version 3). The preview copies every frame into its own texture, because the decoder reuses its textures as soon as the sample is released. The shared memory `Global\Nexus.Camera.Frames.2` is created by the camera source inside Frame Server (the Local Service account may create Global objects), and Nexus opens it; until then frames go through `C:\ProgramData\Nexus\frames.bin`. The header holds the frame number and the publish time. The source does not answer a frame request at once: the request waits for the event `Global\Nexus.Camera.Ready.2`, which Nexus sets after every frame, so programs get each phone frame once and at its pace. With no new frame for 200 ms the source repeats the last one. The preview keeps a delay of 40 ms behind the capture time and up to 120 ms after late frames; after a longer pause from the phone the schedule starts again 40 ms behind the new frame, or there would be more waiting frames than the queue holds and the picture would stand still for seconds. While the phone's camera or microphone runs, the Windows app turns off background Wi-Fi scanning through `WlanSetInterface` and turns on media streaming mode: scanning took the radio off the channel and delayed frames by 100–900 ms. The core lists network interfaces for device discovery at most once every two seconds: on the iPhone one discovery tick listed them four times and took 40–80 ms.

### Feature messages and a computer's sound

Handoff, notifications, calls and messages, the remote (device-control and media-control), presence, photos, contacts, and the calendar travel as one `FEATURE_MESSAGE` frame (`0x0401`) on the same session as files and the clipboard. The body is JSON, and its schema is checked by `nexus-protocol/src/feature.rs` before sending and on receipt. The core hands the frame only to a trusted device that announced the feature, and only if this side announced it too. The app gets a `NEXUS_EVENT_FEATURE` event with the JSON and does the system part itself: EventKit, Contacts, PhotoKit, Core Audio, media keys, local notifications. On Windows this is C#: the schema is repeated in `nexus-windows/src/Nexus.FileTransfer/Protocol/FeatureWire.cs`, `FeatureHub` in `Nexus.App` routes it, and the system part lives in the feature projects (`LockWorkStation`, the Core Audio endpoint volume, media keys, UI Automation for the browser tab, Windows toast notifications). Photo originals go as an ordinary file transfer. On Android the schema is repeated in `nexus-android/core/src/main/java/nexus/android/core/FeatureWire.kt`, `FeatureHub` in `nexus-app` routes it, and the system part lives in the `nexus-android/features/*` modules: MediaStore, ContactsContract, CalendarContract, `NotificationListenerService`, `MediaSession`, `ACTION_DIAL`, and `ACTION_SENDTO`. Android only sends its notifications to computers and does not show a computer's notifications. The core measures length limits in UTF-8 bytes, so Android cuts strings by bytes (`FeatureWire.cut`), and Russian text does not go over the limit.

A computer's sound on a phone is a third TLS connection (`STREAM_OPEN`, `STREAM_AUDIO`, `STREAM_STOP`) with the same handshake and trust. The computer opens it and sends PCM. The phone gets the blocks through the media callback and plays them itself. Capturing the sound (ScreenCaptureKit) and playing it (AVAudioEngine) stay in Swift. On Windows the sound is captured by WASAPI (process capture without Nexus on Windows 11, the whole mix on Windows 10), and the phone's sound is played by AudioGraph, both in `nexus-windows/src/Nexus.MediaStreaming`. The other way, from the iPhone to the Mac, the stream is opened by the ReplayKit broadcast extension `NexusBroadcast` (`nexus-ios/features/media-streaming/broadcast`). It is a separate process with its own `NexusCore` but the same identity: the data folder lives in the App Group, and the key in the group's keychain (`nexus_set_keychain_group`). The extension starts no listener and no discovery; it opens only one outgoing stream to the address the app wrote into the App Group. Android plays a computer's sound through `AudioTrack` with a 120–450 ms buffer (`nexus-android/features/media-streaming`) and shows media buttons through `MediaSession`; it sends its own sound to a computer from the same process: `AudioPlaybackCaptureConfiguration` after MediaProjection consent, a foreground service of type `mediaProjection`, 48 kHz stereo, 20 ms blocks.

New capabilities (`photos`, `contacts`, `calendar`, `media-control`, `quiet-mode`) are not part of the signed HELLO bits, so that an old core on Windows, Android, and Linux does not reject the handshake.

### Shared pointer

The pointer does not go through NXS1. It is the UDP packet `NXSP` on port 47621 and the mDNS record `_nexusptr._udp`. The edge-crossing formula and packet building live in `nexus-ffi` (`nexus_pointer_step`, `nexus_pointer_encode`, `nexus_pointer_decode`). Capturing the mouse and placing the pointer stay in Swift, C#, and C++ (on Linux the InputCapture portal and libei for capture, Mutter RemoteDesktop for input). While the switch is on, each side reads `_nexusptr._udp` and sends a greeting to the address in that record. Files dragged over the edge go as an ordinary NXS1 transfer with a `dragId` field (`nexus_send_drag`). Rust puts them in `pointer-drop/<dragId>/` and reports the paths, and the platform starts the system drag under the pointer (AppKit, OLE). Linux puts such files in the downloads folder and opens Files on them: GNOME on Wayland does not take a file from a drag started by a remote pointer through Xwayland.

### Virtual display

The virtual display does not go through the core. It is the same NXRD channel as remote desktop, except that the host first creates a new display the size of the viewer's screen and then captures it. On the Mac the display is made by `CGVirtualDisplay` (`nexus-macos/features/virtual-display`; the `CVirtualDisplay` target finds the private classes by name at run time). On Windows the display is added by Nexus's own Nexus Display driver (`src/Nexus.VirtualDisplay/Driver`): an IddCx indirect display driver on UMDF 2, in user mode, without a Microsoft signature. It creates the `Root\NexusDisplay` adapter without a monitor. `DisplayDriver` opens its device interface (`GUID_NEXUS_DISPLAY_INTERFACE`) and sends `IOCTL_NEXUS_DISPLAY_ADD` with the viewer's size and rate: the driver plugs in one monitor with the EDID `NXS` "Nexus Display" and that mode first. `IOCTL_NEXUS_DISPLAY_REMOVE` unplugs it. Nexus keeps the handle open while the display is needed, and the driver unplugs the monitor itself when the handle closes, including when Nexus crashed. The output is found through `EnumDisplayDevices`. The driver only takes frames and releases them; capture works as from an ordinary screen. `Scripts/build-display-driver.ps1` builds the package unsigned and without a certificate. `NexusDisplaySetup.exe`, after one administrator prompt, signs it on this PC: it makes a self-signed certificate "Nexus Display Driver (this PC)", signs `NexusDisplay.dll`, builds the `NexusDisplay.cat` catalog through the wintrust CDF API (as `makecat` does, SHA-256) and signs it, adds the certificate's public half to the machine's `Root` and `TrustedPublisher` stores, and deletes the private key. It then removes earlier Nexus Display packages from the driver store (Windows knows a package by its INF and would otherwise reuse the old catalog), creates the device, and installs the driver. `uninstall` removes the device, every Nexus Display package, and the certificate, including the build PC's certificate that older versions trusted. Capture, HEVC, the full-screen window, and input are the same remote-desktop classes, with their own `DesktopController` in display mode.

### What the core does now

Implemented: the session, LAN discovery, pairing, trust, file transfer, and the clipboard between Mac, Windows, Linux, iPhone, and Android, plus the second TLS session for the camera and microphone from the iPhone and Android to the Mac, Windows, and Linux. The shared-pointer formula is in the core too; pixels and input are not. Decoding a frame and writing into Nexus Microphone are not in the core either. The other features in the catalog are a trait, a state, and `NotImplemented` or `Unsupported`. Success is never faked.

The platform shows permission dialogs itself. The core returns `PermissionRequired { feature, permission }`.

### Apps

Mac, Windows, Linux, iPhone, and Android call the core through the FFI. The window and the device list stay in the app. The code of a catalog feature lives in its own folder, not in the window. A test is written together with the feature.

| App | Window | Feature folder | Test |
| --- | --- | --- | --- |
| `nexus-macos` | `nexus-app` | `features/<name>` | `features/<name>/Tests` |
| `nexus-windows` | `src/Nexus.App` | `src/Nexus.<Name>` | `tests/Nexus.<Name>.Tests` |
| `nexus-ios` | `nexus-app` | `features/<name>` | `NexusDeviceTests` |
| `nexus-android` | `nexus-app` | `features/<name>` | `features/<name>/src/test` |
| `nexus-linux` | `nexus-app` | `features/<name>` | `features/<name>/Tests` (CTest) |

`nexus-ios` is a SwiftUI app. The `Nexus.xcodeproj` project links `libnexus_ffi.a`. The window, the session, and the core calls live in `nexus-app`: `NexusApp` holds the screen, `NexusFFI` talks to the C ABI, `NexusCore` holds the device list. Next to it are the feature folders: file transfer, clipboard, camera, microphone, battery, device info, pairing confirmation, and find. The iPhone has four tabs: Devices, Share (files, clipboard, links; the pages turn with a swipe or with the control at the top), Media (camera and microphone for a computer, the Mac's sound), and Remote (a remote for a computer). What a computer sent opens as the device's history with a long press on Devices. The iPhone's photos, contacts, and calendar are given to the Mac from `features/photo-library`, `features/contacts`, and `features/calendar`. The iPhone has no remote desktop and no shared pointer. The camera and microphone capture only while Nexus is on screen and go to a trusted computer over a second TLS connection. `NexusDeviceTests` checks these features without a separate protocol.
