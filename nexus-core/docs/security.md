# Модель угроз / Threat model

[Русский](#русский) · [English](#english)

## Русский

Этот документ честно описывает, от чего Nexus защищает, а от чего нет. Сообщить об уязвимости: [SECURITY.md](../../SECURITY.md). Подробности протокола: [protocol.md](protocol.md).

### Что мы защищаем

Nexus соединяет устройства одного человека. Через него проходят файлы, буфер обмена, экран и ввод компьютера, камера и микрофон телефона, уведомления, ссылки, фото, контакты и календарь. Главное, что нужно защитить:

- **содержимое** — файлы, текст буфера, картинку экрана, звук, личные данные телефона;
- **управление** — чтобы чужой не мог двигать мышью, нажимать клавиши, блокировать компьютер или запускать звук поиска;
- **доверие** — чтобы чужое устройство не стало «своим» без ведома человека.

### Как устроено доверие

- У каждого устройства своя пара ключей ECDSA P-256 и случайный идентификатор. Идентификатор не выводится из IP, MAC-адреса или имени компьютера.
- Доверенное устройство — это идентификатор плюс отпечаток (SHA-256) открытого ключа. Смена имени доверие не переносит, другой ключ — другое устройство. Доверие не истекает: устройство остаётся подтверждённым, пока его не уберут или не заблокируют. Старые версии считали подтверждение действительным только сутки; оставшийся от них срок в `trust.json` больше не учитывается.
- Новое сопряжение подтверждают люди на обоих устройствах, на принимающем и на просящем: Face ID, Touch ID или пароль на Mac и iPhone, Windows Hello на Windows, отпечаток, лицо или код экрана на Android, пароль пользователя через polkit на Linux. Окно подтверждения на каждом устройстве показывает имя, платформу и отпечаток ключа другого устройства и один и тот же шестизначный код сопряжения. Код считается из обоих открытых ключей и двух случайных чисел: просящее устройство сначала присылает хеш своего числа, получает число второй стороны и только потом раскрывает своё. Поэтому посредник в сети не может подобрать ключ под нужный код: совпадение у него выходит с вероятностью один на миллион. Коды совпали — на другом конце то самое устройство. Поэтому просящее устройство тоже спрашивает своего человека: ответ «разрешено» с другой стороны может дать кто угодно, кто ответил по адресу, и без своего подтверждения новое устройство доверенным не становится.
- Соединение к уже известному устройству (файл, буфер, сообщение фичи, сведения об устройстве) идёт дальше, только если ответило именно оно: со своим идентификатором и тем ключом, с которым его подтвердили. Иначе по этому адресу ничего не уходит, запись доверия не меняется, и пробуется следующий адрес устройства. Поэтому посторонний, который повторил в сети сменяемый идентификатор доверенного устройства со своим адресом, получает только отказ.
- Все соединения NXS1 (файлы, буфер, сообщения фич, камера, микрофон, звук) идут по взаимному TLS 1.3. Сертификат самоподписанный и закреплён: его отпечаток должен совпасть с подписанным `HELLO`. Системные центры сертификации не участвуют.
- Экран (NXRD) и общий курсор идут по UDP, но закрыты AES-256-GCM. Ключ даёт ядро (`nexus_udp_key`) только для устройства, которое оно сейчас считает доверенным, и у каждой сессии он свой: HKDF от ECDH двух устройств и случайных nonce этой сессии. Экран пускает смотрящего только после того, как тот ответил на вызов хоста пакетом, закрытым новым ключом, поэтому записанный `Hello`, отправленный ещё раз, не меняет ни ключ, ни адрес картинки; молчащий 10 секунд смотрящий отпускается. В пакетах курсора есть счётчик, который только растёт, и записанный пакет второй раз не применяется; ключ курсора меняется при каждом запуске получателя. Заблокированное и удалённое устройство ключа не получает, а смотрящий, который держит экран, теряет его сразу. В `Hello`, пробе и `NXSK` только сменяемый идентификатор, без постоянного id и открытого ключа.
- Команда «найти устройство» подписана ключом отправителя, живёт около 30 секунд и не повторяется. Звук включает только доверенное устройство.

### Что может доверенное устройство

Доверие в Nexus широкое: подтверждая устройство, человек пускает его почти во всё, что включено. Доверенное устройство может:

- присылать файлы без вопроса: файлы от доверенного устройства принимаются сразу, файлы от чужого — только после ответа человека. Файлы — единственное, что может прислать чужое устройство: буфер обмена (текст и фото), сообщения фич, сведения об устройстве, камеру и микрофон телефона и команду поиска ядро принимает только от доверенного. Телефоны тоже предлагают файлы неподтверждённому устройству только после предупреждения. Такие файлы идут по гостевому соединению без сопряжения: никто не становится доверенным, принимающая сторона спрашивает о каждой передаче, а кроме файлов по этому соединению ничего не принимается;
- получать и менять буфер обмена, пока синхронизация буфера включена;
- смотреть экран и управлять мышью и клавиатурой, пока на компьютере включён показ экрана; отдельного вопроса при подключении нет;
- перетаскивать файлы общим курсором и вести курсор и клавиатуру, пока общий курсор включён;
- блокировать компьютер, усыплять его, менять громкость и управлять медиа, если включено «Разрешить доверенным телефонам управлять»;
- смотреть фото, контакты и календарь телефона, если на телефоне включены соответствующие переключатели;
- присылать уведомления, ссылки (они открываются в браузере, если включено «Открывать ссылки с доверенных устройств»), просьбы позвонить и написать сообщение — их всё равно подтверждает касание на телефоне;
- включать звук поиска;
- получать сведения об устройстве: модель, систему, заряд батареи.

Поэтому доверять стоит только своим устройствам, а лишние удалять.

На Mac у каждого подтверждённого устройства на его странице есть «Разрешения»: общий буфер, у телефона — пульт, у телефона на Android — уведомления, у компьютера — общий курсор и открытие ссылок. Выключенное право Mac проверяет у себя: такому устройству он не шлёт буфер и отбрасывает его буфер, команды пульта и уведомления. Выключенный курсор убирает компьютер из общего курсора в обе стороны, а его ссылки ложатся в буфер, а не открываются. Права на файлы и экран этим не меняются; чтобы отрезать устройство целиком, его удаляют или блокируют.

На Windows то же самое: «Разрешения» на странице устройства в разделе «Устройства» — общий буфер у любого устройства, у телефона пульт и уведомления на этом ПК (у iPhone они приходят по Bluetooth, ANCS, и ПК просто не показывает их), у компьютера общий курсор и открытие ссылок. Выключенное право ПК проверяет у себя: такому устройству он не шлёт буфер и отбрасывает его буфер, команды пульта отклоняет с ошибкой «Этот ПК не принимает команды пульта с этого телефона. Включите это в Nexus › Устройства.», его уведомления не показывает, его ссылки кладёт в буфер, а не открывает, и убирает его из общего курсора в обе стороны (курсор, если был там, возвращается домой). Хранятся только выключенные права (`%LOCALAPPDATA%\Nexus\device-permissions.json`); «Убрать» и «Заблокировать» сбрасывают права устройства.

### Посторонний в той же сети

Кто угодно в той же Wi-Fi или в той же сети Tailscale:

- **видит объявления Nexus**: mDNS `_nexus._tcp`, `_nexusrd._udp`, `_nexusptr._udp`, UDP-пробы присутствия и объявление `NXSK` общего курсора. В них имя устройства (в нём часто есть имя владельца), платформа, список возможностей и адреса устройства, включая адреса Tailscale. Идентификатора устройства, отпечатка и открытого ключа в них нет: вместо идентификатора идёт сменяемый, который меняется каждые 15 минут и при смене адресов. Узнать в нём своё устройство может только доверенное: у него есть ключ присутствия, полученный после сопряжения. Имя устройства остаётся видно, оно нужно для первого сопряжения, поэтому по редкому имени и адресам устройство всё ещё можно узнать. Если это важно, дайте устройству общее имя, например «Ноутбук». Когда устройство удаляют из доверенных или блокируют, у этого устройства меняется ключ присутствия и сразу меняется идентификатор: удалённое устройство больше не узнаёт его объявления, а оставшиеся доверенные получают новый ключ по открытой сессии или при следующем подключении;
- **может спросить порт 47623**, показывает ли компьютер экран (вид `14`, Probe). Ответ (`15`, Present) уходит только доверенному устройству, которое ядро узнало по сменяемому идентификатору; чужому — тишина. Сама проба тоже несёт только сменяемый идентификатор и не несёт ключа, поэтому по пробе, ушедшей на старый адрес, чужой компьютер ничего не узнаёт. Отправителя с подменённым адресом ответ не раскрывает больше, чем объявление `_nexusrd._udp` в той же сети;
- **не видит содержимое**: файлы, буфер, сообщения фич, экран, курсор, камера и звук зашифрованы. Видны только размеры и время пакетов и открытый 28-байтный заголовок NXRD;
- **может попросить сопряжение**: на устройстве появится окно подтверждения. Если человек по ошибке нажмёт «Разрешить», чужое устройство станет доверенным со всеми правами выше. Частые просьбы могут раздражать;
- **может слать любые байты**: пакеты обнаружения, `HELLO` и пакеты NXRD разбираются ещё до проверки доверия. Ошибка в этом разборе — самое вероятное место для уязвимости, поэтому этот код фаззится (см. «Как проверяется разбор чужих байтов»);
- **может спросить пробу присутствия** (UDP 47622). Ответ с именем, возможностями и адресами уходит только на адрес домашней или рабочей сети, Tailscale или другой mesh-сети, не чаще 4 раз в секунду на адрес и 64 раз всего, и только на полный запрос, который сам несёт объявление. Поэтому компьютер с публичным адресом не отдаёт эти сведения в интернет, а подделанный адрес отправителя не превращает пробу в усилитель трафика. Копия чужого объявления со своего адреса не добавляет этот адрес к доверенному устройству; если посторонний подделает и сам пакет, ядро потратит на такой адрес одну попытку соединения, а проверка устройства в `HELLO` закроет её до любых данных;
- **может мешать**: забить сеть, рвать соединения. От отказа в обслуживании в локальной сети Nexus не защищает. Но то, что приходит до доверия, ядро держит в пределах: использованные числа сопряжения хранятся 10 минут и не больше 4096, увиденные устройства — 2 минуты и не больше 512.

### Посторонний рядом по Bluetooth

- Телефон и компьютер объявляют сервис Nexus по Bluetooth LE. В объявлении и в читаемой характеристике лежат сменяемый идентификатор (тот же, что в mDNS), порт, IPv4-адреса и имя устройства. Постоянного идентификатора нет; узнать устройство при следующей встрече посторонний может по имени и адресам, но не по идентификатору. Bluetooth-адрес радио меняют сами системы (iOS, macOS, Android); BlueZ на Linux и Windows могут держать постоянный адрес.
- Команда поиска по Bluetooth проверяется так же, как по сети: подпись, срок, доверенный ключ.
- Уведомления iPhone на Windows и Linux идут по ANCS через обычное системное сопряжение Bluetooth. Их защищает шифрование Bluetooth, а не Nexus.

### Кража или потеря устройства

- **Кто разблокировал украденное доверенное устройство, получает все права этого устройства** (см. «Что может доверенное устройство»). Поэтому после потери удалите или заблокируйте его на всех остальных устройствах: «Удалить» забывает устройство, «Заблокировать» ещё и не пускает его снова. Это нужно сделать на каждом устройстве отдельно. На Windows удалённое или заблокированное устройство к тому же сразу теряет экран, который смотрит, и общий курсор, и больше не получает ключ экрана и курсора. На Mac это будет в следующей пачке: пока там заблокированное устройство при включённом показе экрана ещё может войти к экрану и курсору.
- **Где лежит ключ устройства:**
  - Mac и iPhone — в связке ключей. На iPhone ключ доступен после первой разблокировки с момента включения телефона: иначе система, запустив приложение в фоне на заблокированном телефоне, не дала бы ядру его ключ. Он по-прежнему переходит в зашифрованную резервную копию. При переносе ключа в группу приложения ключ сначала записывается в группу и читается обратно, и только потом старая копия удаляется: раньше старая удалялась первой, и неудачная запись теряла ключ вместе со всеми сопряжениями. Если записанная копия читается не такой, её сразу убирают из группы, чтобы при следующем запуске не взять её вместо исправной. Если записать в группу нельзя (сборка без App Group, например переподписанный `.ipa`), Nexus продолжает работать со старой копией;
  - Windows — в `identity.json`, закрытый DPAPI учётной записи пользователя;
  - Linux — в Secret Service (связка ключей GNOME, KWallet), закрытой паролем входа; в `identity.json` только отметка `privateKeyStore: "secret-service"`. Если Secret Service не запущен (например, без графического сеанса), ключ остаётся в `identity.json` с правами `0600`;
  - Android — в `identity.json`, зашифрованный AES-256-GCM ключом из Android Keystore (StrongBox, если он есть в телефоне, иначе TEE). Ключ Keystore не покидает защищённое железо, поэтому одного файла мало, чтобы получить ключ устройства.

  Ключ Android Keystore не переносится в резервную копию и на новый телефон, поэтому `identity.json` в копию больше не входит; не входит и `trust.json` с ключами присутствия других устройств, и вообще ничего из Nexus: для нового ключа они бесполезны. Ошибка Keystore (например, сразу после загрузки) не считается отсутствием ключа: `identity.json` остаётся на месте, и Nexus пробует снова при следующем запуске, а не создаёт новую личность. FileProvider отдаёт другим приложениям только папки обмена в кэше, а не весь каталог `files/` с `identity.json` и `trust.json`. После восстановления или переноса телефон получает новый ключ, и его нужно заново подтвердить на остальных устройствах. Файл, который нельзя открыть, Nexus откладывает как `identity-unreadable-<время>.json` и создаёт новый ключ. Перед записью ядро один раз открывает только что зашифрованный ключ: если хранилище не вернуло тот же ключ, он остаётся в файле с правами 0600, а не запирается насовсем. Включайте шифрование диска (FileVault, BitLocker, LUKS) и блокировку экрана.
- **Ключ в памяти.** Закрытый ключ в памяти ядра стирается, когда больше не нужен (`zeroize`): байты ключа и ключа TLS не остаются в освобождённой памяти и в дампах процесса. Копию, которую держит сама библиотека TLS или система, ядро стереть не может.
- **Кто может открыть ключ на этом же компьютере.** Ключ зашифрован на всех системах. На Mac связка ключей отдаёт его без вопроса только Nexus, а другой программе — после ответа человека. На iPhone и Android другую программу к ключу не пускает песочница. На Windows (DPAPI) и Linux (Secret Service) ключ закрыт паролем входа и привязан к учётной записи: на другом компьютере или под другой учётной записью файл бесполезен, а программы того же пользователя в открытом сеансе система между собой не различает. Это часть общего правила: от вредоносной программы под той же учётной записью Nexus не защищает (см. ниже).
- Список доверенных устройств, история и кэши (например, контакты телефона на компьютере) лежат в папке данных Nexus без отдельного шифрования. `trust.json` пишется через временный файл и читается только своей учётной записью (права `0600` на Mac, Linux и в песочнице телефона); файл, обрезанный сбоем питания, откладывается как `trust-unreadable-<время>.json`, и Nexus запускается без доверенных устройств — их подтверждают заново.

### Как проверяется разбор чужих байтов

CI (`.github/workflows/ci.yml`) запускается на каждый push, pull request и раз в сутки:

- **Фаззинг ядра** (`fuzz/`, `cargo fuzz`, nightly): кадры и сообщения NXS1 из потока TLS, порезанные где угодно, с проверкой, что разобранное сообщение снова кодируется в то же самое (`frame`); сообщения фич (`feature`); пакет поиска (`find`); проба присутствия UDP 47622 (`probe`); TXT-записи и адреса mDNS `_nexus._tcp` (`mdns_txt`); части кадров камеры и звука (`media`); куски текста и фото буфера от нескольких устройств (`clipboard`). Закрытые функции открыты для фаззера только функцией `fuzz` крейтов `nexus-core` и `nexus-discovery`; в сборку приложений она не входит. На push каждая цель идёт 30 секунд, раз в сутки — 10 минут.
- **Пакеты экрана и курсора в приложениях.** Linux: цели libFuzzer `nexus_fuzz_desktop` (NXRD, UDP 47623) и `nexus_fuzz_pointer` (`NXSK`/`NXSE`, UDP 47621), под ASan и UBSan; без libFuzzer они собираются со случайным драйвером и идут в CTest. Mac (`nexus-rd-tests`, `nexus-pointer-tests`) и Windows (`NoiseTests` в `Nexus.RemoteDesktop.Tests` и `Nexus.SharedPointer.Tests`): десятки тысяч испорченных и случайных пакетов с фиксированным зерном; на Mac ещё и срезы `Data`, начинающиеся не с нуля, и хост экрана, который получает этот шум от постороннего и никого не пускает.
- **Miri** проверяет списки, которые ядро отдаёт через C ABI (`nexus_capabilities`, `nexus_discover` и их `*_free`), и пакет курсора через `nexus_pointer_encode`/`nexus_pointer_decode`: нет обращения после освобождения, двойного освобождения, утечки и чтения за концом.
- **Зависимости.** `cargo deny` (`deny.toml`) проверяет `Cargo.lock` по базе RustSec, лицензии (всё совместимо с GPL-3.0-or-later), источники и дубликаты; уязвимость или unsound в зависимости роняет CI. Dependabot раз в неделю предлагает обновления Rust, GitHub Actions, Gradle и NuGet, а исправления безопасности — сразу.
- **Linux CTest под ASan и UBSan** (`-DNEXUS_SANITIZE=ON`): все тесты фич без Qt.

### Другие пользователи этого Mac

- **Микрофон телефона.** Nexus отдаёт звук драйверу Nexus Microphone через два файла в `/Library/Audio/Plug-Ins/HAL/NexusMicrophone.driver/Contents/Resources`. Установщик делает их файлами того пользователя, который ставил драйвер, с группой `_coreaudiod` и правами `640`: пишет только Nexus этого пользователя, читает только coreaudiod. Другой пользователь Mac не слышит телефон и не подменяет звук. Файлов в `/tmp` больше нет. Драйвер, поставленный до этой версии, держит файлы открытыми для всех (`666`), пока страница «Микрофон телефона» не обновит его.
- **Камера телефона.** Кадры для плагинов камеры и OBS лежат в `/tmp/nexus-camera`. Nexus открывает этот файл, только если это обычный файл этого пользователя, никогда не идёт по ссылке, оставленной там кем-то другим, и делает его доступным только себе (`600`).
- **Ссылка `nexus-send://`.** Её может открыть любой сайт или программа. Окно отправки с путями из ссылки открывается, только если ссылку прислал процесс из бандла Nexus, то есть расширение Finder; остальные ссылки Nexus пропускает.
- **Отправка с Android.** Другое приложение может «поделиться» с Nexus файлом. Nexus берёт только ссылки `content://`, которые выдало это приложение. Путь `file://` Nexus открыл бы со своими правами, и любое приложение могло бы подложить в окно отправки закрытые файлы Nexus, например `identity.json`; такие ссылки пропускаются, и строка состояния об этом говорит.
- **Ссылки с компьютера на телефоне.** iPhone и Android открывают пришедшую с компьютера ссылку, только если это `http`, `https`, `mailto`, `tel` или `sms`, те же, что телефон отправляет сам. Ссылка с другой схемой (схема приложения, `intent:`, `content:`, `file:`) открыла бы другое приложение сразу, поэтому она ложится в буфер как текст.
- **Find device по Bluetooth.** Записать характеристику Find может любое устройство рядом, ещё до создания пары; пакет проверяет ядро, когда он собран целиком. Поэтому Mac, iPhone и Android держат не больше одного пакета (155 байт) на отправителя и не больше восьми отправителей, а запись за пределы пакета отклоняют.
- **Фото по запросу компьютера.** Номер запроса попадает в путь папки только буквами и цифрами.

### Чего Nexus не защищает

- **От вредоносной программы под той же учётной записью**, на любом из доверенных устройств. Она может читать папку данных и управлять Nexus.
- **От человека с доступом к разблокированному доверенному устройству.**
- **От взломанной или изменённой системы**, включая подменённый Nexus.
- **От анализа трафика**: по размеру и времени пакетов видно, что идёт передача, экран или звук.
- **От отказа в обслуживании** в локальной сети.
- **Драйвер виртуального монитора на Windows.** Microsoft его не подписывала. `NexusDisplaySetup.exe` подписывает драйвер на том ПК, куда его ставит: создаёт там свой самоподписанный сертификат, добавляет его открытую часть в доверенные `Root` и `TrustedPublisher` компьютера и сразу удаляет закрытый ключ. Подписать им что-то ещё потом нельзя, поэтому доверенный сертификат не открывает дверь чужим программам. Но сам драйвер выполняется с правами системы, и Windows доверяет ему потому, что его так поставили: ставьте только пакет, собранный вами или взятый из релиза Nexus.
- **Неподписанные сборки.** Релизы Mac и Windows не подписаны Apple и Microsoft. Пользователь снимает предупреждение Gatekeeper или SmartScreen сам, поэтому подлинность скачанного файла ничто не проверяет: качайте только со страницы релизов проекта.

## English

This document honestly describes what Nexus protects against and what it does not. To report a vulnerability: [SECURITY.md](../../SECURITY.md). Protocol details: [protocol.md](protocol.md).

### What we protect

Nexus connects one person's devices. Files, the clipboard, a computer's screen and input, a phone's camera and microphone, notifications, links, photos, contacts, and the calendar pass through it. The main things to protect:

- **content** — files, clipboard text, the screen picture, sound, the phone's personal data;
- **control** — so that a stranger cannot move the mouse, press keys, lock the computer, or start the find sound;
- **trust** — so that a stranger's device cannot become "yours" without the person knowing.

### How trust works

- Each device has its own ECDSA P-256 key pair and a random identifier. The identifier is not derived from the IP, the MAC address, or the computer's name.
- A trusted device is an identifier plus the fingerprint (SHA-256) of its public key. A new name does not carry trust over; another key is another device. Trust does not expire: a device stays confirmed until it is removed or blocked. Older builds let a confirmation lapse after a day; the expiry they left in `trust.json` is no longer read.
- A new pairing is confirmed by the people on both devices, the receiving one and the requesting one: Face ID, Touch ID, or the password on the Mac and iPhone, Windows Hello on Windows, a fingerprint, face, or screen passcode on Android, the user's password through polkit on Linux. The confirmation window on each device shows the name, the platform, and the key fingerprint of the other device, and the same six-digit pairing code. The code comes from both public keys and two random numbers: the requesting device first sends a hash of its number, gets the other side's number, and only then reveals its own. So a man in the middle cannot grind a key for the code he needs: a match comes out one time in a million. If the codes match, the other end is that very device. That is why the requesting device asks its person too: anyone who answers at an address can say "allowed", and without its own confirmation a new device does not become trusted.
- A connection to a device already known here (a file, the clipboard, a feature message, device info) goes on only if that very device answered: with its own identifier and the key it was confirmed with. Otherwise nothing goes to that address, the trust record does not change, and the device's next address is tried. So a stranger who repeated a trusted device's rotating identifier on the network with an address of their own gets only a refusal.
- Every NXS1 connection (files, clipboard, feature messages, camera, microphone, sound) runs over mutual TLS 1.3. The certificate is self-signed and pinned: its fingerprint must match the signed `HELLO`. System certificate authorities play no part.
- The screen (NXRD) and the shared pointer run over UDP but are sealed with AES-256-GCM. The core gives the key (`nexus_udp_key`) only for a device it trusts now, and each session has its own: an HKDF of the two devices' ECDH and that session's random nonces. The screen lets a viewer in only after it answered the host's challenge with a packet sealed with the new key, so a recorded `Hello` sent again changes neither the key nor where the picture goes; a viewer silent for 10 seconds is let go. Pointer packets carry a counter that only grows, so a recorded packet is not applied twice; the pointer key changes each time the receiver starts. A blocked or removed device gets no key, and a viewer holding the screen loses it at once. `Hello`, the probe, and `NXSK` carry only the rotating identifier, no permanent id and no public key.
- The find-device command is signed with the sender's key, lives for about 30 seconds, and is not repeated. Only a trusted device starts the sound.

### What a trusted device can do

Trust in Nexus is broad: by confirming a device, a person lets it into almost everything that is turned on. A trusted device can:

- send files without asking: files from a trusted device are accepted at once, files from a stranger only after the person answers. Files are the one thing a stranger can send: the core takes the clipboard (text and photos), feature messages, device details, the phone's camera and microphone, and the find command only from a trusted device. The phones too offer files to an unconfirmed device only after a warning. Such files go over a guest connection without pairing: nobody becomes trusted, the receiving side asks about each transfer, and nothing but files is taken over that connection;
- receive and change the clipboard while clipboard sync is on;
- view the screen and control the mouse and keyboard while screen sharing is on on the computer; there is no separate prompt when it connects;
- drag files with the shared pointer and drive the pointer and keyboard while the shared pointer is on;
- lock the computer, put it to sleep, change the volume, and control media if "Let trusted phones control" is on;
- view the phone's photos, contacts, and calendar if the matching switches are on on the phone;
- send notifications, links (they open in the browser if "Open links from trusted devices" is on), and requests to call or write a message — those still need a tap on the phone;
- start the find sound;
- get device info: model, system, battery charge.

So trust only your own devices, and remove the ones you no longer need.

On the Mac every confirmed device has Permissions on its page: the shared clipboard, the remote for a phone, notifications for an Android phone, and the shared pointer and opening links for a computer. The Mac checks a permission that is off on its own side: it sends that device no clipboard and drops its clipboard, remote commands, and notifications. A pointer that is off takes the computer out of the shared pointer both ways, and links that are off land on the clipboard instead of opening. Files and the screen are not affected; to cut a device off completely, remove or block it.

Windows does the same: Permissions on a device's page under Devices — the shared clipboard for any device, the remote and notifications on this PC for a phone (an iPhone's come over Bluetooth, ANCS, and the PC just does not show them), and the shared pointer and opening links for a computer. The PC checks a permission that is off on its own side: it sends that device no clipboard and drops its clipboard, turns its remote commands down with "This PC does not take remote commands from this phone. Turn it on in Nexus › Devices.", does not show its notifications, puts its links on the clipboard instead of opening them, and takes it out of the shared pointer both ways (a pointer that was there comes home). Only the permissions that are off are kept (`%LOCALAPPDATA%\Nexus\device-permissions.json`); Remove and Block reset a device's permissions.

### A stranger on the same network

Anyone on the same Wi-Fi or the same Tailscale network:

- **sees Nexus's announcements**: mDNS `_nexus._tcp`, `_nexusrd._udp`, `_nexusptr._udp`, the UDP presence probes, and the shared pointer's `NXSK` announcement. They hold the device name (it often contains the owner's name), the platform, the capability list, and the device's addresses, including Tailscale addresses. They hold no device identifier, no fingerprint, and no public key: in place of the identifier goes a rotating one that changes every 15 minutes and when the addresses change. Only a trusted device can recognize its own device in it: it has the presence key it got after pairing. The device name stays visible because the first pairing needs it, so a rare name and the addresses still let the device be recognized. If that matters, give the device a common name such as "Laptop". When a device is removed from trust or blocked, this device moves to a new presence key and a new identifier at once: the removed device no longer recognizes its announcements, and the remaining trusted devices get the new key over an open session or at their next connection;
- **can ask port 47623** whether the computer shares its screen (kind `14`, Probe). The answer (`15`, Present) goes only to a trusted device the core recognized by its rotating identifier; anyone else gets silence. The probe itself carries only a rotating identifier and no key, so a probe that went to an old address tells a stranger's computer nothing. Even to a spoofed address the answer gives away no more than the `_nexusrd._udp` announcement on the same network;
- **does not see the content**: files, the clipboard, feature messages, the screen, the pointer, the camera, and sound are encrypted. Only the sizes and timing of packets and the 28-byte NXRD header in the clear are visible;
- **can ask to pair**: a confirmation window appears on the device. If the person presses Allow by mistake, the stranger's device becomes trusted with all the rights above. Frequent requests can be a nuisance;
- **can send any bytes**: discovery packets, `HELLO`, and NXRD packets are parsed before trust is checked. A bug in that parsing is the most likely place for a vulnerability, so this code is fuzzed (see "How parsing untrusted bytes is checked");
- **can ask the presence probe** (UDP 47622). The answer with the name, the capabilities, and the addresses goes only to an address on a home or office network, Tailscale, or another mesh, at most 4 times a second per address and 64 in all, and only to a full query that carries its own announcement. So a computer with a public address does not hand this out to the internet, and a spoofed sender address does not turn the probe into a traffic amplifier. A copy of someone's announcement sent from another address does not add that address to a trusted device; if a stranger forges the packet itself, the core spends one connection attempt on that address, and the device check in `HELLO` closes it before any data;
- **can get in the way**: flood the network, break connections. Nexus does not protect against denial of service on the local network. But what arrives before trust is kept within limits: used pairing numbers are kept for 10 minutes and at most 4096 of them, devices seen for 2 minutes and at most 512.

### A stranger nearby over Bluetooth

- The phone and the computer announce a Nexus service over Bluetooth LE. The announcement and a readable characteristic hold the rotating identifier (the same as in mDNS), the port, the IPv4 addresses, and the device name. There is no permanent identifier; a stranger can recognize the device next time by its name and addresses, but not by an identifier. The systems change the radio's Bluetooth address themselves (iOS, macOS, Android); BlueZ on Linux and Windows may keep a fixed one.
- The find command over Bluetooth is checked the same way as over the network: signature, expiry, trusted key.
- iPhone notifications on Windows and Linux come over ANCS through ordinary system Bluetooth pairing. Bluetooth encryption protects them, not Nexus.

### A stolen or lost device

- **Whoever unlocks a stolen trusted device gets all of that device's rights** (see What a trusted device can do). So after a loss, remove or block it on every other device: Remove forgets the device, Block also keeps it from coming back. This has to be done on each device separately. On Windows a removed or blocked device also loses the screen it is viewing and the shared pointer at once, and gets no screen or pointer key again. On the Mac this follows in the next batch: until then a blocked device there can still reach the screen and the pointer if sharing is on.
- **Where the device key lives:**
  - Mac and iPhone — in the keychain. On the iPhone the key can be read after the first unlock since the phone started: otherwise the system, starting the app in the background on a locked phone, would not give the core its key. It still goes into the encrypted backup. When the key moves into the app group, it is first written to the group and read back, and only then is the old copy removed: the old one used to go first, and a failed write lost the key along with every pairing. A copy that reads back different is taken out of the group at once, so the next start does not pick it over the good one. When the group cannot be written (a build without the App Group, such as a re-signed `.ipa`), Nexus keeps working with the old copy;
  - Windows — in `identity.json`, sealed with the user account's DPAPI;
  - Linux — in the Secret Service (the GNOME keyring, KWallet), locked with the sign-in password; `identity.json` holds only the marker `privateKeyStore: "secret-service"`. If no Secret Service runs (for example, without a graphical session), the key stays in `identity.json` with `0600` permissions;
  - Android — in `identity.json`, encrypted with AES-256-GCM by a key from Android Keystore (StrongBox if the phone has it, otherwise the TEE). The Keystore key never leaves the secure hardware, so the file alone does not give the device key.

  The Android Keystore key does not go into a backup or to a new phone, so `identity.json` is no longer part of the backup; neither is `trust.json` with other devices' presence keys, nor anything else of Nexus: they are of no use to a new key. A Keystore error (for example, right after a boot) does not count as a missing key: `identity.json` stays in place and Nexus tries again at the next launch instead of making a new identity. The FileProvider hands other apps only the sharing folders in the cache, not the whole `files/` folder with `identity.json` and `trust.json`. After a restore or a move, the phone gets a new key and has to be confirmed again on the other devices. A file that cannot be opened is set aside as `identity-unreadable-<time>.json`, and Nexus makes a new key. Before it writes the file, the core opens the freshly sealed key once: if the store does not give the same key back, the key stays in the 0600 file instead of being locked away for good. Turn on disk encryption (FileVault, BitLocker, LUKS) and a screen lock.
- **The key in memory.** The core wipes the private key from its memory when it no longer needs it (`zeroize`): the bytes of the device key and the TLS key do not stay in freed memory or in a process dump. A copy the TLS library or the system keeps itself is out of the core's reach.
- **Who can open the key on the same computer.** The key is encrypted on every system. On the Mac the keychain gives it without a prompt only to Nexus, and to another program only after the person answers. On the iPhone and Android the sandbox keeps other programs away from the key. On Windows (DPAPI) and Linux (Secret Service) the key is locked with the sign-in password and tied to the account: the file is useless on another computer or under another account, and the system does not tell programs of the same user apart in an open session. This is part of the general rule: Nexus does not protect against malware under the same account (see below).
- The list of trusted devices, history, and caches (for example, the phone's contacts on a computer) live in the Nexus data folder without separate encryption. `trust.json` is written through a temporary file and is readable by its own account only (`0600` on the Mac, Linux, and in the phone's sandbox); a file cut short by a power loss is set aside as `trust-unreadable-<time>.json`, and Nexus starts with no trusted devices, which are confirmed again.

### How parsing untrusted bytes is checked

CI (`.github/workflows/ci.yml`) runs on every push, pull request, and once a day:

- **Core fuzzing** (`fuzz/`, `cargo fuzz`, nightly): NXS1 frames and messages from the TLS stream, cut anywhere, with a check that a decoded message encodes back to the same thing (`frame`); feature messages (`feature`); the Find packet (`find`); the presence probe on UDP 47622 (`probe`); mDNS `_nexus._tcp` TXT entries and addresses (`mdns_txt`); camera and sound parts (`media`); clipboard text and photo pieces from several devices (`clipboard`). Private functions are open to the fuzzer only through the `fuzz` feature of the `nexus-core` and `nexus-discovery` crates, which no app build turns on. On a push each target runs for 30 seconds, once a day for 10 minutes.
- **Screen and pointer packets in the apps.** Linux: the libFuzzer targets `nexus_fuzz_desktop` (NXRD, UDP 47623) and `nexus_fuzz_pointer` (`NXSK`/`NXSE`, UDP 47621), under ASan and UBSan; without libFuzzer they build with a random driver and run in CTest. Mac (`nexus-rd-tests`, `nexus-pointer-tests`) and Windows (`NoiseTests` in `Nexus.RemoteDesktop.Tests` and `Nexus.SharedPointer.Tests`): tens of thousands of damaged and random packets from a fixed seed; on the Mac also `Data` slices that do not start at 0, and a screen host that takes this noise from a stranger and lets nobody in.
- **Miri** checks the lists the core hands out through the C ABI (`nexus_capabilities`, `nexus_discover`, and their `*_free`) and the pointer packet through `nexus_pointer_encode`/`nexus_pointer_decode`: no use after free, double free, leak, or read past the end.
- **Dependencies.** `cargo deny` (`deny.toml`) checks `Cargo.lock` against the RustSec database, licenses (everything compatible with GPL-3.0-or-later), sources, and duplicates; a vulnerable or unsound dependency fails CI. Dependabot proposes Rust, GitHub Actions, Gradle, and NuGet updates weekly, and security fixes at once.
- **Linux CTest under ASan and UBSan** (`-DNEXUS_SANITIZE=ON`): every feature test that needs no Qt.

### Other users of this Mac

- **The phone microphone.** Nexus hands sound to the Nexus Microphone driver through two files in `/Library/Audio/Plug-Ins/HAL/NexusMicrophone.driver/Contents/Resources`. The installer makes them the files of the user who installed the driver, with the `_coreaudiod` group and mode `640`: only that user's Nexus writes them and only coreaudiod reads them. Another user of the Mac cannot hear the phone or replace its sound. There are no files in `/tmp` any more. A driver installed before this version keeps the files open to everyone (`666`) until the Remote audio page updates it.
- **The phone camera.** Frames for the camera plug-ins and OBS are in `/tmp/nexus-camera`. Nexus opens that file only if it is a plain file of this user, never follows a link someone else left there, and makes it readable by this user alone (`600`).
- **The `nexus-send://` link.** Any web page or app can open it. The Send window takes the paths from a link only when a process inside the Nexus bundle sent it, that is the Finder extension; Nexus ignores any other link.
- **Sharing on Android.** Another app can share a file with Nexus. Nexus takes only the `content://` URIs that app hands over. A `file://` path would be opened with Nexus's own rights, so any app could have put Nexus's private files, such as `identity.json`, into the Send window; such links are skipped, and the status line says so.
- **Links from a computer on the phone.** The iPhone and Android open a link from a computer only when it is `http`, `https`, `mailto`, `tel`, or `sms`, the same ones the phone sends itself. A link with another scheme (an app's own scheme, `intent:`, `content:`, `file:`) would open another app at once, so it lands on the clipboard as text.
- **Find device over Bluetooth.** Any device in range can write the Find characteristic, before any pairing; the core checks the packet once it is whole. So the Mac, the iPhone, and Android keep at most one packet (155 bytes) per sender and at most eight senders, and refuse a write past the packet.
- **Photos a computer asks for.** The request id goes into the folder path with its letters and digits only.

### What Nexus does not protect against

- **Malware under the same user account** on any of the trusted devices. It can read the data folder and drive Nexus.
- **A person with access to an unlocked trusted device.**
- **A compromised or modified system**, including a replaced Nexus.
- **Traffic analysis**: the size and timing of packets show that a transfer, a screen, or sound is running.
- **Denial of service** on the local network.
- **The Windows virtual display driver.** Microsoft has not signed it. `NexusDisplaySetup.exe` signs the driver on the PC it installs it on: it makes its own self-signed certificate there, adds the public half to the machine's trusted `Root` and `TrustedPublisher` stores, and deletes the private key at once. Nothing else can be signed with it afterwards, so the trusted certificate opens no door for other programs. The driver itself still runs with system rights, and Windows trusts it because it was installed this way: install only a package you built or one from a Nexus release.
- **Unsigned builds.** The Mac and Windows releases are not signed by Apple or Microsoft. People clear the Gatekeeper or SmartScreen warning themselves, so nothing checks that a downloaded file is genuine: download only from the project's releases page.
