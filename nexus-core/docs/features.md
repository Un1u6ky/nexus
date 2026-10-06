# Каталог фич

[Русский](#русский) · [English](#english)

## Русский

Статусы: реализовано, прототип, заглушка, не поддерживается, зависит от платформы, будущее.

Реализованы передача файлов, сессия, обнаружение, сопряжение, доверие, транспорт локальной сети, а также картинка удалённого стола и ввод между Mac и Windows. Ядро объявляет возможность `file-transfer` и ничего больше: устройство не рекламирует то, чего не умеет. Экран и ввод идут отдельным каналом и в список возможностей не входят. Имена в коде нейтральные. Аналогии с продуктами Apple остаются только в этом документе.

Разрешение запрашивает платформа. Ядро в этом случае возвращает `PermissionRequired`.


| Фича                    | Статус               | Возможность            | Разрешение               | Транспорт                      | macOS                | Windows           | iOS                  | Android              | Linux                |
| ----------------------- | -------------------- | ---------------------- | ------------------------ | ------------------------------ | -------------------- | ----------------- | -------------------- | -------------------- | -------------------- |
| Session, pairing, trust | Реализовано          | —                      | —                        | TCP + TLS                      | да                   | да                | будущее              | будущее              | будущее              |
| LAN discovery           | Реализовано          | —                      | локальная сеть           | mDNS `_nexus._tcp`             | да                   | да                | будущее              | будущее              | будущее              |
| BLE discovery           | Зависит от платформы | —                      | bluetooth                | радио платформы, список в ядре | да                   | да                | будущее              | будущее              | будущее              |
| File transfer           | Реализовано          | передача файлов        | чтение файлов            | TCP + TLS                      | да                   | да                | будущее              | будущее              | будущее              |
| Clipboard sync          | Заглушка             | буфер обмена           | чтение буфера            | —                              | будущее              | будущее           | будущее              | будущее              | будущее              |
| Activity handoff        | Заглушка             | продолжение            | действие пользователя    | —                              | будущее              | будущее           | будущее              | будущее              | будущее              |
| Remote camera           | Заглушка             | камера                 | камера                   | —                              | будущее              | будущее           | будущее              | будущее              | будущее              |
| Remote audio            | Заглушка             | удалённый звук         | микрофон                 | —                              | будущее              | будущее           | будущее              | будущее              | будущее              |
| Remote input            | Реализовано          | удалённый ввод         | наблюдение за вводом     | UDP                            | да                   | да                | не поддерживается    | будущее              | не поддерживается    |
| Virtual display         | Заглушка             | экран                  | захват экрана            | —                              | будущее              | будущее           | будущее              | будущее              | будущее              |
| Screen mirror           | Реализовано          | показ экрана           | захват экрана            | UDP                            | да                   | да                | не поддерживается    | будущее              | не поддерживается    |
| Media streaming         | Заглушка             | поток медиа            | воспроизведение          | UDP                            | будущее              | будущее           | зависит от платформы | зависит от платформы | будущее              |
| Notifications           | Заглушка             | уведомления            | уведомления              | —                              | будущее              | будущее           | будущее              | будущее              | будущее              |
| Calls                   | Заглушка             | звонки                 | микрофон                 | —                              | будущее              | будущее           | будущее              | будущее              | будущее              |
| Messages                | Заглушка             | сообщения              | контакты                 | —                              | будущее              | будущее           | будущее              | будущее              | будущее              |
| Hotspot sharing         | Заглушка             | точка доступа          | локальная сеть           | —                              | будущее              | будущее           | будущее              | будущее              | будущее              |
| Device context          | Заглушка             | контекст устройства    | сведения об устройстве   | —                              | будущее              | будущее           | будущее              | будущее              | будущее              |
| Authentication          | Зависит от платформы | аутентификация         | локальная аутентификация | платформа                      | будущее              | будущее           | будущее              | будущее              | будущее              |
| Secure approval         | Заглушка             | подтверждение          | локальная аутентификация | —                              | будущее              | будущее           | будущее              | будущее              | будущее              |
| Device control          | Заглушка             | управление устройством | администрирование        | —                              | будущее              | будущее           | будущее              | будущее              | будущее              |
| Presence                | Заглушка             | присутствие            | локальная сеть           | —                              | будущее              | будущее           | будущее              | будущее              | будущее              |
| Battery                 | Заглушка             | батарея                | сведения об устройстве   | —                              | будущее              | будущее           | будущее              | будущее              | будущее              |
| Photo library           | Заглушка             | библиотека фото        | фото                     | TCP + TLS                      | будущее              | будущее           | будущее              | будущее              | будущее              |
| Contacts                | Заглушка             | контакты               | контакты                 | —                              | будущее              | не поддерживается | будущее              | будущее              | зависит от платформы |
| Calendar                | Заглушка             | календарь              | календарь                | —                              | будущее              | не поддерживается | будущее              | будущее              | зависит от платформы |
| Media control           | Заглушка             | управление медиа       | воспроизведение          | —                              | зависит от платформы | будущее           | зависит от платформы | будущее              | будущее              |
| Quiet mode              | Заглушка             | тихий режим            | уведомления              | —                              | будущее              | будущее           | будущее              | зависит от платформы | будущее              |
| Find device             | Заглушка             | найти устройство       | —                        | —                              | будущее              | будущее           | зависит от платформы | будущее              | будущее              |
| Shared pointer          | Заглушка             | общий курсор           | наблюдение за вводом     | —                              | будущее              | будущее           | не поддерживается    | не поддерживается    | зависит от платформы |


В клетках платформ только слова из списка статусов и «да» у уже сделанного. «Будущее» значит, что обычное приложение на этой ОС это сможет, но Nexus ещё не делает. «Не поддерживается» значит, что этой стороны не будет: у Windows нет общей книги контактов и календаря, телефоны не участвуют в общем курсоре. «Зависит от платформы» значит урезанный системный путь. iOS и macOS управляют только своим плеером. Android может включить системный тихий режим после отдельного доступа и снимает чужой звук, только если то приложение не закрылось. iPhone играет присланный звук и не снимает системный микс, а сигнал «найти» слышит, только пока Nexus на экране. Linux зависит от среды рабочего стола. Открыть ссылку на другом устройстве входит в продолжение действия. Системные напоминания читаются только на iOS и macOS.

Транспорты Bluetooth, прямое соединение и реле по-прежнему возвращают «не поддерживается»: по Bluetooth байты файла не идут. Каждое устройство само поднимает локальное реле и кладёт свой адрес в объявление Bluetooth. Если прямой порт недоступен, второе устройство набирает этот адрес и ядро склеивает два TCP-сокета. Внутри сокета остаётся TLS 1.3 и NXS1, реле файл не читает. Отдельная команда `nexus relay` или переменная `NEXUS_RELAY` остаётся для случая, когда устройства не видят адреса друг друга. Это не STUN, не TURN и не облачный аккаунт. Папка уходит одним переносом с относительными путями, несколько переносов идут параллельно. В протоколе нет пароля Wi‑Fi, обхода системной аутентификации и видеокодека.

Состояния заглушки: ожидание, затем вызов, затем сбой с ошибкой «не реализовано» или «не поддерживается». Состояния передачи файла: ожидает, соединение, передача, завершено, отменено, сбой.

## English

Statuses: Implemented, Prototype, Stub, Unsupported, PlatformSpecific, Future.

Implemented covers file transfer, the session, discovery, pairing, trust, LAN transport, and the remote-desktop picture and input between Mac and Windows. The core advertises the `file-transfer` capability and nothing else: a device does not advertise what it cannot do. The screen and input travel on a separate channel and are not capabilities. Names in code stay neutral. Analogies with Apple products stay in this document only.

The platform asks for permission. The core then returns `PermissionRequired`.


| Feature                 | Status           | Capability       | Permission           | Transport                        | macOS            | Windows     | iOS              | Android          | Linux            |
| ----------------------- | ---------------- | ---------------- | -------------------- | -------------------------------- | ---------------- | ----------- | ---------------- | ---------------- | ---------------- |
| Session, pairing, trust | Implemented      | —                | —                    | TCP + TLS                        | yes              | yes         | future           | future           | future           |
| LAN discovery           | Implemented      | —                | local-network        | mDNS `_nexus._tcp`               | yes              | yes         | future           | future           | future           |
| BLE discovery           | PlatformSpecific | —                | bluetooth            | platform radio, list in the core | yes              | yes         | future           | future           | future           |
| File transfer           | Implemented      | file-transfer    | filesystem.read      | TCP + TLS                        | yes              | yes         | future           | future           | future           |
| Clipboard sync          | Stub             | clipboard        | clipboard.read       | —                                | future           | future      | future           | future           | future           |
| Activity handoff        | Stub             | handoff          | user-activity        | —                                | future           | future      | future           | future           | future           |
| Remote camera           | Stub             | camera           | camera               | —                                | future           | future      | future           | future           | future           |
| Remote audio            | Stub             | remote-audio     | microphone           | —                                | future           | future      | future           | future           | future           |
| Remote input            | Implemented      | remote-input     | input-monitoring     | UDP                              | yes              | yes         | Unsupported      | future           | Unsupported      |
| Virtual display         | Stub             | display          | screen-capture       | —                                | future           | future      | future           | future           | future           |
| Screen mirror           | Implemented      | screen-mirroring | screen-capture       | UDP                              | yes              | yes         | Unsupported      | future           | Unsupported      |
| Media streaming         | Stub             | media-streaming  | media-playback       | UDP                              | future           | future      | PlatformSpecific | PlatformSpecific | future           |
| Notifications           | Stub             | notifications    | notifications        | —                                | future           | future      | future           | future           | future           |
| Calls                   | Stub             | calls            | microphone           | —                                | future           | future      | future           | future           | future           |
| Messages                | Stub             | messages         | contacts             | —                                | future           | future      | future           | future           | future           |
| Hotspot sharing         | Stub             | hotspot          | local-network        | —                                | future           | future      | future           | future           | future           |
| Device context          | Stub             | device-context   | device-info          | —                                | future           | future      | future           | future           | future           |
| Authentication          | PlatformSpecific | authentication   | local-authentication | platform                         | future           | future      | future           | future           | future           |
| Secure approval         | Stub             | secure-approval  | local-authentication | —                                | future           | future      | future           | future           | future           |
| Device control          | Stub             | device-control   | device-admin         | —                                | future           | future      | future           | future           | future           |
| Presence                | Stub             | presence         | local-network        | —                                | future           | future      | future           | future           | future           |
| Battery                 | Stub             | battery          | device-info          | —                                | future           | future      | future           | future           | future           |
| Photo library           | Stub             | photos           | photos               | TCP + TLS                        | future           | future      | future           | future           | future           |
| Contacts                | Stub             | contacts         | contacts             | —                                | future           | Unsupported | future           | future           | PlatformSpecific |
| Calendar                | Stub             | calendar         | calendar             | —                                | future           | Unsupported | future           | future           | PlatformSpecific |
| Media control           | Stub             | media-control    | media-playback       | —                                | PlatformSpecific | future      | PlatformSpecific | future           | future           |
| Quiet mode              | Stub             | quiet-mode       | notifications        | —                                | future           | future      | future           | PlatformSpecific | future           |
| Find device             | Stub             | find-device      | —                    | —                                | future           | future      | PlatformSpecific | future           | future           |
| Shared pointer          | Stub             | shared-pointer   | input-monitoring     | —                                | future           | future      | Unsupported      | Unsupported      | PlatformSpecific |


Platform cells use the status words above, plus `yes` where the feature already works. The Russian section marks the same cells `да`. `future` means an ordinary app on that OS can do it, and Nexus does not yet. `Unsupported` means that side will not be built: Windows has no shared contacts or calendar store, and phones do not join the shared pointer. `PlatformSpecific` means a narrower system path. iOS and macOS can control only Nexus's own player. Android can turn on the system quiet mode after a separate grant, and it captures another app's audio only when that app allows it. An iPhone plays received audio and does not capture the system mix, and it hears a find-device sound only while Nexus is on screen. Linux depends on the desktop. Opening a link on another device belongs to `handoff`. System reminders can be read only on iOS and macOS.

`Bluetooth` and `P2P` transports, and the `Relay` trait, still return `Unsupported`: file bytes never travel over Bluetooth. Each device starts a local relay and puts its address in the Bluetooth advertisement. When the direct port is unreachable, the other device dials that address and the core splices two TCP sockets. Inside the socket the bytes stay TLS 1.3 and NXS1. The relay does not read the file. A separate `nexus relay` or `NEXUS_RELAY` remains for the case where the devices cannot see each other's addresses. This is not STUN, TURN, or a cloud account. A folder moves as one transfer with relative paths. Several transfers run in parallel. The protocol carries no Wi-Fi password, no bypass of system authentication, and no video codec.

Stub states: `Idle` → call → `Failed` with `NotImplemented` or `Unsupported`. File transfer states: `Pending`, `Connecting`, `Transferring`, `Completed`, `Cancelled`, `Failed`.