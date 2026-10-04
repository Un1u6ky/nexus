# Каталог фич

Статусы: Implemented, Prototype, Stub, Unsupported, PlatformSpecific, Future.

Implemented только у передачи файлов и у сессии, обнаружения, pairing, trust и LAN-транспорта. Ядро объявляет capability `file-transfer` и ничего больше: устройство не рекламирует то, чего не умеет. Имена в коде нейтральные. Аналогии с продуктами Apple остаются только в этом документе.

Разрешение запрашивает платформа. Ядро в этом случае возвращает `PermissionRequired`.

| Фича | Статус | Capability | Разрешение | Транспорт | macOS | Windows | iOS | Android | Linux |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Сессия, pairing, trust | Implemented | — | — | TCP + TLS | да | да | future | future | future |
| Обнаружение LAN | Implemented | — | local-network | mDNS `_nexus._tcp` | да | да | future | future | future |
| Обнаружение BLE | PlatformSpecific | — | bluetooth | радио платформы, список в ядре | да | да | future | future | future |
| File transfer | Implemented | file-transfer | filesystem.read | TCP + TLS | да | да | future | future | future |
| Clipboard sync | Stub | clipboard | clipboard.read | — | future | future | future | future | future |
| Activity handoff | Stub | handoff | user-activity | — | future | future | future | future | future |
| Remote camera | Stub | camera | camera | — | future | future | future | future | future |
| Remote audio | Stub | remote-audio | microphone | — | future | future | future | future | future |
| Remote input | Stub | remote-input | input-monitoring | — | future | future | future | future | future |
| Virtual display | Stub | display | screen-capture | — | future | future | future | future | future |
| Screen mirror | Stub | screen-mirroring | screen-capture | — | future | future | future | future | future |
| Media streaming | Stub | media-streaming | media-playback | — | future | future | future | future | future |
| Notifications | Stub | notifications | notifications | — | future | future | future | future | future |
| Calls | Stub | calls | microphone | — | future | future | future | future | future |
| Messages | Stub | messages | contacts | — | future | future | future | future | future |
| Hotspot sharing | Stub | hotspot | local-network | — | future | future | future | future | future |
| Remote capture | Stub | remote-capture | camera | — | future | future | future | future | future |
| Markup | Stub | markup | filesystem.write | — | future | future | future | future | future |
| Device context | Stub | device-context | device-info | — | future | future | future | future | future |
| Authentication | PlatformSpecific | authentication | local-authentication | платформа | future | future | future | future | future |
| Secure approval | Stub | secure-approval | local-authentication | — | future | future | future | future | future |
| Device control | Stub | device-control | device-admin | — | future | future | future | future | future |
| Presence | Stub | presence | local-network | — | future | future | future | future | future |

Транспорты `Bluetooth`, `P2P` и trait `Relay` по-прежнему возвращают `Unsupported`: по Bluetooth байты файла не идут. Каждое устройство само поднимает локальное реле и кладёт свой адрес в объявление Bluetooth. Если прямой порт недоступен, второе устройство набирает этот адрес и ядро склеивает два TCP-сокета. Внутри сокета остаётся TLS 1.3 и NXS1, реле файл не читает. Отдельный `nexus relay` или `NEXUS_RELAY` остаётся для случая, когда устройства не видят адреса друг друга. Это не STUN/TURN и не облачный аккаунт. Папка уходит одним переносом с относительными путями, несколько переносов идут параллельно. В протоколе нет пароля Wi-Fi, обхода системной аутентификации и видеокодека.

Состояния заглушки: `Idle` → вызов → `Failed` и ошибка `NotImplemented` или `Unsupported`. Состояния передачи файла: `Pending`, `Connecting`, `Transferring`, `Completed`, `Cancelled`, `Failed`.
