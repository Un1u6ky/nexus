# Протокол NXS1 / NXS1 protocol

[Русский](#русский) · [English](#english)

## Русский

Это протокол передачи файлов, буфера и медиа с телефона. Окна macOS, Windows и iOS говорят на нём через Rust-ядро. Общий курсор и удалённый стол по NXS1 не идут.

### Кадр

Все числа big-endian. Заголовок 12 байт.

| Поле | Размер |
| --- | --- |
| magic | 4, ASCII `NXS1` |
| version | u8, сейчас `1` |
| type | u16 |
| flags | u8 |
| length | u32 |
| payload | `length` байт |

Старший байт `type` — пространство фичи: `0x00` сессия, `0x01` передача файлов, `0x02` буфер, `0x03` камера и микрофон, `0x04` сообщения фич, `0x05` звук компьютера на телефоне. Управляющий payload — UTF-8 JSON в camelCase, не больше 64 КиБ. Данные чанка файла и куска медиа — не больше 64 КиБ. У чанка файла заголовок 32 байта, у куска медиа — 14.

### Подпись

Подпись считается не по JSON, а по каноническим байтам. Алгоритм — ECDSA P-256 + SHA-256, подпись raw `R||S` (64 байта). Публичный ключ — несжатая точка `0x04 || X || Y` (65 байт). Приватный ключ на провод не попадает.

`HELLO`: тег `NXS-HELLO`, deviceId 16, длина имени u16, имя UTF-8 (1..=64), платформа u8, версия протокола u8, биты capabilities u64, публичный ключ 65, nonce 16, отпечаток сертификата 32.

`PAIR_REQUEST`: тег `NXS-PAIR-REQ`, deviceId 16, nonce 16.

`PAIR_RESPONSE`: тег `NXS-PAIR-RES`, deviceId отвечающего 16, accepted u8, эхо nonce 16.

Повтор nonce отклоняется.

В подписанные биты HELLO входят только возможности, которые знает каждое выпущенное ядро: от `file-transfer` до `find-device` (биты 0–21). `photos`, `contacts`, `calendar` и `media-control` идут в списке, но не в подписи. Старое ядро выбрасывает незнакомые имена до проверки подписи, и с новыми битами в подписи она бы не сошлась. Список всё равно идёт внутри взаимного TLS с закреплённым отпечатком сертификата.

### Сессия

1. TCP и взаимный TLS 1.3. Сертификат самоподписанный, ключ тот же, что у identity. Проверка не использует системное доверие: отпечаток сертификата должен совпасть с подписанным `HELLO`.
2. Клиент пишет `HELLO`, сервер читает и пишет свой `HELLO`, клиент читает.
3. Так же, по очереди, `CAPABILITIES`.
4. Клиент пишет `PAIR_REQUEST`, сервер отвечает `PAIR_RESPONSE`. В `PAIR_REQUEST` есть поле `commitment`: SHA-256 от тега `NXS-PAIR-COMMIT` и случайного числа клиента (16 байт), base64. Если серверу нужно спросить человека, он до вопроса пишет `PAIR_CODE` со своим числом, клиент отвечает `PAIR_CODE` со своим, сервер сверяет его с `commitment`. Код сопряжения — первые 4 байта SHA-256 от тега `NXS-PAIR-CODE`, открытого ключа клиента, открытого ключа сервера, числа клиента и числа сервера, как big-endian u32 по модулю 1 000 000, в виде `123 456`. Оба экрана показывают этот код, пока человек решает. Своё число сервер отдаёт только после `commitment`, а клиент своё — только после числа сервера, поэтому ни одна сторона не может подогнать код. Клиент без `commitment` (старое ядро) неизвестным устройством стать не может; доверенным он подключается как прежде. Клиент, для которого сервер новый, после `PAIR_CODE` тоже спрашивает своего человека (то же событие `PairingRequested` с тем же кодом) и отвечает `PRESENCE_KEY` только после разрешения. Сервер ждёт этот ответ столько же, сколько ждёт человека (120 с и ещё 10 с), и сохраняет доверие только после него: клиент, который отказал, закрывает соединение. Если сервер ответил «принято» без `PAIR_CODE` (он уже доверяет клиенту, а клиент ему нет), клиент не доверяет серверу: он отвечает случайным ключом присутствия, затем `TRUST_REVOKE`, и следующая попытка снова спрашивает обоих людей с кодом. Заблокированное у себя устройство клиент о сопряжении не просит. Узел с `auto_accept_pairing` (CLI, тесты) доверяет без вопроса, как раньше.

   Соединение, открытое к известному устройству (`nexus_connect_device`, файл, буфер после переподключения, сообщение фичи, сведения об устройстве), продолжается, только если в `HELLO` пришли `deviceId` этого устройства и отпечаток ключа из его записи доверия; заблокированное устройство тоже не годится. Иначе клиент закрывает соединение с ошибкой `Another device answered at this address.` до `PAIR_REQUEST` и до любых данных, запись доверия не меняется, и пробуется следующий адрес устройства. Идентификатор без записи — это сменяемый идентификатор ещё не подтверждённого устройства: тогда решает сопряжение.
5. Принятый `PAIR_RESPONSE` несёт поле `presence`: ключ присутствия сервера, 32 байта base64. Клиент отвечает `PRESENCE_KEY` со своим. Ключ присутствия — HMAC-SHA256 закрытого ключа устройства по тегу `NXS-PRESENCE-KEY`; он идёт только доверенному и хранится в `trust.json` (`presenceKey`), там же открытый ключ устройства (`publicKey`). Старый сервер поля не пишет, тогда и клиент молчит.
6. Файлы идут только после принятого pairing и только если в пересечении есть `file-transfer`. Буфер идёт по тому же соединению, если в пересечении есть `clipboard`.
7. Камера и микрофон идут вторым TLS-соединением с тем же рукопожатием и тем же доверием. Это соединение не занимает файловый канал. Сразу после рукопожатия Mac, Windows или Linux пишет `MEDIA_OPEN`. iPhone или телефон на Android уводит этот сокет в медиапетлю. Старый клиент `MEDIA_OPEN` не пишет, поэтому обычная сессия не меняется.

Таймауты: рукопожатие 10 с, ожидание решения о pairing 120 с, простой передачи 30 с. TLS-рукопожатие входящего соединения идёт отдельно от приёма и тоже ограничено 10 с: соединение, которое молчит или шлёт не TLS, закрывается и не мешает другим, а слушающий порт остаётся прежним. Одновременно идут не больше 32 таких рукопожатий; соединение сверх них закрывается сразу. Клиент ждёт `PAIR_RESPONSE` столько же, сколько сервер ждёт человека (120 с и ещё 10 с), а не 10 с рукопожатия. Если от одного устройства приходит несколько соединений, пока вопрос о pairing открыт (повтор, камера, файл), они ждут одного и того же ответа: вопрос показывается один раз, и решение человека уходит во все эти соединения. Код считается только в первом из них. Соединение с тем же `deviceId`, но другим ключом к этому вопросу не присоединяется и получает отказ. Если человек отклонил сопряжение, этот же ключ минуту получает отказ без нового вопроса: другое устройство сразу подключается снова (повтор, камера, сведения), и окно не всплывает заново.

Открытое соединение следит за тишиной через TCP keepalive: после 15 с без данных система спрашивает другую сторону раз в 5 с и после трёх вопросов без ответа закрывает соединение, то есть примерно за 30 с. На Linux и Android тот же срок действует для байтов, которые другая сторона не подтверждает (`TCP_USER_TIMEOUT`). Запись, которая 30 с не может отдать байты системе, закрывает соединение с ошибкой `connection closed: the other device stopped reading`. Так уснувший ноутбук, телефон без Wi-Fi или выключенное устройство пропадают из сессий и из списка за полминуты, а не через минуты или часы, и команды не копятся за мёртвым сокетом. Прикладного ping нет: на keepalive отвечает система, поэтому приложение телефона в фоне соединение не теряет.

`TRUST_REVOKE` от доверенного устройства с ключом из его записи значит, что оно забыло эту сторону. Сторона удаляет его запись, как при удалении человеком: закрывает сессию, переходит на новый ключ присутствия и шлёт событие `TrustChanged` с состоянием `removed`. От недоверенного или заблокированного устройства, а также от другого ключа под тем же `deviceId`, кадр ничего не меняет.

### Объявления

Ни одно объявление не несёт идентификатор устройства, отпечаток или открытый ключ. Вместо идентификатора идёт сменяемый, 16 байт в виде UUID: 8 случайных байт и первые 8 байт HMAC-SHA256 ключа присутствия по тегу `NXS-PRESENCE` и этим 8 байтам. Ядро берёт новый каждые 15 минут и при смене своих адресов. Он стоит в записи `id` и в имени экземпляра mDNS `_nexus._tcp` (поля `fp` больше нет), в пробе присутствия, в пробе экрана (`14`) и её ответе (`15`), в Bluetooth-объявлении и характеристике, в `id` записей `_nexusrd._udp` и `_nexusptr._udp` и в объявлении `NXSK`. Получатель проверяет его ключами присутствия доверенных устройств (`nexus_resolve_presence`) и получает настоящий `deviceId`; свой старый идентификатор ядро тоже узнаёт. Узнаётся и заблокированное устройство (ключ остаётся в его записи), и удалённое, пока процесс не перезапущен: оно остаётся одной строкой под своим `deviceId`, а не новой строкой на каждый сменяемый идентификатор. Удаление и блокировка закрывают открытую сессию с этим устройством. После удаления или блокировки ядро переходит на новый ключ присутствия: HMAC-SHA256 закрытого ключа по тегу `NXS-PRESENCE-KEY` и номеру поколения (u32 big-endian; поколение 0 — без номера), номер хранится в `trust.json` (`presenceGeneration`). Новый идентификатор объявляется сразу, а доверенным устройствам с открытой сессией новый ключ уходит кадром `PRESENCE_KEY` в той же сессии; остальные получают его при следующем подключении. Bluetooth-объявление подхватывает новый идентификатор в течение полуминуты. Чужой идентификатор остаётся как есть: неизвестное устройство видно под ним до следующей смены, а после сопряжения узнаётся сразу. По Bluetooth и по сети неизвестное устройство может прийти под разными идентификаторами: в Bluetooth-отчёте бывает прежний, иногда с портом прошлого запуска. Записи неизвестных устройств с одинаковыми именем и системой ядро сводит в одну строку под идентификатором из сети, если у них есть общий адрес или у одной адресов нет вовсе (короткое Bluetooth-объявление их не несёт). Порт не сравнивается. Сразу после сопряжения ключ присутствия другой стороны ещё не пришёл, и её объявление на миг не узнаётся: неизвестная запись с теми же именем и системой и общим адресом, что у доверенного устройства, становится частью его строки. Какой из идентификаторов ядро оставит, может меняться от секунды к секунде (например, когда сессия с настоящим `deviceId` то открывается, то закрывается), поэтому Linux-приложение, которое держит пропавшее устройство в списке 12 секунд, не держит его, если то же имя, система и адрес уже видны под другим идентификатором.

Проба присутствия — UDP на порт 47622, пакет `NXOV`: запрос (вид `1`) несёт объявление того, кто спрашивает, ответ (вид `2`) — объявление отвечающего: сменяемый идентификатор, порт, имя, систему, возможности и адреса. Ответ уходит только на частный адрес, адрес Tailscale или другой mesh-сети, link-local и loopback, не чаще 4 раз в секунду на один адрес и 64 раз в секунду всего. Короткий запрос из 6 байт без объявления ответа не получает: ответ в разы длиннее запроса. Запрос или ответ с другого адреса не запоминается вовсе. Устройство, которое уже в списке, получает адрес отправителя, только если тот есть в адресах самого пакета: копия чужого пакета со своего адреса не добавляет его к доверенному устройству. У одного устройства не больше 8 адресов. Список пиров Tailscale (`tailscale status --json`) ядро спрашивает раз в 45 с и при смене своих адресов, а не каждую секунду. Увиденные по сети и Bluetooth устройства ядро помнит 2 минуты и не больше 512 записей.

Trust — это `deviceId` плюс SHA-256 публичного ключа. Смена имени доверие не переносит. Другой ключ — другое устройство, даже при том же id. Состояния: trusted и blocked. Запись сессии живёт сутки.

### Передача файла

`FILE_TRANSFER_REQUEST`, затем N сообщений `FILE_METADATA` (не больше 100 000 файлов и папок, вся передача не больше 100 ГиБ), затем `ACCEPT` или `REJECT`, затем чанки, затем `COMPLETE` отправителя. Получатель проверяет SHA-256 и отвечает `COMPLETE` или `ERROR`.

Каждое `FILE_METADATA` получатель проверяет до того, как оставит его в памяти: `fileIndex` идёт по порядку с нуля, имя не пустое и не длиннее 1024 байт, тип не длиннее 128 байт, хеш — не длиннее 64 знаков, у папки размер 0, а сумма размеров равна `totalBytes` из запроса. Иначе соединение закрывается.

Файлы, перетащенные общим курсором через край экрана, идут той же передачей. В `FILE_TRANSFER_REQUEST` тогда есть необязательное поле `dragId` (UUID), а все перетащенные элементы едут одной передачей. Старый получатель поле не знает и кладёт файлы в обычную папку. Новый принимает такую передачу без вопроса только от доверенного устройства, кладёт её в `pointer-drop/<dragId>/` в каталоге данных, а не в папку сохранения, и после `COMPLETE` шлёт событие `DragFilesReady` с путями перетащенных элементов. Чужое устройство получает `REJECT`. Папки `pointer-drop` старше часа удаляются при запуске.

Чанк: transferId 16, fileIndex u32, offset u64, dataLen u32, data. Запись идёт в `.{transferId}.{index}.nexuspart`. После совпадения хеша файл записывается на диск (`fsync`) и только потом получает своё имя. Имя чистится от `..`, разделителей, NUL, управляющих символов и зарезервированных имён Windows. Коллизия даёт `name (2).ext`; файл, который уже лежит под этим именем, никогда не заменяется: имя занимается жёсткой ссылкой, которая не ложится поверх существующего файла, а на файловой системе без жёстких ссылок (FAT, часть памяти телефона) — проверкой и переименованием. Если заняты все 10 000 вариантов имени, передача заканчивается ошибкой `every name for this file is taken`. Отмена и обрыв удаляют частичный файл. Частичные файлы старше часа, которые остались после сбоя или принудительного закрытия, ядро удаляет при запуске и при смене папки сохранения (до 4 уровней папок, не больше 20 000 записей).

Отправитель читает и хеширует файлы в отдельном потоке, а чтение, запись и переименование идут через `block_in_place`: большой файл или медленный диск не занимают рабочие потоки, на которых идут другие сессии, камера и приём соединений. Событие прогресса уходит приложению с первым чанком, затем не чаще раза в 100 мс и с последним чанком; раньше оно шло на каждые 64 КиБ.

На соединении сессии одновременно идут не больше одного файла и одного фото. Сессия отдаёт им ход пачками по 1 МиБ. Текст буфера и ping проходят между пачками. Кадр буфера или ping посередине файла не отменяет передачу. Второй файл или второе фото ждут, пока слот освободится. Сторона, которая сама открыла соединение, шлёт файл отдельным TLS-соединением.

### Буфер

`CLIPBOARD_TEXT` — JSON `{ "text" }`. Текст не пустой. Если он не помещается в кадр управления на 64 КиБ, следом идут части с полями `offset` и `total` в байтах. Части уходят пачками примерно по 1 МиБ, и получатель показывает текст после последней части. Весь текст не длиннее 200 МиБ. Оба конца должны объявить `clipboard`.

`CLIPBOARD_IMAGE` — не JSON. Заголовок 32 байта: id 16, offset u64, total u64, затем байты PNG. Кусок не больше 64 КиБ, всё фото не больше 200 МиБ. Картинка собирается по id и появляется у получателя после последнего куска. Одно устройство шлёт одно фото за раз: первый кусок нового фото бросает недособранное, куски другого id пропускаются. Получатель кладёт фото в `clipboard-in/` в каталоге данных, а не в папку загрузок, с расширением по содержимому (`png`, `jpg`, `gif`, `tiff`, `heic`), и отдаёт путь приложению; файлы старше часа там удаляются при запуске. Скопированные файлы фото не считаются: значок или картинка, которую система кладёт рядом с файлом, не отправляется. Только один скопированный файл-картинка читается из самого файла и уходит как фото; остальные файлы через буфер не идут.

### Сведения об устройстве

`DEVICE_STATUS_REQUEST` — пустой JSON. Его принимает только доверенное устройство, которое само объявило `device-context`. Иначе кадр игнорируется.

`DEVICE_STATUS` — JSON `{ "model", "system", "batteryPercent", "batteryState" }`. `batteryPercent` от 0 до 100 либо отсутствует. `batteryState`: `charging`, `full`, `unplugged`, `none`. При `none` процента нет.

### Камера и микрофон

Одна медиасессия на процесс. Новый `MEDIA_OPEN` заменяет прежнюю и не шлёт ей ложный `Stopped`. Mac, Windows или Linux — клиент: он открывает сессию и может её остановить. iPhone или телефон на Android — сервер: он отвечает `MEDIA_READY` и шлёт куски.

`MEDIA_OPEN` — JSON `{ "version", "video", "audio", "maxWidth", "maxHeight", "maxFps" }`. `version` сейчас `1`. Нулевые ширина, высота и частота значат, что видео в этом открытии нет.

`MEDIA_READY` — JSON `{ "width", "height", "fps", "sampleRate", "channels" }`. Ноль в размере значит, что эта сторона остановила камеру и микрофон ещё жив. Ноль в `sampleRate` значит, что остановился микрофон и камера ещё жива.

`MEDIA_STOP` — JSON `{ "reason" }`. Обрыв сокета тоже заканчивает сессию.

`MEDIA_VIDEO` и `MEDIA_AUDIO` — не JSON. Заголовок 14 байт: `timestamp_us` u64, `flags` u16, `index` u16, `count` u16, затем данные. Флаг `1` в `flags` — ключевой кадр видео. Куски одного кадра несут одну метку времени. Новая метка бросает недособранный кадр. В кадре не больше 64 кусков, то есть 4 МиБ: кадр из большего числа кусков получатель не собирает, а отправитель такой кадр пропускает и продолжает сессию. Кадр не называет кодек. Приложение кладёт в видео H.264 Annex-B с телефона, в звук — PCM 48 кГц, моно, Int16, блоки около 20 мс.

Очередь кадров камеры и звука на отправку держит не больше 4 МиБ. Пока соединение стоит, новый кадр, которому нет места, бросается ещё до очереди, а видео затем пропускает кадры до следующего ключевого и просит его у кодировщика (`KeyframeWanted`). Раньше телефон копил в памяти всё, что снял, пока система не закрывала приложение.

### Сообщения фич

`FEATURE_MESSAGE` (`0x0401`) — JSON `{ "feature", "kind", ... }`, не больше 64 КиБ. Одна схема на все ОС лежит в `nexus-protocol/src/feature.rs`: ядро проверяет сообщение и перед отправкой, и при приёме, и не по схеме не отправляет и не отдаёт приложению. Кадр уходит только устройству, которое объявило эту фичу: старое ядро не знает типа и закрыло бы сессию. Принимается он только от доверенного устройства и только если эта сторона тоже объявила фичу. Иначе кадр молча пропускается. Ответ на запрос несёт тот же `requestId`. У любой фичи есть `kind: "error"` с полями `requestId` и `reason`: `disabled` (раздел выключен), `denied` (нет системного доступа) или текст для человека.

| feature | kind | Поля |
| --- | --- | --- |
| `handoff` | `open` | `url` (`http`, `https`, `mailto`, `tel`, `sms`, до 8 КиБ) или `text` (до 60 000 байт) |
| `notifications` | `post` | `id`, `app`, `title`, `body`, `time` (unix), `reply` (необязательно, true: на уведомление можно ответить текстом) |
| `notifications` | `dismiss` | `id` |
| `notifications` | `reply` | `id`, `text` (1–4096 байт; ответ компьютера на уведомление телефона) |
| `calls` | `dial` | `number` (цифры и `+-().*#,;`, пробелы), `name?` |
| `messages` | `compose` | `recipients` (до 20), `body` (до 4096) |
| `device-control` | `command` | `action`: `lock`, `sleep`, `display-sleep`, `volume-up`, `volume-down`, `mute`, `set-volume` с `value` от 0 до 1 |
| `device-control` | `state-request`, `state` | `state`: `volume?`, `muted?`, `actions` — что умеет управляемый компьютер |
| `media-control` | `command` | `action`: `play-pause`, `next`, `previous` |
| `presence` | `state` | `state`: `active`, `idle`, `locked`, `background`; `since` |
| `photos` | `list` → `items` | `requestId`, `offset`, `limit` до 200 → `total`, `offset`, `items` (`id`, `created`, `kind`: `photo`/`video`/`live`, `w`, `h`, `duration?`) |
| `photos` | `thumbs` → `thumb` | `ids` (до 60) → по одному `thumb` на фото: `id`, `jpeg` — base64, JPEG не больше 40 000 байт |
| `photos` | `fetch` | `ids` (до 60). Оригиналы уходят обычной передачей файлов |
| `contacts` | `list` → `items` | `requestId`, `offset`, `limit` до 200, `query?` → `total`, `offset`, `items` (`id`, `name`, `org?`, `phones`, `emails` — `{ label, value }`) |
| `calendar` | `list` → `items` | `from`, `to` (unix, не больше 62 дней) → `items` (`id`, `title`, `start`, `end`, `allDay`, `location?`, `calendar?`, `color?` как `#RRGGBB`), `total?` |
| `quiet-mode` | `state`, `state-request` | `state`: `on` (включён ли режим «Не беспокоить»), `since` (unix, когда его меняли на этом устройстве). `state-request` просит прислать `state` |

Длинный ответ делится на несколько кадров с тем же `requestId`: у страницы фото и контактов есть `offset` и `total`, у календаря — `total`.

Кто какую роль играет, решает приложение. Mac и Windows — управляемые компьютеры и смотрят фото, контакты и календарь телефона. iPhone — пульт и источник: команду `device-control` к нему он отклоняет ошибкой. Mac на запрос своих фото, контактов и календаря отвечает ошибкой. Linux — тоже управляемый компьютер и смотрит данные телефона; на запрос своих фото, контактов, календаря и на просьбу позвонить он отвечает ошибкой. `quiet-mode` объявляют Linux и Android: сторона берёт чужое `state`, если оно отличается от её режима и его `since` не меньше её собственного.

### Звук компьютера на телефоне

Третье TLS-соединение с тем же рукопожатием. Компьютер — клиент: сразу после рукопожатия пишет `STREAM_OPEN` (`0x0501`) JSON `{ "version": 1, "sampleRate", "channels" }`, затем `STREAM_AUDIO` (`0x0502`) — тот же 14-байтный заголовок, что у `MEDIA_AUDIO`, с PCM Int16 little-endian, каналы вперемежку. `STREAM_STOP` (`0x0503`) — JSON `{ "reason" }` с любой стороны. Принимающая сторона берёт поток только от доверенного устройства, только если оба объявили `media-streaming`, и только 44 100 или 48 000 Гц и 1–2 канала. Роли не привязаны к ОС: кто открыл соединение, тот шлёт звук. Mac так играет свой звук на iPhone, а расширение трансляции iPhone (NexusBroadcast) — звук экрана iPhone на Mac. Один поток на процесс, в одну сторону. Он не мешает камере и микрофону. Очередь звука на отправку, как у камеры, держит не больше 4 МиБ: звук, которому нет места, бросается.

Сервер после рукопожатия ждёт первое сообщение около 80 мс: `MEDIA_OPEN` или `STREAM_OPEN` уводят сокет в медиапетлю или в поток звука, другое сообщение или тишина делают его файловой сессией. По Wi-Fi телефона первое сообщение часто приходит позже. Файловая сессия, получив `MEDIA_OPEN` или `STREAM_OPEN`, закрывает свою очередь команд (новые команды уйдут другим соединением) и отдаёт сокет той же медиапетле или потоку. Раньше такое опоздание рвало соединение как неожиданное сообщение, и звук iPhone на компьютер не начинался. Такая сессия возвращает и возможности, которые устройство объявило до этого соединения, как при раннем `STREAM_OPEN`: расширение трансляции объявляет меньше, чем приложение. Молчащее соединение не забирает командный канал у живой сессии того же устройства, только у закрытой: иначе уведомления и другие сообщения фич шли бы в соединение звука и не доходили.

### Типы

| Тип | Значение |
| --- | --- |
| HELLO | `0x0001` |
| DEVICE_INFO | `0x0002` |
| CAPABILITIES | `0x0003` |
| PAIR_REQUEST | `0x0004` |
| PAIR_RESPONSE | `0x0005` |
| PING | `0x0006` |
| PONG | `0x0007` |
| ERROR | `0x0008` |
| TRUST_REVOKE | `0x0009` |
| DEVICE_STATUS_REQUEST | `0x000A` |
| DEVICE_STATUS | `0x000B` |
| FIND | `0x000C` |
| PAIR_CODE | `0x000D` |
| PRESENCE_KEY | `0x000E` |
| FILE_TRANSFER_REQUEST | `0x0101` |
| FILE_TRANSFER_ACCEPT | `0x0102` |
| FILE_TRANSFER_REJECT | `0x0103` |
| FILE_METADATA | `0x0104` |
| FILE_CHUNK | `0x0105` |
| FILE_TRANSFER_COMPLETE | `0x0106` |
| FILE_TRANSFER_CANCEL | `0x0107` |
| CLIPBOARD_TEXT | `0x0201` |
| CLIPBOARD_IMAGE | `0x0202` |
| MEDIA_OPEN | `0x0301` |
| MEDIA_READY | `0x0302` |
| MEDIA_VIDEO | `0x0303` |
| MEDIA_AUDIO | `0x0304` |
| MEDIA_STOP | `0x0305` |
| FEATURE_MESSAGE | `0x0401` |
| STREAM_OPEN | `0x0501` |
| STREAM_AUDIO | `0x0502` |
| STREAM_STOP | `0x0503` |

### Экран

Это не кадр NXS1. UDP, порт 47623, объявление mDNS `_nexusrd._udp`. Если доверенный компьютер уже найден передачей файлов, стол открывается на его адресе и этом порту, в том числе на mesh-адресе вроде Tailscale. Через mesh-сеть mDNS не доходит, поэтому смотрящий раз в 5 секунд шлёт каждому доверенному компьютеру в сети вид `14` (Probe) на все IPv4-адреса из передачи файлов, порт 47623. Payload — как у Hello: сменяемый идентификатор смотрящего 36 символами и 65 нулевых байт на месте открытого ключа. Компьютер, который показывает экран или предлагает себя дисплеем, узнаёт в идентификаторе доверенное устройство через ядро, берёт его сохранённый ключ (`nexus_agree_device`) и отвечает видом `15` (Present): свой сменяемый идентификатор 36 символами и режим (`display` или пусто, как TXT `mode`). Смотрящий тоже узнаёт ответившего через ядро. Проба старой версии с настоящим id и ключом по-прежнему принимается. Ключ сессии от пробы не меняется. Ответ принимается только с того адреса, на который ушла проба, и только с id компьютера, которого там спросили; без нового ответа 15 секунд компьютер пропадает из списка. Оба вида открыты, как Hello. Старый хост не знает этих видов и молча их отбрасывает, тогда компьютер виден только по mDNS. Заголовок NXRD 28 байт остаётся открытым, полезная нагрузка закрыта AES-256-GCM. Ключ — SHA-256 от ECDH двух устройств и строки `nexus-udp-v1`. Hello несёт id и открытый ключ, Accept отвечает своим ключом. Чужой ключ, чей отпечаток не в списке доверенных, не принимается. Датаграмма не длиннее 1200 байт, чтобы кадр прошёл путь в 1280 байт. В группе фрагментов два пакета чётности: обычный XOR и второй по полю GF(256), поэтому один или два потерянных фрагмента собираются обратно. Вид `11` — вторая чётность. Видеокадр всегда HEVC; флаг `1` у него — ключевой кадр. Флаг `2` раньше отмечал картинку JPEG, теперь его никто не шлёт и не читает, бит оставлен свободным.

Виртуальный монитор идёт тем же NXRD. Hello с флагом `8` просит у хоста новый монитор, поля `width` и `height` этого Hello — экран зрителя в пикселях (не больше 3840×2160, чётные числа). Хост, предлагающий монитор, объявляет `_nexusrd._udp` с записью TXT `mode=display`, отвечает на Hello без флага отказом и шлёт Accept только когда монитор создан и захват идёт. Страница удалённого стола не показывает компьютеры с `mode=display`, страница виртуального монитора показывает только их. Зритель, закрывая окно, шлёт открытый Reject: хост перестаёт слать кадры этому адресу, а виртуальный монитор убирает. Так поступает и зритель на Linux. Хост на Linux создаёт монитор через Mutter (`RecordVirtual`) только в сеансе Wayland.

На Windows поиск `_nexusrd._udp` открывается один раз и остаётся открытым, пока работает Nexus: он не отменяется и не запускается заново по таймеру. Компьютер, о котором поиск давно не напоминал, раз в несколько секунд проверяется одним запросом по его имени (второй запрос по тому же имени не уходит, пока не ответил первый), а если он молчит около 20 секунд, список убирает его сам. Имя, которое поиск называл, но которого нет в списке, проверяется раз в 30 секунд в течение десяти минут. Записи поиска и результат запроса освобождаются сразу после чтения.

### Общий курсор

Это не кадр NXS1 и не TLS. UDP, порт 47621, объявление mDNS `_nexusptr._udp`. Объявление ключа начинается с `NXSK`: версия, ширина, высота, id и открытый ключ. id — сменяемый идентификатор, а на месте ключа 65 нулевых байт: получатель узнаёт устройство через ядро и берёт ключ, сохранённый при последнем подключении (`nexus_agree_device`). Объявление старой версии с настоящим ключом по-прежнему принимается. Дальше пакет курсора закрыт: `NXSE`, nonce 12 байт, шифр 40 байт, метка 16 байт. Открытый пакет `NXSP` не принимается. Внутри, после расшифровки, те же 40 байт.

| Поле | Смещение |
| --- | --- |
| magic `NXSP` | 0, 4 байта |
| version `1` | 4 |
| kind | 5 |
| button | 6 |
| down, `1` если кнопка нажата | 7 |
| device id | 8, 16 байт |
| x, y, width, height | 24, четыре u16 |
| scroll | 32, i16 |

Байты 34–39 нулевые. `kind`: `1` hello, `2` enter, `3` move, `4` button, `5` scroll, `6` leave, `7` key. У клавиши `x` — код Mac, `button` — модификаторы, `down` — нажатие. Shift+Alt и Command+Space уходят как код языка `0x3F`. Короткий пакет и чужая метка отбрасываются. Идентификатор внутри принимается только если пакет открыл ключ этого же устройства. Открытое объявление `NXSK` становится приветствием только когда его сменяемый идентификатор узнан как доверенное устройство и для него есть сохранённый ключ, или когда его открытый ключ совпал с доверенной записью этого идентификатора. Куда встать на другом экране и как собрать эти байты, считают `nexus_pointer_step`, `nexus_pointer_encode` и `nexus_pointer_decode`. Ввод и курсор остаются на платформе.

У `enter` поле `down` = 1 и `button` = 0 значат, что левая кнопка зажата: курсор несёт перетаскивание. Принимающая сторона ничего не нажимает, пока файлы не пришли передачей с `dragId`. Потом она сама начинает системное перетаскивание под курсором, и `button` up от отправителя отпускает его над тем приложением, что под курсором. `leave` до отпускания отменяет перетаскивание без сброса. Если кнопку отпустили раньше, чем файлы дошли, они кладутся в папку сохранения.

### Звук поиска

Команда идёт двумя путями сразу. По Bluetooth она пишется в характеристику `E7584E58-5553-426C-4500-4E6578757303` сервиса `…7301`. По локальной сети тот же пакет уходит кадром NXS1 `FIND` (`0x000C`) без JSON, 155 байт как есть, и только тому, кто объявил возможность `find-device`: старое приложение не знает этого кадра. Если сессии нет, отправитель сначала подключается по LAN. Срабатывает тот путь, что дошёл первым. Второй экземпляр того же пакета `nexus_find_open` отклоняет как повтор в течение минуты, поэтому звук не начинается заново. Пакет 155 байт. Подпись ECDSA P-256 стоит на первых 91 байтах. Принимающая сторона проверяет подпись, срок и то, что отпечаток ключа принадлежит уже доверенному устройству. Заблокированное и неизвестное устройство звук не включает. Собрать и проверить пакет: `nexus_find_seal` и `nexus_find_open`.

| Поле | Смещение |
| --- | --- |
| magic `NXFD` | 0, 4 байта |
| version `1` | 4 |
| command, `1` play, `2` stop | 5 |
| expiry, unix u32 | 6 |
| device id отправителя | 10, 16 байт |
| публичный ключ | 26, 65 байт |
| подпись | 91, 64 байта |

Отправитель ставит срок на 30 секунд вперёд. Пакет принимается, если срок не раньше чем на 20 секунд в прошлом и не дальше чем на 90 секунд в будущем.

### Совместимость версий

Устройства обновляются не одновременно: у одного человека может стоять одна версия Nexus на Mac и другая на телефоне. Ниже — как ядро ведёт себя сейчас и как менять протокол, чтобы старые и новые приложения продолжали работать вместе.

Как сейчас:

- **Версия кадра.** В заголовке каждого кадра `version` = `1`. Кадр с другой версией ядро не разбирает (`BadVersion`) и закрывает соединение.
- **Версия протокола в `HELLO`.** Она тоже `1` и входит в подпись. Если версия другая, ядро отклоняет рукопожатие.
- **Незнакомый тип кадра.** Ядро возвращает `UnknownType` и закрывает сессию. Поэтому новый тип кадра посылается только устройству, которое объявило соответствующую возможность.
- **Возможности (`CAPABILITIES`) — главный способ добавлять новое.** Функция работает, только если её объявили оба устройства. Старое приложение незнакомые имена возможностей выбрасывает и просто не видит новую функцию, а соединение не рвётся.
- **Подпись `HELLO`** охватывает только биты возможностей 0–21 (см. «Подпись»). Новые возможности идут в списке, но не в подписанных битах, иначе подпись нового устройства не сошлась бы у старого.
- **Незнакомые поля JSON** ядро пропускает: схемы не запрещают лишних полей. Сообщение фичи с незнакомым `feature` или `kind` не проходит проверку схемы и молча пропускается, сессия остаётся.
- **Свои версии у отдельных частей.** `MEDIA_OPEN` и `STREAM_OPEN` несут `version` = `1`: телефон отвечает на другую версию `MEDIA_STOP`, а поток звука с другой версией не принимается. У пакетов NXRD (экран), `NXSP` (общий курсор) и `NXFD` (звук поиска) байт версии тоже `1`; пакет с другой версией отбрасывается без ответа.
- **Что видит человек.** Если версии кадра или протокола не совпали, устройства просто не соединяются: приложение не говорит, что дело в версии.

Правила для изменений:

1. **Новая функция — новая возможность.** Новое имя в списке возможностей и, если нужно, новые типы кадров в её пространстве `type`. Кадр уходит только устройству, которое объявило эту возможность. Версия кадра не меняется.
2. **Новое поле в JSON — необязательное.** Получатель живёт без него, отправитель не рассчитывает, что старое устройство его поймёт.
3. **Новый бит возможности не входит в подписанные биты `HELLO`.**
4. **Версию кадра или протокола поднимать, только если меняется то, что нельзя объявить возможностью:** заголовок кадра, рукопожатие, подпись или TLS. Тогда новое ядро какое-то время понимает и прежнюю версию, а приложение при несовпадении показывает, какое устройство обновить, например «Обновите Nexus на Mac», а не молча не соединяется.
5. **Изменение раскладки бинарного пакета** (NXRD, курсор, поиск, заголовки кусков медиа и чанков файла) — новая версия этого пакета, и получатель какое-то время принимает обе.

## English

This is the protocol for files, the clipboard, and phone media. The macOS, Windows, and iOS windows speak it through the Rust core. The shared pointer and remote desktop do not travel over NXS1.

### Frame

All numbers are big-endian. The header is 12 bytes.

| Field | Size |
| --- | --- |
| magic | 4, ASCII `NXS1` |
| version | u8, currently `1` |
| type | u16 |
| flags | u8 |
| length | u32 |
| payload | `length` bytes |

The high byte of `type` is the feature space: `0x00` session, `0x01` file transfer, `0x02` clipboard, `0x03` camera and microphone, `0x04` feature messages, `0x05` a computer's sound on a phone. A control payload is UTF-8 JSON in camelCase, at most 64 KiB. The data of a file chunk and of a media piece is at most 64 KiB. A file chunk has a 32-byte header, a media piece a 14-byte one.

### Signature

The signature is computed over canonical bytes, not over the JSON. The algorithm is ECDSA P-256 + SHA-256, a raw `R||S` signature (64 bytes). The public key is the uncompressed point `0x04 || X || Y` (65 bytes). The private key never goes on the wire.

`HELLO`: tag `NXS-HELLO`, deviceId 16, name length u16, UTF-8 name (1..=64), platform u8, protocol version u8, capability bits u64, public key 65, nonce 16, certificate fingerprint 32.

`PAIR_REQUEST`: tag `NXS-PAIR-REQ`, deviceId 16, nonce 16.

`PAIR_RESPONSE`: tag `NXS-PAIR-RES`, the responder's deviceId 16, accepted u8, echoed nonce 16.

A repeated nonce is rejected.

The signed HELLO bits hold only the capabilities every released core knows: `file-transfer` through `find-device` (bits 0–21). `photos`, `contacts`, `calendar`, and `media-control` are in the list but not in the signature. An old core drops unknown names before it checks the signature, and with new bits in the signature it would not match. The list still travels inside mutual TLS with a pinned certificate fingerprint.

### Session

1. TCP and mutual TLS 1.3. The certificate is self-signed, with the same key as the identity. The check does not use system trust: the certificate fingerprint must match the signed `HELLO`.
2. The client writes `HELLO`, the server reads it and writes its own `HELLO`, the client reads it.
3. The same, in turn, for `CAPABILITIES`.
4. The client writes `PAIR_REQUEST`, the server answers `PAIR_RESPONSE`. `PAIR_REQUEST` has a `commitment` field: the SHA-256 of the tag `NXS-PAIR-COMMIT` and the client's random number (16 bytes), base64. If the server has to ask the person, it first writes `PAIR_CODE` with its own number, the client answers `PAIR_CODE` with its number, and the server checks it against `commitment`. The pairing code is the first 4 bytes of the SHA-256 of the tag `NXS-PAIR-CODE`, the client's public key, the server's public key, the client's number, and the server's number, as a big-endian u32 modulo 1,000,000, written `123 456`. Both screens show this code while the person decides. The server gives out its number only after the `commitment`, and the client its own only after the server's number, so neither side can steer the code. A client without `commitment` (an old core) cannot become a new trusted device; a trusted one connects as before. A client to which the server is new asks its own person too after `PAIR_CODE` (the same `PairingRequested` event with the same code) and answers `PRESENCE_KEY` only once it is allowed. The server waits for that answer as long as it waits for its person (120 s plus 10 s) and keeps the trust only after it: a client that refused closes the connection. If the server answers "accepted" without `PAIR_CODE` (it already trusts the client, and the client does not trust it), the client does not trust the server: it answers with a random presence key, then `TRUST_REVOKE`, and the next attempt asks both people again with a code. The client does not ask a device it blocked to pair. A node with `auto_accept_pairing` (the CLI, tests) trusts without asking, as before.

   A connection opened to a known device (`nexus_connect_device`, a file, the clipboard after a reconnect, a feature message, device info) goes on only if the `HELLO` carries that device's `deviceId` and the key fingerprint from its trust record; a blocked device does not qualify either. Otherwise the client closes the connection with the error `Another device answered at this address.` before `PAIR_REQUEST` and before any data, the trust record does not change, and the device's next address is tried. An id with no record is the rotating id of a device not confirmed yet: then the pairing decides.
5. An accepted `PAIR_RESPONSE` carries a `presence` field: the server's presence key, 32 bytes base64. The client answers `PRESENCE_KEY` with its own. The presence key is the HMAC-SHA256 of the device's private key over the tag `NXS-PRESENCE-KEY`; it goes only to a trusted device and is kept in `trust.json` (`presenceKey`), next to the device's public key (`publicKey`). An old server writes no such field, and then the client stays silent too.
6. Files go only after an accepted pairing and only if `file-transfer` is in the intersection. The clipboard goes over the same connection if `clipboard` is in the intersection.
7. The camera and microphone go over a second TLS connection with the same handshake and the same trust. That connection does not take the file channel. Right after the handshake the Mac, Windows, or Linux writes `MEDIA_OPEN`. The iPhone or the Android phone moves that socket into the media loop. An old client does not write `MEDIA_OPEN`, so the ordinary session does not change.

Timeouts: handshake 10 s, waiting for the pairing decision 120 s, transfer idle 30 s. The TLS handshake of an incoming connection runs apart from accepting and is limited to 10 s too: a connection that stays silent or sends something other than TLS is closed and does not hold up the others, and the listening port stays the same. At most 32 such handshakes run at once; a connection beyond them is closed at once. The client waits for `PAIR_RESPONSE` as long as the server waits for the person (120 s plus 10 s), not the 10 s handshake time. When several connections from one device arrive while a pairing question is open (a retry, the camera, a file), they wait for the same answer: the question is shown once, and the person's decision goes to all of them. Only the first of them computes a code. A connection with the same `deviceId` but another key does not join that question and is refused. If the person refused the pairing, the same key is refused for a minute without a new question: the other device reconnects at once (a retry, the camera, device info), and the window does not come back.

An open connection watches for silence with TCP keepalive: after 15 s without data the system asks the other side every 5 s and closes the connection after three unanswered questions, about 30 s in all. On Linux and Android the same limit holds for bytes the other side does not acknowledge (`TCP_USER_TIMEOUT`). A write that cannot hand its bytes to the system for 30 s closes the connection with `connection closed: the other device stopped reading`. A laptop that went to sleep, a phone that left the Wi-Fi, or a device that lost power thus leaves the sessions and the list within half a minute, not after minutes or hours, and commands do not pile up behind a dead socket. There is no application ping: the system answers keepalive, so a phone app in the background keeps its connection.

`TRUST_REVOKE` from a trusted device, with the key in its record, means it forgot this side. This side removes its record as when the person removes it: the session closes, this device moves to a new presence key, and a `TrustChanged` event with the state `removed` goes out. From an untrusted or blocked device, or from another key under the same `deviceId`, the frame changes nothing.

### Announcements

No announcement carries the device identifier, the fingerprint, or the public key. In place of the identifier goes a rotating one, 16 bytes written as a UUID: 8 random bytes and the first 8 bytes of the HMAC-SHA256 of the presence key over the tag `NXS-PRESENCE` and those 8 bytes. The core draws a new one every 15 minutes and when its addresses change. It is the `id` record and the instance name of mDNS `_nexus._tcp` (there is no `fp` field any more), it is in the presence probe, in the screen probe (`14`) and its answer (`15`), in the Bluetooth advertisement and characteristic, in the `id` of the `_nexusrd._udp` and `_nexusptr._udp` records, and in the `NXSK` announcement. A receiver checks it against the presence keys of trusted devices (`nexus_resolve_presence`) and gets the real `deviceId`; the core also recognizes its own old identifier. A blocked device is recognized too (its record keeps the key), and so is a removed one until the process restarts: it stays one row under its `deviceId` instead of a new row for each rotating identifier. Removing or blocking closes the open session with that device. After a removal or a block the core moves to a new presence key: the HMAC-SHA256 of the private key over the tag `NXS-PRESENCE-KEY` and a generation number (u32 big-endian; generation 0 has no number), kept in `trust.json` (`presenceGeneration`). The new identifier is announced at once, and trusted devices with an open session get the new key as a `PRESENCE_KEY` frame in that session; the others get it at their next connection. The Bluetooth advertisement picks up the new identifier within half a minute. Anyone else's identifier stays as it is: an unknown device is listed under it until the next change, and is recognized right after pairing. Over Bluetooth and over the network an unknown device can come under different identifiers: a Bluetooth report may still carry an earlier one, sometimes with the port of an earlier run. The core folds the entries of unknown devices with the same name and system into one row under the network identifier when they share an address or one of them names none (a short Bluetooth advertisement carries none). The port is not compared. Right after pairing the other side's presence key has not come yet, so its announcement is not recognized for a moment: an unknown entry with the same name and system and an address shared with a trusted device becomes part of that device's row. Which identifier the core keeps can change from one second to the next (for example, while a session under the real `deviceId` opens and closes), so the Linux app, which holds a device that left the list for 12 seconds, does not hold it when the same name, system, and address are already seen under another identifier.

The presence probe is UDP to port 47622, an `NXOV` packet: a query (kind `1`) carries the asking device's announcement, an answer (kind `2`) the answering one's: the rotating identifier, the port, the name, the system, the capabilities, and the addresses. An answer goes only to a private address, a Tailscale or other mesh address, link-local, or loopback, at most 4 times a second to one address and 64 times a second in all. The short 6-byte query without an announcement gets no answer: the answer is many times its size. A query or an answer from any other address is not remembered at all. A device already in the list gets the sender's address only when the packet itself lists it: a copy of someone's packet sent from another address does not add that address to a trusted device. One device keeps at most 8 addresses. The core asks for the Tailscale peers (`tailscale status --json`) every 45 s and when its own addresses change, not every second. Devices seen over the network and Bluetooth are remembered for 2 minutes, at most 512 of them.

Trust is the `deviceId` plus the SHA-256 of the public key. A new name does not carry trust over. Another key is another device, even with the same id. The states are trusted and blocked. A session record lives for a day.

### File transfer

`FILE_TRANSFER_REQUEST`, then N `FILE_METADATA` messages (at most 100,000 files and folders, the whole transfer at most 100 GiB), then `ACCEPT` or `REJECT`, then the chunks, then the sender's `COMPLETE`. The receiver checks the SHA-256 and answers `COMPLETE` or `ERROR`.

The receiver checks each `FILE_METADATA` before it keeps it in memory: `fileIndex` counts up from zero, the name is not empty and at most 1024 bytes, the type at most 128 bytes, the hash at most 64 characters, a folder has size 0, and the sizes add up to `totalBytes` from the request. Otherwise the connection closes.

Files dragged over the screen edge with the shared pointer use the same transfer. `FILE_TRANSFER_REQUEST` then has an optional `dragId` field (a UUID), and all the dragged items travel as one transfer. An old receiver does not know the field and puts the files in the usual folder. A new one accepts such a transfer without asking, only from a trusted device, puts it in `pointer-drop/<dragId>/` in the data folder rather than in the save folder, and after `COMPLETE` sends a `DragFilesReady` event with the paths of the dragged items. A stranger gets `REJECT`. `pointer-drop` folders older than an hour are removed at launch.

Chunk: transferId 16, fileIndex u32, offset u64, dataLen u32, data. It is written to `.{transferId}.{index}.nexuspart`. Once the hash matches, the file is written to disk (`fsync`) and only then gets its name. The name is cleaned of `..`, separators, NUL, control characters, and reserved Windows names. A collision gives `name (2).ext`; a file already under that name is never replaced: the name is claimed with a hard link, which does not go over an existing file, and on a file system without hard links (FAT, some phone storage) with a check and a rename. If all 10,000 variants of the name are taken, the transfer ends with `every name for this file is taken`. A cancel or a dropped connection removes the partial file. Partial files older than an hour, left by a crash or a forced quit, are removed at launch and when the save folder changes (up to 4 folder levels, at most 20,000 entries).

The sender reads and hashes the files on a thread of its own, and reading, writing, and renaming go through `block_in_place`: a large file or a slow disk does not hold the worker threads that run the other sessions, the camera, and accepting connections. A progress event goes to the app with the first chunk, then at most every 100 ms, and with the last chunk; it used to go out for every 64 KiB.

At most one file and one photo travel on a session connection at a time. The session gives them turns in 1 MiB batches. Clipboard text and ping pass between the batches. A clipboard or ping frame in the middle of a file does not cancel the transfer. A second file or a second photo waits until the slot is free. The side that opened the connection itself sends a file over a separate TLS connection.

### Clipboard

`CLIPBOARD_TEXT` is JSON `{ "text" }`. The text is not empty. If it does not fit in a 64 KiB control frame, parts with `offset` and `total` fields in bytes follow. The parts go in batches of about 1 MiB, and the receiver shows the text after the last part. The whole text is at most 200 MiB. Both ends must announce `clipboard`.

`CLIPBOARD_IMAGE` is not JSON. A 32-byte header: id 16, offset u64, total u64, then the PNG bytes. A piece is at most 64 KiB, the whole picture at most 200 MiB. The picture is put together by id and appears at the receiver after the last piece. One device sends one picture at a time: the first piece of a new picture drops the unfinished one, and pieces of another id are skipped. The receiver puts the picture in `clipboard-in/` in the data folder, not in the download folder, with an extension from its content (`png`, `jpg`, `gif`, `tiff`, `heic`), and hands the path to the app; files there older than an hour are removed at launch. Copied files do not count as a picture: the icon or picture the system puts next to a file is not sent. Only a single copied image file is read from the file itself and goes as a picture; other files do not go through the clipboard.

### Device info

`DEVICE_STATUS_REQUEST` is empty JSON. Only a trusted device that announced `device-context` itself gets it accepted. Otherwise the frame is ignored.

`DEVICE_STATUS` is JSON `{ "model", "system", "batteryPercent", "batteryState" }`. `batteryPercent` is 0 to 100 or absent. `batteryState`: `charging`, `full`, `unplugged`, `none`. With `none` there is no percent.

### Camera and microphone

One media session per process. A new `MEDIA_OPEN` replaces the old one and does not send it a false `Stopped`. The Mac, Windows, or Linux is the client: it opens the session and may stop it. The iPhone or the Android phone is the server: it answers `MEDIA_READY` and sends the pieces.

`MEDIA_OPEN` is JSON `{ "version", "video", "audio", "maxWidth", "maxHeight", "maxFps" }`. `version` is currently `1`. A zero width, height, and rate mean there is no video in this opening.

`MEDIA_READY` is JSON `{ "width", "height", "fps", "sampleRate", "channels" }`. A zero size means this side stopped the camera and the microphone is still live. A zero `sampleRate` means the microphone stopped and the camera is still live.

`MEDIA_STOP` is JSON `{ "reason" }`. A dropped socket also ends the session.

`MEDIA_VIDEO` and `MEDIA_AUDIO` are not JSON. A 14-byte header: `timestamp_us` u64, `flags` u16, `index` u16, `count` u16, then the data. Flag `1` in `flags` is a video keyframe. The pieces of one frame carry one timestamp. A new timestamp drops an unfinished frame. A frame has at most 64 pieces, that is 4 MiB: the receiver does not put together a frame of more pieces, and the sender skips such a frame and keeps the session. The frame does not name the codec. The app puts H.264 Annex-B from the phone in video, and PCM 48 kHz, mono, Int16, blocks of about 20 ms in audio.

The queue of camera and sound samples waiting to be sent holds at most 4 MiB. While the connection is stalled, a new sample with no room is dropped before the queue, and the video then skips frames up to the next keyframe and asks the encoder for one (`KeyframeWanted`). The phone used to keep everything it captured in memory until the system closed the app.

### Feature messages

`FEATURE_MESSAGE` (`0x0401`) is JSON `{ "feature", "kind", ... }`, at most 64 KiB. One schema for every OS lives in `nexus-protocol/src/feature.rs`: the core checks a message both before sending and on receipt, and does not send or hand to the app what does not match the schema. The frame goes only to a device that announced this feature: an old core does not know the type and would close the session. It is accepted only from a trusted device and only if this side announced the feature too. Otherwise the frame is skipped silently. An answer to a request carries the same `requestId`. Every feature has `kind: "error"` with `requestId` and `reason` fields: `disabled` (the area is off), `denied` (no system access), or text for a person.

| feature | kind | Fields |
| --- | --- | --- |
| `handoff` | `open` | `url` (`http`, `https`, `mailto`, `tel`, `sms`, up to 8 KiB) or `text` (up to 60,000 bytes) |
| `notifications` | `post` | `id`, `app`, `title`, `body`, `time` (unix), `reply` (optional, true: the notification takes a typed answer) |
| `notifications` | `dismiss` | `id` |
| `notifications` | `reply` | `id`, `text` (1–4096 bytes); a computer's answer to a phone's notification |
| `calls` | `dial` | `number` (digits and `+-().*#,;`, spaces), `name?` |
| `messages` | `compose` | `recipients` (up to 20), `body` (up to 4096) |
| `device-control` | `command` | `action`: `lock`, `sleep`, `display-sleep`, `volume-up`, `volume-down`, `mute`, `set-volume` with `value` from 0 to 1 |
| `device-control` | `state-request`, `state` | `state`: `volume?`, `muted?`, `actions` — what the controlled computer can do |
| `media-control` | `command` | `action`: `play-pause`, `next`, `previous` |
| `presence` | `state` | `state`: `active`, `idle`, `locked`, `background`; `since` |
| `photos` | `list` → `items` | `requestId`, `offset`, `limit` up to 200 → `total`, `offset`, `items` (`id`, `created`, `kind`: `photo`/`video`/`live`, `w`, `h`, `duration?`) |
| `photos` | `thumbs` → `thumb` | `ids` (up to 60) → one `thumb` per photo: `id`, `jpeg` — base64, a JPEG of at most 40,000 bytes |
| `photos` | `fetch` | `ids` (up to 60). The originals go as an ordinary file transfer |
| `contacts` | `list` → `items` | `requestId`, `offset`, `limit` up to 200, `query?` → `total`, `offset`, `items` (`id`, `name`, `org?`, `phones`, `emails` — `{ label, value }`) |
| `calendar` | `list` → `items` | `from`, `to` (unix, at most 62 days) → `items` (`id`, `title`, `start`, `end`, `allDay`, `location?`, `calendar?`, `color?` as `#RRGGBB`), `total?` |
| `quiet-mode` | `state`, `state-request` | `state`: `on` (whether Do Not Disturb is on), `since` (unix, when it was last changed on this device). `state-request` asks for a `state` |

A long answer is split into several frames with the same `requestId`: a page of photos and contacts has `offset` and `total`, the calendar has `total`.

The app decides who plays which role. The Mac and Windows are controlled computers and view the phone's photos, contacts, and calendar. The iPhone is the remote and the source: it rejects a `device-control` command sent to it with an error. The Mac answers a request for its own photos, contacts, and calendar with an error. Linux is a controlled computer too and views the phone's data; it answers a request for its own photos, contacts, calendar, and a request to call with an error. `quiet-mode` is announced by Linux and Android: a side takes the other's `state` if it differs from its own mode and its `since` is not earlier than its own.

### A computer's sound on a phone

A third TLS connection with the same handshake. The computer is the client: right after the handshake it writes `STREAM_OPEN` (`0x0501`) JSON `{ "version": 1, "sampleRate", "channels" }`, then `STREAM_AUDIO` (`0x0502`) — the same 14-byte header as `MEDIA_AUDIO`, with PCM Int16 little-endian, channels interleaved. `STREAM_STOP` (`0x0503`) is JSON `{ "reason" }` from either side. The receiving side takes the stream only from a trusted device, only if both announced `media-streaming`, and only at 44,100 or 48,000 Hz and 1–2 channels. The roles are not tied to the OS: whoever opened the connection sends the sound. That is how the Mac plays its sound on the iPhone, and how the iPhone broadcast extension (NexusBroadcast) sends the iPhone screen's sound to the Mac. One stream per process, in one direction. It does not get in the way of the camera and microphone. The sound queue waiting to be sent holds at most 4 MiB, as the camera's does: sound with no room is dropped.

After the handshake the server waits about 80 ms for the first message: `MEDIA_OPEN` or `STREAM_OPEN` moves the socket into the media loop or the sound stream, any other message or silence makes it a file session. Over a phone's Wi-Fi the first message often arrives later. A file session that gets `MEDIA_OPEN` or `STREAM_OPEN` closes its command queue (new commands go over another connection) and hands the socket to the same media loop or stream. Before, such a late message dropped the connection as an unexpected message, and the iPhone's sound did not start on the computer. Such a session also puts back the capabilities the device announced before this connection, as an early `STREAM_OPEN` does: the broadcast extension announces less than the app. A silent connection does not take the command channel from a live session of the same device, only from a closed one: otherwise notifications and other feature messages would go into the sound connection and never arrive.

### Types

| Type | Value |
| --- | --- |
| HELLO | `0x0001` |
| DEVICE_INFO | `0x0002` |
| CAPABILITIES | `0x0003` |
| PAIR_REQUEST | `0x0004` |
| PAIR_RESPONSE | `0x0005` |
| PING | `0x0006` |
| PONG | `0x0007` |
| ERROR | `0x0008` |
| TRUST_REVOKE | `0x0009` |
| DEVICE_STATUS_REQUEST | `0x000A` |
| DEVICE_STATUS | `0x000B` |
| FIND | `0x000C` |
| PAIR_CODE | `0x000D` |
| PRESENCE_KEY | `0x000E` |
| FILE_TRANSFER_REQUEST | `0x0101` |
| FILE_TRANSFER_ACCEPT | `0x0102` |
| FILE_TRANSFER_REJECT | `0x0103` |
| FILE_METADATA | `0x0104` |
| FILE_CHUNK | `0x0105` |
| FILE_TRANSFER_COMPLETE | `0x0106` |
| FILE_TRANSFER_CANCEL | `0x0107` |
| CLIPBOARD_TEXT | `0x0201` |
| CLIPBOARD_IMAGE | `0x0202` |
| MEDIA_OPEN | `0x0301` |
| MEDIA_READY | `0x0302` |
| MEDIA_VIDEO | `0x0303` |
| MEDIA_AUDIO | `0x0304` |
| MEDIA_STOP | `0x0305` |
| FEATURE_MESSAGE | `0x0401` |
| STREAM_OPEN | `0x0501` |
| STREAM_AUDIO | `0x0502` |
| STREAM_STOP | `0x0503` |

### Screen

This is not an NXS1 frame. UDP, port 47623, the mDNS announcement `_nexusrd._udp`. If file transfer has already found a trusted computer, the desktop opens at its address and this port, including a mesh address such as Tailscale. mDNS does not cross a mesh network, so every 5 seconds the viewer sends kind `14` (Probe) to every IPv4 address file transfer knows for each trusted computer that is online, port 47623. The payload is the Hello one: the viewer's rotating identifier as 36 characters and 65 zero bytes in place of the public key. A computer that shares its screen or offers itself as a display recognizes a trusted device in the identifier through its core, takes its stored key (`nexus_agree_device`), and answers with kind `15` (Present): its own rotating identifier as 36 characters and its mode (`display` or empty, as in the TXT `mode`). The viewer recognizes the answering computer through its core too. An older probe with a real id and key is still accepted. A probe does not change the session key. An answer counts only from the address the probe went to and only with the id of the computer asked there; with no new answer for 15 seconds the computer leaves the list. Both kinds are open, as Hello is. An old host does not know them and drops them silently; then the computer is seen through mDNS only. The 28-byte NXRD header stays in the clear, the payload is sealed with AES-256-GCM. The key is the SHA-256 of the two devices' ECDH and the string `nexus-udp-v1`. Hello carries the id and the public key, Accept answers with its own key. A foreign key whose fingerprint is not in the trusted list is not accepted. A datagram is at most 1200 bytes so the frame fits a 1280-byte path. A group of fragments has two parity packets: a plain XOR and a second one over GF(256), so one or two lost fragments are rebuilt. Kind `11` is the second parity. A video frame is always HEVC; flag `1` on it marks a keyframe. Flag `2` once marked a JPEG still picture; nothing sends or reads it now, and the bit is left free.

The virtual display uses the same NXRD. A Hello with flag `8` asks the host for a new display; the `width` and `height` fields of that Hello are the viewer's screen in pixels (at most 3840×2160, even numbers). A host that offers a display announces `_nexusrd._udp` with the TXT record `mode=display`, refuses a Hello without the flag, and sends Accept only once the display is created and capture runs. The remote-desktop page does not show computers with `mode=display`, the virtual-display page shows only them. A viewer that closes the window sends an open Reject: the host stops sending frames to that address, and a virtual display removes it. The Linux viewer does the same. A Linux host creates the display through Mutter (`RecordVirtual`) only in a Wayland session.

On Windows the `_nexusrd._udp` browse is opened once and stays open while Nexus runs: it is not cancelled and not restarted on a timer. A computer the browse has not mentioned for a while is checked with one query by its name every few seconds (a second query for the same name does not go out until the first one answered), and if it stays silent for about 20 seconds the list removes it itself. A name the browse mentioned that is not in the list is checked every 30 seconds for ten minutes. The browse records and the query result are released right after they are read.

### Shared pointer

This is not an NXS1 frame and not TLS. UDP, port 47621, the mDNS announcement `_nexusptr._udp`. The key announcement starts with `NXSK`: version, width, height, id, and the public key. The id is the rotating identifier, and the key is 65 zero bytes: the receiver recognizes the device through its core and takes the key stored at the last connection (`nexus_agree_device`). An older announcement with a real key is still accepted. After that the pointer packet is sealed: `NXSE`, a 12-byte nonce, a 40-byte ciphertext, a 16-byte tag. An open `NXSP` packet is not accepted. Inside, after decryption, are the same 40 bytes.

| Field | Offset |
| --- | --- |
| magic `NXSP` | 0, 4 bytes |
| version `1` | 4 |
| kind | 5 |
| button | 6 |
| down, `1` if the button is pressed | 7 |
| device id | 8, 16 bytes |
| x, y, width, height | 24, four u16 |
| scroll | 32, i16 |

Bytes 34–39 are zero. `kind`: `1` hello, `2` enter, `3` move, `4` button, `5` scroll, `6` leave, `7` key. For a key, `x` is the Mac key code, `button` the modifiers, `down` the press. Shift+Alt and Command+Space go as the language code `0x3F`. A short packet and a foreign tag are dropped. The id inside is accepted only if the packet was opened by that same device's key. An open `NXSK` announcement becomes a greeting only when its rotating identifier is recognized as a trusted device with a stored key, or when its public key matches the trusted record for that id. Where to land on the other screen and how to put these bytes together is computed by `nexus_pointer_step`, `nexus_pointer_encode`, and `nexus_pointer_decode`. Input and the pointer stay on the platform.

On `enter`, `down` = 1 and `button` = 0 mean the left button is held: the pointer carries a drag. The receiving side presses nothing until the files have arrived by a transfer with `dragId`. Then it starts a system drag under the pointer itself, and the sender's `button` up releases it over the app under the pointer. `leave` before the release cancels the drag without a drop. If the button was released before the files arrived, they go to the save folder.

### Find sound

The command goes two ways at once. Over Bluetooth it is written to the characteristic `E7584E58-5553-426C-4500-4E6578757303` of the service `…7301`. Over the local network the same packet goes as the NXS1 frame `FIND` (`0x000C`) without JSON, 155 bytes as they are, and only to a device that announced the `find-device` capability: an old app does not know this frame. If there is no session, the sender connects over the LAN first. Whichever way arrives first works. `nexus_find_open` rejects a second copy of the same packet as a repeat for a minute, so the sound does not start again. The packet is 155 bytes. The ECDSA P-256 signature covers the first 91 bytes. The receiving side checks the signature, the expiry, and that the key fingerprint belongs to an already trusted device. A blocked or unknown device does not start the sound. To build and check the packet: `nexus_find_seal` and `nexus_find_open`.

| Field | Offset |
| --- | --- |
| magic `NXFD` | 0, 4 bytes |
| version `1` | 4 |
| command, `1` play, `2` stop | 5 |
| expiry, unix u32 | 6 |
| sender device id | 10, 16 bytes |
| public key | 26, 65 bytes |
| signature | 91, 64 bytes |

The sender sets the expiry 30 seconds ahead. The packet is accepted if the expiry is no more than 20 seconds in the past and no more than 90 seconds in the future.

### Version compatibility

Devices are not updated at the same time: one person may have one version of Nexus on a Mac and another on a phone. Below is how the core behaves now and how to change the protocol so that old and new apps keep working together.

How it is now:

- **Frame version.** Every frame header has `version` = `1`. The core does not parse a frame with another version (`BadVersion`) and closes the connection.
- **Protocol version in `HELLO`.** It is `1` too and is part of the signature. If the version differs, the core rejects the handshake.
- **Unknown frame type.** The core returns `UnknownType` and closes the session. That is why a new frame type goes only to a device that announced the matching capability.
- **Capabilities (`CAPABILITIES`) are the main way to add something new.** A feature works only if both devices announced it. An old app drops unknown capability names and simply does not see the new feature, and the connection stays up.
- **The `HELLO` signature** covers only capability bits 0–21 (see Signature). New capabilities go in the list but not in the signed bits, or a new device's signature would not match on an old one.
- **Unknown JSON fields** are skipped by the core: the schemas do not forbid extra fields. A feature message with an unknown `feature` or `kind` fails the schema check and is skipped silently; the session stays.
- **Separate versions for separate parts.** `MEDIA_OPEN` and `STREAM_OPEN` carry `version` = `1`: the phone answers another version with `MEDIA_STOP`, and a sound stream with another version is not accepted. The NXRD (screen), `NXSP` (shared pointer), and `NXFD` (find sound) packets have a version byte of `1` too; a packet with another version is dropped without an answer.
- **What a person sees.** If the frame or protocol versions do not match, the devices simply do not connect: the app does not say that the version is the reason.

Rules for changes:

1. **A new feature is a new capability.** A new name in the capability list and, if needed, new frame types in its `type` space. The frame goes only to a device that announced the capability. The frame version does not change.
2. **A new JSON field is optional.** The receiver works without it, and the sender does not count on an old device understanding it.
3. **A new capability bit is not part of the signed `HELLO` bits.**
4. **Raise the frame or protocol version only when something changes that cannot be announced as a capability:** the frame header, the handshake, the signature, or TLS. Then the new core understands the previous version for a while too, and on a mismatch the app shows which device to update, for example "Update Nexus on the Mac", instead of silently not connecting.
5. **A change to the layout of a binary packet** (NXRD, the pointer, find, the media-piece and file-chunk headers) is a new version of that packet, and the receiver accepts both for a while.
