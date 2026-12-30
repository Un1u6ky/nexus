# Nexus для Linux · Nexus for Linux

[Русский](#русский) · [English](#english)

## Русский

### Что это

Приложение Nexus для Linux на C++ и Qt 6. Слева в окне боковая панель из шести разделов, как на Mac и Windows: Устройства, Обмен, Экран, Телефон, Медиа и внизу Настройки, под ними «Мои устройства». Над страницей заголовок раздела, справа одно меню устройства раздела (только устройства в сети, в Files ещё неподтверждённые рядом, которым можно отправить файлы), под ним вкладки; раздел помнит вкладку и устройство между запусками. Окно открывается короткой заставкой (кроме автозапуска). Тема светлая или тёмная, как в GNOME (Настройки › Внешний вид), и меняется сразу вслед за системой; на Wayland шапку и края окна Nexus рисует сам, в той же теме. Nexus запускается в одном экземпляре: второй запуск (из меню, из «Файлов» или по ссылке `tel:`) передаёт своё уже запущенному, даже пока тот ещё стартует. Есть значок в трее и русский язык. Сеть, доверие и файлы идут через Rust-ядро ([nexus-core](../nexus-core)) по `NXS1`. Проверено на Ubuntu 24.04 с GNOME на Wayland. Общее описание проекта: [README.md](../README.md).

### Что умеет

- **Разделы в окне Nexus.** В настройках можно скрыть «Обмен», «Экран», «Телефон» и «Медиа» целиком или выбрать отдельные вкладки и функции. «Устройства» и «Настройки» доступны всегда. Выбор сохраняется после перезапуска. Имя ПК, автозапуск, папка входящих файлов и язык находятся на первом экране настроек. Ниже одним списком идут разделы окна, пульт с телефона, блокировка при уходе и драйверы. Отдельная строка «О программе» открывает обновления, поддержку, обратную связь, журнал и удаление Nexus.

- **Устройства.** Этот ПК, «Мои устройства» карточками (статус, LAN/Nexus Direct/BLE, заряд), «Добавить устройство» с ждущими подтверждения и «Заблокированные». На странице устройства — присутствие (активен, в фоне, заблокирован), «Найти», «Файлы», «Камера» и «Микрофон» или «Экран» и «Курсор», «Разрешения» (общий буфер, пульт и уведомления у телефона, общий курсор и ссылки у компьютера), «Убрать» и «Заблокировать». Раздел «Соединение» показывает маршрут (LAN или Nexus Direct), последнюю измеренную задержку ping и число возобновлённых передач; кнопка «Проверить соединение» измеряет задержку. Неподтверждённое устройство рядом только по Bluetooth можно подтвердить кнопкой «Подтвердить» без общей сети. Новое сопряжение подтверждается паролем пользователя через polkit. Подтверждение спрашивают оба устройства, и оба показывают один и тот же шестизначный код сопряжения; разрешайте на обоих, только если коды совпали. Блокировка подтверждённого устройства разрывает сопряжение и скрывает вас из его списков после доставки по сети. Для этого Nexus должен быть обновлён на обоих устройствах.
- **Отвязка устройств.** При удалении подтверждённого устройства Nexus разрывает сопряжение на обоих устройствах. Если второе устройство выключено или Nexus закрыт, отзыв сохраняется до следующей встречи в сети. Для повторного сопряжения снова подтвердите устройства.
- **Файлы** в обе стороны с компьютерами и телефонами: кнопками, перетаскиванием в окно и через Ctrl+V. Nexus подаёт короткие сигналы при начале отправки, входящем запросе и успешном завершении передачи. Принятый файл можно показать в «Файлах».
- **Буфер обмена** с Mac, Windows, iPhone и Android: текст и фото, с историей последних 10 копий. Скопированный файл как фото не уходит: только один файл-картинка отправляется как фото, остальные файлы идут через File transfer. В истории видны устройство-источник и время. Записи можно удалить по одной или очистить весь список. Кнопка «Копировать» кладёт запись в местный буфер и при включённой синхронизации отправляет её доступным доверенным устройствам.
- **Удалённый стол** с Mac и Windows в обе стороны. Linux отдаёт экран в HEVC, 60 или 120 к/с, монитор выбирается из списка, и принимает мышь и клавиатуру. Доверенный iPad также может смотреть экран и управлять ПК. Курсор идёт отдельно от картинки и двигается у зрителя, даже когда экран стоит. Частоту 60 или 120 можно сменить, не прекращая показ. Подтверждённый компьютер подключается без вопроса.
- **Общий курсор и клавиатура** с Mac и Windows. «Расположение» на вкладке Курсор: «Определять самому», «Слева» или «Справа» — при выбранной стороне курсор уходит только с этого края. Курсор уходит с левого или правого края основного монитора. Файл из Files можно унести курсором на другой компьютер. Файл, принесённый курсором с другого компьютера, сохраняется в папку загрузок, и Files открывается на нём.
- **Медиа › Камера.** Картинка с телефона или другого доверенного компьютера в окне Nexus и в других программах как камера Nexus Camera. Linux также передаёт свою веб-камеру на другой компьютер. «Остановить» сразу убирает картинку.
- **Медиа › Микрофон.** Микрофон телефона или компьютера в других программах как источник Nexus Microphone, со шкалой уровня. Linux может отдавать свой системный микрофон другому компьютеру.
- **Nexus Direct.** Сначала подтвердите устройства в общей сети. Когда общей сети нет, отправьте файл со страницы «Файлы», нажмите «Nexus Direct» в карточке устройства, запустите камеру или микрофон доверенного телефона рядом по Bluetooth или выберите компьютер на вкладках «Удалённый стол» и «Монитор»: подключение начнётся само, под строкой будет «Подключение», а затем откроется медиа или экран. Подтвердите запрос на втором устройстве. Для Mac, iPhone и iPad сеть создаёт Linux, для Windows — ПК с Windows. Между двумя Linux роль зависит от доступных адаптеров. Android 10 и новее обычно создаёт сеть сам, а при отсутствии Wi-Fi Direct может попросить об этом Linux. Обновите Nexus на обоих устройствах. Если свободного адаптера нет, Nexus спросит разрешение сменить сеть и после сеанса попробует восстановить прежнюю. Сеанс завершается по кнопке «Отключить Nexus Direct» или через две минуты простоя.
- **Найти устройство.** Linux пищит по команде с другого устройства и сам вызывает звук на другом. Команда идёт по Bluetooth и по сети.
- **Сведения об устройствах.** Модель, система и батарея этого компьютера и доверенных устройств в разделе «Устройства» и на странице каждого устройства.
- **Блокировка при уходе.** Компьютер блокируется, когда выбранный телефон уходит, как динамическая блокировка Windows. Перед блокировкой Nexus закрывает свои открытые меню (иначе GNOME пишет «Не удалось заблокировать») и проверяет, что экран заблокирован. iPhone, сопряжённый для уведомлений, слышен по Bluetooth и при свёрнутом Nexus.
- **Пульт (Remote control).** Доверенный iPhone или телефон на Android блокирует этот компьютер, усыпляет его или экран, выключает его через logind, меняет громкость и нажимает пуск, следующий и предыдущий трек. Выключается одним переключателем.
- **Сенсорная панель телефона.** Разрешите пульт для телефона в Nexus и разблокируйте рабочий стол. На телефоне выберите этот ПК на вкладке «Пульт» и откройте «Сенсорная панель». Если Linux запросит доступ к мыши и клавиатуре, подтвердите его на ПК. В GNOME и KDE Plasma свайп тремя пальцами влево переключает на следующий рабочий стол, вправо — на предыдущий. Тап тремя пальцами — средний клик. На Linux с доступом к `/dev/uinput` при запуске Nexus щипок приближает содержимое под курсором в приложениях с поддержкой жестов тачпада. Доступные при вводе символы зависят от раскладки и среды рабочего стола.
- **Продолжение (Activity handoff).** Ссылка или текст на другое устройство и с него: ссылка открывается в браузере, текст ложится в буфер. Последние пять записей остаются в списке. Записи можно удалить по одной или очистить весь список. Ссылку из списка можно снова открыть, а любую запись — скопировать.
- **Виртуальный монитор.** Этот компьютер получает ещё один монитор, который другой компьютер показывает на весь экран, 60 или 120 Гц, или сам становится монитором другого компьютера. Свой монитор добавляется только в GNOME на Wayland. Монитором может быть и iPhone или телефон на Android: после Add Display компьютер появляется на телефоне во вкладке Media, в разделе Second display, и телефон показывает монитор в альбомной ориентации, касания работают как мышь. На вкладке Display телефоны тоже есть в меню устройств: там видно, показывает ли телефон монитор сейчас.
- **Медиа › Звук.** Звук этого компьютера играет на другом компьютере или телефоне, а звук другого устройства — здесь. Один поток в одну сторону, с переключателем отключения местного звука.
- **Фото, контакты и календарь телефона.** Сетка фото с загрузкой оригиналов в папку для файлов, контакты с поиском (остаются на диске, когда телефона нет рядом), календарь на две недели.
- **Телефон › Звонки и сообщения.** Входящий звонок виден и в отдельном окне, даже когда Nexus свёрнут. Окно можно закрыть без отклонения звонка или отключить переключателем в блоке Phone headset. Журнал звонков и «Сообщения» по умолчанию свёрнуты и раскрываются кнопкой. На странице остаются имя или номер, таймер и доступные действия: ответить, отклонить, завершить разговор, выключить микрофон, удержать звонок или открыть клавиатуру. Для звонков в приложениях Android кнопки зависят от уведомления приложения. Здесь же блок **Phone headset**: включите «Использовать этот компьютер как гарнитуру телефона» и выберите сопряжённый телефон справа; переключатель окна звонка находится внизу этого блока. Компьютер подключается к нему как Bluetooth-гарнитура Hands-Free через BlueZ и PipeWire (нужен PipeWire 1.4 или новее со службой Telephony), звонок можно принять, отклонить или завершить, а его звук идёт в динамики и микрофон компьютера. Пока гарнитура не подключена, звук остаётся на телефоне. Закрытие Nexus возвращает звук телефону.
- **Журнал и SMS.** С разрешения Android можно перезвонить из журнала, читать переписку и отправлять SMS через телефон. «Доставлено» появляется только после отчёта о доставке. История сохраняется на компьютере после перезапуска. Для iPhone доступна только местная история Nexus. Набор номера и отправку черновика подтверждают на iPhone. Открыть черновик можно и на Android без прямой отправки SMS. Ссылки `tel:` и `sms:` можно открывать в Nexus.
- **Уведомления.** Уведомления iPhone (по Bluetooth, ANCS) и телефона на Android показываются на странице и как уведомления рабочего стола; одноразовый код (по тому же правилу, что на Mac и Windows) сразу копируется и стоит в заголовке уведомления с кнопками «Копировать» и, в GNOME, «Вставить», которая печатает код в окно с курсором ввода; у звонка с iPhone — «Ответить» и «Отклонить». Код не попадает в историю буфера и не уходит на другие устройства через синхронизацию буфера, а через две минуты в буфер возвращается то, что было до него; выключается переключателем «Сразу копировать коды». На сообщение с телефона на Android, у которого приложение даёт ответ текстом, можно ответить в карточке на странице: «Ответить», поле ввода и «Отправить». Беззвучные уведомления iPhone (включён режим фокусирования) тоже всплывают.
- **Не беспокоить (Quiet mode).** Режим и его синхронизация управляются в самом верху вкладки «Телефон › Уведомления». В GNOME режим «Не беспокоить» синхронизируется с другими доверенными устройствами, на которых включена эта функция. Пока Nexus работает и Bluetooth включён, с доверенными iPhone и iPad доступна двусторонняя синхронизация и по Bluetooth LE.
- **Поделиться через Nexus.** Правый щелчок по файлу в «Файлах» отправляет его на выбранное устройство.
- **Nexus Web (PWA).** Раздел Nexus Web (в боковой панели над настройками) включает локальный сервер для браузеров в этой сети: локальный адрес и QR-код, одноразовый восьмизначный код с таймером и кнопкой «Новый код», отпечаток сертификата, список сопряжённых браузеров с восемью разрешениями (`device-info` включено по умолчанию, остальные выключены), «Отключить» и «Отозвать»; список и статус подключения обновляются каждую секунду. Браузер открывает HTTPS-адрес на порту 47624 после однократной установки локального сертификата через bootstrap-адрес на порту 47625 и ввода кода; обходить предупреждение о сертификате нельзя. В браузере доступны «Устройства» (обзор компьютера, браузеры и разрешения), «Обмен» (вкладки «Файлы», «Буфер», «Продолжение»), «Медиа», «Показ экрана», «Пульт» (тачпад и управление компьютером вместе) и последние «Настройки» (разделы появляются по мере выданных разрешений): имя и возможности ПК, установка PWA, язык, тема, папка загрузок (через File System Access API, где доступно; на телефоне или планшете можно выбрать место сохранения через системное меню «Поделиться», если браузер поддерживает передачу файлов) и отключение; «Устройства» показывают ПК и браузеры, подключённые через Nexus Web, а не все доверенные устройства ПК, и обновляют список опросом. В «Медиа», «Показе экрана» и «Пульте» выбирается онлайн-компьютер Windows, Mac или Linux: браузер передаёт камеру и микрофон выбранному ПК, смотрит его экран и управляет им. Буфер обмена передаётся как текст и PNG-изображения: браузер отправляет текст сразу на все видимые устройства онлайн, включая сам компьютер (тогда текст попадает в его буфер), показывает полученные текст и изображения и вставляет текст кнопкой. В «Файлах» и «Продолжении» выбираются только устройства онлайн. Handoff отправляет ссылку или текст на устройство или браузер и хранит историю отправленного. Файл через Files уходит выбранному устройству или компьютеру (там ложится в папку загрузок) с прогрессом, скоростью, отменой и SHA-256; загрузка из браузера возобновляется после обрыва, передача на устройство начинается заново, предел браузерной передачи 8 ГБ. Полученное компьютером можно скачать в браузер, а при выбранной папке загрузок файл сохраняется прямо в неё. При разрешении `device-control` браузер управляет ПК (блокировка, сон, громкость, медиаклавиши) и показывает громкость и состояние звука в «Пульте» и «Медиа». Камеру и микрофон браузера, а также системный звук ПК можно использовать в браузере (микрофон запрашивается прямо по нажатию, ошибки браузера и разрешений различаются; звук ПК по умолчанию отключается на самом ПК на время прослушивания), а когда браузер передаёт камеру или микрофон, в нативном разделе Nexus Web видно активность и есть кнопка «Остановить». При разрешении `screen` страница предлагает режим «Удалённый рабочий стол» (экран ПК (H.264 через FFmpeg) с управлением мышью и клавиатурой при разрешении `remote-input` через портал/libei) или «Виртуальный монитор» (отдельный монитор для просмотра), без двух независимых флажков; без WebCodecs/H.264 страница честно сообщает об этом. Сопряжённый браузер показывается в нативном Nexus как устройство web и может получать файлы, буфер и Handoff; в браузере есть раздел «Пульт» с тачпадом, скрытой клавиатурой и управлением компьютером, тачпад с исправленными касанием и системными жестами, скрытая клавиатура без показа набранного текста и вставка из буфера кнопкой. Сервер выключен по умолчанию, запоминает выбор между запусками, работает только в локальной сети и в интернет не ходит.
- **Трей.** Значок Nexus в области уведомлений: открыть окно, отправить файлы, выйти. Закрытое окно прячется в трей, Nexus продолжает работать. Запущенный при входе Nexus сразу остаётся в трее.
- **Русский язык.** Язык следует системе; в настройках можно выбрать «Как в системе», English или Русский.
- **Обратная связь.** Settings › Feedback (в Settings): адрес `nexus_app_feedback@proton.me`, кнопки «Написать письмо» (открывает почту с темой и версией Nexus) и «Скопировать адрес». В самом низу настроек написана версия приложения.
- **Поддержать Nexus.** Settings › About: кнопки Boosty и Tribute открывают страницы донатов в браузере.
- **Обновление.** Settings › About › «Проверить обновления»: Nexus выходит в интернет (на `github.com`) только по этой кнопке и по «Обновить». AppImage скачивает новый файл рядом с собой, проверяет подпись списка и SHA-256, встаёт на место старого и перезапускается, root не нужен. Пакет `.deb`, `.rpm` или Arch ставится через `pkexec /usr/lib/nexus/install-update` с паролем администратора: помощник сам, от root, ещё раз проверяет подпись, версию и SHA-256 и зовёт `apt-get`, `dnf` или `pacman`. Если пароль не дали, показывается команда для терминала. Сборка из исходников только сообщает о новой версии.

### Что нужно

- Linux с GNOME (Mutter) на Wayland: экран и ввод идут через Mutter. В других средах — через xdg-desktop-portal.
- Qt 6, CMake, компилятор C++ и пакеты из `Scripts/install-deps.sh`: FFmpeg, PipeWire, libei, OpenSSL, Avahi, libsecret, v4l2loopback.
- BlueZ и PipeWire 1.4 или новее со службой Telephony — для режима телефонной гарнитуры (HFP). В Ubuntu 24.04 штатный PipeWire старее, поэтому там блок Phone headset честно сообщает, что служба недоступна.
- Rust ([rustup](https://rustup.rs)).
- Для сборки пакета: [nfpm](https://nfpm.goreleaser.com/install/). Чтобы просто установить Nexus из готового пакета, ничего из этого не нужно.
- Для аппаратного HEVC: драйвер NVIDIA (NVENC) или Mesa с VA-API (AMD, Intel). Без них экран кодирует процессор (x265). Для передачи своей веб-камеры нужна камера V4L2 и кодировщик H.264 в FFmpeg (libx264 или libopenh264).

### Сборка

Один раз поставьте зависимости (спросит пароль sudo):

```bash
./nexus-linux/Scripts/install-deps.sh
```

Скрипт ставит пакеты, модуль камеры v4l2loopback, правило polkit для подтверждения сопряжения и увеличивает буфер UDP. При включённом Secure Boot Ubuntu попросит придумать пароль MOK: после перезагрузки на синем экране выберите Enroll MOK и введите его.

Потом ядро, из корня репозитория, и окно:

```bash
cargo build -p nexus-ffi --release
cd nexus-linux
cmake -S . -B build
cmake --build build
```

Окно линкует `target/release/libnexus_ffi.a`. Программа — `nexus-linux/app/Nexus`. Собирается только на Linux.

Оболочка Nexus Web (`nexus-web/dist`) уже собрана и встраивается в ядро; после правок в `nexus-web/` пересоберите её (`npm ci && npm run build` в `nexus-web/`, нужен Node.js) до сборки ядра.

Сборка сама закрывает Nexus, запущенный из этой папки (`app/Nexus`), прежде чем заменить его, как сборка Windows: `Scripts/close-running.sh` шлёт ему SIGTERM, и он выходит как из меню трея; Nexus из другой папки не трогается. Новый Nexus после сборки запускается вручную.

#### Пакет: .deb, .rpm и Arch

Установщик собирается одной командой из `nexus-linux` (нужны те же зависимости, Rust и nfpm):

```bash
./Scripts/build-package.sh
```

Скрипт сам узнаёт формат по `/etc/os-release`; его можно указать: `deb`, `rpm` или `archlinux`. Он собирает ядро и окно в Release в своей папке `build-package/` (`app/Nexus` не трогается) и кладёт пакет в `dist/`: `nexus_<версия>-1_amd64.deb`, `nexus-<версия>-1.x86_64.rpm` или `nexus-<версия>-1-x86_64.pkg.tar.zst`. Всё, что входит в пакет, описано в `packaging/nfpm.yaml`: программа `/usr/bin/nexus`, ярлык и значки, действие polkit для сопряжения, настройки Nexus Camera (v4l2loopback) и буферы UDP для удалённого стола. После установки пакет сразу загружает камеру и применяет буферы. Зависимости .deb берутся из `dpkg-shlibdeps`, у .rpm это имена библиотек, у Arch — библиотеки с их старшей версией (`libavcodec.so=61-64`), как пишет makepkg, а прочее — имена пакетов; расширение «Файлов» и XWayland идут рекомендованными пакетами. Модуль камеры .deb не тянет сам: Ubuntu поставляет v4l2loopback подписанным вместе с ядром, а сборка через DKMS при Secure Boot требует ключ MOK. В пакет входит и `/usr/lib/nexus/install-extra` (в исходниках `packaging/install-extra.sh`): кнопки «Установить» в Настройках › «Драйверы и плагины» запускают его через `pkexec`, и он ставит модуль камеры или расширение «Файлов» менеджером пакетов этой системы.

Каждый пакет собирается на своём семействе дистрибутивов: `.deb` — на Ubuntu или Debian, `.rpm` — на Fedora, пакет Arch — на Arch или Manjaro. Программа линкуется с библиотеками той системы, а версии FFmpeg везде разные, поэтому пакет, собранный на другой системе, там не установится. Скрипт и не соберёт пакет чужого формата: пакет Arch, собранный на Ubuntu, встал бы на Manjaro, но не запустился бы без `libavcodec.so.60`. `.deb`, собранный на Ubuntu 24.04, подходит для Ubuntu 24.04 и систем на ней (Linux Mint 22, Pop!_OS 24.04).

#### Портативная версия: AppImage

```bash
./Scripts/build-appimage.sh
```

Скрипт собирает ядро и окно в Release в своей папке `build-appimage/` и кладёт в `dist/` один файл `Nexus-<версия>-x86_64.AppImage`, который запускается без установки на большинстве нынешних дистрибутивов. В первый раз он скачивает в `build-appimage/tools` linuxdeploy, его плагин Qt и appimagetool. Внутри AppImage лежат Qt с плагинами Wayland и X11, FFmpeg и прочие библиотеки программы, `install-extra` и правило polkit для сопряжения. Не кладутся glibc, графические драйверы и PipeWire: PipeWire грузит свои плагины из папок той системы, где собран. `libva` (VA-API) берётся из системы, ведь драйверу видеокарты нужна `libva` не старее его самого, а копия из AppImage идёт в ход только там, где своей `libva` нет. Поэтому AppImage собирают на самой старой системе, где он должен работать: собранный на Ubuntu 24.04, он идёт на Ubuntu 24.04 и новее, Debian 13, Fedora 40 и новее, Arch и Manjaro. Среда выполнения статическая, ей нужен `fusermount3`, а не старый `libfuse2`.

### Установка и запуск

**Из пакета.** Двойной щелчок по `.deb` в «Файлах» открывает App Center, а `.rpm` — «Приложения» GNOME: «Установить», пароль, и Nexus появляется в списке приложений. В примерах ниже указаны имена файлов для версии 2.0 на x86_64. Используйте имя скачанного или собранного файла.

```bash
sudo apt install ./nexus_2.0.0-1_amd64.deb
```

```bash
sudo dnf install ./nexus-2.0.0-1.x86_64.rpm
```

```bash
sudo pacman -U nexus-2.0.0-1-x86_64.pkg.tar.zst
```

`apt` и `dnf` сами ставят нужные библиотеки и рекомендованные пакеты; `pacman` на Arch и Manjaro рекомендованные только показывает. Модуль камеры и расширение «Файлов», если их нет, ставятся кнопкой «Установить» в Настройках › «Драйверы и плагины»: она спрашивает пароль администратора и берёт пакет, подходящий системе (на Ubuntu — модуль из пакета ядра, на Manjaro — модуль для своего ядра, иначе `v4l2loopback-dkms`). Модуль камеры на Fedora лежит в RPM Fusion. Модуль, собранный через DKMS, при включённом Secure Boot попросит пароль MOK, как при сборке из исходников. Удалить: `sudo apt remove nexus`, `sudo dnf remove nexus` или `sudo pacman -R nexus`. Настройки и ключ устройства в домашней папке при этом остаются.

Nexus из пакета (`/usr/bin/nexus`) пользуется ярлыком пакета и убирает ярлык, оставшийся в домашней папке от запуска из исходников. Если потом снова запустить `app/Nexus`, он положит свой ярлык обратно, и меню будет открывать его.

**AppImage.** Ничего не ставится:

```bash
chmod +x Nexus-2.0-x86_64.AppImage && ./Nexus-2.0-x86_64.AppImage
```

Nexus сам кладёт ярлык в меню и включает автозапуск, указывая на этот файл, так что его лучше сразу положить туда, где он будет жить (например, `~/Applications`). Без пакета системе не хватает трёх вещей, и две из них ставятся из настроек с паролем администратора: правило polkit для сопряжения и дополнительные компоненты (модуль камеры и расширение «Файлов»). Кнопки установки находятся в «Настройки › Драйверы и плагины». Пока правила polkit нет, новое устройство подтверждается в диалоге Nexus. Третье — увеличенные буферы UDP для удалённого стола: без них экран работает, но на потерях может чаще подтормаживать. Удалить: удалить файл, ярлык `~/.local/share/applications/nexus.desktop` и автозапуск `~/.config/autostart/nexus.desktop`.

**Из исходников.**

```bash
./app/Nexus
```

Исполняемый файл — `app/Nexus`. При запуске Nexus сам кладёт под домашнюю папку ярлык (`~/.local/share/applications/nexus.desktop`) и значки, поэтому он появляется в списке приложений GNOME. Значки лежат в `assets/linux`. Второй запуск не открывает второе окно, а передаёт файлы или ссылку первому.

В настройках можно включить «Запускать вместе с Linux»: Nexus будет запускаться при входе сразу в трей, без окна. Там же «Блокировка при уходе»: телефон и включатель. Там же выбирается язык и включается «Поделиться через Nexus» в файловом менеджере.

Удаление: «Настройки › О программе › Удалить Nexus». Окно перечисляет, что есть на этом компьютере: пакет удаляется через `pkexec` и менеджер пакетов вместе с настройками Nexus Camera и правилом polkit (пароль спрашивается один раз), а без пароля — автозапуск, ярлык, «Поделиться через Nexus», `~/.local/share/nexus`, `~/.cache/Nexus` и AppImage. Пакеты, которые поставила кнопка «Установить» (v4l2loopback, расширение Files), остаются. Nexus, запущенный не из пакета (сборка или AppImage), не трогает правило polkit установленного пакета. Галочка «Удалить также ключ устройства и список доверенных устройств» включена по умолчанию и убирает ключ и из Secret Service. Если пароль не дали, окно показывает команду, которую можно выполнить в терминале.

### Тесты

```bash
ctest --test-dir build
```

У каждой возможности свой тест в `features/<имя>/Tests`. Им не нужен ни экран, ни Qt. Тесты `nexus-app/Tests/LaunchSplashTests.cpp` (CTest `nexus-app/splash`, когда играет заставка) и `nexus-app/Tests/SectionStateTests.cpp` (CTest `nexus-app/sections`) проверяет вкладки разделов и выбор устройства в меню раздела, `nexus-app/Tests/DevicePermissionsTests.cpp` (CTest `nexus-app/permissions`) — разрешения устройств и их JSON. Тесту общего курсора нужно собранное ядро. Тест `nexus-app/Tests/SessionTests.cpp` (CTest `nexus-app/session`) собирается с окном и тоже требует ядро и Qt: он закрывает Session посреди отправки и проверяет, что файл всё равно доходит. В CTest идут и два фаззера пакетов, экрана (`nexus_fuzz_desktop`) и курсора (`nexus_fuzz_pointer`), на случайных входах; `NEXUS_FUZZ_RUNS` задаёт число входов.

Только тесты, без Qt и медиапакетов, под ASan и UBSan:

```bash
cmake -S . -B build-san -DNEXUS_FEATURES_ONLY=ON -DNEXUS_SANITIZE=ON
cmake --build build-san && ctest --test-dir build-san
```

С clang и `-DNEXUS_FUZZ=ON` фаззеры собираются с libFuzzer: `build/nexus_fuzz_desktop -max_total_time=60`.

### Первый запуск

- Если включён брандмауэр, разрешите входящий TCP для Nexus, mDNS (UDP 5353), UDP 47623 (удалённый стол) и UDP 47621 (общий курсор). При включённом Nexus Web нужны ещё TCP 47624 (HTTPS) и 47625 (HTTP только для установки сертификата); сертификат ставится в браузере через bootstrap-адрес, отпечаток сверяется с Nexus, обходить предупреждение браузера нельзя.
- На Android в настройках Nexus откройте Share from this phone › Calls & messages и разрешите нужные функции: звонки, журнал и сообщения. Для звонков в приложениях нужен доступ к уведомлениям. На компьютере звонки и сообщения можно отключить отдельно в разрешениях каждого телефона.
- При первом включении общего курсора GNOME спросит разрешение на захват ввода.
- Для Nexus Direct нужны Bluetooth LE с BlueZ и адаптер Wi-Fi под управлением NetworkManager. Для создания сети адаптер должен поддерживать режим точки доступа. NetworkManager может раздавать интернет через эту сеть.
- Bluetooth должен быть включён, иначе Find device работает только по сети.
- Для режима телефонной гарнитуры (HFP) нужны PipeWire 1.4 или новее со службой Telephony, включённый Bluetooth и телефон, сопряжённый с этим ПК в системных настройках Bluetooth. Включите «Использовать этот компьютер как гарнитуру телефона» на вкладке «Телефон › Звонки и сообщения» и выберите телефон.
- Mac видит этот компьютер по BLE, даже если системная видимость Bluetooth в Linux выключена. Когда Linux читает данные присутствия Mac по BLE, он передаёт свои по той же связи.
- iPhone, сопряжённый для уведомлений, видит этот компьютер по BLE и звонит ему без Wi-Fi: по связи для уведомлений Linux пишет iPhone свои данные и ждёт звонок уведомлением.
- «Поделиться через Nexus» появляется в меню «Файлов» сразу, если стоит пакет `python3-nautilus` (его ставят пакет Nexus и `Scripts/install-deps.sh`); «Файлы» нужно перезапустить: `nautilus -q`. Без пакета пункт лежит в подменю «Сценарии», а в Настройках › «Драйверы и плагины» рядом с переключателем есть кнопка «Установить».
- Значок в трее на Ubuntu показывает расширение AppIndicator, оно включено из коробки. В чистом GNOME его нужно поставить.
- Для «Не беспокоить» на телефоне с Android включите Nexus › Настройки › Quiet mode и дайте доступ к режиму «Не беспокоить».
- Для уведомлений iPhone сопрягите iPhone в Настройках › Bluetooth системы, включите «Уведомления iPhone» на странице Notifications и разрешите уведомления на iPhone, когда он спросит. Заново сопряжённый iPhone Nexus подхватывает сам примерно за 15 секунд. Если не спросил: на iPhone Настройки › Bluetooth › ⓘ у этого ПК › «Показывать системные уведомления».
- Чтобы окно пароля при сопряжении было по-русски, ещё раз запустите `sudo Scripts/install-deps.sh`: он ставит действие polkit с русским текстом. Пакет Nexus ставит его сразу.

### Полезно знать

- Для проверки прямого маршрута в общей сети включите «Только Nexus Direct» на Linux в «Настройки › О программе › Настройки отладки» и на другом устройстве. Полностью перезапустите Nexus на обоих устройствах.

- Окно рисуется прямо в Wayland: через XWayland 23 с драйвером NVIDIA при наведении на миг всплывали старые кадры окна (другая страница). Буфер обмена и однопиксельные края экрана для общего курсора идут через отдельное соединение с XWayland без окна: GNOME на Wayland не показывает чужие копии буфера фоновым программам, а окно Wayland нельзя поставить у края экрана. В сеансе X11 всё работает через X, как раньше. Нужен пакет `qt6-wayland`.
- Super+Пробел GNOME забирает себе. Смена раскладки, пока окно удалённого стола впереди, переключает язык и на другом компьютере.
- На процессоре x265 даёт 20–40 к/с в 2560×1440. Для 60 к/с нужен NVENC или VA-API.
- Пока включён Share pointer, на левом и правом крае основного монитора стоит невидимая полоса шириной 1 пиксель: через неё Nexus узнаёт, какой файл уносят на другой компьютер.
- Файл с другого компьютера нельзя бросить прямо в приложение Linux: GNOME принимает такое перетаскивание, но сам файл не забирает. Поэтому он ложится в папку загрузок.
- Камера Nexus Camera — это `/dev/video42`. Микрофон Nexus Microphone есть, пока Nexus запущен.
- После установки драйвера NVIDIA Ubuntu может входить в сеанс X11. Удалённый стол работает и там, а свой виртуальный монитор Nexus добавляет только в сеансе Wayland («Ubuntu на Wayland» на экране входа). С автовходом экрана входа нет; тогда сеанс выбирает кнопка «Включить Wayland со следующего входа» на вкладке Экран › Монитор или команда `busctl call org.freedesktop.Accounts /org/freedesktop/Accounts/User$(id -u) org.freedesktop.Accounts.User SetSession s ubuntu-wayland` и перезагрузкой. В X11 GNOME иногда перестаёт присылать кадры экрана на пару секунд.
- Экран берётся с видеокарты (DMA-BUF), и на NVIDIA кадр переводится в NV12 и кодируется там же: на RTX 3070 в 2560×1440 это 0,35 мс на перевод и 2,3 мс на кодирование. GNOME не отдаёт кадры чаще частоты монитора и теряет часть кадров на самой частоте: на мониторе 60 Гц выходит 40–48 к/с, на 120 Гц и выше — ровные 60. Для 120 к/с монитор должен работать на 240 Гц (Параметры › Дисплеи). Виртуальный монитор получает ровно выбранную частоту, 60 или 120 Гц. `NEXUS_DESKTOP_SELFTEST=120 ./app/Nexus` печатает раз в секунду, сколько кадров пришло и сколько заняло кодирование, без второго компьютера; `NEXUS_DESKTOP_SHM=1` возвращает старый путь через общую память.
- Control+клик с Mac — это правый клик, как на самом Mac.
- Чужой экран Nexus декодирует на видеокарте: NVDEC на NVIDIA, VA-API на AMD и Intel, без них — процессор. Второй монитор Mac при 120 Гц показывается с частотой около 110 к/с. `NEXUS_DESKTOP_TRACE=1 ./app/Nexus` печатает раз в секунду, сколько кадров пришло, декодировано и показано.
- Ключ устройства лежит в связке ключей GNOME (Secret Service) под именем «Nexus device key»; в `identity.json` только отметка. Без Secret Service, например при запуске без графического сеанса, ключ остаётся в `identity.json` с правами `0600`. Связка ключей открывается паролем входа. При автовходе она остаётся заблокированной: Nexus просит GNOME её открыть, пишет об этом на странице «Файлы» и запускает ядро, как только связку разблокировали, без перезапуска. Пока она заблокирована, устройства не видны.
- Сервер Nexus Web хранит сертификат центра (`web/ca.json`, закрытый ключ в Secret Service или в файле с правами `0600`), список браузеров (`web/clients.json`) и выбор включения (`web/preferences.json`) в `~/.local/share/nexus/web`. Удаление этой папки при выключенном сервере выпускает новый сертификат, который придётся установить в браузерах заново.
- Громкость меняется через `wpctl`, медиаклавиши идут плееру через MPRIS, блокировка и сон — через logind. Пароль для этого не нужен.
- «Вставить» у одноразового кода печатает его через удалённый стол GNOME, поэтому на секунду-две в верхней панели появляется значок удалённого управления. Код в любом случае уже лежит в буфере обмена.

## English

### What it is

The Nexus app for Linux, in C++ and Qt 6. The window has a sidebar of six sections on the left, as on the Mac and Windows: Devices, Share, Screen, Phone, Media, and Settings at the bottom, with My devices under them. Above the page stand the section title, the section's one device menu at its right (only devices online, in Files also unconfirmed ones nearby that can take files), and the tabs under it; a section keeps its tab and device between runs. The window opens with a short launch animation (not at sign-in). The theme is light or dark as GNOME says (Settings › Appearance) and follows a change at once; on Wayland Nexus draws its own header and window edges, in the same theme. Nexus runs once: a second start (from the menu, from Files, or for a `tel:` link) hands over to the one already running, also while it is still starting. There is a tray icon and a Russian translation. The network, trust, and files go through the Rust core ([nexus-core](../nexus-core)) over `NXS1`. Tested on Ubuntu 24.04 with GNOME on Wayland. Project overview: [README.md](../README.md).

### What it does

- **Sections in the Nexus window.** In Settings, hide Share, Screen, Phone, or Media, or choose individual tabs and features. Devices and Settings are always available. Your choices survive restarts. The PC name, startup switch, incoming files folder, and language are on the first Settings screen. Window sections, phone remote, away lock, and drivers appear together below. A separate About row opens updates, support, feedback, the connection log, and uninstall controls.

- **Devices.** This PC, My devices as cards (status, LAN/Nexus Direct/BLE, charge), Add device with the devices waiting for confirmation, and Blocked. A device's page has its presence (active, in background, locked), Find, Files, Camera and Microphone or Screen and Pointer, Permissions (the shared clipboard, the remote and notifications for a phone, the shared pointer and links for a computer), Remove, and Block. The Connection section shows the route (LAN or Nexus Direct), the last measured ping latency, and the number of resumed transfers; Check connection measures the latency. An unconfirmed device nearby only over Bluetooth can be confirmed with Confirm without a shared network. A new pairing is confirmed with the user's password through polkit. Both devices ask for the confirmation and show the same six-digit pairing code; allow on both only if the codes match. Blocking a confirmed device ends the pairing and hides you from its lists once the block is delivered over the network. This requires an updated Nexus on both devices.
- **Unpairing devices.** Removing a confirmed device unpairs the two devices. If the other device is offline or Nexus is closed, Nexus keeps the revocation and delivers it when the two apps can reach each other again. To pair again, confirm the devices again.
- **Files** both ways with computers and phones: with buttons, by dropping onto the window, and with Ctrl+V. Nexus plays short chimes when sending starts, when an incoming request arrives, and when a transfer succeeds. A received file can be shown in Files.
- **Clipboard** with a Mac, Windows, an iPhone, and an Android phone: text and photos, with a history of the last 10 copies. A copied file is not sent as a photo: only a single picture file goes as a photo, and other files go through File transfer. The history shows the source device and time. Delete an entry or clear the whole list. Copy puts an entry on the local clipboard and, while sync is on, sends it to reachable trusted devices.
- **Remote desktop** with a Mac and Windows both ways. Linux shares its screen as HEVC at 60 or 120 fps, the monitor picked from a list, and takes the mouse and keyboard. A trusted iPad can also view and control the PC. The pointer goes apart from the picture and moves for the viewer even while the screen stands still. The rate, 60 or 120, can change without stopping the share. A confirmed computer connects without a prompt.
- **Shared pointer and keyboard** with a Mac and Windows. Arrangement on the Pointer tab: Find out myself, On the left, or On the right — with a side chosen the pointer leaves only by that edge. The pointer leaves by the left or right edge of the primary monitor. A file from Files can be carried to the other computer with the pointer. A file brought over by the pointer from another computer is saved to the download folder, and Files opens on it.
- **Media › Camera.** The picture from a phone or another trusted computer shows in Nexus and in other apps as Nexus Camera. Linux can also send its webcam to another computer. Stop takes the picture away at once.
- **Media › Microphone.** A phone or computer microphone appears in other apps as the Nexus Microphone source, with a level meter. Linux can also send its system microphone to another computer.
- **Nexus Direct.** Pair on a shared network first. Without a shared network, send a file from the Files page, select Nexus Direct on the device card, start the camera or microphone of a trusted phone nearby over Bluetooth, or choose a computer on Remote desktop or Display: Nexus connects by itself, shows Connecting under the row and then opens the media or screen. Approve the request on the other device. Linux hosts for Mac, iPhone and iPad. Windows hosts for Linux. Between two Linux PCs the role depends on available adapters. Android 10 or later usually hosts, but can ask Linux to host if Wi-Fi Direct is unavailable. Update Nexus on both devices. If no adapter is free, Nexus asks before switching networks and tries to restore the previous one afterwards. Select Stop Nexus Direct to end the session, or let it close after two idle minutes.
- **Find device.** Linux beeps on another device's command and rings other devices. The command goes over Bluetooth and over the network.
- **Device details.** Model, system, and battery of this computer and of trusted devices, in the Devices section and on each device's page.
- **Lock when away.** The computer locks when the chosen phone goes away, like Windows Dynamic Lock. Before locking Nexus closes its open menus (otherwise GNOME says it was unable to lock) and checks that the screen locked. An iPhone paired for notifications is heard over Bluetooth also while Nexus on it is in the background.
- **Remote control.** A trusted iPhone or Android phone locks this computer, puts it or its display to sleep, shuts it down through logind, sets the volume, and presses play, next, and previous. One switch turns it off.
- **Phone trackpad.** Allow remote control for the phone in Nexus and unlock the desktop. On the phone, select this PC in Remote and open Trackpad. If Linux asks for mouse and keyboard access, allow it on the PC. In GNOME and KDE Plasma, swipe left with three fingers for the next workspace or right for the previous one. A three-finger tap is a middle click. When Nexus can open `/dev/uinput` at startup, pinching zooms content under the pointer in apps that support touchpad gestures. Which characters can be typed depends on the desktop and its keyboard layout.
- **Activity handoff.** A link or text to another device and from it: a link opens in the browser, text lands on the clipboard. The last five entries stay in the list. Delete individual entries or clear the whole list. Open a link again or copy any entry from the list.
- **Virtual display.** This computer gets one more monitor that another computer shows full screen at 60 or 120 Hz, or becomes the monitor of another computer. Its own monitor is added only in GNOME on Wayland. An iPhone or an Android phone can be the display too: after Add Display the computer shows up on the phone's Media tab under Second display, and the phone shows the monitor in landscape, with touches as a mouse. On the Display tab the device menu lists the phones too, and shows whether a phone is the display now.
- **Media › Sound.** This computer's sound plays on another computer or a phone, and the other device's sound plays here. One stream in one direction, with a switch to mute local sound.
- **The phone's photos, contacts, and calendar.** A photo grid that downloads originals into the save folder, contacts with search (kept on disk for when the phone is away), and a two-week calendar.
- **Phone › Calls & Messages.** Incoming calls also appear in a separate window, even when Nexus is minimized. Close it without declining the call or turn it off with the switch in the Phone headset block. Call history and Messages start collapsed and expand with a button. The page still shows the caller, timer and available controls: answer, decline, end, mute, hold or open the keypad. For calls in Android apps, the controls depend on the app’s notification. The same tab holds the **Phone headset** block: turn on “Use this computer as phone headset” and choose a paired phone on the right; the show-call-window switch sits at the bottom of the block. The computer connects to it as a Bluetooth hands-free headset through BlueZ and PipeWire (PipeWire 1.4 or newer with the Telephony service is required), calls can be accepted, declined, or ended, and call audio goes to the computer's speakers and microphone. Until the headset connects, sound stays on the phone. Closing Nexus returns audio to the phone.
- **Call history and SMS.** With Android permissions, call back from the log, read conversations and send SMS through the phone. Delivered appears only after a delivery report. History stays on the computer across restarts. For iPhone, only local Nexus history is available. Confirm dialing a number or sending a draft on the iPhone. You can also open a draft on Android without sending SMS directly. Nexus can open `tel:` and `sms:` links.
- **Notifications.** An iPhone's notifications (over Bluetooth, ANCS) and an Android phone's show on the page and as desktop notifications; a one-time code (found by the same rule as on the Mac and Windows) is copied at once and is the notification's title, with Copy and, on GNOME, Paste, which types the code into the window that has the keyboard; an iPhone call has Answer and Decline. The code stays out of clipboard history and clipboard sync, and after two minutes what was copied before comes back; Copy codes at once turns this off. A message from an Android phone whose app takes a typed answer can be answered on its card on the page: Reply, a text box, and Send. An iPhone's silent notifications (a Focus is on) pop up too.
- **Quiet mode.** Manage Do Not Disturb and its synchronization at the top of the Phone › Notifications tab. On GNOME, Do Not Disturb syncs with other trusted devices that enabled the feature. While Nexus runs with Bluetooth on, trusted iPhone and iPad devices can also sync in both directions over Bluetooth LE.
- **Share with Nexus.** A right click on a file in Files sends it to the device you pick.
- **Nexus Web (PWA).** The Nexus Web section (in the sidebar above Settings) turns on the local server for browsers on this network: the local address and QR code, the one-time eight-digit code with a timer and New code, the certificate fingerprint, the list of paired browsers with eight permissions (`device-info` is on by default, the rest are off), Disconnect, and Revoke; the list and Connected/Disconnected state refresh every second. A browser opens the HTTPS address on port 47624 after installing the local certificate once through the bootstrap address on port 47625 and entering the code; bypassing the certificate warning is not allowed. The browser has Devices (the computer overview, browsers, and permissions), Share (the Files, Clipboard, and Handoff tabs), Media, Screen, Remote (the touchpad and computer controls together), and Settings last (each section appears as its permission is granted): the PC's name and capabilities, PWA installation, language, theme, a download folder (through the File System Access API where available; phones and tablets also offer destinations in the system share sheet where file sharing is supported), and disconnect; Devices shows the PC and the browsers connected through Nexus Web, not every trusted device of the PC, and refreshes by polling. Media, Screen, and Remote choose an online Windows, Mac, or Linux computer: the browser sends the camera and microphone to it, views its screen, and controls it. The clipboard is carried as text and PNG images: the browser sends text to every visible online device, including the computer itself (the text then goes into its clipboard), shows arrived text and images, and pastes clipboard text with a button. Files and Handoff list only online devices. Handoff sends a link or text to a device or browser and keeps a history of sent items. A file goes through Files to the chosen device or to the computer itself (where it lands in the downloads folder) with progress, speed, cancel, and SHA-256; the browser upload resumes after a break, a device transfer starts over, and a browser transfer is limited to 8 GB. A file the computer received can be downloaded to the browser, and with a download folder chosen the file is saved directly there. With the `device-control` permission the browser controls the PC (lock, sleep, volume, media keys) and shows the volume and mute state in Remote and Media. The browser's camera and microphone, and the PC's sound, are available in the browser (the microphone is requested right in the click handler, browser errors are shown separately from permission errors, and the PC's sound is muted on the PC by default while listening); when a browser shares its camera or microphone the native Nexus Web section shows activity and a Stop button. With `screen` the page offers Remote desktop (the PC screen (H.264 through FFmpeg) with mouse and keyboard control when `remote-input` is allowed through the portal/libei) or Virtual monitor (a separate monitor for viewing), without two independent checkboxes; without WebCodecs/H.264 the page honestly says so. A paired browser is shown in native Nexus as a web device and can receive files, clipboard, and Handoff; the browser has Remote with the touchpad, computer controls, and a hidden keyboard, a touchpad with fixed taps and system gestures, a hidden keyboard that shows no typed text, and a Paste button for clipboard text. The server is off by default, remembers the choice across launches, works only on the local network, and does not go to the internet.
- **Tray.** A Nexus icon in the notification area: open the window, send files, exit. A closed window hides to the tray and Nexus keeps running. Started at sign-in, Nexus stays in the tray.
- **Russian.** The language follows the system; Settings picks System, English, or Русский.
- **Feedback.** Settings › Feedback (in Settings): the address `nexus_app_feedback@proton.me`, Write an email (opens the mail app with a subject and the Nexus version), and Copy address. The app version is at the very bottom of Settings.
- **Support Nexus.** Settings › About: Boosty and Tribute open the donation pages in the browser.
- **Update.** Settings › About › Check for updates: Nexus goes to the internet (to `github.com`) only from this button and from Update. The AppImage downloads the new file next to itself, checks the list's signature and the SHA-256, takes the old one's place, and restarts, with no root. A `.deb`, `.rpm`, or Arch package goes through `pkexec /usr/lib/nexus/install-update` with the administrator password: the helper, as root and on its own, checks the signature, the version, and the SHA-256 again and runs `apt-get`, `dnf`, or `pacman`. When the password is not given, a command for the terminal is shown. A build from source only tells about a new version.

### Requirements

- Linux with GNOME (Mutter) on Wayland: the screen and input go through Mutter. Other desktops use xdg-desktop-portal.
- Qt 6, CMake, a C++ compiler, and the packages from `Scripts/install-deps.sh`: FFmpeg, PipeWire, libei, OpenSSL, Avahi, libsecret, v4l2loopback.
- BlueZ and PipeWire 1.4 or newer with the Telephony service for phone headset mode (HFP). Ubuntu 24.04 ships an older PipeWire, so there the Phone headset block honestly reports that the service is unavailable.
- Rust ([rustup](https://rustup.rs)).
- To build a package: [nfpm](https://nfpm.goreleaser.com/install/). Installing Nexus from a ready package needs none of this.
- For hardware HEVC: the NVIDIA driver (NVENC) or Mesa with VA-API (AMD, Intel). Without them the processor encodes the screen (x265). Sharing this computer's webcam requires a V4L2 camera and an H.264 encoder in FFmpeg (libx264 or libopenh264).

### Build

Install the dependencies once (asks for the sudo password):

```bash
./nexus-linux/Scripts/install-deps.sh
```

The script installs the packages, the v4l2loopback camera module, the polkit rule for pairing approval, and raises the UDP buffer limit. With Secure Boot on, Ubuntu asks you to choose a MOK password: after the reboot pick Enroll MOK on the blue screen and enter it.

Then the core, from the repository root, and the window:

```bash
cargo build -p nexus-ffi --release
cd nexus-linux
cmake -S . -B build
cmake --build build
```

The window links `target/release/libnexus_ffi.a`. The program is `nexus-linux/app/Nexus`. It builds only on Linux.

The Nexus Web shell (`nexus-web/dist`) is prebuilt and embedded into the core; after changing `nexus-web/`, rebuild it (`npm ci && npm run build` in `nexus-web/`, Node.js is needed) before building the core.

The build closes a Nexus running from this folder (`app/Nexus`) before it replaces it, as the Windows build does: `Scripts/close-running.sh` sends it SIGTERM and it quits as Exit in the tray does; a Nexus from another folder is left alone. Start the new Nexus yourself after the build.

#### Package: .deb, .rpm, and Arch

The installer is one command from `nexus-linux` (it needs the same dependencies, Rust, and nfpm):

```bash
./Scripts/build-package.sh
```

The script picks the format from `/etc/os-release`; you can name it: `deb`, `rpm`, or `archlinux`. It builds the core and the window in Release in a folder of its own, `build-package/` (`app/Nexus` is left alone), and writes the package into `dist/`: `nexus_<version>-1_amd64.deb`, `nexus-<version>-1.x86_64.rpm`, or `nexus-<version>-1-x86_64.pkg.tar.zst`. What the package holds is in `packaging/nfpm.yaml`: the program `/usr/bin/nexus`, the launcher and icons, the polkit action for pairing, the Nexus Camera settings (v4l2loopback), and the UDP buffers for remote desktop. Once installed, the package loads the camera and applies the buffers at once. The .deb dependencies come from `dpkg-shlibdeps`, the .rpm ones are library names, and the Arch ones are libraries with their major version (`libavcodec.so=61-64`), as makepkg writes them, and package names for the rest; the Files extension and XWayland come as recommended packages. The .deb does not pull the camera module itself: Ubuntu ships v4l2loopback signed with its kernel, and a DKMS build needs a MOK key with Secure Boot on. The package also holds `/usr/lib/nexus/install-extra` (`packaging/install-extra.sh` in the source): the Install buttons in Settings › Drivers and plug-ins run it through `pkexec`, and it installs the camera module or the Files extension with this system's package manager.

Build each package on its own family of distributions: the `.deb` on Ubuntu or Debian, the `.rpm` on Fedora, the Arch package on Arch or Manjaro. The program links that system's libraries, and the FFmpeg version differs on each, so a package built on another system does not install there. Nor does the script build a package of another format: an Arch package built on Ubuntu would install on Manjaro but not start without `libavcodec.so.60`. A `.deb` built on Ubuntu 24.04 fits Ubuntu 24.04 and the systems built on it (Linux Mint 22, Pop!_OS 24.04).

#### Portable: AppImage

```bash
./Scripts/build-appimage.sh
```

The script builds the core and the window in Release in a folder of its own, `build-appimage/`, and writes one file into `dist/`, `Nexus-<version>-x86_64.AppImage`, which runs without installing on most current distributions. The first time it downloads linuxdeploy, its Qt plug-in, and appimagetool into `build-appimage/tools`. The AppImage holds Qt with its Wayland and X11 plug-ins, FFmpeg and the program's other libraries, `install-extra`, and the polkit rule for pairing. It leaves out glibc, the graphics drivers, and PipeWire: PipeWire loads its plug-ins from the folders of the system it was built on. `libva` (VA-API) comes from the system, since the graphics driver needs a `libva` as new as itself; the AppImage's copy is used only where the system has none. So build the AppImage on the oldest system it should run on: built on Ubuntu 24.04, it runs on Ubuntu 24.04 and later, Debian 13, Fedora 40 and later, Arch, and Manjaro. Its runtime is static and needs `fusermount3`, not the old `libfuse2`.

### Install and run

**From a package.** A double click on the `.deb` in Files opens App Center, and on the `.rpm` GNOME Software: Install, the password, and Nexus shows in the app list. The examples below use the x86_64 filenames for version 2.0. Use the filename you downloaded or built.

```bash
sudo apt install ./nexus_2.0.0-1_amd64.deb
```

```bash
sudo dnf install ./nexus-2.0.0-1.x86_64.rpm
```

```bash
sudo pacman -U nexus-2.0.0-1-x86_64.pkg.tar.zst
```

`apt` and `dnf` install the libraries and the recommended packages themselves; `pacman` on Arch and Manjaro only lists the recommended ones. When the camera module or the Files extension is missing, the Install button in Settings › Drivers and plug-ins installs it: it asks for the administrator password and picks the package that fits the system (on Ubuntu the module from the kernel's package, on Manjaro the module for its kernel, otherwise `v4l2loopback-dkms`). On Fedora the camera module is in RPM Fusion. A module built through DKMS asks for a MOK password with Secure Boot on, as in a build from source. To remove: `sudo apt remove nexus`, `sudo dnf remove nexus`, or `sudo pacman -R nexus`. Settings and the device key in the home folder stay.

Nexus from a package (`/usr/bin/nexus`) uses the package's launcher and removes the one a run from source left in the home folder. If you run `app/Nexus` again later, it puts its own launcher back, and the menu opens that one.

**AppImage.** Nothing is installed:

```bash
chmod +x Nexus-2.0-x86_64.AppImage && ./Nexus-2.0-x86_64.AppImage
```

Nexus puts its launcher in the menu and turns on autostart by itself, pointing at this file, so move the file to where it will stay first (for example `~/Applications`). Without a package the system misses three things, and two of them are installed from Settings with the administrator password: the polkit rule for pairing and the optional components (the camera module and the Files extension). Their Install buttons are in Settings › Drivers and plug-ins. Until the polkit rule is installed, new devices are confirmed in the Nexus dialog. The third is the larger UDP buffers for remote desktop: without them the screen works, but may stutter more on losses. To remove: delete the file, the launcher `~/.local/share/applications/nexus.desktop`, and the autostart entry `~/.config/autostart/nexus.desktop`.

**From source.**

```bash
./app/Nexus
```

The executable is `app/Nexus`. When it starts, Nexus puts a launcher entry (`~/.local/share/applications/nexus.desktop`) and its icons under the home folder, so it shows in the GNOME app list. The icons are in `assets/linux`. A second start does not open a second window; it hands its files or link to the first.

Settings has "Start with Linux": Nexus then starts in the tray when you sign in, with no window. Lock when away is there too: the phone and the switch. The language and Share with Nexus in the file manager are set there too.

To uninstall: Settings › About › Uninstall Nexus. The window lists what this computer has: the package goes through `pkexec` and the package manager together with Nexus Camera's settings and the polkit rule (the password is asked once), and without a password autostart, the launcher, Share with Nexus, `~/.local/share/nexus`, `~/.cache/Nexus`, and the AppImage go. The packages the Install buttons added (v4l2loopback, the Files extension) stay. A Nexus not started from the package (a build or the AppImage) leaves an installed package's polkit rule alone. The box "Also remove the device key and the list of trusted devices" is on by default and clears the key from the Secret Service too. When the password is refused, the window shows the command to run in a terminal.

### Tests

```bash
ctest --test-dir build
```

Each feature has its own test in `features/<name>/Tests`. They need neither a screen nor Qt. The tests `nexus-app/Tests/LaunchSplashTests.cpp` (CTest `nexus-app/splash`, when the launch animation plays) and `nexus-app/Tests/SectionStateTests.cpp` (CTest `nexus-app/sections`) checks the section tabs and which device a section's menu chooses, and `nexus-app/Tests/DevicePermissionsTests.cpp` (CTest `nexus-app/permissions`) the device permissions and their JSON. The shared-pointer test needs the built core. The test `nexus-app/Tests/SessionTests.cpp` (CTest `nexus-app/session`) builds with the window and needs the core and Qt too: it closes the Session halfway through a send and checks that the file still arrives. CTest also runs two packet fuzzers, for the screen (`nexus_fuzz_desktop`) and the pointer (`nexus_fuzz_pointer`), on random input; `NEXUS_FUZZ_RUNS` sets how many inputs.

Only the tests, without Qt or the media packages, under ASan and UBSan:

```bash
cmake -S . -B build-san -DNEXUS_FEATURES_ONLY=ON -DNEXUS_SANITIZE=ON
cmake --build build-san && ctest --test-dir build-san
```

With clang and `-DNEXUS_FUZZ=ON` the fuzzers build with libFuzzer: `build/nexus_fuzz_desktop -max_total_time=60`.

### First launch

- If a firewall is on, allow inbound TCP for Nexus, mDNS (UDP 5353), UDP 47623 (remote desktop), and UDP 47621 (shared pointer). With Nexus Web on, TCP 47624 (HTTPS) and 47625 (HTTP only for certificate setup) are needed too; the certificate is installed in the browser through the bootstrap address, the fingerprint is compared with Nexus, and bypassing the browser's warning is not allowed.
- On Android, open Share from this phone › Calls & messages in Nexus Settings and allow the features you need: Calls, Call history and Messages. Calls in apps need notification access. On the computer, you can turn off Calls and Messages separately in each phone’s permissions.
- The first time the shared pointer is turned on, GNOME asks to allow input capture.
- Nexus Direct requires Bluetooth LE with BlueZ and a Wi-Fi adapter managed by NetworkManager. Hosting requires access point support. NetworkManager may share the computer’s internet connection over this network.
- Bluetooth should be on, or Find device works only over the network.
- Phone headset mode (HFP) needs PipeWire 1.4 or newer with the Telephony service, Bluetooth on, and a phone paired with this PC in the system Bluetooth settings. Turn on “Use this computer as phone headset” on Phone › Calls & Messages and choose the phone.
- A Mac sees this computer over BLE even when system-wide Bluetooth discoverability is off on Linux. When Linux reads the Mac's presence over BLE, it sends its own presence on the same link.
- An iPhone paired for its notifications sees this computer over BLE and rings it without Wi-Fi: over the notifications link Linux writes its details to the iPhone and takes the ring as a notification.
- Share with Nexus shows in the Files menu itself when the `python3-nautilus` package is installed (the Nexus package and `Scripts/install-deps.sh` install it); restart Files with `nautilus -q`. Without the package the entry is under Scripts, and Settings › Drivers and plug-ins has an Install button next to the switch.
- The tray icon on Ubuntu is shown by the AppIndicator extension, which is on out of the box. Plain GNOME needs it installed.
- For Quiet mode, on the Android phone turn on Nexus › Settings › Quiet mode and allow Do Not Disturb access.
- For iPhone notifications, pair the iPhone in the system's Settings › Bluetooth, turn on Notifications of an iPhone on the Notifications page, and allow notifications on the iPhone when it asks. Nexus takes up an iPhone paired anew by itself within about 15 seconds. If it does not ask: on the iPhone, Settings › Bluetooth › ⓘ next to this PC › Share System Notifications.
- For the pairing password dialog in Russian, run `sudo Scripts/install-deps.sh` once more: it installs the polkit action with Russian text. The Nexus package installs it from the start.

### Good to know

- To test the direct route on a shared network, turn on Nexus Direct only in Settings › About › Debug settings on Linux, do the same on the other device, and fully restart Nexus on both.

- The window is drawn on Wayland itself: through XWayland 23 with the NVIDIA driver, old frames of the window (another page) flashed up on hover. The clipboard and the shared pointer's one-pixel screen edges go through a connection of their own to XWayland, with no window: GNOME on Wayland hides other apps' clipboard copies from background programs, and a Wayland window cannot be placed at the screen's edge. In an X11 session everything goes through X as before. It needs the `qt6-wayland` package.
- GNOME keeps Super+Space for itself. A layout change while the remote-desktop window is in front switches the language on the other computer too.
- On the processor x265 gives 20–40 fps at 2560×1440. 60 fps needs NVENC or VA-API.
- While Share pointer is on, an invisible one-pixel strip sits on the left and right edges of the primary monitor: that is how Nexus learns which file is being carried to the other computer.
- A file from another computer cannot be dropped straight into a Linux app: GNOME accepts such a drag but never reads the file. So it lands in the download folder.
- The Nexus Camera is `/dev/video42`. The Nexus Microphone exists while Nexus runs.
- With automatic login there is no sign-in screen to pick the session on; then the "Use Wayland from the next sign-in" button on Screen › Display or `busctl call org.freedesktop.Accounts /org/freedesktop/Accounts/User$(id -u) org.freedesktop.Accounts.User SetSession s ubuntu-wayland` and a restart pick Wayland. In X11 GNOME at times stops sending screen pictures for a couple of seconds.
- After the NVIDIA driver is installed, Ubuntu may sign in to an X11 session. Remote desktop works there too, while Nexus adds its own virtual monitor only in a Wayland session ("Ubuntu on Wayland" on the sign-in screen).
- The screen is taken from the graphics card (DMA-BUF), and on NVIDIA the picture is turned into NV12 and encoded there too: on an RTX 3070 at 2560×1440 that is 0.35 ms to convert and 2.3 ms to encode. GNOME sends no more pictures than the monitor's refresh rate and loses some at exactly that rate: a 60 Hz monitor gives 40–48 fps, 120 Hz or more gives a steady 60. For 120 fps the monitor has to run at 240 Hz (Settings › Displays). The virtual monitor gets exactly the rate picked, 60 or 120 Hz. `NEXUS_DESKTOP_SELFTEST=120 ./app/Nexus` prints once a second how many frames came and how long encoding took, with no second computer; `NEXUS_DESKTOP_SHM=1` brings back the old shared-memory path.
- A Control-click from a Mac is a right click, as on the Mac itself.
- Nexus decodes another computer's screen on the graphics card: NVDEC on NVIDIA, VA-API on AMD and Intel, otherwise the processor. A Mac's second display at 120 Hz shows at about 110 fps. `NEXUS_DESKTOP_TRACE=1 ./app/Nexus` prints once a second how many frames came, were decoded, and were shown.
- The device key lives in the GNOME keyring (Secret Service) as "Nexus device key"; `identity.json` holds only a marker. Without a Secret Service, for example when started without a graphical session, the key stays in `identity.json` with `0600` permissions. The keyring opens with the sign-in password. With automatic login it stays locked: Nexus asks GNOME to open it, says so on the Files page, and starts the core as soon as the keyring is unlocked, without a restart. While it is locked, no devices are seen.
- The Nexus Web server keeps the CA certificate (`web/ca.json`, the private key in the Secret Service or in a file with `0600`), the browser list (`web/clients.json`), and the on/off choice (`web/preferences.json`) in `~/.local/share/nexus/web`. Removing that folder while the server is off issues a new certificate, which has to be installed in the browsers again.
- The volume is set through `wpctl`, media keys reach the player through MPRIS, lock and sleep go through logind. None of it needs a password.
- Paste on a one-time code types it through GNOME's remote desktop, so the remote-control icon shows in the top bar for a second or two. The code is on the clipboard either way.
