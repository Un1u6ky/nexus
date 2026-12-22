# Nexus для macOS · Nexus for macOS

[Русский](#русский) · [English](#english)

## Русский

### Что это

Приложение Nexus для Mac: окно на SwiftUI и значок в строке меню. Сеть, доверие и файлы идут через Rust-ядро ([nexus-core](../nexus-core)) по `NXS1`. Общее описание проекта: [README.md](../README.md).

### Что умеет

- **Устройства.** Список приходит из ядра (mDNS `_nexus._tcp`) и по Bluetooth. Раздел Devices: этот Mac, свои устройства карточками с батареей, Add device (устройства, которые ждут подтверждения в сети или рядом) и Blocked. Карточка открывает страницу устройства: модель, система, батарея, в сети ли оно и как (LAN, Nexus Direct, BLE), плитки Find, Files, звук, камера и микрофон телефона или экран и курсор компьютера, разрешения (общий буфер, пульт, уведомления с Android, у компьютера общий курсор и открытие ссылок — для каждого устройства отдельно), Remove и Block. Новое сопряжение подтверждается Touch ID или паролем Mac. Подтверждение спрашивают оба устройства, и оба показывают один и тот же шестизначный код сопряжения; разрешайте на обоих, только если коды совпали. Блокировка подтверждённого устройства разрывает сопряжение и скрывает вас из его списков после доставки по сети. Для этого Nexus должен быть обновлён на обоих устройствах.
- **Отвязка устройств.** При удалении подтверждённого устройства Nexus разрывает сопряжение на обоих устройствах. Если второе устройство выключено или Nexus закрыт, отзыв сохраняется до следующей встречи в сети. Для повторного сопряжения снова подтвердите устройства.
- **Файлы.** Один или несколько файлов и папка, в обе стороны. Приём в «Загрузки» или в выбранную папку. Проверка размера и SHA-256, отмена, защита от имён вроде `../../file`. У полученного файла кнопка Show in Finder открывает Finder с ним.
- **Буфер обмена** с доверенным компьютером, iPhone и Android: текст и фото. Скопированный файл как фото не уходит: только один файл-картинка отправляется как фото, остальные файлы идут через File transfer. В истории видны устройство-источник и время. Записи можно удалить по одной или очистить весь список. Кнопка «Копировать» кладёт запись в местный буфер и при включённой синхронизации отправляет её доступным доверенным устройствам.
- **Удалённый стол** с ПК на Windows и Linux в обе стороны: Mac показывает свой экран или смотрит экран другого компьютера. Картинка в HEVC, управление мышью и клавиатурой. Доверенные iPad и Android-планшеты также могут смотреть уже демонстрируемый экран Mac и управлять им.
- **Виртуальный монитор** с ПК на Windows или Linux в обе стороны. Mac получает ещё один монитор, который другой компьютер показывает на весь экран, или сам становится его монитором. Монитор делает частный `CGVirtualDisplay`, без драйвера. Размер — как экран зрителя, частота 60 или 120 Гц. Пока Mac показывает чужой монитор, свой курсор Mac над ним скрыт: курсор другого компьютера уже есть в картинке. Выйти из полного экрана: Control-Option-Shift-D, на любой раскладке. Монитором может быть и iPhone или телефон на Android: после Add Display компьютер появляется на телефоне во вкладке Media, в разделе Second display, и телефон показывает монитор в альбомной ориентации, касания работают как мышь. На вкладке Display телефоны тоже есть в меню устройств: там видно, показывает ли телефон монитор сейчас.
- **Общий курсор** с ПК на Windows и Linux: мышь и клавиатура уходят за край экрана. В Arrangement можно оставить «Определять самому» (курсор уходит с любой стороны, как раньше) или указать, слева или справа стоит другой компьютер: тогда курсор уходит только с этой стороны. Выбор общий: на ПК он показывается зеркально («Слева» здесь — «Справа» там), и последний выбор на любом из двух компьютеров меняет его на обоих, даже пока сам курсор выключен. Файл или папку можно перетащить курсором на другой компьютер и бросить в любое приложение под курсором. Можно и забрать файл с экрана ПК к себе.
- **Микрофон телефона.** С iPhone или Android: шкала уровня и системный вход Nexus Microphone для других программ. В колонки звук не идёт.
- **Камера телефона в OBS.** Источник Nexus Camera, 1920×1080, 60 кадров. Плагин лежит в бандле и ставится кнопкой в «Настройки › Драйверы и плагины», рядом с драйвером Nexus Microphone; пароль не нужен. Системной камеры для других программ нет: для неё нужен платный Apple Developer Program, поэтому пункт Remote camera в меню скрыт.
- **Найти устройство.** Mac пищит по команде с другого устройства и сам вызывает звук на другом (Play Sound на странице устройства). Команда идёт по Bluetooth и по сети.
- **Activity handoff.** Ссылка или текст на другое устройство, в том числе адрес передней вкладки Safari, Chrome, Arc или Edge (страница Activity handoff и меню строки меню). Ссылка с iPhone открывается в браузере Mac, текст ложится в буфер. Список Recent хранит последние 5 ссылок и текстов и остаётся после перезапуска. Записи можно удалить по одной или очистить весь список. Ссылку из списка можно снова открыть, а любую запись — скопировать.
- **Remote control.** iPhone или телефон на Android — пульт этого Mac: блокировка, сон, сон дисплея, выключение, громкость, Mute и медиаклавиши для любого плеера. Выключение идёт как из меню Apple: программы могут попросить сохранить данные, а macOS один раз спросит, можно ли Nexus управлять System Events. «Настройки › Пульт с телефона» включает и выключает пульт. Разрешение пульта для доверенного iPhone или телефона на Android также позволяет управлять мышью и вводить текст на разблокированном Mac. Для переключения рабочих столов свайпом включите Control + ←/→ в настройках клавиатуры Mac → Сочетания клавиш → Mission Control. Щипок двумя пальцами на тачпаде плавно приближает или отдаляет содержимое около курсора в приложениях Mac с поддержкой щипка.
- **Фото, контакты и календарь телефона.** Страницы Photos (миниатюры, Download присылает оригиналы), Contacts (поиск, Call и Message) и Calendar (14 дней). Работают с iPhone и с телефоном на Android, пока на телефоне работает Nexus и там включён нужный раздел.
- **Calls & Messages.** Номер или готовое сообщение уходят на iPhone, а Call и Send нажимают на телефоне. Nexus можно выбрать для ссылок `tel:` и `sms:`.
- **Notifications.** Уведомления с телефона баннером и списком. Mac их только принимает. Одноразовый код из сообщения сразу копируется в буфер обмена, его остаётся вставить. Код не попадает в историю буфера и не уходит на другие устройства через синхронизацию буфера, а через две минуты в буфер возвращается то, что было до него; выключается переключателем «Сразу копировать коды». На сообщение с телефона на Android, у которого приложение даёт ответ текстом, можно ответить полем «Ответить» в баннере или кнопкой «Ответить» в списке; на уведомления iPhone ответить нельзя.
- **Блокировка при уходе.** «Настройки › Блокировка при уходе»: Mac блокируется, когда выбранный телефон ушёл (по Bluetooth-сигналу), если Mac полминуты никто не трогал, как динамическая блокировка Windows.
- **Язык.** Settings › Language: как в системе, English или русский. Меняется после перезапуска Nexus.
- **Sound on phone.** Звук Mac играет на iPhone или телефоне на Android, в том числе в наушниках и с выключенным экраном. В обратную сторону звук телефона (с вкладки Media на телефоне: трансляция на iPhone, захват звука на Android) играет на Mac. Переключатель «Mute this Mac while the phone plays» работает и на идущем потоке: звук глушится и возвращается сразу.
- **Присутствие.** Mac сообщает, активен ли он, простаивает или заблокирован; у подтверждённых устройств видно их состояние.
- **Nexus Web (прототип).** Раздел Nexus Web (в боковой панели над настройками) включает локальный сервер для браузеров в этой сети: показывает локальный адрес и QR-код, одноразовый восьмизначный код с таймером и кнопкой New code, отпечаток сертификата и список сопряжённых браузеров с девятью разрешениями (`device-info` включено по умолчанию, остальные — нет), кнопками Disconnect и Revoke. Браузер открывает HTTPS-адрес на порту 47624 после однократной установки локального сертификата через bootstrap-адрес на порту 47625 и ввода кода; обходить предупреждение о сертификате нельзя. Сейчас в браузере доступны Overview, Devices, Files, Clipboard, Handoff, Notifications, Media и Settings (разделы появляются по мере выданных разрешений): состояние браузера и разрешения, имя и возможности Mac, установка PWA, язык, тема и отключение; Devices показывает Mac и браузеры, подключённые через Nexus Web, а не все доверенные устройства Mac; Буфер обмена передаётся как текст и PNG-изображения: браузер отправляет текст на выбранное доверенное устройство или на сам компьютер (тогда текст попадает в его буфер), показывает полученные текст и изображения, а раздел Handoff отправляет ссылку или текст на устройство. Файл через Files уходит выбранному устройству или самому компьютеру (там он ложится в папку загрузок) с прогрессом, скоростью, отменой и SHA-256; загрузка из браузера возобновляется после обрыва, передача на устройство при обрыве начинается заново; предел браузерной передачи 8 ГБ. Полученное компьютером можно скачать в браузер, пока работает сервер. Уведомления телефона показываются в браузере, если он сам разрешил уведомления. При разрешении `device-control` браузер управляет Mac (блокировка, сон, громкость, медиаклавиши). Камеру и микрофон телефона и самого браузера, а также системный звук Mac можно передавать в обе стороны: телефон и браузер дают H.264 через WebCodecs и PCM через Web Audio, браузер становится Nexus Camera и Nexus Microphone, а звук Mac играет в браузере. При разрешении `screen` браузер смотрит экран Mac (H.264 720p–4K, 30–120 к/с, адаптивное снижение качества; основной дисплей масштабируется под выбранное качество без создания пустого виртуального монитора), при `remote-input` — управляет мышью, клавиатурой, касанием и стилусом (нужен Универсальный доступ; без него браузер получает сообщение). В разделе Nexus Web видно, что браузер использует экран, ввод, камеру, микрофон или звук, и есть кнопка «Остановить». Без WebCodecs/H.264 страница честно сообщает, что экран или камера недоступны. Сервер выключен по умолчанию, запоминает выбор между запусками, работает только в локальной сети и в интернет не ходит.
- **Обратная связь.** Settings › Feedback (в Settings): адрес `nexus_app_feedback@proton.me`, кнопки «Написать письмо» (открывает почту с темой и версией Nexus) и «Скопировать адрес». В самом низу настроек написана версия приложения.
- **Поддержать Nexus.** Settings › About: кнопки Boosty и Tribute открывают страницы донатов в браузере.
- **Обновление.** Settings › About › «Проверить обновления»: Nexus выходит в интернет (на `github.com`) только по этой кнопке и по «Обновить». «Обновить» скачивает `.dmg`, проверяет подпись списка ключом выпусков и SHA-256 файла, проверяет подпись нового `Nexus.app`, совпадение идентификатора подписи и сертификата «Nexus Release» (иначе пропали бы разрешения Универсального доступа и Записи экрана), после выхода Nexus переносит старое приложение в Корзину и открывает новое. Если Nexus стоит из `.pkg` в `/Applications` от root, один раз спрашивается пароль администратора. Сборка без сертификата «Nexus Release» сама не обновляется.
- **Nexus Direct (экспериментально).** С соседним Mac, iPhone или iPad маршрут для файлов и команд появляется автоматически при включённых Bluetooth и Wi-Fi. На доверенном устройстве Android 10 или новее откройте «Устройства › Nexus Direct» и выберите этот Mac. На Linux нажмите «Nexus Direct» в карточке этого Mac. Когда общей сети с ПК на Windows нет, нажмите «Подтвердить» у нового устройства или нажмите «Nexus Direct» в карточке доверенного ПК, найденного по Bluetooth. При доступной LAN и во время прямого соединения кнопка скрыта. Windows создаёт временную точку доступа Wi-Fi Direct, к которой подключается Mac. Если Wi-Fi свободен с обеих сторон, доверенные устройства пробуют подключиться сами. Перед сменой сети Mac спросит разрешение. После сеанса он попробует вернуться в прежнюю сеть.

- **Не беспокоить.** В настройках включите синхронизацию «Не беспокоить» с доверенными устройствами. При включении Nexus сам создаёт и подписывает команды `Nexus Focus On`, `Nexus Focus Off` и `Nexus Focus Status` для чтения фактического состояния фокусирования. Подтвердите добавление подготовленных команд один раз в приложении «Команды». Если Nexus сообщает об ошибке чтения или изменения фокусирования, выберите «Настроить фокусирование автоматически». Для синхронизации с iPhone в настройках фокусирования Apple включите «На всех устройствах».

### Что нужно

- macOS 14 или новее. Mac на Apple silicon или на Intel (для Intel — отдельная сборка `-Intel`).
- Swift из Command Line Tools (`xcode-select --install`). Полный Xcode не обязателен.
- Rust ([rustup](https://rustup.rs)).
- Для камеры: [OBS](https://obsproject.com) в `/Applications`.
- Для Nexus Direct с Windows нужны Bluetooth LE на обоих устройствах и свободный адаптер с поддержкой точки доступа Wi-Fi Direct на ПК.

### Сборка

Установите обе цели Rust один раз, затем соберите универсальное приложение из `nexus-macos`:

```bash
rustup target add aarch64-apple-darwin x86_64-apple-darwin
./Scripts/package-app.sh
```

Скрипт собирает приложение, ядро и плагины для arm64 и x86_64, кладёт бандл в `App/Nexus.app`, подписывает его и ставит плагин OBS, если OBS уже есть. Подпись берётся по порядку: `NEXUS_SIGN_IDENTITY`, сертификат «Nexus Release», сертификат Apple Development, иначе ad-hoc. Сертификат «Nexus Release» создаёт один раз `./Scripts/make-signing-identity.sh`: он самоподписанный и лежит только в вашей связке ключей. macOS привязывает к подписи разрешения (универсальный доступ, запись экрана, микрофон). Ad-hoc подпись новая у каждой сборки, и после обновления их пришлось бы выдавать заново; с одним сертификатом они сохраняются. Связка ключей всё равно один раз спросит пароль Mac после каждого обновления: у самоподписанного приложения нет Team ID, и она запоминает доступ для каждой сборки отдельно. Скрипт сохраняет копию сертификата в `~/Documents`: храните её отдельно, иначе следующий релиз будет подписан другим сертификатом. Перед заменой он закрывает запущенный Nexus. Подписанный драйвер Nexus Microphone лежит в бандле (`Contents/Resources/NexusMicrophone.driver`). На этот Mac скрипт ставит его сам, только когда изменился его код или подпись, потому что переустановка перезапускает звук системы. Переставить его принудительно: `NEXUS_MIC_REINSTALL=1 ./Scripts/package-app.sh`; не трогать, чтобы поставить его со страницы, как на чужом Mac: `NEXUS_MIC_INSTALL=0 ./Scripts/package-app.sh`. Rust-ядро статически включено в обе архитектуры приложения: бандл не ссылается на папку `target`, и его можно скопировать на другой Mac с macOS 14 и новее. Под macOS 14 ядро собирается через `.cargo/config.toml` в корне репозитория.

Образ `Nexus-<версия>.dmg` и пакет `Nexus-<версия>.pkg` подходят для обеих архитектур. При переходе с отдельной сборки на универсальную установите её вручную поверх предыдущей версии. Последующие обновления на обоих типах Mac используют один образ. Аппаратное кодирование HEVC для удалённого стола на Intel зависит от видеокарты Mac (надёжно — с чипом T2). Оболочка Nexus Web (`nexus-web/dist`) уже собрана и встраивается в ядро; после правок в `nexus-web/` пересоберите её (`npm ci && npm run build` в `nexus-web/`, нужен Node.js) до `cargo build -p nexus-ffi --release` или `./Scripts/package-app.sh`.

### Установка и запуск

```bash
open ./App/Nexus.app
```

Сборка с GitHub не нотаризована Apple, поэтому при первом запуске macOS её не откроет. Один раз сделайте одно из двух:

- откройте Nexus, закройте окно с предупреждением, затем «Системные настройки → Конфиденциальность и безопасность» и «Всё равно открыть» внизу (в macOS 15 и новее пункт «Открыть» в контекстном меню больше этого не делает);
- или в Терминале: `xattr -dr com.apple.quarantine /Applications/Nexus.app`.

Сборка из исходников (`./Scripts/package-app.sh`) этого не требует: она не скачана из интернета.

Установщик `.pkg` собирает из готового бандла `./Scripts/build-pkg.sh` (сначала `./Scripts/package-app.sh`): он кладёт `build/Nexus-<версия>.pkg`, который ставит Nexus в `/Applications`. Сам пакет не подписан (для этого нужен сертификат Developer ID Installer), поэтому на другом Mac его первый раз открывают так же, через «Всё равно открыть». Драйвер Nexus Microphone пакет в систему не ставит: он лежит в приложении и ставится со страницы «Микрофон телефона». Удалить: «Настройки › О программе › Удалить Nexus» (см. ниже).

Портативная версия — это сам `Nexus.app`: он запускается из любой папки, хоть с флешки, и ничего не ставит. Раздавать его удобно образом диска: `./Scripts/build-dmg.sh` (тоже после `./Scripts/package-app.sh`) кладёт `build/Nexus-<версия>.dmg` с `Nexus.app` и ссылкой на «Программы», куда его перетаскивают. Образ тоже не подписан и не заверен Apple, поэтому первый запуск — через «Всё равно открыть» или `xattr -dr com.apple.quarantine` на скопированный `Nexus.app`. Запущенный прямо из «Загрузок» или из образа без этого, Nexus работает из временной копии (App Translocation), и автозапуск с пунктом в Finder могут не держаться, поэтому лучше сначала положить его на постоянное место. Драйвер Nexus Microphone и плагин OBS ставятся со своих страниц, как обычно. Удалить: Settings › Uninstall Nexus или перетащить `Nexus.app` в Корзину.

Для разработки соберите ядро командой `cargo build -p nexus-ffi --release` из корня репозитория, затем запустите `swift run Nexus` из `nexus-macos`. `./Scripts/package-app.sh` собирает плагин OBS в бандл (`Contents/Resources/nexus-camera.plugin`) и, если OBS уже есть, сразу ставит его. Если OBS поставили позже, плагин ставит «Настройки › Драйверы и плагины › Установить» или `./Scripts/install-obs-plugin.sh`.

Камера в OBS:

1. Полностью закройте OBS и откройте снова: Nexus Camera появляется только после перезапуска.
2. В Nexus откройте Media › Camera, выберите телефон в панели инструментов и нажмите Start у камеры.
3. В OBS: «Настройки → Видео», базовое разрешение `1920×1080`, частота `60`.
4. В сцене: «Источники → + → Nexus Camera». Пока телефон не передаёт картинку, источник чёрный.

Удаление: «Настройки › О программе › Удалить Nexus». Окно перечисляет, что есть на этом Mac, и один раз спрашивает пароль администратора: Nexus Microphone (звук во всех приложениях прервётся на секунду), запись установщика `.pkg`, автозапуск, плагин OBS, данные в `~/Library/Application Support/Nexus`, настройки и разрешения macOS. Галочка «Удалить также ключ устройства и список доверенных устройств» включена по умолчанию: после этого Mac придётся связать с остальными заново. Затем `Nexus.app` уходит в Корзину и Nexus закрывается. Если просто перетащить `Nexus.app` в Корзину, Nexus Microphone удалит фоновая задача: через минуту она спросит пароль.

### Тесты

`swift test` здесь не работает: в Command Line Tools нет XCTest. Тесты — отдельные программы:

```bash
swift run nexus-bridge-tests      # мост к ядру
swift run nexus-file-tests
swift run nexus-pointer-tests
swift run nexus-rd-tests
swift run nexus-vd-tests        # виртуальный монитор
swift run nexus-update-tests    # обновление: подмена приложения во временной папке
swift run nexus-uninstall-tests # удаление: весь список во временной домашней папке
swift run nexus-handoff-tests   # и так же notifications, calls, messages, device-control,
                                # media-control, presence, photos, contacts, calendar, streaming
```

Все цели тестов перечислены в `Package.swift`: `nexus-*-tests`.

Тесты модели Nexus Web (`WebTests`) — цель XCTest, как `RemoteInputTests` и `QuietModeTests`; с установленным Xcode их запускает `swift test --filter WebModelTests`, а с одними Command Line Tools они не собираются. `swift run nexus-web-tests` проверяет H.264-кодировщик и захват экрана на подставном источнике кадров, отображение клавиш, нормализацию и отпускание ввода, приёмники камеры и микрофона браузера. Сервер Nexus Web проверяется из корня репозитория: `cargo test -p nexus-web`.

Для проверки Direct на сопряжённой паре запустите `swift run nexus-direct-tests --radio` одновременно с [тестом на втором компьютере](../nexus-windows/README.md#тесты). Тест требует по одному доверенному компьютеру другой платформы, проверяет BLE и временную точку на ПК. Mac остаётся в своей сети.

### Первый запуск

- macOS спросит доступ к локальной сети и Bluetooth. При смене сети для Nexus Direct доступ к геопозиции может понадобиться, чтобы узнать имя прежней сети Wi-Fi. Если имя недоступно, Nexus оставит подключение без изменений.
- В списке устройств отметка BLE для Windows и Linux обновляется и тогда, когда ПК сам передаёт Mac свои данные присутствия по Bluetooth.
- Связка ключей «Вход» может спросить пароль Mac: приложение читает свой ключ устройства. «Разрешать всегда» запоминает выбор до следующего обновления Nexus; после обновления связка спросит ещё раз. Универсальный доступ и запись экрана обновление не сбрасывает.
- Удалённый стол, виртуальный монитор и Sound on phone требуют «Запись экрана и системного звука», управление этим Mac, общий курсор, сенсорная панель телефона и медиаклавиши с пульта требуют «Универсальный доступ».
- Микрофон телефона: страница «Микрофон телефона» предлагает «Установить Nexus Microphone» (или «Обновить», если в новой версии Nexus драйвер новее). macOS один раз спросит пароль администратора: драйвер копируется в `/Library/Audio/Plug-Ins/HAL`, звук системы на мгновение перезапускается.
- Send Browser Tab один раз спрашивает разрешение управлять Safari или Chrome. Уведомления с других устройств спрашивают разрешение на уведомления.
- Nexus Web по умолчанию выключен. В разделе Nexus Web (над настройками) включите сервер и откройте bootstrap-адрес (HTTP, порт 47625) на устройстве с браузером или отсканируйте QR-код. Скачайте сертификат, установите его как доверенный корневой (в связку ключей текущего пользователя с доверием или в браузере, который доверяет системным), сверьте отпечаток с Certificate fingerprint в Nexus, затем откройте HTTPS-адрес (порт 47624) и введите код с Mac. Не обходите предупреждение браузера о сертификате. Если брандмауэр macOS спросит о входящих подключениях Nexus, разрешите порты 47624 и 47625.
- Сборка без App Sandbox и без подписи Apple: Bonjour и входящий TCP работают без платного профиля разработчика.

### Полезно знать

- Окно: в боковой панели шесть разделов — Devices, Share (Files, Clipboard, Handoff), Screen (Remote desktop, Display, Pointer), Phone (Notifications, Calls, Phone data), Media (Sound, Camera, Microphone) и Settings, а под ними My devices: свои устройства с батареей, каждое открывает свою страницу. Вкладки раздела — переключатель вверху страницы, а справа в панели инструментов меню устройства: в нём только устройства в сети (в Files — ещё неподтверждённые рядом, которым можно отправить файлы), его выбирают один раз на раздел, и все вкладки работают с ним; у Media три вкладки: Sound — звук Mac на другое устройство и звук другого устройства на Mac, Camera — камера телефона или компьютера, Microphone — микрофон телефона или компьютера в Nexus Microphone; компьютер из меню Media и сам отдаёт Mac свою камеру и микрофон (а Mac отдаёт свои ему), когда его просят; в Phone data есть ещё один переключатель на странице (Photos, Contacts, Calendar). Группа Coming later появляется, только когда в ней есть заглушка. В Files файлы можно бросить в поле или вставить ⌘V: скопированные в Finder файлы уходят на устройство из меню. Имя Mac, запуск при входе, папка для файлов, Remote control, драйверы и плагины, обратная связь и лог (последней группой) — в Settings: пункт, прикреплённый внизу боковой панели, как на Windows и Linux; Nexus → Settings… (⌘,) открывает её же.
- На первом экране «Настроек» собраны имя Mac, запуск при входе, язык и папка входящих файлов. Пульт, блокировка при уходе и установка компонентов для микрофона и камеры открываются отдельными страницами. Обновления, обратная связь, поддержка и журнал находятся в «О программе».
- В «Настройки › Разделы в окне Nexus» можно скрывать разделы «Обмен», «Экран», «Телефон» и «Медиа» целиком или выбирать отдельные функции, например оставить в разделе «Экран» только виртуальный монитор, а в «Медиа» — только звук. Скрытая функция убирается и с плитки на карточке устройства. По умолчанию всё показано. «Устройства» и «Настройки» доступны всегда. Выбор сохраняется на этом Mac и применяется сразу. Скрытие меняет только интерфейс, фоновые службы и текущие сеансы продолжают работать.
- Окно открывается в наименьшем размере (1003×653) и меньше не становится. При запуске руками оно около секунды показывает заставку Nexus и переходит в приложение; при входе в систему, при повторном открытии уже работающего Nexus и при возвращении окна из Dock заставки нет.
- При входе в систему окно не открывается, Nexus остаётся в строке меню.
- Вторая сторона для проверки — ПК на Windows или команда `nexus` из корня ([README.md](../README.md#ядро-и-cli)). Без окна есть и своя проверка: `swift run nexus-cli listen --dir ~/Downloads` и `swift run nexus-cli send --host 127.0.0.1 --port <port> ~/some-file`.
- Перетаскиваемые курсором файлы ждут в `~/Library/Application Support/Nexus/pointer-drop` и удаляются через час.
- Файлы, через которые Nexus отдаёт звук драйверу Nexus Microphone, принадлежат пользователю, поставившему драйвер, и группе coreaudiod: другие пользователи этого Mac их не читают. Nexus предлагает обновить драйвер, если изменились его код, параметры или подпись. Новый номер версии приложения сам по себе обновления драйвера не требует. Ссылку `nexus-send://` Nexus принимает только от своего расширения Finder.
- Виртуальный монитор использует частный API macOS. Если в новой версии macOS его не станет, страница Virtual display скажет, что монитор добавить нельзя. Монитор живёт, пока его показывают: закрыли окно на другом компьютере — монитор пропал, окна вернулись на экраны Mac.
- Локальный сервер Nexus Web хранит сертификат центра (`web/ca.json`, закрытый ключ запечатан в связке ключей), список браузеров с хэшами ключей (`web/clients.json`) и выбор включения (`web/preferences.json`) в `~/Library/Application Support/Nexus/web/`. Удаление папки `web/` при выключенном сервере выпускает новый сертификат, и его нужно установить на браузерах заново.

## English

### What it is

The Nexus app for Mac: a SwiftUI window and a menu-bar icon. The network, trust, and files go through the Rust core ([nexus-core](../nexus-core)) over `NXS1`. Project overview: [README.md](../README.md).

### What it does

- **Devices.** The list comes from the core (mDNS `_nexus._tcp`) and from Bluetooth. The Devices section shows this Mac, your devices as cards with their battery, Add device (the devices waiting to be confirmed on this network or nearby), and Blocked. A card opens the device's page: model, system, battery, whether and how it is online (LAN, Nexus Direct, BLE), the Find and Files tiles and the phone's sound, camera, and microphone tiles (a computer shows Screen and Pointer instead), permissions (shared clipboard, the remote, notifications from Android, and for a computer the shared pointer and opening links — for each device on its own), Remove, and Block. A new pairing is confirmed with Touch ID or the Mac password. Both devices ask for the confirmation and show the same six-digit pairing code; allow on both only if the codes match. Blocking a confirmed device ends the pairing and hides you from its lists once the block is delivered over the network. This requires an updated Nexus on both devices.
- **Unpairing devices.** Removing a confirmed device unpairs the two devices. If the other device is offline or Nexus is closed, Nexus keeps the revocation and delivers it when the two apps can reach each other again. To pair again, confirm the devices again.
- **Files.** One or more files and a folder, both ways. Saves to Downloads or a chosen folder. Size and SHA-256 checks, cancel, and rejection of names such as `../../file`. A received file has Show in Finder, which opens Finder on it.
- **Clipboard** with a trusted computer, an iPhone, and an Android phone: text and photos. A copied file is not sent as a photo: only a single picture file goes as a photo, and other files go through File transfer. The history shows the source device and time. Delete an entry or clear the whole list. Copy puts an entry on the local clipboard and, while sync is on, sends it to reachable trusted devices.
- **Remote desktop** with a Windows PC or Linux both ways: the Mac shares its screen or views the other computer. HEVC picture, mouse and keyboard control. Trusted iPads and Android tablets can also view and control the Mac once its screen is shared.
- **Virtual display** with a Windows or Linux PC both ways. The Mac gets one more monitor that the other computer shows full screen, or the Mac becomes its monitor. The private `CGVirtualDisplay` makes the monitor, with no driver. It has the viewer's screen size and runs at 60 or 120 Hz. While the Mac shows another computer's monitor, its own Mac pointer is hidden over it: the other computer's pointer is already in the picture. Press Control-Option-Shift-D to leave full screen, on any keyboard layout. An iPhone or an Android phone can be the display too: after Add Display the computer shows up on the phone's Media tab under Second display, and the phone shows the monitor in landscape, with touches as a mouse. On the Display tab the device menu lists the phones too, and shows whether a phone is the display now.
- **Shared pointer** with a Windows PC or Linux: the mouse and keyboard move past the screen edge. Under Arrangement, Find out myself lets the pointer leave by either side, as before, or you say whether the other computer stands on the left or on the right: then the pointer leaves only by that side. The choice is shared: the PC shows it mirrored (On the left here is On the right there), and the latest choice on either computer changes it on both, even while the pointer itself is off. A file or folder can be dragged to the other computer with the pointer and dropped into any app under it. A file on the PC's screen can be brought back too.
- **Phone microphone.** From an iPhone or Android phone: a level meter and the Nexus Microphone input for other apps. The sound is not played through the speakers.
- **Phone camera in OBS.** The Nexus Camera source, 1920×1080 at 60 fps. The plug-in sits in the bundle and Settings › Drivers and plug-ins installs it, next to the Nexus Microphone driver; no password is needed. There is no system camera for other apps: that needs a paid Apple Developer Program membership, so the Remote camera item is hidden in the menu.
- **Find device.** The Mac beeps on another device's command and rings other devices (Play Sound on the device's page). The command goes over Bluetooth and over the network.
- **Activity handoff.** A link or text to another device, including the front tab of Safari, Chrome, Arc, or Edge (the Activity handoff page and the menu-bar menu). A link from the iPhone opens in the Mac's browser; text goes to the clipboard. The Recent list keeps the last 5 links and texts and is still there after a restart. Delete individual entries or clear the whole list. Open a link again or copy any entry from the list.
- **Remote control.** An iPhone or an Android phone is this Mac's remote: lock, sleep, display sleep, shut down, volume, Mute, and media keys for any player. Shut down works as the Apple menu does: apps may ask to save first, and macOS asks once whether Nexus may control System Events. Settings › Phone remote turns the remote on and off. Granting remote control to a trusted iPhone or Android phone also allows pointer and keyboard input on the unlocked Mac. To switch desktops with a swipe, enable Control + Left/Right Arrow in Keyboard → Keyboard Shortcuts → Mission Control. Pinching with two fingers on the trackpad smoothly magnifies content around the pointer in Mac apps that support trackpad pinch gestures.
- **The phone's photos, contacts, and calendar.** The Photos (thumbnails, Download brings the originals), Contacts (search, Call and Message), and Calendar (14 days) pages. They work with an iPhone and an Android phone while Nexus runs on the phone and the matching switch is on there.
- **Calls & Messages.** A number or a ready message goes to the iPhone, and Call and Send are tapped on the phone. Nexus can be chosen for `tel:` and `sms:` links.
- **Notifications.** A phone's notifications as banners and a list. The Mac only receives them. A one-time code from a text message is copied to the clipboard at once, ready to paste. The code stays out of clipboard history and clipboard sync, and after two minutes what was copied before comes back; Copy codes at once turns this off. A message from an Android phone whose app takes a typed answer can be answered with the Reply field in the banner or the Reply button in the list; an iPhone's notifications cannot be answered.
- **Lock when away.** Settings › Lock when away: the Mac locks when the chosen phone goes away (by its Bluetooth signal) and nobody has used the Mac for half a minute, as Dynamic Lock does on Windows.
- **Language.** Settings › Language: the system's, English, or Russian. It changes after Nexus restarts.
- **Sound on phone.** The Mac's sound plays on an iPhone or an Android phone, including headphones and with the screen off. The other way, the phone's sound (from the phone's Media tab: a broadcast on the iPhone, audio capture on Android) plays on the Mac. The "Mute this Mac while the phone plays" switch also works on a running stream: the sound is muted and comes back at once.
- **Presence.** The Mac says whether it is active, idle, or locked; confirmed devices show theirs.
- **Nexus Web (prototype).** The Nexus Web section (in the sidebar above Settings) turns on the local server for browsers on this network: it shows the local address and QR code, the one-time eight-digit code with a timer and New code, the certificate fingerprint, and the list of paired browsers with nine permissions (`device-info` is on by default, the rest are off), plus Disconnect and Revoke. A browser opens the HTTPS address on port 47624 after installing the local certificate once through the bootstrap address on port 47625 and entering the code; bypassing the certificate warning is not allowed. For now the browser has Overview, Devices, Files, Clipboard, Handoff, Notifications, Media, and Settings (each section appears as its permission is granted): the browser's state and permissions, the Mac's name and capabilities, PWA installation, language, theme, and disconnect; Devices shows the Mac and the browsers connected through Nexus Web, not every trusted device of the Mac; The clipboard is carried as text and PNG images: the browser sends text to a chosen trusted device or to the computer itself (the text then goes into its clipboard), shows the text and images that arrive, and the Handoff section sends a link or text to a device. A file goes through Files to the chosen device or to the computer itself (where it lands in the downloads folder) with progress, speed, cancel, and SHA-256; the browser upload resumes after a break, a device transfer starts over, and a browser transfer is limited to 8 GB. A file the computer received can be downloaded to the browser while the server runs. A phone's notifications are shown in the browser when the browser allows notifications. With the `device-control` permission the browser controls the Mac (lock, sleep, volume, media keys). The phone's and the browser's camera and microphone, and the Mac's sound, work both ways: the phone and browser give H.264 through WebCodecs and PCM through Web Audio, the browser becomes Nexus Camera and Nexus Microphone, and the Mac's sound plays in the browser. With the `screen` permission the browser watches the Mac's screen (H.264 720p–4K, 30–120 fps, adaptive quality drop; the main display is scaled to the chosen quality without creating an empty virtual monitor); with `remote-input` it controls the mouse, keyboard, touch, and stylus (Accessibility is required; without it the browser gets a message). The Nexus Web section shows when a browser uses the screen, input, camera, microphone, or sound, with a Stop button. Without WebCodecs/H.264 the page honestly says the screen or camera is unavailable. The server is off by default, remembers the choice across launches, works only on the local network, and does not go to the internet.
- **Feedback.** Settings › Feedback (in Settings): the address `nexus_app_feedback@proton.me`, Write an email (opens the mail app with a subject and the Nexus version), and Copy address. The app version is at the very bottom of Settings.
- **Support Nexus.** Settings › About: Boosty and Tribute open the donation pages in the browser.
- **Update.** Settings › About › Check for updates: Nexus goes to the internet (to `github.com`) only from this button and from Update. Update downloads the `.dmg`, checks the list's signature with the release key and the file's SHA-256, validates the new `Nexus.app` signature and checks that the signing identifier and "Nexus Release" certificate match (otherwise the Accessibility and Screen Recording permissions would be lost), and after Nexus quits moves the old app to the Trash and opens the new one. When Nexus was installed from the `.pkg` into `/Applications` as root, the administrator password is asked once. A build without the "Nexus Release" certificate does not update itself.
- **Nexus Direct (experimental).** With Bluetooth and Wi-Fi on, a nearby Mac, iPhone or iPad gets a direct route for files and commands automatically. On a trusted Android 10 or later device, open Devices › Nexus Direct and select this Mac. On Linux, select Nexus Direct on this Mac’s device card. Without a shared network, choose Confirm for a new Windows PC or select Nexus Direct on the card of a trusted PC detected over Bluetooth. The button is hidden when LAN is available or a direct connection is active. Windows creates a temporary Wi-Fi Direct access point that the Mac joins. Trusted devices try to connect automatically when Wi-Fi is free at both ends. The Mac asks before changing networks and tries to rejoin the previous one afterwards.

- **Do Not Disturb.** In Settings, enable Share Do Not Disturb to sync with trusted devices. When enabled, Nexus prepares and signs `Nexus Focus On`, `Nexus Focus Off`, and `Nexus Focus Status` to read the actual system Focus. Confirm adding the prepared shortcuts once in Shortcuts. If Nexus reports an error reading or changing Focus, select Set up Focus automatically. To sync with the iPhone, enable Share Across Devices in Apple Focus settings.

### Requirements

- macOS 14 or newer. An Apple silicon or an Intel Mac (Intel has its own `-Intel` build).
- Swift from the Command Line Tools (`xcode-select --install`). Full Xcode is optional.
- Rust ([rustup](https://rustup.rs)).
- For the camera: [OBS](https://obsproject.com) in `/Applications`.
- Nexus Direct with Windows needs Bluetooth LE on both devices and a free Wi-Fi Direct adapter that can host a group on the PC.

### Build

Install both Rust targets once, then build the universal app from `nexus-macos`:

```bash
rustup target add aarch64-apple-darwin x86_64-apple-darwin
./Scripts/package-app.sh
```

The script builds the app, core, and plug-ins for arm64 and x86_64, writes the bundle to `App/Nexus.app`, signs it, and installs the OBS plugin when OBS is present. The signature is, in order: `NEXUS_SIGN_IDENTITY`, the "Nexus Release" certificate, an Apple Development certificate, otherwise ad hoc. `./Scripts/make-signing-identity.sh` makes "Nexus Release" once: it is self-signed and stays in your keychain only. macOS ties permissions (Accessibility, Screen Recording, Microphone) to the signature. An ad-hoc signature is new with every build, so they would have to be granted again after each update; with one certificate they stay. The keychain still asks for the Mac password once after each update: a self-signed app has no Team ID, so the keychain remembers access per build. The script saves a copy of the certificate in `~/Documents`: keep it elsewhere, or the next release will be signed with another certificate. It quits a running Nexus before replacing it. The signed Nexus Microphone driver sits inside the bundle (`Contents/Resources/NexusMicrophone.driver`). The script installs it on this Mac itself, only when its code or signature changed, because a reinstall restarts the system audio. To force it: `NEXUS_MIC_REINSTALL=1 ./Scripts/package-app.sh`; to leave it alone and install it from the page, as on another Mac: `NEXUS_MIC_INSTALL=0 ./Scripts/package-app.sh`. The Rust core is statically linked into both architectures: the bundle does not point at the `target` folder and can be copied to another Mac with macOS 14 or later. `.cargo/config.toml` at the repository root builds the core for macOS 14.

Both the `Nexus-<version>.dmg` image and the `Nexus-<version>.pkg` installer support both architectures. To switch from a single-architecture build, install the universal version over it by hand. Subsequent updates on both types of Mac use the same disk image. Hardware HEVC encoding for remote desktop on Intel depends on the Mac's graphics (reliable with a T2 chip). The Nexus Web shell (`nexus-web/dist`) is prebuilt and embedded into the core; after changing `nexus-web/`, rebuild it (`npm ci && npm run build` in `nexus-web/`, Node.js is needed) before `cargo build -p nexus-ffi --release` or `./Scripts/package-app.sh`.

### Install and run

```bash
open ./App/Nexus.app
```

A build from GitHub is not notarized by Apple, so macOS will not open it at first. Once, do one of these:

- open Nexus, close the warning, then go to System Settings → Privacy & Security and click Open Anyway at the bottom (on macOS 15 and later, Open in the context menu no longer does this);
- or in Terminal: `xattr -dr com.apple.quarantine /Applications/Nexus.app`.

A build from source (`./Scripts/package-app.sh`) needs neither: it was not downloaded from the internet.

`./Scripts/build-pkg.sh` wraps the built bundle into an installer (run `./Scripts/package-app.sh` first): it writes `build/Nexus-<version>.pkg`, which installs Nexus into `/Applications`. The package itself is not signed (that needs a Developer ID Installer certificate), so on another Mac it is opened the first time the same way, with Open Anyway. The package does not install the Nexus Microphone driver into the system: it sits inside the app and the Phone microphone page installs it. To remove: Settings › About › Uninstall Nexus (see below).

The portable form is `Nexus.app` itself: it runs from any folder, even a USB stick, and installs nothing. A disk image is the easy way to hand it out: `./Scripts/build-dmg.sh` (also after `./Scripts/package-app.sh`) writes `build/Nexus-<version>.dmg` with `Nexus.app` and a link to Applications to drag it onto. The image is not signed or notarized either, so it is opened the first time with Open Anyway or `xattr -dr com.apple.quarantine` on the copied `Nexus.app`. Started straight from Downloads or from the image without that, Nexus runs from a temporary copy (App Translocation), and launch at login and the Finder entry may not stick, so put it where it will stay first. The Nexus Microphone driver and the OBS plug-in are installed from their pages, as usual. To remove: Settings › Uninstall Nexus, or drag `Nexus.app` to the Trash.

For development, build the core with `cargo build -p nexus-ffi --release` from the repository root, then run `swift run Nexus` from `nexus-macos`. `./Scripts/package-app.sh` builds the OBS plug-in into the bundle (`Contents/Resources/nexus-camera.plugin`) and installs it at once when OBS is there. When OBS came later, Settings › Drivers and plug-ins › Install or `./Scripts/install-obs-plugin.sh` installs it.

The camera in OBS:

1. Quit OBS completely and open it again: Nexus Camera is listed only after the restart.
2. In Nexus open Media › Camera, pick the phone in the toolbar, and press Start on the camera row.
3. In OBS: Settings → Video, base resolution `1920×1080`, frame rate `60`.
4. In the scene: Sources → + → Nexus Camera. The source stays black until the phone is sending video.

To uninstall, open Settings › About › Uninstall Nexus. The window lists what this Mac has and asks for the administrator password once: Nexus Microphone (sound in every app stops for a second), the `.pkg` receipt, launch at login, the OBS plug-in, the data in `~/Library/Application Support/Nexus`, and the macOS preferences and permissions. The box "Also remove the device key and the list of trusted devices" is on by default: the Mac then has to be paired with the others again. Then `Nexus.app` goes to the Trash and Nexus quits. If you only drag `Nexus.app` to the Trash, a background task removes Nexus Microphone: it asks for the password a minute later.

### Tests

`swift test` does not work here: the Command Line Tools have no XCTest. The tests are separate programs:

```bash
swift run nexus-bridge-tests      # the core bridge
swift run nexus-file-tests
swift run nexus-pointer-tests
swift run nexus-rd-tests
swift run nexus-vd-tests        # virtual display
swift run nexus-update-tests    # update: the app swap in a temporary folder
swift run nexus-uninstall-tests # uninstall: the whole list in a temporary home folder
swift run nexus-handoff-tests   # and likewise notifications, calls, messages, device-control,
                                # media-control, presence, photos, contacts, calendar, streaming
```

`Package.swift` lists every test target: `nexus-*-tests`.

The Nexus Web model tests (`WebTests`) are an XCTest target, like `RemoteInputTests` and `QuietModeTests`; with Xcode installed they run with `swift test --filter WebModelTests`, while with the Command Line Tools alone they do not build. `swift run nexus-web-tests` checks the H.264 encoder and screen capture on a fake frame source, key mapping, input clamping and release, and the browser camera/microphone sinks. The Nexus Web server is checked from the repository root: `cargo test -p nexus-web`.

To check Direct on a paired Mac and PC, run `swift run nexus-direct-tests --radio` alongside the [other computer’s test](../nexus-windows/README.md#tests). Each computer needs exactly one trusted peer of the other platform. This checks BLE and the temporary group on the PC. The Mac stays on its network.

### First launch

- macOS asks for Local Network and Bluetooth. Changing networks for Nexus Direct may need Location access to read the current Wi-Fi name. If the name is unavailable, Nexus leaves the connection alone.
- The BLE badge for a Windows or Linux computer also updates when the PC sends its presence directly to the Mac over Bluetooth.
- The login keychain may ask for the Mac password, because the app reads its own device key. "Always Allow" remembers the choice until the next Nexus update; after an update the keychain asks once more. An update does not reset Accessibility or Screen Recording.
- Remote desktop, the virtual display, and Sound on phone need Screen & System Audio Recording; controlling this Mac, the shared pointer, the phone trackpad, and remote media keys need Accessibility.
- Phone microphone: the Phone microphone page offers Install Nexus Microphone (or Update, when a newer Nexus carries a newer driver). macOS asks for an administrator password once: the driver is copied into `/Library/Audio/Plug-Ins/HAL`, and the system audio restarts for a moment.
- Send Browser Tab asks once to control Safari or Chrome. Notifications from other devices ask for notification permission.
- Nexus Web is off by default. In the Nexus Web section (above Settings) turn the server on and open the bootstrap address (HTTP, port 47625) on the device with the browser, or scan the QR code. Download the certificate and install it as a trusted root (in the current user's keychain with trust, or in a browser that trusts the system store), compare the fingerprint with Certificate fingerprint in Nexus, then open the HTTPS address (port 47624) and enter the code from the Mac. Do not bypass the browser's certificate warning. If the macOS firewall asks about incoming connections for Nexus, allow ports 47624 and 47625.
- The build is not sandboxed and not signed by Apple: Bonjour and inbound TCP work without a paid developer profile.

### Good to know

- The window's sidebar has six sections — Devices, Share (Files, Clipboard, Handoff), Screen (Remote desktop, Display, Pointer), Phone (Notifications, Calls, Phone data), Media (Sound, Camera, Microphone), and Settings — and under them My devices: your devices with their battery, each opening its own page. A section's tabs are a segmented control at the top of the page, with the device menu at the right of the toolbar: it lists only devices online (in Files also unconfirmed ones nearby that can take files), the device is picked once per section and every tab works with it; Media has three tabs: Sound — this Mac's sound on the other device and the other device's sound here, Camera — the phone's or computer's camera, Microphone — the phone's or computer's microphone into Nexus Microphone; a computer in the Media menu also sends this Mac its own camera and microphone (and this Mac sends its own to it) when asked; and Phone data has one more switch on the page (Photos, Contacts, Calendar). The Coming later group shows only while it holds a stub. In Files, files can be dropped on the area or pasted with ⌘V: files copied in Finder go to the device from the menu. The Mac name, launch at login, the save folder, Remote control, drivers and plug-ins, feedback, and the log (the last group) are in Settings: the row pinned to the bottom of the sidebar, as on Windows and Linux; Nexus → Settings… (⌘,) opens it too.
- The Settings overview groups the Mac name, launch at login, language, and incoming files folder. The phone remote, Lock when away, and the microphone and camera installers open on their own pages. Updates, feedback, support, and the log are under About.
- Settings › Sections in the Nexus window lets you hide Share, Screen, Phone, and Media or choose individual features, for example to keep only the virtual display in Screen or only Sound in Media. A hidden feature also leaves the tiles on a device's page. Everything is shown by default. Devices and Settings are always available. Changes apply immediately and are saved on this Mac. Hiding pages changes the interface only. Background services and active sessions keep running.
- The window opens at its smallest size (1003×653) and gets no smaller. A launch by hand shows the Nexus animation for about a second before the app; a login launch, reopening a Nexus that already runs, and the window coming back from the Dock show none.
- A login launch does not open the window; Nexus stays in the menu bar.
- The other side for a check can be a Windows PC or the `nexus` command from the root ([README.md](../README.md#core-and-cli)). There is also a check without the window: `swift run nexus-cli listen --dir ~/Downloads` and `swift run nexus-cli send --host 127.0.0.1 --port <port> ~/some-file`.
- Files dragged with the pointer wait in `~/Library/Application Support/Nexus/pointer-drop` and are removed after an hour.
- The files through which Nexus hands sound to the Nexus Microphone driver belong to the user who installed the driver and to the coreaudiod group: other users of this Mac cannot read them. Nexus offers to update the driver when its code, settings, or signer change. A new app version alone needs no driver update. Nexus takes a `nexus-send://` link only from its own Finder extension.
- The virtual display uses a private macOS API. If a later macOS drops it, the Virtual display page says a monitor cannot be added. The monitor lives while it is shown: when the window on the other computer closes, the monitor goes and windows move back to the Mac's screens.
- The local Nexus Web server keeps the CA certificate (`web/ca.json`, the private key sealed in the keychain), the browser list with credential hashes (`web/clients.json`), and the on/off choice (`web/preferences.json`) in `~/Library/Application Support/Nexus/web/`. Removing the `web/` folder while the server is off issues a new certificate, which then has to be installed on the browsers again.
