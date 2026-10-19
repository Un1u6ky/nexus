# Каталог фич

[Русский](#русский) · [English](#english)

## Русский

Статусы: реализовано, прототип, заглушка, не поддерживается, зависит от платформы, будущее.

Реализованы передача файлов и синхронизация буфера между Mac, Windows и iPhone, сессия, обнаружение, сопряжение, доверие, транспорт локальной сети, общий курсор между Mac и Windows, картинка удалённого стола и ввод между Mac и Windows, а также камера и микрофон с iPhone на Mac. Ядро объявляет `file-transfer`, приложения Mac, Windows и iPhone добавляют `clipboard`: устройство не рекламирует то, чего не умеет. Экран, ввод и курсор идут отдельным каналом и в список возможностей не входят. Камера и микрофон идут вторым TLS-соединением и тоже не входят в этот список. Имена в коде нейтральные. Аналогии с продуктами Apple остаются только в этом документе.

Разрешение запрашивает платформа. Ядро в этом случае возвращает `PermissionRequired`.


| Фича                    | Статус               | Возможность            | Разрешение               | Транспорт                      | macOS                | Windows           | iOS                  | Android              | Linux                |
| ----------------------- | -------------------- | ---------------------- | ------------------------ | ------------------------------ | -------------------- | ----------------- | -------------------- | -------------------- | -------------------- |
| Session, pairing, trust | Реализовано          | —                      | —                        | TCP + TLS                      | да                   | да                | да                   | будущее              | будущее              |
| LAN discovery           | Реализовано          | —                      | локальная сеть           | mDNS `_nexus._tcp`             | да                   | да                | да                   | будущее              | будущее              |
| BLE discovery           | Зависит от платформы | —                      | bluetooth                | радио платформы, список в ядре | да                   | да                | да                   | будущее              | будущее              |
| File transfer           | Реализовано          | передача файлов        | чтение файлов            | TCP + TLS                      | да                   | да                | да                   | будущее              | будущее              |
| Clipboard sync          | Реализовано          | буфер обмена           | чтение буфера            | TCP + TLS                      | да                   | да                | да                   | будущее              | будущее              |
| Activity handoff        | Заглушка             | продолжение            | действие пользователя    | —                              | будущее              | будущее           | будущее              | будущее              | будущее              |
| Remote camera           | Реализовано          | камера                 | камера                   | TCP + TLS                      | зависит от платформы | будущее           | да                   | будущее              | будущее              |
| Remote audio            | Реализовано          | удалённый звук         | микрофон                 | TCP + TLS                      | да                   | будущее           | да                   | будущее              | будущее              |
| Remote input            | Реализовано          | удалённый ввод         | наблюдение за вводом     | UDP                            | да                   | да                | не поддерживается    | не поддерживается    | будущее              |
| Virtual display         | Заглушка             | экран                  | захват экрана            | —                              | будущее              | будущее           | будущее              | будущее              | будущее              |
| Screen mirror           | Реализовано          | показ экрана           | захват экрана            | UDP                            | да                   | да                | не поддерживается    | не поддерживается    | будущее              |
| Media streaming         | Заглушка             | поток медиа            | воспроизведение          | UDP                            | будущее              | будущее           | зависит от платформы | зависит от платформы | будущее              |
| Notifications           | Заглушка             | уведомления            | уведомления              | —                              | будущее              | будущее           | будущее              | будущее              | будущее              |
| Calls                   | Заглушка             | звонки                 | микрофон                 | —                              | будущее              | будущее           | будущее              | будущее              | будущее              |
| Messages                | Заглушка             | сообщения              | контакты                 | —                              | будущее              | будущее           | будущее              | будущее              | будущее              |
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
| Quiet mode              | Заглушка             | тихий режим            | уведомления              | —                              | не поддерживается    | не поддерживается | не поддерживается    | будущее              | будущее              |
| Find device             | Реализовано          | найти устройство       | bluetooth                | Bluetooth                      | да                   | будущее           | зависит от платформы | будущее              | будущее              |
| Shared pointer          | Реализовано          | общий курсор           | наблюдение за вводом     | UDP `_nexusptr._udp`           | да                   | да                | не поддерживается    | не поддерживается    | зависит от платформы |




Remote camera собрана: iPhone снимает кадры, Mac их принимает. Системная камера в других программах не активируется без платного Apple Developer Program, поэтому пункт скрыт в приложении на Mac и расширение камеры не регистрируется.

Find device работает между Mac и iPhone по уже существующему Bluetooth. Доверенное устройство просит другое сыграть или остановить звук. Пакет подписан и живёт около 30 секунд. Чужой и заблокированный пакет звук не включают. Если iPhone заблокирован, но Nexus не смахнули, система может ненадолго разбудить приложение и начать звук. После смахивания или перезагрузки команда не доходит, пока Nexus снова не откроют. Это не Find My. Громкость — текущий уровень устройства. Windows пока в будущем.

Remote audio собрана: iPhone снимает микрофон, пока Nexus на экране, и шлёт звук на Mac. Камера и микрофон идут одной сессией: запуск и остановка одной стороны не глушат другую. На Mac звук в колонки не выводится, на экране шкала уровня, а тот же поток пишет системный вход Nexus Microphone. Этот вход виден, только пока Nexus запущен. Пока захват идёт, iPhone не гасит экран. Уход приложения в фон останавливает и камеру, и микрофон.

В клетках платформ только слова из списка статусов и «да» у уже сделанного. «Будущее» значит, что обычное приложение на этой ОС это сможет, но Nexus ещё не делает. «Не поддерживается» значит, что этой стороны не будет: у Windows нет общей книги контактов и календаря, телефоны не участвуют в общем курсоре, а Mac, Windows и iOS не включают системный тихий режим. «Зависит от платформы» значит урезанный системный путь. iOS и macOS управляют только своим плеером. Android может включить системный тихий режим после отдельного доступа и снимает чужой звук, только если то приложение не закрылось. iPhone в будущем потоке медиа играет присланный звук и не снимает системный микс. Это не Remote audio: там телефон сам отдаёт микрофон. Сигнал «найти» он слышит, только пока Nexus на экране. Linux зависит от среды рабочего стола. Открыть ссылку на другом устройстве входит в продолжение действия. Системные напоминания читаются только на iOS и macOS.

По Bluetooth байты файла не идут: объявление только показывает адрес. Файл идёт по TCP и TLS 1.3 напрямую, в том числе по mesh-сети вроде Tailscale. Папка уходит одним переносом с относительными путями, несколько переносов идут параллельно. В протоколе нет пароля Wi‑Fi и обхода системной аутентификации. Кадры камеры и блоки микрофона идут вторым TLS-соединением. Кадр не называет кодек: приложение кладёт в него H.264 с телефона и PCM микрофона.

Состояния заглушки: ожидание, затем вызов, затем сбой с ошибкой «не реализовано» или «не поддерживается». Состояния передачи файла: ожидает, соединение, передача, завершено, отменено, сбой.

## English

Statuses: Implemented, Prototype, Stub, Unsupported, PlatformSpecific, Future.

Implemented covers file transfer and clipboard sync between Mac, Windows, and iPhone, the shared pointer between Mac and Windows, the session, discovery, pairing, trust, LAN transport, the remote-desktop picture and input between Mac and Windows, and the iPhone camera and microphone on a Mac. The core advertises `file-transfer`, and the Mac, Windows, and iPhone apps add `clipboard`: a device does not advertise what it cannot do. The screen, input, and pointer travel on a separate channel and are not capabilities. The camera and microphone travel on a second TLS connection and are not capabilities either. Names in code stay neutral. Analogies with Apple products stay in this document only.

The platform asks for permission. The core then returns `PermissionRequired`.


| Feature                 | Status           | Capability       | Permission           | Transport                        | macOS            | Windows     | iOS              | Android          | Linux            |
| ----------------------- | ---------------- | ---------------- | -------------------- | -------------------------------- | ---------------- | ----------- | ---------------- | ---------------- | ---------------- |
| Session, pairing, trust | Implemented      | —                | —                    | TCP + TLS                        | yes              | yes         | yes              | future           | future           |
| LAN discovery           | Implemented      | —                | local-network        | mDNS `_nexus._tcp`               | yes              | yes         | yes              | future           | future           |
| BLE discovery           | PlatformSpecific | —                | bluetooth            | platform radio, list in the core | yes              | yes         | yes              | future           | future           |
| File transfer           | Implemented      | file-transfer    | filesystem.read      | TCP + TLS                        | yes              | yes         | yes              | future           | future           |
| Clipboard sync          | Implemented      | clipboard        | clipboard.read       | TCP + TLS                        | yes              | yes         | yes              | future           | future           |
| Activity handoff        | Stub             | handoff          | user-activity        | —                                | future           | future      | future           | future           | future           |
| Remote camera           | Implemented      | camera           | camera               | TCP + TLS                        | PlatformSpecific | future      | yes              | future           | future           |
| Remote audio            | Implemented      | remote-audio     | microphone           | TCP + TLS                        | yes              | future      | yes              | future           | future           |
| Remote input            | Implemented      | remote-input     | input-monitoring     | UDP                              | yes              | yes         | Unsupported      | Unsupported      | future           |
| Virtual display         | Stub             | display          | screen-capture       | —                                | future           | future      | future           | future           | future           |
| Screen mirror           | Implemented      | screen-mirroring | screen-capture       | UDP                              | yes              | yes         | Unsupported      | Unsupported      | future           |
| Media streaming         | Stub             | media-streaming  | media-playback       | UDP                              | future           | future      | PlatformSpecific | PlatformSpecific | future           |
| Notifications           | Stub             | notifications    | notifications        | —                                | future           | future      | future           | future           | future           |
| Calls                   | Stub             | calls            | microphone           | —                                | future           | future      | future           | future           | future           |
| Messages                | Stub             | messages         | contacts             | —                                | future           | future      | future           | future           | future           |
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
| Quiet mode              | Stub             | quiet-mode       | notifications        | —                                | Unsupported      | Unsupported | Unsupported      | future           | future           |
| Find device             | Implemented      | find-device      | bluetooth            | Bluetooth                        | yes              | future      | PlatformSpecific | future           | future           |
| Shared pointer          | Implemented      | shared-pointer   | input-monitoring     | UDP `_nexusptr._udp`             | yes              | yes         | Unsupported      | Unsupported      | PlatformSpecific |


Remote camera is implemented: the iPhone captures frames and the Mac receives them. The system camera does not activate in other apps without a paid Apple Developer Program membership, so the Mac app hides the item and does not register the camera extension.

Remote audio is implemented: the iPhone captures the microphone while Nexus is on screen and sends it to the Mac. The camera and the microphone share one session: starting or stopping one side leaves the other running. The Mac does not play the sound through its speakers. It shows a level meter and writes the same stream to the Nexus Microphone input. That input is listed only while Nexus is running. While either capture is running, the iPhone keeps the screen awake. Leaving the app stops both.

Find device is implemented between a Mac and an iPhone over the existing Bluetooth service. A trusted device can ask the other to play or stop a generated two-tone sound. The packet is signed and expires in about 30 seconds; a stranger or a blocked device does not start the sound. The Mac menu-bar app listens the whole time it is running. On iPhone the sound plays while Nexus is open. If the phone is locked but Nexus was not swiped away, iOS may wake the app briefly for the Bluetooth write and start the sound. After the app is swiped away or the phone reboots, the command does not arrive until Nexus is opened again. This is not Find My. Volume follows the current device level. The playback category bypasses the silent switch only. Windows is still future.

Platform cells use the status words above, plus `yes` where the feature already works. The Russian section marks the same cells `да`. `future` means an ordinary app on that OS can do it, and Nexus does not yet. `Unsupported` means that side will not be built: Windows has no shared contacts or calendar store, phones do not join the shared pointer, and Mac, Windows, and iOS cannot turn on the system quiet mode. `PlatformSpecific` means a narrower system path. iOS and macOS can control only Nexus's own player. Android can turn on the system quiet mode after a separate grant, and it captures another app's audio only when that app allows it. In a future media stream an iPhone plays received audio and does not capture the system mix. That is not Remote audio: there the phone sends its own microphone. A find-device sound can also start when the iPhone is locked, as long as Nexus was not swiped away; after a swipe or a reboot it waits until Nexus is opened again. Linux depends on the desktop. Opening a link on another device belongs to `handoff`. System reminders can be read only on iOS and macOS.

File bytes never travel over Bluetooth: the advertisement only carries an address. A file moves over TCP and TLS 1.3 directly, including over a mesh network such as Tailscale. A folder moves as one transfer with relative paths. Several transfers run in parallel. The protocol carries no Wi-Fi password and no bypass of system authentication. Camera frames and microphone blocks travel on a second TLS connection. The frame does not name a codec: the app puts the phone's H.264 and the microphone PCM in it.

Stub states: `Idle` → call → `Failed` with `NotImplemented` or `Unsupported`. File transfer states: `Pending`, `Connecting`, `Transferring`, `Completed`, `Cancelled`, `Failed`.