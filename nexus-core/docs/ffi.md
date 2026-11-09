# C ABI

`include/nexus.h` и крейт `nexus-ffi` — граница ядра. `nexus-macos` и `nexus-ios` вызывают её из Swift, `nexus-windows` из C#, `nexus-android` из Kotlin через JNI. Проверка самого ABI — Rust-тесты `nexus-ffi` и программа `tests/ffi-harness`, которую собирает `cc` и линкует со статической библиотекой.

Два `NexusCore` в harness — разные устройства: у каждого свой временный каталог и свой `identity.json`. Общий trust store не используется. Путь: create, start, connect, HELLO, CAPABILITIES, pair, trust, отправка файла, приём, сверка SHA-256, события, stop, destroy. После `destroy` оба каталога удаляются.

## Память

Handle — непрозрачный `NexusCore *`. Снаружи нет `Vec`, `String`, `Result` и trait object.

`NexusResult.message` принадлежит вызывающему. Освобождение — `nexus_string_free`. Для успеха указатель может быть `NULL`, и `nexus_string_free(NULL)` ничего не делает.

`NexusStringList` — массив `char *`, который выделило ядро. Освобождение целиком через `nexus_string_list_free`. Отдельные строки из списка повторно не освобождаются.

Указатели внутри `NexusEvent` живут только на время вызова callback. Их нельзя сохранять. Нужные строки копируются до возврата.

## Потоки

Callback вызывается с отдельного потока, не из-под замка ядра. Перед `nexus_core_destroy` callback снимается: `nexus_set_event_callback(core, NULL, NULL)`. `user_data` возвращается как есть.

Ошибки — целый код (`NEXUS_OK`, `NEXUS_NOT_IMPLEMENTED`, `NEXUS_UNSUPPORTED`, `NEXUS_PERMISSION_REQUIRED`, `NEXUS_INVALID_ARGUMENT`, `NEXUS_IO`, `NEXUS_PROTOCOL`) и текст. Вызов заглушки возвращает `NEXUS_NOT_IMPLEMENTED` или `NEXUS_UNSUPPORTED`.

## Swift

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

## C#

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

## Где сохранён полученный файл

У `NEXUS_EVENT_TRANSFER_COMPLETED` (`3`) в `message` пути полученной передачи, по одному на строку: по одному на каждый файл или папку верхнего уровня, уже с суффиксом вроде `name (2).ext`, если имя было занято. У отправленной передачи и у перетаскивания курсором `message` пустой. По этим путям приложения показывают кнопку, которая ведёт к файлу.

## Общий курсор

`nexus_pointer_step`, `nexus_pointer_encode` и `nexus_pointer_decode` не требуют `NexusCore`. Они не выделяют память, которую нужно освобождать. Захват мыши и постановка курсора через границу не проходят.

`nexus_pointer_step` принимает текущую точку, сдвиг и размеры двух экранов. `home_right` имеет смысл, пока точка на другом экране: `0` — домой только через его левый край, правый упирается; `1` — домой только через правый, левый упирается. `out_kind`: `0` остался на этом экране, `1` перешёл, `2` движется на другом, `3` вернулся. `out_remote` — `0` или `1`. Координаты — `out_x` и `out_y`.

`nexus_pointer_encode` пишет 40 байт в `out`. `id` — 16 байт уже в порядке пакета. `nexus_pointer_decode` читает их обратно. Короткий или чужой пакет даёт `NEXUS_PROTOCOL`. Пустой указатель даёт `NEXUS_INVALID_ARGUMENT`.

Проверка формулы — `cargo test -p nexus-ffi pointer::`.

## Звук поиска по сети

`nexus_find_send(core, peer, packet, len)` отправляет пакет из `nexus_find_seal` по сессии NXS1 и при необходимости сначала подключается по LAN. Устройство без возможности `find-device` даёт `NEXUS_UNSUPPORTED`. На принимающей стороне событие `NEXUS_EVENT_FIND` (`18`): `device_id` — отправитель, `message` — пакет в hex. Приложение превращает его в байты и проверяет `nexus_find_open`, как пакет из Bluetooth. `nexus_find_open` отклоняет повтор того же пакета в течение минуты.

## Перетаскивание общим курсором

`nexus_send_drag(core, peer, drag_id, paths, count)` отправляет `count` путей одной передачей с полем `dragId`. Ответ приходит, когда передача закончилась. На принимающей стороне событие `NEXUS_EVENT_DRAG_FILES` (`17`): `device_id` — отправитель, `transfer_id` — `drag_id`, `message` — пути перетащенных элементов в папке `pointer-drop`, по одному на строку. Системное перетаскивание с этими путями начинают Swift и C#.

## Камера и микрофон

`nexus_set_media_callback` ставит отдельный callback, не `NexusEvent`. Указатели внутри `NexusMediaC` живут только на время вызова. Байты нужно скопировать до возврата.

`nexus_media_open` открывает вторую TLS-сессию с уже доверенным устройством. Его зовут Mac, Windows и Linux. `video` и `audio` — `0` или `1`. `nexus_media_ready` и `nexus_media_send` зовут iPhone и Android: первое сообщает размер кадра и формат звука, второе отдаёт один кадр или один блок PCM. `video` в отправке — `1` для кадра и `0` для звука. `nexus_media_stop` закрывает сессию.

`kind`: `NEXUS_MEDIA_OPENED` `1`, `NEXUS_MEDIA_READY` `2`, `NEXUS_MEDIA_VIDEO` `3`, `NEXUS_MEDIA_AUDIO` `4`, `NEXUS_MEDIA_STOPPED` `5`. В `OPENED` бит 0 поля `flags` — видео, бит 1 — звук. Перед `nexus_core_destroy` callback снимается тем же вызовом с `NULL`.

## Сообщения фич

`nexus_send_feature(core, peer, json)` отправляет одно сообщение фичи (UTF-8 JSON, схемы — в `protocol.md`) доверенному устройству и сразу возвращается: ядро берёт живую сессию или само подключается по LAN. Сообщение не по схеме даёт `NEXUS_INVALID_ARGUMENT`. Если эта сторона не объявила фичу, тоже `NEXUS_INVALID_ARGUMENT`. Если устройство её не объявило, `NEXUS_UNSUPPORTED`. На принимающей стороне приходит событие `NEXUS_EVENT_FEATURE` (`19`): `device_id` — отправитель, `name` — фича, `message` — JSON, уже проверенный по схеме. Раскладка `NexusEvent` не изменилась, поэтому старые обёртки видят `19` как неизвестное событие и пропускают его. Обёртка Windows (`nexus-windows/src/Nexus.FFI/NexusClient.cs`) превращает `19` в `NexusEvent.Feature`, а медиа `7`, `8` и `9` — в `NexusMedia.StreamOpened`, `StreamAudio` и `StreamStopped`; JNI на Android (`nexus-android/core/src/main/cpp/nexus_jni.c`, `NexusClient.kt`) превращает `19` в `NexusEvent.Feature`, а `7`, `8` и `9` — в `NexusMedia.StreamOpened`, `StreamAudio` и `StreamStopped`; блоки звука идут прямо в `onStreamAudio` на потоке ядра, мимо главного потока. Он же обёртывает `nexus_send_feature`, `nexus_stream_open`, `nexus_stream_send` и `nexus_stream_stop`: `sendFeature`, `streamOpen`, `streamSend`, `streamStop`.

## Звук компьютера на телефоне

`nexus_stream_open(core, host, port, sample_rate, channels)` открывает третье TLS-соединение к телефону, который объявил `media-streaming`. `sample_rate` — 44100 или 48000, `channels` — 1 или 2. `nexus_stream_send(core, timestamp_us, bytes, len)` отдаёт блок PCM Int16 little-endian, отсчёты каналов идут вперемежку. Блоки, отданные до ответа телефона, ждут в очереди. `nexus_stream_stop(core)` закрывает поток с любой из двух сторон.

Роли не привязаны к ОС: кто вызвал `nexus_stream_open`, тот шлёт, а другая сторона играет. Так же работает расширение трансляции iPhone, которое шлёт звук экрана на Mac.

`nexus_set_keychain_group(group)` на iPhone кладёт ключ устройства в связку ключей этой группы доступа — App Group, общей с расширением. Вызывается до `nexus_core_create`. Ключ, сохранённый раньше в группе самого приложения, при следующем чтении переносится в общую.

На принимающей стороне заметки приходят в тот же callback, что и у камеры: `NEXUS_MEDIA_STREAM_OPENED` `7` (`sample_rate`, `channels`), `NEXUS_MEDIA_STREAM_AUDIO` `8` (`bytes`) и `NEXUS_MEDIA_STREAM_STOPPED` `9` (`bytes` — причина). На компьютере приходит только `STREAM_STOPPED`, когда поток закончился.
