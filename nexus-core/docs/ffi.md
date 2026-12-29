# C ABI

[Русский](#русский) · [English](#english)

## Русский

`include/nexus.h` и крейт `nexus-ffi` — граница ядра. `nexus-macos` и `nexus-ios` вызывают её из Swift, `nexus-windows` из C#, `nexus-android` из Kotlin через JNI. Проверка самого ABI — Rust-тесты `nexus-ffi` и программа `tests/ffi-harness`. На Mac и Linux её собирает `cc` и линкует со статической библиотекой, на Windows — `cl.exe` из Visual Studio с `nexus_ffi.dll` через библиотеку импорта, как приложение на C#.

Два `NexusCore` в harness — разные устройства: у каждого свой временный каталог и свой `identity.json`. Общий trust store не используется. Путь: create, start, connect, HELLO, CAPABILITIES, pair, trust, отправка файла, приём, сверка SHA-256, события, stop, destroy. После `destroy` оба каталога удаляются.

### Память

Handle — непрозрачный `NexusCore *`. Снаружи нет `Vec`, `String`, `Result` и trait object.

`NexusResult.message` принадлежит вызывающему. Освобождение — `nexus_string_free`. Для успеха указатель может быть `NULL`, и `nexus_string_free(NULL)` ничего не делает.

`NexusStringList` — массив `char *`, который выделило ядро. Освобождение целиком через `nexus_string_list_free`. Отдельные строки из списка повторно не освобождаются. Списки `NexusStringList` и `NexusPeerList` ядро выделяет ровно на `count` элементов, поэтому освобождение возвращает аллокатору тот же размер.

На Android мост JNI (`nexus_jni.c`) переводит строки Kotlin в UTF-8 сам, через `GetStringChars`, и обратно через `NewString` (`nexus_utf.h`). `GetStringUTFChars` и `NewStringUTF` дают «modified UTF-8»: эмодзи там — два суррогата по три байта, ядро не принимало такую строку, и имя, буфер, уведомление или файл с эмодзи не проходили. Одиночный суррогат становится U+FFFD.

Указатели внутри `NexusEvent` живут только на время вызова callback. Их нельзя сохранять. Нужные строки копируются до возврата. Строка C не может нести символ NUL: если он есть в тексте (буфер, имя), из строки выпадает только он, а не весь текст, как раньше.

### Потоки

Callback вызывается с отдельного потока, не из-под замка ядра. Перед `nexus_core_destroy` callback снимается: `nexus_set_event_callback(core, NULL, NULL)`. `user_data` возвращается как есть. Ядро, созданное через `nexus_core_create`, не хранит копий событий: каждое событие уходит только в callback, поэтому текст буфера и сообщения фич не остаются в памяти ядра.

Ошибки — целый код (`NEXUS_OK`, `NEXUS_NOT_IMPLEMENTED`, `NEXUS_UNSUPPORTED`, `NEXUS_PERMISSION_REQUIRED`, `NEXUS_INVALID_ARGUMENT`, `NEXUS_IO`, `NEXUS_PROTOCOL`) и текст. Вызов заглушки возвращает `NEXUS_NOT_IMPLEMENTED` или `NEXUS_UNSUPPORTED`.

Паника внутри ядра не выходит за границу: каждый экспорт ловит её и возвращает `NEXUS_IO` с текстом `Nexus hit an internal error.` (у функций без результата — ничего, у `nexus_core_listening_port` — `0`, у `nexus_core_create` — `NULL`). Раньше так защищались лишь несколько вызовов, а с Rust 1.81 паника на границе `extern "C"` закрывает всё приложение. Замок, отравленный такой паникой, ядро не считает ошибкой: следующий вызов работает дальше. Требования к указателям каждого экспорта описаны в разделе `# Safety` документации крейта `nexus-ffi`.

`NEXUS_EVENT_TRANSFER_FAILED` (`4`) приходит и отправителю, если отправка оборвалась не отменой (соединение закрылось, файл изменился во время отправки). На Mac и iPhone текст ошибки ядра переводится через таблицу `Localizable.strings`, если там есть такая строка. `NEXUS_EVENT_TRANSFER_PROGRESS` (`2`) приходит с первым чанком, затем не чаще раза в 100 мс и с последним чанком, а не на каждые 64 КиБ. Его `device` — устройство на другом конце: доверенное устройство шлёт файлы без вопроса, и только отсюда принимающее приложение узнаёт, от кого передача (раньше поле было пустым). `NEXUS_EVENT_TRANSFER_REQUESTED` (`8`) несёт в `message` имя отправителя из его `HELLO`: неподтверждённого устройства может не быть в списке, а окно должно сказать, кто шлёт. `NEXUS_EVENT_TRUST_CHANGED` (`10`) с `message` `removed` значит, что другое устройство попросило его забыть (`TRUST_REVOKE`) и ядро удалило его из доверенных; приложение обновляет список, как после своего «Удалить». `NEXUS_EVENT_CLIPBOARD_IMAGE` (`14`) несёт в `message` путь фото в папке `clipboard-in` каталога данных; приложение читает файл и удаляет его, а забытые файлы ядро удаляет через час, при следующем запуске.

### Swift

```swift
import Darwin

@_silgen_name("nexus_core_create")
func nexus_core_create(
    _ dataDir: UnsafePointer<CChar>,
    _ deviceName: UnsafePointer<CChar>,
    _ saveDir: UnsafePointer<CChar>?,
    _ autoAcceptPairing: Int32,
    _ autoAcceptFiles: Int32,
    _ loopbackOnly: Int32
) -> OpaquePointer?

@_silgen_name("nexus_core_destroy")
func nexus_core_destroy(_ core: OpaquePointer?)
```

`user_data` колбэков в `NexusClient.swift` (Mac и iPhone) — не сам клиент, а отдельный объект `Deliveries` с обработчиками событий. Ядро держит его retained, пока колбэки установлены, и отпускает после того, как `nexus_set_event_callback(core, NULL, NULL)` дождался потока колбэков. Раньше туда передавался клиент без удержания: если последний владелец отпускал его, пока шло событие, `deinit` либо видел, как поток колбэков удерживает уже уничтожаемый объект, либо запускался на самом этом потоке и ждал сам себя (`failed to join thread`). Проверка — `nexus-bridge-tests`.

### C#

```csharp
[DllImport("nexus_ffi", CallingConvention = CallingConvention.Cdecl)]
public static extern IntPtr nexus_core_create(
    byte[] dataDir,
    byte[] deviceName,
    byte[] saveDir,
    int autoAcceptPairing,
    int autoAcceptFiles,
    int loopbackOnly);

[DllImport("nexus_ffi", CallingConvention = CallingConvention.Cdecl)]
public static extern void nexus_core_destroy(IntPtr core);
```

Тот же заголовок подходит для CsWin32. Окна Mac, Windows и Linux уже вызывают его. В Windows-обёртке есть и `nexus_send_feature`, `nexus_stream_open`, `nexus_stream_send`, `nexus_stream_stop`: `NexusClient.SendFeature`, `OpenStream`, `SendStream`, `StopStream`.

### Где сохранён полученный файл

У `NEXUS_EVENT_TRANSFER_COMPLETED` (`3`) в `message` пути полученной передачи, по одному на строку: по одному на каждый файл или папку верхнего уровня, уже с суффиксом вроде `name (2).ext`, если имя было занято. У отправленной передачи и у перетаскивания курсором `message` пустой. По этим путям приложения показывают кнопку, которая ведёт к файлу.

### Сопряжение и сменяемый идентификатор

`NEXUS_EVENT_PAIRING_REQUESTED` (`5`): другое устройство просит сопряжение. `name`, `platform`, `fingerprint` — его имя, платформа и отпечаток ключа, `message` — шестизначный код `123 456`. Окно показывает код крупно. `NEXUS_EVENT_PAIRING_CODE` (`20`) приходит на просящее устройство, пока другое спрашивает человека: `device_id`, `name`, `platform` — то, у кого просят, `message` — тот же код. Его показывают, пока не придёт `NEXUS_EVENT_PAIRING_COMPLETED` (`11`) или `NEXUS_EVENT_PAIRING_REJECTED` (`21`) с тем же `device_id`. `21` приходит и на спрашивающее устройство, если вопрос закрылся без согласия, например по таймауту.

`nexus_udp_key(core, device, context, context_len, out_key)` даёт 32-байтный ключ одной сессии экрана или курсора с доверенным устройством: HKDF-SHA256 от ключа пары (SHA-256 их ECDH и `nexus-udp-v1`) с `context` (1–256 байт) как солью и info `nexus-udp-v2`. Заблокированному и удалённому устройству — ошибка. Экран передаёт `NXRD`, nonce смотрящего и nonce хоста, курсор — `NXSE` и nonce получателя (см. `protocol.md`). Mac, Windows и Linux берут ключи экрана и курсора только так, iPhone и Android — ключ экрана, когда показывают монитор компьютера (`NexusClient.udpKey`; на Android через JNI `nativeUdpKey`, который отдаёт `null`, если ядро ключа не дало); `nexus_agree`, `nexus_agree_device` и `nexus_agree_trusted` ниже остаются в C ABI, но приложения их больше не зовут.

`nexus_agree_trusted(core, device, peer, 65, out_key)` даёт тот же ключ экрана и курсора, что `nexus_agree`, но только устройству, которое ядро сейчас считает доверенным, и только с ключом из его записи; заблокированному, удалённому или чужому ключу — ошибку. Его зовут для `Hello` со своим ключом вместо `nexus_agree`: список доверенных в окне содержит и заблокированные устройства и меняется из другого потока.

`nexus_presence_id(core, out_id)` даёт сменяемый идентификатор, который объявляется вместо `deviceId`: в Bluetooth, в записях `_nexusrd._udp` и `_nexusptr._udp`, в `NXSK`, в `_nexus._tcp` на iPhone. Он меняется каждые 15 минут и при смене адресов, поэтому приложение спрашивает его заново перед каждым объявлением и раз в полминуты сверяет. `nexus_resolve_presence(core, seen, out_id)` превращает услышанный идентификатор в `deviceId` доверенного устройства; свой идентификатор даёт свой `deviceId`, чужой возвращается без изменений. `nexus_note_nearby_at` делает это сам. `nexus_agree_device(core, device, out_key)` даёт тот же 32-байтный ключ экрана и курсора, что `nexus_agree`, но по открытому ключу, который ядро сохранило для доверенного устройства. Его зовут, когда в `NXSK` вместо ключа нули.

### Nexus Direct

Перед подключением вызовите `nexus_direct_plan` с UUID устройства. Ядро обновляет список маршрутов. Результат: 0 — подключение недоступно, 1 — LAN, 2 — одноранговый Wi-Fi Apple, 3 — создать группу, 4 — запросить группу у другого устройства, 5 — запросить группу у Windows, 6 — прямой сеанс уже открыт. Выбор маршрута не заменяет проверку доверия и согласие на смену сети.

Если LAN появляется, пока прямой сеанс ещё открыт, `nexus_direct_plan` возвращает 1 (LAN), а `nexus_discover` отдаёт LAN-адрес и порт. `nexus_direct_active` при этом остаётся 1 для уже открытых потоков; новые передачи файлов ядро ведёт по LAN. Прямой сеанс закрывается по простою или явно.

`nexus_quality(core, device, &out)` без блокировки заполняет `NexusQuality` для диагностики: `route` (те же коды, что у `nexus_direct_plan`), `direct`, `lan`, `bluetooth`, `online`, `session`, `rtt_ms`, `resumes`, `resume_failures`. `rtt_ms` равен -1, пока по открытому сеансу не прошёл успешный `nexus_ping`, и вне открытого сеанса; `nexus_ping` запоминает измеренную задержку. `nexus_quality_measure(core, device, &out)` при необходимости открывает сеанс, отправляет ping и возвращает обновлённую структуру; вызов блокирующий, его делают вне потока окна. `resumes` и `resume_failures` считают на этой стороне завершённые и закончившиеся отказом автоматические возобновления передач с устройством. Параметры и пароли Wi-Fi в снимок не входят.

На Android и Linux `nexus_direct_plan_wifi` дополнительно принимает три признака: возможность создать группу, предпочтение роли клиента и ответ на запрос другого устройства создать группу. В последнем случае продолжайте обмен только при результате 3. На Android для подключения через `WifiNetworkSpecifier` передайте в `nexus_direct_open_network` ненулевой `Network.getNetworkHandle()` и удерживайте сеть до конца сеанса. Для владельца группы используйте обычный `nexus_direct_open`.

Пока приложение держит временную сеть, вызывайте `nexus_direct_poll` с UUID устройства и признаком активности, например передачи файла или показа экрана. Через 120 секунд простоя ядро запрашивает закрытие сеанса. При результате 0 освободите сеть. Для проверки состояния без изменения таймера используйте `nexus_direct_active`.

При первом сопряжении `nexus_direct_pair_begin` принимает сменяемый идентификатор из BLE и признак инициатора. Вызов `nexus_direct_pair_io` передаёт ядру от 0 до 128 байт TLS и возвращает до 128 байт для отправки по GATT. Для маленького MTU используйте `nexus_direct_pair_io_limited(core, attempt, input, len, output, output_len, &count, &out_peer)`: он пишет не больше `output_len` байт (`1..512`) и позволяет слать TLS‑данные кадрами `[0x20] + до 19 байт`; остаток читается следующим вызовом с пустым входом. Пока UUID результата нулевой, продолжайте обмен, в том числе при пустом ответе. Подтверждение использует обычные события сопряжения. Первое сопряжение по BLE работает на всех платформах без общей сети: центральное устройство пишет пробу `0x17` со своим сменяемым идентификатором в характеристику `…7306` сервиса Direct (Windows — в сервисе присутствия `…7301`), периферия отвечает `0x02`; затем центральное устройство шлёт кадры `[0x20] + фрагмент` (размер см. в [протоколе](protocol.md)), а периферия отвечает такими же кадрами или `[0x21]`, когда её ядро закончило.

Для доверенного устройства `nexus_direct_begin` возвращает локальный UUID попытки и первый пакет владельца группы. Параметр `role` равен 0 для обычного клиента, 1 для владельца и 2 для клиента, сохраняющего параметры сети. Режим 2 требует обновлённого ядра на обоих устройствах. Передавайте 17-байтные пакеты через `nexus_direct_step`, пропуская нулевой результат. Получите имя сети и пароль один раз через `nexus_direct_credentials` в два буфера по 33 байта. Последний пакет владельца уходит только после появления IPv4 группы. Вызовите блокирующий `nexus_direct_open` в рабочем потоке с локальным IPv4 и адресом владельца в сетевом порядке. При успехе `nexus_discover` возвращает адрес прямого подключения, `lan = 0`, а `nexus_direct_active` для этого устройства даёт 1. Вызов `nexus_direct_cancel` с UUID попытки отменяет незавершённый обмен, в том числе ожидание подключения в `nexus_direct_open`. Открытый сеанс закройте по UUID устройства через `nexus_direct_close`.

При обновлении списка с неопознанными устройствами BLE вызовите `nexus_presence_refresh_candidate(core, &seen)`. Нулевой UUID означает, что проверка не нужна. Для выданного идентификатора прочитайте `…7306`, сверьте идентификатор и используйте пробу `0x18` вместо `0x17`. В `nexus_direct_pair_begin` передайте исходный сменяемый идентификатор собеседника и режим 3 у инициатора, 2 у получателя (для ручной пробы — 1 и 0 соответственно). Передавайте байты через тот же `nexus_direct_pair_io_limited` с первого сообщения. При успехе обновите список. При отказе не запускайте сопряжение: следующую попытку планирует ядро.

### Общий курсор

`nexus_pointer_step`, `nexus_pointer_encode` и `nexus_pointer_decode` не требуют `NexusCore`. Они не выделяют память, которую нужно освобождать. Захват мыши и постановка курсора через границу не проходят.

`nexus_pointer_step` принимает текущую точку, сдвиг и размеры двух экранов. `home_right` имеет смысл, пока точка на другом экране: `0` — домой только через его левый край, правый упирается; `1` — домой только через правый, левый упирается. `out_kind`: `0` остался на этом экране, `1` перешёл, `2` движется на другом, `3` вернулся. `out_remote` — `0` или `1`. Координаты — `out_x` и `out_y`.

`nexus_pointer_encode` пишет 40 байт в `out`. `id` — 16 байт уже в порядке пакета. `nexus_pointer_decode` читает их обратно. Короткий или чужой пакет даёт `NEXUS_PROTOCOL`. Пустой указатель даёт `NEXUS_INVALID_ARGUMENT`.

Проверка формулы — `cargo test -p nexus-ffi pointer::`.

### Звук поиска по сети

`nexus_find_send(core, peer, packet, len)` отправляет пакет из `nexus_find_seal` по сессии NXS1 и при необходимости сначала подключается по LAN. Устройство без возможности `find-device` даёт `NEXUS_UNSUPPORTED`. На принимающей стороне событие `NEXUS_EVENT_FIND` (`18`): `device_id` — отправитель, `message` — пакет в hex. Приложение превращает его в байты и проверяет `nexus_find_open`, как пакет из Bluetooth. `nexus_find_open` отклоняет повтор того же пакета в течение минуты. `nexus_find_open_from(core, packet, len, out_play, out_sender)` делает то же и пишет в `out_sender` доверенное устройство, запечатавшее пакет: остановив звук у себя, приложение шлёт ему `stop`, чтобы кнопка «Найти» там вернулась.

### Перетаскивание общим курсором

`nexus_send_drag(core, peer, drag_id, paths, count)` отправляет `count` путей одной передачей с полем `dragId`. Ответ приходит, когда передача закончилась. На принимающей стороне событие `NEXUS_EVENT_DRAG_FILES` (`17`): `device_id` — отправитель, `transfer_id` — `drag_id`, `message` — пути перетащенных элементов в папке `pointer-drop`, по одному на строку. Системное перетаскивание с этими путями начинают Swift и C#.

### Камера и микрофон

`nexus_set_media_callback` ставит отдельный callback, не `NexusEvent`. Указатели внутри `NexusMediaC` живут только на время вызова. Байты нужно скопировать до возврата.

`nexus_media_open` открывает вторую TLS-сессию с уже доверенным устройством. Его зовут Mac, Windows и Linux. `video` и `audio` — `0` или `1`. `nexus_media_ready` и `nexus_media_send` зовут iPhone и Android, а также Mac, Windows и Linux, когда доверенный компьютер попросил их камеру или микрофон: первое сообщает размер кадра и формат звука, второе отдаёт один кадр или один блок PCM. `video` в отправке — `1` для кадра и `0` для звука. `nexus_media_stop` закрывает сессию.

`kind`: `NEXUS_MEDIA_OPENED` `1`, `NEXUS_MEDIA_READY` `2`, `NEXUS_MEDIA_VIDEO` `3`, `NEXUS_MEDIA_AUDIO` `4`, `NEXUS_MEDIA_STOPPED` `5`, `NEXUS_MEDIA_KEYFRAME` `6` (ядро просит кодировщик создать ключевой кадр). В `OPENED` бит 0 поля `flags` — видео, бит 1 — звук, `bytes` — 16 байт UUID устройства, открывшего сессию. Перед `nexus_core_destroy` callback снимается тем же вызовом с `NULL`.

### Сообщения фич

`nexus_write_input(core, peer, json)` ждёт записи сообщения `remote-input` в открытую TLS-сессию. iPhone и Android вызывают его вне главного потока и за это время складывают сдвиги.

`nexus_write_handoff(core, peer, json)` аналогично ждёт записи сообщения `handoff/open` в открытую доверенную TLS-сессию. Расширение Share на iPhone и iPad вызывает его после подключения, вне главного потока, чтобы не завершиться до записи ссылки.

`nexus_send_feature(core, peer, json)` отправляет одно сообщение фичи (UTF-8 JSON, схемы — в `protocol.md`) доверенному устройству и сразу возвращается: ядро берёт живую сессию или само подключается по LAN. Сообщение не по схеме даёт `NEXUS_INVALID_ARGUMENT`. Если эта сторона не объявила фичу, тоже `NEXUS_INVALID_ARGUMENT`. Если устройство её не объявило, `NEXUS_UNSUPPORTED`. На принимающей стороне приходит событие `NEXUS_EVENT_FEATURE` (`19`): `device_id` — отправитель, `name` — фича, `message` — JSON, уже проверенный по схеме. Раскладка `NexusEvent` не изменилась, поэтому старые обёртки видят `19` как неизвестное событие и пропускают его. Обёртка Windows (`nexus-windows/src/Nexus.FFI/NexusClient.cs`) превращает `19` в `NexusEvent.Feature`, а медиа `7`, `8` и `9` — в `NexusMedia.StreamOpened`, `StreamAudio` и `StreamStopped`; JNI на Android (`nexus-android/core/src/main/cpp/nexus_jni.c`, `NexusClient.kt`) превращает `19` в `NexusEvent.Feature`, а `7`, `8` и `9` — в `NexusMedia.StreamOpened`, `StreamAudio` и `StreamStopped`; блоки звука идут прямо в `onStreamAudio` на потоке ядра, мимо главного потока. Он же обёртывает `nexus_send_feature`, `nexus_stream_open`, `nexus_stream_send` и `nexus_stream_stop`: `sendFeature`, `streamOpen`, `streamSend`, `streamStop`.

### Звук компьютера на телефоне

`nexus_stream_open(core, host, port, sample_rate, channels)` открывает третье TLS-соединение к устройству, которое объявило `media-streaming`. `sample_rate` — 44100 или 48000, `channels` — 1 или 2. `nexus_stream_send(core, timestamp_us, bytes, len)` отдаёт блок PCM Int16 little-endian, отсчёты каналов идут вперемежку. Блоки, отданные до ответа телефона, ждут в очереди. `nexus_stream_stop(core)` закрывает поток с любой из двух сторон.

Роли не привязаны к ОС: кто вызвал `nexus_stream_open`, тот шлёт, а другая сторона играет. Так же работает расширение трансляции iPhone, которое шлёт звук экрана на Mac.

`nexus_set_keychain_group(group)` на iPhone кладёт ключ устройства в связку ключей этой группы доступа — App Group, общей с расширением. Вызывается до `nexus_core_create`. Ключ, сохранённый раньше в группе самого приложения, при следующем чтении переносится в общую.

`nexus_set_key_store(name, seal, open, context)` на Android и Linux отдаёт ядру хранилище приложения для ключа устройства. Вызывается до `nexus_core_create`. `seal` получает ключ и возвращает запечатанный блоб, `open` получает блоб и возвращает ключ; оба отдают байты через `put(sink, bytes, len)` до возврата и возвращают 0 при успехе. Ядро пишет `name` в `privateKeyStore`, а блоб в `privateKeySealed`. Если `seal` не удался, ключ остаётся в файле. Вызовы могут прийти из любого потока. Windows, Mac и iPhone держат ключ в своём хранилище и этот вызов не учитывают. Android регистрирует `android-keystore` в `JNI_OnLoad`, Linux — `secret-service` в `Core`.

`nexus_forget_identity(data_dir)` при удалении из настроек забывает это устройство: удаляет ключ устройства (keychain на Mac и iPhone; на Windows ключ под DPAPI лежит в `identity.json`), `identity.json` и список доверия (`trust.json`, отложенные `trust-unreadable-*.json` и их `.tmp`) в `data_dir`. Остальные файлы папки остаются. Перед вызовом каждое ядро на этой папке должно быть уничтожено (`nexus_core_destroy`). Папка без этих файлов — не ошибка. Ключ, запечатанный хранилищем приложения (`nexus_set_key_store`), удаляет само приложение: Linux очищает элементы схемы `org.nexus.DeviceKey` в Secret Service.

На принимающей стороне заметки приходят в тот же callback, что и у камеры: `NEXUS_MEDIA_STREAM_OPENED` `7` (`sample_rate`, `channels` и 16 байт UUID отправителя в `bytes`), `NEXUS_MEDIA_STREAM_AUDIO` `8` (`bytes`) и `NEXUS_MEDIA_STREAM_STOPPED` `9` (`bytes` — причина). На отправляющей стороне приходит только `STREAM_STOPPED`, когда поток закончился.

### Обновление

Функции `nexus_update_*` не ходят в сеть и не требуют `core`: скачивает приложение, а ядро проверяет.

- `nexus_update_manifest_url()` и `nexus_update_signature_url()` — статические строки (освобождать не нужно): `https://github.com/Un1u6ky/nexus/releases/latest/download/latest.json` и тот же адрес с `.sig`.
- `nexus_update_check(manifest, manifest_len, signature, signature_len, current_version, kind, &out_json)` проверяет подпись `latest.json` ключом выпусков (подпись — base64 или 64 сырых байта), версию и выбирает файл вида `kind`: `macos-dmg`, `macos-dmg-intel`, `windows-setup`, `windows-portable`, `linux-appimage`, `linux-deb`, `linux-rpm`, `linux-pacman`, `android-apk`, `ios-ipa`. `current_version` — числа через точку. `out_json` (освобождается `nexus_string_free`): `{"available", "version", "date", "notes", "release_url", "manual", "file": {"name", "size", "sha256", "url"} | null}`. `available` — версия в списке новее; `manual` — новее, но файла этого вида нет или текущая версия ниже `min_version`, тогда `file` пуст и ставить надо вручную со страницы `release_url`. Универсальная сборка macOS запрашивает `macos-dmg` на обеих архитектурах. Вид `macos-dmg-intel` относится к прежним отдельным выпускам для Intel.
- `nexus_update_verify_file(manifest, manifest_len, signature, signature_len, name, path)` ещё раз проверяет подпись, затем размер и SHA-256 файла `path` против файла `name` из списка.

Отказ приходит как `NEXUS_PROTOCOL` (подпись, список, несовпадение файла) или `NEXUS_IO` (файл не прочитался) с одним английским предложением в `message`, без префикса: приложения переводят его как ключ («The update list is not signed by the Nexus release key.», «The update list could not be read.», «The downloaded file does not match the signed update list.», «The downloaded file could not be read.»).

### Nexus Web

Функции `nexus_web_*` есть только на macOS, Windows и Linux; на iPhone и Android их нет в сборке, а заголовок помечает их как часть настольных приложений. Сервер выключен по умолчанию, пока приложение не вызовет `nexus_web_start` или `nexus_web_autostart`.

- `nexus_web_set_policy(core, callback, context)` задаёт политику приложения для Web: `callback(context, kind, device)` возвращает ненулевое значение, если разрешено; `kind` `1` — буфер обмена (глобальный выключатель и разрешение Shared clipboard устройства). `device` — 16 байт UUID другого устройства. Политика проверяется для входящих событий буфера и для отправки буфера устройству; `NULL` разрешает всё. Вызывать до `nexus_web_start`; контекст должен жить, пока жив сервер.
- `nexus_web_start(core, https_port, bootstrap_port, advertise)` запускает локальный сервер. Порт `0` берёт сохранённый или стандартный (`47624` для HTTPS, `47625` для bootstrap); одинаковые ненулевые порты — ошибка. `advertise != 0` публикует `_nexus-web._tcp` в mDNS. Выбор и порты сохраняются в `web/preferences.json` каталога данных узла. Повторный вызов при уже запущенном сервере ничего не меняет.
- `nexus_web_autostart(core)` запускает сервер, только если он был оставлен включённым в прошлый раз.
- `nexus_web_stop(core)` останавливает сервер, закрывает сессии и запоминает, что Nexus Web выключен.
- `nexus_web_status(core)` возвращает UTF-8 JSON (освобождать `nexus_string_free`): `enabled`, `preferred`, `url`, `urls`, `bootstrapUrl`, `httpsPort`, `bootstrapPort`, `pairingCode`, `pairingCodeExpiresUnix`, `qrSvg`, `qrMatrix`, `certificateFingerprint`, `hostname`, `browsers`, `activity`. `activity` — объект `{screen, screenViewers, screenFps, screenFrames, screenDropped, input, inputDropped, camera, microphone, sound, mediaAudioBlocks, mediaVideoFrames, mediaVideoDropped}`: что браузеры делают с компьютером сейчас и счётчики для нативного окна. `qrMatrix` — модули QR-кода строками из `0` и `1` без тихой зоны, чтобы окно нарисовало QR само; `qrSvg` — тот же код в SVG. `browsers` — массив объектов `{deviceId, name, platform, connected, activeSessions, createdUnix, lastSeenUnix, permissions}`, где `permissions` — восемь булевых полей `deviceInfo`, `files`, `clipboard`, `handoff`, `screen`, `remoteInput`, `media`, `deviceControl`. `preferred` — было ли включение сохранено, даже когда сервер сейчас остановлен; у выключенного сервера адреса, код и QR пустые, порты `0`.
- `nexus_web_rotate_code(core)` заменяет одноразовый код сопряжения и возвращает новый статус JSON; если сервер выключен — `NULL`.
- `nexus_web_set_permission(core, device, name, allowed)` меняет одно разрешение сопряжённого браузера. `name`: `device-info`, `files`, `clipboard`, `handoff`, `screen`, `remote-input`, `media`, `device-control`. Изменение сразу приходит открытому браузеру по WSS.
- `nexus_web_disconnect(core, device)` закрывает все сессии браузера, сохраняя его доверие: браузер сможет переподключиться со своим сохранённым credential.
- `nexus_web_revoke(core, device)` навсегда удаляет браузер: сессии закрываются, сохранённый credential перестаёт работать.

Пока сервер запущен, подключённые сопряжённые браузеры также входят в ответы `nexus_discover` и `nexus_trusted_text` как доверенные устройства платформы `web` (возможности по их разрешениям: `file-transfer`, `clipboard`, `handoff`). Для такого идентификатора `nexus_connect_device` возвращает его же, `nexus_send_file`, `nexus_send_drag`, `nexus_send_clipboard`, `nexus_send_clipboard_image`, `nexus_send_feature` и `nexus_write_handoff` доставляют данные в сессии браузера через Nexus Web с проверкой его разрешений, а `nexus_remove_trust` и `nexus_block` отзывают браузер. Если `nexus_send_feature` отправляет на собственный id состояние `device-control`/`media-control` (`kind:"state"`), пока сервер Nexus Web запущен, ядро передаёт его в сервер для вкладки «Управление» в разделе «Пульт» вместо NXS1. Записи в `trust.json` и NXS1-сеанса при этом не появляется.


Остальные функции и события Nexus Web:

- `nexus_web_screen_frame(core, data, len, timestamp_us, keyframe, width, height, fps)` отдаёт один сжатый H.264 Annex-B кадр экрана (до 4 МБ, `timestamp_us` — микросекунды Unix). Ядро строит avcC из SPS/PPS и AVCC-юниты общим кодом с камерой и кладёт их в очередь каждого зрителя не больше чем из 4 кадров. `NEXUS_INVALID_ARGUMENT` — сервер выключен, пустой кадр, больше 4 МБ или нулевой размер; `NEXUS_IO` — кадр не удалось поставить в очередь.
- `nexus_web_microphone(core, timestamp_us, data, len)` принимает PCM микрофона браузера: Int16 моно 48 кГц, не больше 64 КБ (ровно 20 мс — 1920 байт). Блок уходит приложению как `NEXUS_MEDIA_AUDIO`; ошибка — `NEXUS_INVALID_ARGUMENT`.
- `nexus_web_camera_frame(core, timestamp_us, keyframe, width, height, data, len)` принимает H.264 Annex-B камеры браузера: до 2 МБ, до 1920×1080. Кадр уходит приложению как `NEXUS_MEDIA_VIDEO`.
- `nexus_web_sound_audio(core, timestamp_us, data, len)` отдаёт блок системного звука для слушающих браузеров: Int16 стерео 48 кГц, до 1 МБ; сервер копирует блок в очередь каждой слушающей сессии (256 сообщений, видео — 4 кадра, старые кадры отбрасываются).
- `nexus_web_report_error(core, code, message)` сообщает причину отказа активным сеансам соответствующей функции: показ экрана (`permission`, `session`, `core`, `no_screen_recording`), ввод (`too_many`, `no_accessibility`), камера и микрофон (`media_busy`, `no_encoder`, `no_capture`), звук компьютера (`sound_recording` — нет разрешения на запись, `sound_failed` — ошибка захвата). Новые сеансы не получают прежние ошибки.
- `nexus_web_stop_browser_media(core)` останавливает веб-источник камеры/микрофона и захват звука для браузеров из нативного окна.
- События: `NEXUS_EVENT_WEB_SCREEN` (`22`, `message` — JSON управления экраном: `start` с `virtual`, `stop`, `keyframe`, `quality`, `stats`), `NEXUS_EVENT_WEB_INPUT` (`23`, `message` — проверенный JSON `control`/`pointer`/`key`), `NEXUS_EVENT_WEB_MEDIA` (`25`, `message` — `{"camera":true,"microphone":true}` или `false`), `NEXUS_EVENT_WEB_SOUND` (`26`, `message` — `start`, `stop`, `mute` или `unmute`). У всех `device_id` нулевой.

Ошибки — `NEXUS_INVALID_ARGUMENT` (нулевой указатель, неизвестное разрешение, неизвестный браузер, сервер выключен для операций с браузерами, одинаковые порты) или `NEXUS_IO` (порт занят, не удалось сохранить состояние, mDNS без LAN-адреса). Указатель `device` — 16 байт UUID, как у остальных функций с `NexusUuid`.

## English

`include/nexus.h` and the `nexus-ffi` crate are the core's boundary. `nexus-macos` and `nexus-ios` call it from Swift, `nexus-windows` from C#, `nexus-android` from Kotlin through JNI. The ABI itself is checked by the `nexus-ffi` Rust tests and by the `tests/ffi-harness` program. On the Mac and Linux `cc` builds it and links the static library; on Windows Visual Studio's `cl.exe` links it with `nexus_ffi.dll` through its import library, as the C# app uses it.

The two `NexusCore`s in the harness are different devices: each has its own temporary folder and its own `identity.json`. No shared trust store is used. The path: create, start, connect, HELLO, CAPABILITIES, pair, trust, sending a file, receiving it, checking the SHA-256, events, stop, destroy. After `destroy` both folders are removed.

### Memory

The handle is an opaque `NexusCore *`. No `Vec`, `String`, `Result`, or trait object crosses outside.

`NexusResult.message` belongs to the caller. It is freed with `nexus_string_free`. On success the pointer may be `NULL`, and `nexus_string_free(NULL)` does nothing.

`NexusStringList` is an array of `char *` allocated by the core. It is freed as a whole with `nexus_string_list_free`. The individual strings of the list are not freed again. The core allocates `NexusStringList` and `NexusPeerList` for exactly `count` items, so freeing gives the allocator back the same size.

On Android the JNI bridge (`nexus_jni.c`) turns Kotlin strings into UTF-8 itself, through `GetStringChars`, and back through `NewString` (`nexus_utf.h`). `GetStringUTFChars` and `NewStringUTF` give "modified UTF-8": an emoji there is two 3-byte surrogates, the core refused such a string, and a name, clipboard text, notification, or file with an emoji did not go through. A lone surrogate becomes U+FFFD.

The pointers inside `NexusEvent` live only for the duration of the callback. They must not be kept. Copy the strings you need before returning. A C string cannot carry a NUL character: if a text has one (the clipboard, a name), only that character is left out, not the whole text as before.

### Threads

The callback is called from a separate thread, not from under the core's lock. Before `nexus_core_destroy` the callback is removed: `nexus_set_event_callback(core, NULL, NULL)`. `user_data` comes back as it is. A core made with `nexus_core_create` keeps no copies of events: each event goes only to the callback, so clipboard text and feature messages do not stay in the core's memory.

Errors are an integer code (`NEXUS_OK`, `NEXUS_NOT_IMPLEMENTED`, `NEXUS_UNSUPPORTED`, `NEXUS_PERMISSION_REQUIRED`, `NEXUS_INVALID_ARGUMENT`, `NEXUS_IO`, `NEXUS_PROTOCOL`) plus text. A call to a stub returns `NEXUS_NOT_IMPLEMENTED` or `NEXUS_UNSUPPORTED`.

A panic inside the core does not cross the boundary: every export catches it and returns `NEXUS_IO` with the text `Nexus hit an internal error.` (nothing for a function without a result, `0` for `nexus_core_listening_port`, `NULL` for `nexus_core_create`). Only a few calls were guarded before, and since Rust 1.81 a panic at an `extern "C"` boundary closes the whole app. A lock poisoned by such a panic is not an error to the core: the next call carries on. The pointer rules of every export are in the `# Safety` section of the `nexus-ffi` crate documentation.

`NEXUS_EVENT_TRANSFER_FAILED` (`4`) also reaches the sender when a send ended other than by a cancel (the connection closed, the file changed while it was sent). On the Mac and the iPhone the core's error text is translated through `Localizable.strings` when the table has that string. `NEXUS_EVENT_TRANSFER_PROGRESS` (`2`) arrives with the first chunk, then at most every 100 ms, and with the last chunk, not for every 64 KiB. Its `device` is the device on the other end: a trusted device sends files without asking, so this is where the receiving app learns whom the transfer is from (the field used to be empty). `NEXUS_EVENT_TRANSFER_REQUESTED` (`8`) carries the sender's name from its `HELLO` in `message`: an unconfirmed device may not be in the list, and the window has to say who sends. `NEXUS_EVENT_TRUST_CHANGED` (`10`) with `message` `removed` means another device asked to be forgotten (`TRUST_REVOKE`) and the core removed it from trust; the app refreshes its list as after its own Remove. `NEXUS_EVENT_CLIPBOARD_IMAGE` (`14`) carries in `message` the path of the photo in the `clipboard-in` folder of the data folder; the app reads the file and removes it, and the core removes forgotten files an hour old at the next launch.

### Swift

```swift
import Darwin

@_silgen_name("nexus_core_create")
func nexus_core_create(
    _ dataDir: UnsafePointer<CChar>,
    _ deviceName: UnsafePointer<CChar>,
    _ saveDir: UnsafePointer<CChar>?,
    _ autoAcceptPairing: Int32,
    _ autoAcceptFiles: Int32,
    _ loopbackOnly: Int32
) -> OpaquePointer?

@_silgen_name("nexus_core_destroy")
func nexus_core_destroy(_ core: OpaquePointer?)
```

The callbacks' `user_data` in `NexusClient.swift` (Mac and iPhone) is not the client itself but a separate `Deliveries` object with the event handlers. The core holds it retained while the callbacks are installed and lets it go after `nexus_set_event_callback(core, NULL, NULL)` has waited for the callback thread. The client used to be passed unretained: if its last owner let go while an event was being delivered, `deinit` either saw the callback thread retain an object already being destroyed, or ran on that very thread and waited for itself (`failed to join thread`). The check is `nexus-bridge-tests`.

### C#

```csharp
[DllImport("nexus_ffi", CallingConvention = CallingConvention.Cdecl)]
public static extern IntPtr nexus_core_create(
    byte[] dataDir,
    byte[] deviceName,
    byte[] saveDir,
    int autoAcceptPairing,
    int autoAcceptFiles,
    int loopbackOnly);

[DllImport("nexus_ffi", CallingConvention = CallingConvention.Cdecl)]
public static extern void nexus_core_destroy(IntPtr core);
```

The same header works for CsWin32. The Mac, Windows, and Linux windows already call it. The Windows wrapper also has `nexus_send_feature`, `nexus_stream_open`, `nexus_stream_send`, `nexus_stream_stop`: `NexusClient.SendFeature`, `OpenStream`, `SendStream`, `StopStream`.

### Where a received file was saved

For `NEXUS_EVENT_TRANSFER_COMPLETED` (`3`), `message` holds the paths of the received transfer, one per line: one for each top-level file or folder, already with a suffix such as `name (2).ext` if the name was taken. For a sent transfer and for a pointer drag `message` is empty. The apps use these paths for the button that leads to the file.

### Pairing and the rotating identifier

`NEXUS_EVENT_PAIRING_REQUESTED` (`5`): another device asks to pair. `name`, `platform`, `fingerprint` are its name, platform, and key fingerprint, `message` is the six-digit code `123 456`. The window shows the code in large type. `NEXUS_EVENT_PAIRING_CODE` (`20`) arrives on the asking device while the other one asks its person: `device_id`, `name`, `platform` are the device being asked, `message` is the same code. It stays on screen until `NEXUS_EVENT_PAIRING_COMPLETED` (`11`) or `NEXUS_EVENT_PAIRING_REJECTED` (`21`) with the same `device_id` arrives. `21` also arrives on the asked device when the question closed without consent, for example on a timeout.

`nexus_udp_key(core, device, context, context_len, out_key)` gives the 32-byte key of one screen or pointer session with a trusted device: HKDF-SHA256 of the pair key (the SHA-256 of their ECDH and `nexus-udp-v1`) with `context` (1 to 256 bytes) as the salt and the info `nexus-udp-v2`. A blocked or removed device gets an error. The screen passes `NXRD`, the viewer's nonce, and the host's nonce; the pointer passes `NXSE` and the receiver's nonce (see `protocol.md`). Mac, Windows, and Linux take the screen and pointer keys only this way, and the iPhone and Android take the screen key this way when they show a computer's monitor (`NexusClient.udpKey`; on Android through the JNI `nativeUdpKey`, which returns `null` when the core gives no key); `nexus_agree`, `nexus_agree_device`, and `nexus_agree_trusted` below stay in the C ABI, but the apps no longer call them.

`nexus_agree_trusted(core, device, peer, 65, out_key)` gives the same screen and pointer key as `nexus_agree`, but only to a device the core trusts now and only with the key in its record; a blocked or removed device or another key gets an error. It is called for a `Hello` that carries its own key instead of `nexus_agree`: the window's trusted list also holds blocked devices and changes on another thread.

`nexus_presence_id(core, out_id)` gives the rotating identifier announced in place of `deviceId`: over Bluetooth, in the `_nexusrd._udp` and `_nexusptr._udp` records, in `NXSK`, in `_nexus._tcp` on the iPhone. It changes every 15 minutes and when the addresses change, so the app asks for it again before each announcement and checks it every half minute. `nexus_resolve_presence(core, seen, out_id)` turns a heard identifier into a trusted device's `deviceId`; this device's own identifier gives its own `deviceId`, anyone else's comes back unchanged. `nexus_note_nearby_at` does this itself. `nexus_agree_device(core, device, out_key)` gives the same 32-byte screen and pointer key as `nexus_agree`, but from the public key the core stored for a trusted device. It is called when `NXSK` carries zeros in place of the key.

### Nexus Direct

Before connecting, call `nexus_direct_plan` with the device UUID. The core refreshes available routes. The result is 0 for unavailable, 1 for LAN, 2 for Apple peer-to-peer Wi-Fi, 3 to host a group, 4 to request a group from the peer, 5 to request a group from Windows, or 6 for an existing direct session. Route selection still requires trust checks and consent to switch networks.

If LAN appears while a direct session is still open, `nexus_direct_plan` returns 1 (LAN) and `nexus_discover` reports the LAN address and port. `nexus_direct_active` stays 1 for already open streams; the core sends new file transfers over LAN. The direct session closes on idle or on request.

`nexus_quality(core, device, &out)` fills a `NexusQuality` snapshot without blocking: `route` (the same codes as `nexus_direct_plan`), `direct`, `lan`, `bluetooth`, `online`, `session`, `rtt_ms`, `resumes`, `resume_failures`. `rtt_ms` is -1 until a `nexus_ping` over an open session succeeded, and while no session is open; `nexus_ping` records the measured round-trip. `nexus_quality_measure(core, device, &out)` connects the session if needed, pings, and returns the updated structure; it blocks, so call it off the UI thread. `resumes` and `resume_failures` count completed and failed automatic transfer resumes with that device on this side. Wi-Fi names and passwords are never part of the snapshot.

On Android and Linux, `nexus_direct_plan_wifi` takes three additional flags: ability to host, preference for joining, and whether the peer asked this device to host. In the last case proceed with the exchange only on result 3. On Android, when joining through `WifiNetworkSpecifier`, pass the nonzero `Network.getNetworkHandle()` to `nexus_direct_open_network` and hold the network for the lifetime of the session. Group owners use the regular `nexus_direct_open`.

While holding a temporary network, call `nexus_direct_poll` with the device UUID and a flag indicating activity such as a file transfer or screen session. After 120 idle seconds the core requests session closure. Release the network on a zero result. Use `nexus_direct_active` to check state without changing the timer.

For first pairing, pass the rotating identifier seen over BLE and the initiator flag to `nexus_direct_pair_begin`. Each `nexus_direct_pair_io` call takes 0 to 128 bytes of TLS data and returns up to 128 bytes for GATT. For a small MTU use `nexus_direct_pair_io_limited(core, attempt, input, len, output, output_len, &count, &out_peer)`: it writes at most `output_len` bytes (`1..512`) and lets the caller send TLS data in `[0x20] + up to 19 bytes` frames; read the rest with the next call and empty input. Keep pumping while the result UUID is zero, even when no bytes come back. Confirmation uses the usual pairing events. First pairing over BLE works on every platform without a shared network: the central writes probe `0x17` with its rotating identifier to characteristic `…7306` of the Direct service (Windows exposes it in the presence service `…7301`), the peripheral answers `0x02`; the central then sends `[0x20] + fragment` frames (see the [protocol](protocol.md) for sizing) and the peripheral answers with the same frames or with `[0x21]` once its core has finished.

For a trusted peer, `nexus_direct_begin` returns a local attempt UUID and the group owner’s first packet. Pass `role` 0 for a standard client, 1 for the owner or 2 for a client using saved Wi-Fi credentials. Mode 2 requires an updated core on both devices. Exchange 17-byte packets through `nexus_direct_step`, skipping an all-zero result. Read the network name and password once with `nexus_direct_credentials` into two 33-byte buffers. Send the owner’s last packet only once the group has IPv4. Call the blocking `nexus_direct_open` on a worker with local and owner IPv4 addresses in network order. On success `nexus_discover` returns the direct address with `lan = 0` and `nexus_direct_active` returns 1 for that peer. Call `nexus_direct_cancel` with the attempt UUID to cancel a pending exchange, including a connection waiting in `nexus_direct_open`. Close the session by device UUID with `nexus_direct_close`.

When refreshing a list with unidentified BLE devices, call `nexus_presence_refresh_candidate(core, &seen)`. A zero UUID means no check is due. For the returned identifier, read `…7306`, verify the identifier and use probe `0x18` instead of `0x17`. Pass the peer’s raw rotating identifier to `nexus_direct_pair_begin` with mode 3 on the initiator or 2 on the receiver (1 and 0 respectively for the manual probe). Pump bytes through the same `nexus_direct_pair_io_limited` from the first message. Refresh the list on success. On failure leave retries to the core without starting pairing.

### Shared pointer

`nexus_pointer_step`, `nexus_pointer_encode`, and `nexus_pointer_decode` do not need a `NexusCore`. They allocate no memory that has to be freed. Mouse capture and pointer placement do not cross the boundary.

`nexus_pointer_step` takes the current point, the movement, and the sizes of the two screens. `home_right` matters while the point is on the other screen: `0` — home only through its left edge, the right one is a wall; `1` — home only through the right one, the left one is a wall. `out_kind`: `0` stayed on this screen, `1` crossed over, `2` moves on the other one, `3` came back. `out_remote` is `0` or `1`. The coordinates are `out_x` and `out_y`.

`nexus_pointer_encode` writes 40 bytes into `out`. `id` is 16 bytes already in packet order. `nexus_pointer_decode` reads them back. A short or foreign packet gives `NEXUS_PROTOCOL`. A null pointer gives `NEXUS_INVALID_ARGUMENT`.

The formula is checked with `cargo test -p nexus-ffi pointer::`.

### Find sound over the network

`nexus_find_send(core, peer, packet, len)` sends a packet from `nexus_find_seal` over the NXS1 session and connects over the LAN first if needed. A device without the `find-device` capability gives `NEXUS_UNSUPPORTED`. On the receiving side there is the `NEXUS_EVENT_FIND` event (`18`): `device_id` is the sender, `message` is the packet in hex. The app turns it into bytes and checks it with `nexus_find_open`, like a packet from Bluetooth. `nexus_find_open` rejects a repeat of the same packet for a minute. `nexus_find_open_from(core, packet, len, out_play, out_sender)` does the same and writes the trusted device that sealed the packet into `out_sender`: when the app stops the sound on its side, it sends that device a `stop`, so the Find button there goes back.

### Shared-pointer drag

`nexus_send_drag(core, peer, drag_id, paths, count)` sends `count` paths as one transfer with a `dragId` field. The call returns when the transfer is over. On the receiving side there is the `NEXUS_EVENT_DRAG_FILES` event (`17`): `device_id` is the sender, `transfer_id` is the `drag_id`, `message` holds the paths of the dragged items in the `pointer-drop` folder, one per line. Swift and C# start the system drag with these paths.

### Camera and microphone

`nexus_set_media_callback` sets a separate callback, not `NexusEvent`. The pointers inside `NexusMediaC` live only for the duration of the call. Copy the bytes before returning.

`nexus_media_open` opens the second TLS session with an already trusted device. The Mac, Windows, and Linux call it. `video` and `audio` are `0` or `1`. `nexus_media_ready` and `nexus_media_send` are called by the iPhone and Android, and also by the Mac, Windows, and Linux when a trusted computer asked for their camera or microphone: the first reports the frame size and the sound format, the second hands over one frame or one PCM block. `video` in a send is `1` for a frame and `0` for sound. `nexus_media_stop` closes the session.

`kind`: `NEXUS_MEDIA_OPENED` `1`, `NEXUS_MEDIA_READY` `2`, `NEXUS_MEDIA_VIDEO` `3`, `NEXUS_MEDIA_AUDIO` `4`, `NEXUS_MEDIA_STOPPED` `5`, `NEXUS_MEDIA_KEYFRAME` `6` (the core requests an encoder keyframe). In `OPENED`, bit 0 of `flags` is video, bit 1 is sound, and `bytes` holds the 16 UUID bytes of the device that opened the session. Before `nexus_core_destroy` the callback is removed with the same call and `NULL`.

### Feature messages

`nexus_write_input(core, peer, json)` waits for a remote-input message to be written on the open TLS session. iPhone and Android call it off the main thread and coalesce movement while waiting.

`nexus_write_handoff(core, peer, json)` similarly waits for a `handoff/open` message to be written on an open trusted TLS session. The iPhone and iPad Share extension calls it after connecting, off the main thread, so it does not finish before the link is written.

`nexus_send_feature(core, peer, json)` sends one feature message (UTF-8 JSON; the schemas are in `protocol.md`) to a trusted device and returns at once: the core takes a live session or connects over the LAN itself. A message that does not match the schema gives `NEXUS_INVALID_ARGUMENT`. If this side did not announce the feature, also `NEXUS_INVALID_ARGUMENT`. If the device did not announce it, `NEXUS_UNSUPPORTED`. On the receiving side there is the `NEXUS_EVENT_FEATURE` event (`19`): `device_id` is the sender, `name` is the feature, `message` is the JSON, already checked against the schema. The `NexusEvent` layout did not change, so old wrappers see `19` as an unknown event and skip it. The Windows wrapper (`nexus-windows/src/Nexus.FFI/NexusClient.cs`) turns `19` into `NexusEvent.Feature`, and media `7`, `8`, and `9` into `NexusMedia.StreamOpened`, `StreamAudio`, and `StreamStopped`; the Android JNI (`nexus-android/core/src/main/cpp/nexus_jni.c`, `NexusClient.kt`) turns `19` into `NexusEvent.Feature`, and `7`, `8`, and `9` into `NexusMedia.StreamOpened`, `StreamAudio`, and `StreamStopped`; sound blocks go straight to `onStreamAudio` on the core's thread, past the main thread. It also wraps `nexus_send_feature`, `nexus_stream_open`, `nexus_stream_send`, and `nexus_stream_stop`: `sendFeature`, `streamOpen`, `streamSend`, `streamStop`.

### A computer's sound on a phone

`nexus_stream_open(core, host, port, sample_rate, channels)` opens a third TLS connection to a device that announced `media-streaming`. `sample_rate` is 44100 or 48000, `channels` is 1 or 2. `nexus_stream_send(core, timestamp_us, bytes, len)` hands over a block of PCM Int16 little-endian, with channel samples interleaved. Blocks handed over before the phone answered wait in a queue. `nexus_stream_stop(core)` closes the stream from either side.

The roles are not tied to the OS: whoever called `nexus_stream_open` sends, and the other side plays. The iPhone broadcast extension, which sends the screen's sound to the Mac, works the same way.

`nexus_set_keychain_group(group)` on the iPhone puts the device key into the keychain of this access group — the App Group shared with the extension. It is called before `nexus_core_create`. A key saved earlier in the app's own group is moved into the shared one at the next read.

`nexus_set_key_store(name, seal, open, context)` on Android and Linux gives the core the app's store for the device key. It is called before `nexus_core_create`. `seal` gets the key and returns a sealed blob, `open` gets the blob and returns the key; both hand their bytes over through `put(sink, bytes, len)` before they return, and return 0 on success. The core writes `name` into `privateKeyStore` and the blob into `privateKeySealed`. If `seal` fails, the key stays in the file. The calls may come from any thread. Windows, the Mac, and the iPhone keep the key in their own store and ignore this call. Android registers `android-keystore` in `JNI_OnLoad`, Linux registers `secret-service` in `Core`.

`nexus_forget_identity(data_dir)`, called when uninstalling from Settings, forgets this device: it removes the device key (the keychain on the Mac and the iPhone; on Windows the DPAPI-sealed key is inside `identity.json`), `identity.json`, and the trust list (`trust.json`, a set-aside `trust-unreadable-*.json`, and their `.tmp`) in `data_dir`. Other files in the folder stay. Every core on that folder must be destroyed first (`nexus_core_destroy`). A folder without these files is not an error. A key sealed by the app's own store (`nexus_set_key_store`) is the app's to remove: Linux clears the items of the `org.nexus.DeviceKey` schema in the Secret Service.

On the receiving side the notices come into the same callback as for the camera: `NEXUS_MEDIA_STREAM_OPENED` `7` (`sample_rate`, `channels`, and the sender’s 16 UUID bytes in `bytes`), `NEXUS_MEDIA_STREAM_AUDIO` `8` (`bytes`), and `NEXUS_MEDIA_STREAM_STOPPED` `9` (`bytes` is the reason). On the sending side only `STREAM_STOPPED` comes, when the stream has ended.

### Nexus Web

The `nexus_web_*` functions exist only on macOS, Windows, and Linux; iPhone and Android build without them, and the header marks them as desktop-only. The server is off by default until the app calls `nexus_web_start` or `nexus_web_autostart`.

- `nexus_web_set_policy(core, callback, context)` installs the app's policy for Web: `callback(context, kind, device)` returns nonzero when allowed; `kind` `1` is the clipboard (the global switch and the device's Shared clipboard permission). `device` is the other device's 16 UUID bytes. The policy gates incoming clipboard events and clipboard sends to a device; `NULL` allows everything. Call it before `nexus_web_start`; the context must outlive the running server.
- `nexus_web_start(core, https_port, bootstrap_port, advertise)` starts the local server. Port `0` keeps the saved or default port (`47624` for HTTPS, `47625` for bootstrap); equal non-zero ports are an error. `advertise != 0` publishes `_nexus-web._tcp` over mDNS. The choice and ports are saved in `web/preferences.json` in the node's data folder. A second call while the server runs changes nothing.
- `nexus_web_autostart(core)` starts the server only when it was left on last time.
- `nexus_web_stop(core)` stops the server, closes its sessions, and remembers that Nexus Web is off.
- `nexus_web_status(core)` returns UTF-8 JSON (free with `nexus_string_free`): `enabled`, `preferred`, `url`, `urls`, `bootstrapUrl`, `httpsPort`, `bootstrapPort`, `pairingCode`, `pairingCodeExpiresUnix`, `qrSvg`, `qrMatrix`, `certificateFingerprint`, `hostname`, `browsers`, `activity`. `activity` is `{screen, screenViewers, screenFps, screenFrames, screenDropped, input, inputDropped, camera, microphone, sound, mediaAudioBlocks, mediaVideoFrames, mediaVideoDropped}`: what browsers are doing with the computer now and counters for the native window. `qrMatrix` is the QR modules as rows of `0` and `1` without the quiet zone, so a window can draw the QR itself; `qrSvg` is the same code as SVG. `browsers` is an array of `{deviceId, name, platform, connected, activeSessions, createdUnix, lastSeenUnix, permissions}`, where `permissions` has the eight booleans `deviceInfo`, `files`, `clipboard`, `handoff`, `screen`, `remoteInput`, `media`, `deviceControl`. `preferred` says whether being on was saved, even while the server is stopped; a stopped server has empty addresses, code, and QR, and ports `0`.
- `nexus_web_rotate_code(core)` replaces the one-time pairing code and returns the new status JSON; `NULL` when the server is off.
- `nexus_web_set_permission(core, device, name, allowed)` changes one permission of a paired browser. `name`: `device-info`, `files`, `clipboard`, `handoff`, `screen`, `remote-input`, `media`, `device-control`. The change reaches an open browser over WSS at once.
- `nexus_web_disconnect(core, device)` closes every session of the browser and keeps its trust, so it can reconnect with its saved credential.
- `nexus_web_revoke(core, device)` removes the browser for good: sessions end and the saved credential stops working.

While the server runs, connected paired browsers also appear in `nexus_discover` and `nexus_trusted_text` as trusted `web` devices (capabilities follow their permissions: `file-transfer`, `clipboard`, `handoff`). For such an id `nexus_connect_device` returns the same id, while `nexus_send_file`, `nexus_send_drag`, `nexus_send_clipboard`, `nexus_send_clipboard_image`, `nexus_send_feature`, and `nexus_write_handoff` deliver to the browser sessions through Nexus Web under its permissions, and `nexus_remove_trust` and `nexus_block` revoke the browser. When `nexus_send_feature` sends a `device-control`/`media-control` state (`kind:"state"`) to this device's own id while Nexus Web is running, the core passes it to the server for the Control tab inside Remote instead of NXS1. No `trust.json` record or NXS1 session is created.


Other Nexus Web functions and events:

- `nexus_web_screen_frame(core, data, len, timestamp_us, keyframe, width, height, fps)` hands over one compressed H.264 Annex-B screen frame (up to 4 MB, `timestamp_us` in Unix microseconds). The core builds avcC from SPS/PPS and AVCC units with the same code as the camera and queues them for each viewer in at most 4 frames. `NEXUS_INVALID_ARGUMENT` means the server is off, the frame is empty, over 4 MB, or has a zero size; `NEXUS_IO` means it could not be queued.
- `nexus_web_microphone(core, timestamp_us, data, len)` takes browser microphone PCM: Int16 mono 48 kHz, at most 64 KB (20 ms is 1920 bytes). The block reaches the app as `NEXUS_MEDIA_AUDIO`; a bad call returns `NEXUS_INVALID_ARGUMENT`.
- `nexus_web_camera_frame(core, timestamp_us, keyframe, width, height, data, len)` takes browser camera H.264 Annex-B: up to 2 MB and 1920×1080. The frame reaches the app as `NEXUS_MEDIA_VIDEO`.
- `nexus_web_sound_audio(core, timestamp_us, data, len)` gives a computer sound block to listening browsers: Int16 stereo 48 kHz, up to 1 MB; the server copies it into each listening session's queue (256 messages, 4 video frames, old frames are dropped).
- `nexus_web_report_error(core, code, message)` reports a failure to active sessions for the affected feature: screen sharing (`permission`, `session`, `core`, `no_screen_recording`), input (`too_many`, `no_accessibility`), camera and microphone (`media_busy`, `no_encoder`, `no_capture`), or computer sound (`sound_recording` for missing recording permission, `sound_failed` for a capture failure). New sessions do not receive earlier errors.
- `nexus_web_stop_browser_media(core)` stops the browser camera/microphone source and browser sound capture from the native panel or the Media page.
- Events: `NEXUS_EVENT_WEB_SCREEN` (`22`, `message` is screen control JSON: `start` with `virtual`, `stop`, `keyframe`, `quality`, `stats`), `NEXUS_EVENT_WEB_INPUT` (`23`, `message` is validated `control`/`pointer`/`key` JSON), `NEXUS_EVENT_WEB_MEDIA` (`25`, `message` is `{"camera":true,"microphone":true}` or the false form), `NEXUS_EVENT_WEB_SOUND` (`26`, `message` is `start`, `stop`, `mute`, or `unmute`). All have a zero `device_id`.

Errors are `NEXUS_INVALID_ARGUMENT` (null pointer, unknown permission, unknown browser, server off for browser operations, equal ports) or `NEXUS_IO` (port in use, state could not be saved, mDNS with no LAN address). The `device` pointer is 16 UUID bytes, like the other functions that take a `NexusUuid`.

### Update

The `nexus_update_*` functions do not touch the network and take no `core`: the app downloads, the core checks.

- `nexus_update_manifest_url()` and `nexus_update_signature_url()` are static strings (never freed): `https://github.com/Un1u6ky/nexus/releases/latest/download/latest.json` and the same address with `.sig`.
- `nexus_update_check(manifest, manifest_len, signature, signature_len, current_version, kind, &out_json)` checks the signature of `latest.json` with the release key (the signature is base64 or 64 raw bytes), the version, and picks the file of kind `kind`: `macos-dmg`, `macos-dmg-intel`, `windows-setup`, `windows-portable`, `linux-appimage`, `linux-deb`, `linux-rpm`, `linux-pacman`, `android-apk`, `ios-ipa`. `current_version` is dotted numbers. `out_json` (freed with `nexus_string_free`): `{"available", "version", "date", "notes", "release_url", "manual", "file": {"name", "size", "sha256", "url"} | null}`. `available` means the list's version is newer; `manual` means newer, but there is no file of this kind or the running version is below `min_version`, so `file` is null and the person installs by hand from `release_url`. The universal macOS build requests `macos-dmg` on both architectures. The `macos-dmg-intel` kind identifies older Intel-only releases.
- `nexus_update_verify_file(manifest, manifest_len, signature, signature_len, name, path)` checks the signature again, then the size and SHA-256 of the file at `path` against the file `name` in the list.

A refusal comes as `NEXUS_PROTOCOL` (signature, list, file mismatch) or `NEXUS_IO` (the file could not be read) with one English sentence in `message` and no prefix: the apps translate it as a key ("The update list is not signed by the Nexus release key.", "The update list could not be read.", "The downloaded file does not match the signed update list.", "The downloaded file could not be read.").
