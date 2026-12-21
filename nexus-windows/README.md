# Nexus для Windows · Nexus for Windows

[Русский](#русский) · [English](#english)

## Русский

### Что это

Приложение Nexus для Windows на C# и WinUI 3. Сеть, доверие и файлы идут через Rust-ядро ([nexus-core](../nexus-core)) по `NXS1`, так же как на Mac. Общее описание проекта: [README.md](../README.md).

### Что умеет

- **Устройства.** Поиск через mDNS `_nexus._tcp` в ядре и по Bluetooth LE. Раздел «Устройства»: этот ПК, свои устройства карточками (в сети или нет, LAN/Nexus Direct/BLE, заряд), «Добавить устройство» с живым поиском и кнопкой «Подтвердить» и «Заблокированные». У каждого устройства своя страница: плитки Найти, Файлы, Камера и Микрофон (у телефона) или Экран и Курсор (у компьютера), «Разрешения» (общий буфер; у телефона пульт и уведомления на этом ПК; у компьютера общий курсор и открытие ссылок — выключенное право ПК проверяет сам), «Убрать» и «Заблокировать». Файлы, удалённый стол и курсор работают только с подтверждёнными. Новое сопряжение подтверждается Windows Hello: PIN, отпечатком или лицом. Подтверждение спрашивают оба устройства, и оба показывают один и тот же шестизначный код сопряжения; разрешайте на обоих, только если коды совпали. Блокировка подтверждённого устройства разрывает сопряжение и скрывает вас из его списков после доставки по сети. Для этого Nexus должен быть обновлён на обоих устройствах.
- **Отвязка устройств.** При удалении подтверждённого устройства Nexus разрывает сопряжение на обоих устройствах. Если второе устройство выключено или Nexus закрыт, отзыв сохраняется до следующей встречи в сети. Для повторного сопряжения снова подтвердите устройства. На Windows удаление с любой стороны сбрасывает индивидуальные разрешения этого устройства.
- **Файлы.** Отправка кнопкой, перетаскиванием в окно, через Ctrl+V и через пункт Nexus в контекстном меню Проводника. Приём в обе стороны с прогрессом, проверкой SHA-256 и отменой. У полученного файла кнопка «Показать в Проводнике» открывает Проводник с ним. Вкладка Обмен › Файлы отправляет на устройство из меню раздела; кнопка «Вставить» отправляет файлы, скопированные в Проводнике.
- **Буфер обмена** с Mac, Linux, iPhone и Android: текст и фото. Скопированный файл как фото не уходит: только один файл-картинка отправляется как фото, остальные файлы идут через Обмен › Файлы. Копия уходит только на подтверждённые устройства, которые сейчас в сети и которым буфер не выключен на их странице; под переключателем одна строка «Синхронизируется с …», ниже история с поиском. В истории видны устройство-источник и время. Записи можно удалить по одной или очистить весь список. Кнопка «Копировать» кладёт запись в местный буфер и при включённой синхронизации отправляет её доступным доверенным устройствам.
- **Удалённый стол** с Mac и Linux в обе стороны. ПК отдаёт экран аппаратным HEVC и принимает мышь и клавиатуру. Доверенные iPad и Android-планшеты также могут смотреть уже демонстрируемый экран ПК и управлять им.
- **Виртуальный монитор** с Mac или Linux в обе стороны. ПК получает ещё один монитор, который другой компьютер показывает на весь экран, или сам становится его монитором. Монитор добавляет свой драйвер Nexus Display: кнопка «Установить драйвер» на вкладке Экран › Монитор (или в Настройки › Драйверы и плагины) ставит его после одного запроса администратора. Монитор есть только пока его показывают, так что курсор не уходит на пустой экран. Размер — как экран зрителя, частота 60 или 120 Гц. Пока ПК показывает чужой монитор, свой курсор Windows над ним скрыт: курсор другого компьютера уже есть в картинке. Выйти из полного экрана: Ctrl+Alt+Shift+D. Монитором может быть и iPhone или телефон на Android: после Add Display компьютер появляется на телефоне во вкладке Media, в разделе Second display, и телефон показывает монитор в альбомной ориентации, касания работают как мышь. На вкладке Display телефоны тоже есть в меню устройств: там видно, показывает ли телефон монитор сейчас.
- **Общий курсор** с Mac и Linux. В Экран › Курсор › «Расположение» можно сказать, с какой стороны стоит другой компьютер («Определять самому», «Слева», «Справа»): тогда курсор уходит только с этого края. Выбор общий: на Mac или Linux он показывается зеркально («Слева» здесь — «Справа» там), и последний выбор на любом из двух компьютеров меняет его на обоих, даже пока сам курсор выключен. Файл или папку можно перетащить курсором на Mac и бросить в любое приложение. Можно и забрать файл с экрана Mac к себе.
- **Камера телефона.** Картинка с iPhone или Android в окне Nexus. Пока Nexus запущен, те же кадры видны другим программам как камера Nexus Camera, без драйвера ядра. Камера, микрофон и звук собраны в разделе Медиа (вкладки Звук, Камера, Микрофон); превью в окне выключено, пока его не включат переключателем «Предпросмотр». Доверенный Mac или ПК на Windows из меню Медиа отдаёт сюда свою камеру и микрофон так же, а этот ПК отдаёт свои им, когда они просят: их вкладки тогда показывают «Передаётся на …». Если запуск не удался, причина пишется красным под строкой камеры или микрофона. Nexus Camera предлагает два формата, 1080×1920 и 1920×1080, и первым ставит тот, как сейчас лежит телефон, поэтому кадр без чёрных полей. Когда телефон поворачивают, Nexus пересоздаёт камеру в новом формате: программа, которая её показывает, на мгновение теряет камеру и открывает снова. Если программа сама её не открыла или запомнила прежнее разрешение, выберите Nexus Camera или разрешение в ней заново.
- **Микрофон телефона.** Звук телефона уходит в уже установленный виртуальный микрофон, например [VB-CABLE](https://vb-audio.com/Cable/) или Virtual Audio Cable: другие программы выбирают его запись как микрофон. Своего драйвера микрофона на Windows у Nexus нет: Windows ставит звуковой драйвер, только если он подписан через платную подписку (EV-сертификат и подпись Microsoft). Без виртуального микрофона звук играет в динамики, и окно пишет об этом под строкой микрофона. Сам Nexus не называет и не предлагает сторонние программы: виртуальный микрофон ставят сами, Nexus находит VB-CABLE, Virtual Audio Cable и VoiceMeeter. Установлен ли он, видно в Настройки › Драйверы и плагины.
- **Найти устройство.** ПК пищит по команде с другого устройства, и пока пищит, в окне видна полоса «This PC is playing a sound.» с кнопкой Stop. Сам ПК тоже может вызвать звук на другом устройстве плиткой «Найти» на его странице. Команда идёт по Bluetooth и по сети.
- **Сведения об устройствах.** Модель, система и батарея этого ПК и доверенных устройств — на карточках раздела «Устройства» и на странице устройства.
- **Уведомления iPhone.** Вкладка Телефон › Уведомления показывает системные уведомления iPhone (всех приложений) списком и уведомлениями Windows. Они идут по Bluetooth LE через ANCS — открытый протокол Apple для аксессуаров, как у Phone Link; Nexus на iPhone не нужен. Кнопки ANCS работают в списке и в уведомлении: ответить или отклонить звонок, убрать уведомление с iPhone. Там же видны уведомления, которыми телефон делится через Nexus (например, Android). Если Windows потеряла сопряжение с iPhone, Nexus просит найти его снова: откройте Nexus на iPhone, нажмите Search и сопрягите его заново кнопкой Pair. Сопрягайте кнопкой Pair в Nexus, а не в параметрах Windows: они дают только классическую связь (звонки, музыка), а уведомлениям нужен Bluetooth LE. Заново сопряжённый iPhone Nexus подхватывает примерно за 15 секунд, без перезапуска. Уведомления телефона на Android (сообщения, входящие звонки, приложения), которыми он делится через Nexus, показываются там же. Если в уведомлении есть одноразовый код, он сразу копируется и стоит в заголовке уведомления Windows с кнопками Paste (вписать в поле, где стоит курсор) и Copy. Код не попадает в историю буфера (Win+V) и не уходит на другие устройства через синхронизацию буфера, а через две минуты в буфер возвращается то, что было до него; выключается переключателем «Сразу копировать коды». На сообщение с телефона на Android, у которого приложение даёт ответ текстом, можно ответить прямо в уведомлении Windows или в карточке на странице: поле ввода и «Отправить». Беззвучные уведомления iPhone (включён режим фокусирования) тоже всплывают. В выборе iPhone нет доверенных телефонов Android и компьютеров.
- **Продолжение.** Обмен › Продолжение: ссылка или текст уходит на другое устройство и открывается там; ссылка с доверенного устройства открывается в браузере ПК, если включено «Открывать ссылки сразу» и открытие ссылок не выключено на странице устройства, иначе ложится в буфер. Send Browser Tab берёт адрес передней вкладки Edge, Chrome, Brave, Opera, Vivaldi или Firefox; то же есть в меню значка в трее — Open Browser Tab On. Список Recent хранит последние 5 ссылок и текстов и остаётся после перезапуска. Записи можно удалить по одной или очистить весь список. Ссылку из списка можно снова открыть, а любую запись — скопировать.
- **Сенсорная панель телефона.** В Nexus на iPhone или Android откройте «Пульт», выберите этот доверенный ПК и нажмите «Сенсорная панель». Панель поддерживает движение курсора, перетаскивание, три кнопки мыши, прокрутку по обеим осям и ввод с клавиатуры телефона, включая Enter и Backspace. На Windows 11 с поддержкой виртуальной точной сенсорной панели щипок двумя пальцами плавно приближает содержимое около курсора в приложениях с поддержкой этого жеста. Свайп тремя пальцами открывает Alt+Tab. Дальнейшее движение влево или вправо меняет выделенное окно. Когда последний палец отпущен, Windows открывает выделенное окно. Для такого переключения нужны актуальные версии Nexus на ПК и телефоне. Нужны разблокированный сеанс Windows, общий переключатель пульта и разрешение пульта для этого телефона в «Устройствах». Обычный запуск Nexus не даёт вводить текст или нажимать кнопки в окнах, открытых от имени администратора. Защищённый экран UAC для сенсорной панели недоступен.
- **Пульт.** Вкладка Remote на iPhone или телефоне на Android блокирует ПК, усыпляет его или экран, выключает его (как «Завершение работы» в меню «Пуск»), меняет громкость и жмёт медиаклавиши Play/Pause, Next, Previous. Выключается для всех в Настройки › Пульт с телефона или для одного телефона на его странице в разделе «Устройства».
- **Звонки и сообщения.** Телефон › Звонки просит телефон из меню раздела набрать номер или открыть готовое сообщение; на телефоне остаётся нажать «Позвонить» или «Отправить».
- **Фото, контакты и календарь телефона.** Телефон › Данные: Фото (миниатюры и «Скачать» оригиналов), Контакты (поиск, звонок и сообщение) и Календарь (14 дней); «Обновить» скачивает данные с телефона заново. Nexus должен быть открыт на iPhone.
- **Звук.** Медиа › Звук: «Звук ПК → <устройство>» играет звук ПК на телефоне или на другом компьютере (на Windows 11 — без звуков самого Nexus), а звук телефона или другого компьютера, пущенный с его вкладки Media, играет на ПК. Можно глушить ПК, пока играет другое устройство. Переключатель работает и на идущем потоке. Звук телефона играет с запасом, который сам подстраивается под то, как ровно телефон его присылает, без щелчков.
- **Присутствие и блокировка.** ПК сообщает доверенным устройствам, занят он, простаивает или заблокирован, и показывает их состояние на странице устройства. Настройки › Блокировка при уходе блокирует ПК, когда выбранный телефон уходит, как динамическая блокировка.
- **Настройка окна.** В «Настройки › Разделы в окне Nexus» можно скрыть «Обмен», «Экран», «Телефон» и «Медиа» целиком либо выбрать видимые вкладки и функции. «Устройства» и «Настройки» доступны всегда. Имя ПК, автозапуск, язык и папка входящих файлов находятся на первом экране настроек. Пульт, блокировка при уходе и драйверы открываются отдельными страницами.
- **Русский язык.** Настройки › Язык: System, English или Русский, после перезапуска Nexus.
- **Обратная связь.** Настройки › О программе › Обратная связь: адрес `nexus_app_feedback@proton.me`, кнопки «Написать письмо» (открывает почту с темой и версией Nexus) и «Скопировать адрес». Версия приложения — в Настройки › О программе. Лог находится в «О программе › Обслуживание»: «Показать лог» открывает его отдельным окном с переключателем «Подробно».
- **Поддержать Nexus.** Настройки › О программе: кнопки Boosty и Tribute открывают страницы донатов в браузере.
- **Обновление.** Настройки › О программе › «Проверить обновления»: Nexus выходит в интернет (на `github.com`) только по этой кнопке и по «Обновить». Установленная версия скачивает `Nexus-<v>-Setup.exe`, проверяет подпись списка и SHA-256 и запускает установщик тихо: он закрывает Nexus и возвращает его в трей, права администратора не нужны. Portable-версия скачивает новый exe рядом с собой, меняется с ним местами и перезапускается; старый файл (`.old`) удаляется при следующем запуске. Папка portable-версии должна быть доступна на запись.
- **Nexus Direct (экспериментально).** Для двух доверенных ПК с Windows нажмите Nexus Direct на одном и подтвердите подключение на другом. Обоим нужен свободный адаптер Wi-Fi. Для Linux начните подключение на Windows и подтвердите его на Linux. Для доверенного Android 10 или новее, iPhone или iPad нажмите Nexus Direct в карточке устройства и подтвердите подключение на мобильном устройстве. Подключение можно начать с любой стороны. На iPhone и iPad скопируйте пароль из Nexus, выберите указанную сеть в настройках Wi-Fi и вернитесь в приложение. Если общей сети с Mac нет, нажмите «Подтвердить» у нового устройства или нажмите «Nexus Direct» в карточке доверенного Mac, найденного по Bluetooth. При доступной LAN и во время прямого соединения кнопка скрыта. Доверенный Mac и ПК могут подключиться автоматически, если Wi-Fi свободен с обеих сторон. ПК создаёт временную точку доступа Wi-Fi Direct для второго устройства и закрывает её после сеанса.

- **Не беспокоить.** Настройки › Quiet mode синхронизируют системный режим «Не беспокоить» с доверенными устройствами. Доступность зависит от версии системного интерфейса Windows.

### Что нужно

- Windows 11 x64 (сборка 22000 и новее) для Setup и Portable.
- .NET SDK 10. Окно использует установленный Windows App Runtime.
- Rust ([rustup](https://rustup.rs)) с инструментами сборки MSVC: только для `nexus_ffi.dll`. ПК, где окно лишь запускают, Rust не нужен.
- Для микрофона телефона в других программах: виртуальный микрофон, например [VB-CABLE](https://vb-audio.com/Cable/) или Virtual Audio Cable.
- Для уведомлений iPhone: Bluetooth 4.0 (LE) на ПК.
- Для сопряжения: Windows Hello с ПИН-кодом (Параметры › Учётные записи › Варианты входа). Без него Nexus скажет, что Hello не настроен, и новое устройство не подтвердит.
- Для установщика: [Inno Setup 6](https://jrsoftware.org/isdl.php) (`winget install JRSoftware.InnoSetup`).
- Для сборки драйвера виртуального монитора: Visual Studio с C++ (v143) и [Windows Driver Kit](https://learn.microsoft.com/windows-hardware/drivers/download-the-wdk). Без WDK сборка идёт дальше с предупреждением, а у Nexus нет драйвера монитора.
- Для Nexus Direct с Windows нужны Bluetooth LE на обоих устройствах и свободный адаптер с поддержкой точки доступа Wi-Fi Direct на ПК.

### Сборка

Сначала библиотека ядра, из корня репозитория:

```powershell
cargo build -p nexus-ffi --release --target x86_64-pc-windows-msvc
```

Потом приложение, из `nexus-windows`. Сборка сама кладёт `nexus_ffi.dll` рядом с программой, если находит её в `target\x86_64-pc-windows-msvc\release\` или в `nexus-windows\native\`.

```powershell
dotnet build src\Nexus.App\Nexus.App.csproj
```

Программа появляется в `nexus-windows\app\`, драйвер монитора — в `app\NexusDisplay\`. Его собирает `Scripts\build-display-driver.ps1` (нужны заголовки Windows Driver Kit). Пакет не подписывается при сборке и не несёт сертификата: его подписывает `NexusDisplaySetup.exe` на том ПК, куда ставится драйвер (см. «Первый запуск»). Пока исходники драйвера не менялись, собранный пакет не перезаписывается, поэтому установленный адаптер не останавливает сборку. Если Nexus из этой папки запущен, сборка сама закрывает его перед заменой файлов (и `Scripts\package-portable.ps1` тоже), так что предупреждений о занятых файлах нет; Nexus, запущенный из другой папки, она не трогает. Запустите Nexus снова после сборки.

На Mac приложение Windows не собирается: там нет .NET SDK и инструментов Windows.

### Установка и запуск

```powershell
dotnet run --project src\Nexus.App\Nexus.App.csproj
```

Один файл, чтобы отдать на другой ПК вместе с пунктом меню Проводника:

```powershell
.\Scripts\package-portable.ps1
```

Скрипт пишет `dist\Nexus-<версия>-Portable.exe` и печатает его размер. Если этот файл сейчас запущен, он остаётся на месте, а новый файл — `dist\Nexus-<версия>-Portable.updated.exe`.

Сборка не подписана, поэтому при первом запуске скачанного файла SmartScreen покажет «Система Windows защитила ваш компьютер»: нажмите «Подробнее», затем «Выполнить в любом случае». Это нужно один раз.

Установщик с ярлыком в «Пуске» и удалением через «Параметры › Приложения»:

```powershell
.\Scripts\build-installer.ps1
```

Скрипт сначала собирает тот же `dist\Nexus-<версия>-Portable.exe` (с `-NoBuild` берёт уже собранный) и пакует его Inno Setup из `installer\Nexus.iss` в `dist\Nexus-<версия>-Setup.exe`, рядом с портативным; внутри установки программа называется `Nexus.App.exe`. Установщик ставит Nexus только для текущего пользователя в `%LOCALAPPDATA%\Programs\Nexus`, пароль администратора не нужен; язык мастера — русский или английский, по языку Windows. Можно добавить значок на рабочий стол. Новая версия ставится поверх: установщик закрывает Nexus из этой папки; после тихой установки (`/VERYSILENT`) он запускает его снова в трее, а мастер предлагает запустить его галочкой. Удаление закрывает Nexus из этой папки и убирает то, что он записал для себя: автозапуск, регистрацию уведомлений и пункт меню Проводника. Настройки и ключ устройства в `%LOCALAPPDATA%\Nexus` остаются, как и драйвер Nexus Display, если его ставили: он удаляется отдельно (см. «Полезно знать»). Установщик тоже не подписан, и SmartScreen спросит один раз.

Удаление находится в «Настройки › О программе › Обслуживание». Окно перечисляет, что есть на этом ПК, и один раз спрашивает права администратора, если стоит драйвер Nexus Display или Nexus Camera: драйвер с сертификатом, регистрацию камеры, автозапуск, уведомления, меню Проводника, `%LOCALAPPDATA%\Nexus`. Галочка «Удалить также ключ устройства и список доверенных устройств» включена по умолчанию. После выхода установленный Nexus удаляется своим `unins000.exe`, а переносная версия удаляет свой exe. Обычное удаление через «Параметры › Приложения» убирает то же самое, но оставляет `%LOCALAPPDATA%\Nexus` и ключ, чтобы после переустановки связи сохранились.

### Тесты

```powershell
dotnet test Nexus.sln
```

Тесты каждой возможности лежат в `tests\Nexus.<Name>.Tests`.

Для проверки Direct на сопряжённой паре запустите `dotnet run --project tests\Nexus.Direct.Tests -- --radio` одновременно с [тестом на втором компьютере](../nexus-macos/README.md#тесты). Тест требует по одному доверенному компьютеру другой платформы, проверяет BLE и временную точку на ПК. Mac остаётся в своей сети.

### Первый запуск

- Брандмауэр Windows не выключайте. При первом входящем подключении Windows сама спросит разрешение: разрешите Nexus. mDNS (UDP 5353) обычно уже разрешён.
- Права администратора не нужны: в `app.manifest` указан `asInvoker`. Исключение — установка драйвера Nexus Display для виртуального монитора: Windows один раз спросит администратора. Установка подписывает драйвер прямо на этом ПК: создаёт свой самоподписанный сертификат «Nexus Display Driver (this PC)», подписывает им драйвер, добавляет только открытую часть сертификата в доверенные (`Root` и `TrustedPublisher` компьютера) и сразу удаляет закрытый ключ. Подписать этим сертификатом что-то ещё после установки нельзя — ни вам, ни тому, кто собрал Nexus. Сертификат сборочного компьютера, который ставили прежние версии, установка убирает. Антивирус может предупредить о новом доверенном сертификате. Удалить: `NexusDisplay\NexusDisplaySetup.exe uninstall <папка NexusDisplay>` от администратора — уберёт устройство, все пакеты драйвера Nexus Display и сертификат.
- Nexus слушает случайный TCP-порт и публикует его в записи `_nexus._tcp`, поле `port`. Для Nexus Direct временно открывается TCP-порт 47629 на адресе группы.
- Пульт, звонки, фото, контакты, календарь и звук не просят у Windows разрешений. На телефоне нужен работающий Nexus и включённые разделы в Settings › Share from this iPhone (на Android — Share from this phone).
- Чтобы номер или ссылка `sms:` в других программах открывали Телефон › Звонки, выберите Nexus для `tel:` и `sms:` в «Параметры › Приложения › Приложения по умолчанию».
- Уведомления iPhone: на вкладке Телефон › Уведомления включите «Показывать уведомления iPhone» и выберите iPhone. Если его нет в списке, откройте Nexus на iPhone и не уходите с его экрана, нажмите Search, затем Pair и подтвердите сопряжение на iPhone. iPhone один раз спросит, давать ли уведомления этому ПК: разрешите. Если не спросил, на iPhone в «Настройки › Bluetooth» нажмите ⓘ у ПК и включите Share System Notifications.

### Полезно знать

- Разделы — в панели слева, как на Mac: Устройства, Обмен, Экран, Телефон и внизу Настройки, с одноцветными значками; под ними «Мои устройства» с точкой «в сети» и зарядом. У «Устройств» стоит число устройств, ждущих подтверждения. Вкладки раздела — под заголовком страницы, справа от заголовка одно меню устройства на раздел (в Обмене все устройства, в Экране компьютеры, в Телефоне телефоны, и только те, что в сети; в Files ещё неподтверждённые рядом, которым можно отправить файлы); выбор и вкладка запоминаются для каждого раздела. Ширину панели можно менять, потянув за её правый край. Окно не меньше 880×600, на Mica и следует теме системы, в том числе когда Windows переключает светлую и тёмную тему, пока Nexus открыт. При запуске руками окно около секунды показывает заставку Nexus, как на Mac и телефонах, и переходит в приложение; при автозапуске, при открытии уже работающего Nexus, при отправке файлов из меню и при возвращении окна из трея или свёрнутого заставки нет. Ошибка показывается полосой сверху на любой странице: её можно закрыть, через 10 секунд она уходит сама.
- Lock when away слышит телефон по Bluetooth, пока на нём открыт Nexus; iPhone, который ПК уже узнал, слышен и при свёрнутом Nexus, пока iOS не сменит его адрес Bluetooth (примерно раз в 15 минут). iPhone, сопряжённый на вкладке «Уведомления», считается рядом, пока подключён. Так же считается iPhone, подключённый к ПК по обычному Bluetooth (звонки, музыка, Phone Link), — как в динамической блокировке Windows. Пока Lock when away включён, Bluetooth сканирует без минутных пауз. iPhone, сопряжённый на вкладке «Уведомления», слышен и по адресу из сопряжения. Подключение сигнала не выдумывает: в «Настройки › Блокировка при уходе › Сигнал Bluetooth» видно «Signal: … dBm», пока сигнал слышен, «Connected over Bluetooth, no signal heard», пока есть только подключение, и «Not heard for … s», когда телефона не слышно. Близкий телефон — от −50 до −70 дБм, около −90 дБм считается далёким.
- Русские строки собирает `python3 assets/localization/localize.py` из `ru.py` и `ru_windows.py` в `src\Nexus.Localization\ru.json`; `--check-windows` показывает строки без перевода.
- Команда без окна, для проверки с Mac:

  ```powershell
  dotnet run --project src\Nexus.Cli -- listen --port 8765 --dir $env:USERPROFILE\Downloads
  dotnet run --project src\Nexus.Cli -- send --host <ip> --port 8765 C:\path\to\file
  ```

  Без окна сопряжение и файлы принимаются сами. Сверьте отпечаток ключа в журнале.
- Bluetooth на ПК сканирует коротко, 4 с раз в 20 с. После обнаружения Mac ПК сохраняет соединение BLE и каждые 12 секунд запрашивает свежие данные и сообщает о себе, даже если его собственное объявление не видно. Если Nexus обновлён на обоих компьютерах, «Найти устройство» и «Остановить» работают в обе стороны по этому же соединению, даже когда Mac не видит объявление ПК.
- iPhone, сопряжённый с ПК для уведомлений, остаётся в списке и заблокированным, и звонок «найти устройство» до него доходит, пока связь открыта. По этой же связи ПК пишет iPhone свои данные, поэтому iPhone видит ПК по BLE и звонит ему без Wi-Fi.
- Перетаскиваемые курсором файлы ждут в `%LOCALAPPDATA%\Nexus\pointer-drop` и удаляются через час.
- Приватные ключи в журнал не пишутся.
- Значок в трее возвращается сам, если Проводник перезапустился или после входа в систему ещё не был готов. Иконку значка Nexus берёт из своего exe, поэтому портабл-версии не мешает очистка временной папки.
- Уведомления iPhone приходят, пока Nexus запущен (и в трее). Соединение держит Windows и восстанавливает само, когда iPhone снова рядом; тогда список собирается заново, а уведомления, бывшие на iPhone раньше, всплывающими не показываются. Выбор iPhone и переключатели лежат в `%LOCALAPPDATA%\Nexus\phone-notifications.json`.
- Всплывающие уведомления Nexus регистрирует в Windows сам, без пакета: при запуске он пишет своё имя и значок в `HKCU\Software\Classes\AppUserModelId\Nexus.App`. После первого уведомления Nexus появляется в «Параметры › Система › Уведомления», там его можно выключить или настроить. Так работает и портабл-версия; если exe перенести в другую папку, запись обновится при следующем запуске.
- Пока идёт камера или микрофон телефона, Nexus выключает фоновое сканирование Wi-Fi: оно на доли секунды останавливало кадры. После остановки Windows возвращает его сама.
- Nexus Camera отдаёт программам каждый кадр телефона в его ритме. Источник камеры живёт в службе Windows Camera Frame Server: после обновления Nexus новый `NexusCamera.dll` подхватывается, когда служба перезапустится (или после перезагрузки).
- Виртуальный монитор появляется, когда Mac начинает его показывать, и пропадает, когда окно на Mac закрыто. Если Nexus закрыть или он упадёт, монитор тоже пропадёт. Прежний Virtual Display Driver больше не нужен, его можно удалить через winget.

## English

### What it is

The Nexus app for Windows, in C# and WinUI 3. The network, trust, and files go through the Rust core ([nexus-core](../nexus-core)) over `NXS1`, the same as on Mac. Project overview: [README.md](../README.md).

### What it does

- **Devices.** Discovery over mDNS `_nexus._tcp` in the core and over Bluetooth LE. The Devices section: this PC, your devices as cards (online or not, LAN/Nexus Direct/BLE, battery), Add device with the live search and Confirm, and Blocked. Each device has its own page: the Find, Files, and Camera and Microphone (a phone) or Screen and Pointer (a computer) tiles, Permissions (the shared clipboard; the remote and notifications on this PC for a phone; the shared pointer and opening links for a computer — the PC checks a permission that is off itself), Remove, and Block. Files, remote desktop, and the pointer work only with confirmed devices. A new pairing is confirmed with Windows Hello: a PIN, fingerprint, or face. Both devices ask for the confirmation and show the same six-digit pairing code; allow on both only if the codes match. Blocking a confirmed device ends the pairing and hides you from its lists once the block is delivered over the network. This requires an updated Nexus on both devices.
- **Unpairing devices.** Removing a confirmed device unpairs the two devices. If the other device is offline or Nexus is closed, Nexus keeps the revocation and delivers it when the two apps can reach each other again. To pair again, confirm the devices again. On Windows, removing the pairing from either device resets the permissions saved for that peer.
- **Files.** Send with a button, by dropping onto the window, with Ctrl+V, and from the Nexus item in the Explorer context menu. Both ways, with progress, SHA-256 checks, and cancel. A received file has Show in Explorer, which opens Explorer on it. Share › Files sends to the device in the section's menu; Paste sends the files copied in Explorer.
- **Clipboard** with a Mac, Linux, an iPhone, and an Android phone: text and photos. A copied file is not sent as a photo: only a single picture file goes as a photo, and other files go through Share › Files. A copy goes only to confirmed devices that are on the network now and whose clipboard is not turned off on their page; under the switch one line says "Syncs with …", then the history with a search. The history shows the source device and time. Delete an entry or clear the whole list. Copy puts an entry on the local clipboard and, while sync is on, sends it to reachable trusted devices.
- **Remote desktop** with a Mac and Linux both ways. The PC shares its screen as hardware HEVC and takes the mouse and keyboard. Trusted iPads and Android tablets can also view and control the PC once its screen is shared.
- **Virtual display** with a Mac or Linux both ways. The PC gets one more monitor that the other computer shows full screen, or the PC becomes its monitor. Nexus's own Nexus Display driver adds the monitor: Install driver on Screen › Display (or in Settings › Drivers and plug-ins) installs it after one administrator prompt. The monitor exists only while it is shown, so the pointer does not go onto an empty screen. It has the viewer's screen size and runs at 60 or 120 Hz. While the PC shows another computer's monitor, its own Windows pointer is hidden over it: the other computer's pointer is already in the picture. Press Ctrl+Alt+Shift+D to leave full screen. An iPhone or an Android phone can be the display too: after Add Display the computer shows up on the phone's Media tab under Second display, and the phone shows the monitor in landscape, with touches as a mouse. On the Display tab the device menu lists the phones too, and shows whether a phone is the display now.
- **Shared pointer** with a Mac and Linux. Screen › Pointer › Arrangement tells which side the other computer stands on (Find out myself, On the left, On the right); then the pointer leaves only by that edge. The choice is shared: the Mac or Linux shows it mirrored (On the left here is On the right there), and the latest choice on either computer changes it on both, even while the pointer itself is off. A file or folder can be dragged to the Mac with the pointer and dropped into any app. A file on the Mac's screen can be brought back too.
- **Phone camera.** The picture from an iPhone or Android phone shows in the Nexus window. While Nexus runs, other apps see the same frames as the Nexus Camera, with no kernel driver. The camera, the microphone, and the sound are in the Media section (the Sound, Camera, and Microphone tabs); the preview in the window stays off until the Preview switch turns it on. A trusted Mac or Windows PC in the Media menu sends its own camera and microphone here the same way, and this PC sends its own to it when asked: their tabs then show "Sending to …". When a start fails, the reason shows in red under the camera or microphone row. Nexus Camera offers two formats, 1080×1920 and 1920×1080, and puts first the one that matches how the phone lies now, so the frame has no black bars. When the phone is turned, Nexus creates the camera again in the new format: an app that shows it loses the camera for a moment and opens it again. If the app did not open it by itself, or remembers the earlier resolution, pick Nexus Camera or the resolution in it again.
- **Phone microphone.** The phone sound goes to an already installed virtual microphone, such as [VB-CABLE](https://vb-audio.com/Cable/) or Virtual Audio Cable, so other apps can pick its recording side as a microphone. Nexus has no microphone driver of its own on Windows: Windows installs an audio driver only when it is signed through a paid subscription (an EV certificate and Microsoft signing). Without a virtual microphone, the sound plays through the speakers, and the window says so under the microphone row. Nexus itself names and offers no third-party app: you install the virtual microphone yourself, and Nexus finds VB-CABLE, Virtual Audio Cable, and VoiceMeeter. Settings › Drivers and plug-ins shows whether one is installed.
- **Find device.** The PC beeps on another device's command, and while it plays the window shows a "This PC is playing a sound." bar with Stop. The PC can ring other devices too, with the Find tile on a device's page. The command goes over Bluetooth and over the network.
- **Device details.** Model, system, and battery of this PC and of trusted devices, on the Devices cards and on a device's page.
- **iPhone notifications.** Phone › Notifications shows an iPhone's system notifications (of every app) as a list and as Windows notifications. They come over Bluetooth LE through ANCS, Apple's open protocol for accessories, as with Phone Link; Nexus on the iPhone is not needed. The ANCS buttons work in the list and in the notification: answer or decline a call, clear a notification from the iPhone. Notifications that a phone shares through Nexus (an Android phone, for example) show there too. When Windows lost the pairing with the iPhone, Nexus asks to find it again: open Nexus on the iPhone, press Search, and pair it again with Pair. Pair it with Pair in Nexus, not in Windows Settings: Windows Settings make only the classic link (calls, music), and notifications need Bluetooth LE. Nexus picks up an iPhone paired anew within about 15 seconds, without a restart. An Android phone's notifications (messages, incoming calls, apps) that it shares through Nexus show there too. When a notification carries a one-time code, it is copied at once, and the code is the title of the Windows notification, with Paste (type it into the field that has the keyboard) and Copy. The code stays out of Win+V history and clipboard sync, and after two minutes what was copied before comes back; Copy codes at once turns this off. A message from an Android phone whose app takes a typed answer can be answered right in the Windows notification or on the card of the page: a text box and Send. An iPhone's silent notifications (a Focus is on) pop up too. The iPhone picker leaves out trusted Android phones and computers.
- **Handoff.** Share › Handoff: a link or text goes to another device and opens there; a link from a trusted device opens in the PC's browser while Open links right away is on and its links are not turned off on its page, and goes to the clipboard otherwise. Send Browser Tab takes the front tab of Edge, Chrome, Brave, Opera, Vivaldi, or Firefox; the tray icon's menu has the same as Open Browser Tab On. The Recent list keeps the last 5 links and texts and is still there after a restart. Delete individual entries or clear the whole list. Open a link again or copy any entry from the list.
- **Phone trackpad.** In Nexus on iPhone or Android, open Remote, select this trusted PC, and tap Trackpad. The trackpad supports pointer movement, dragging, all three mouse buttons, scrolling on both axes, and text, Enter, and Backspace from the phone keyboard. On Windows 11 with precision touchpad injection support, a two-finger pinch smoothly magnifies content near the pointer in apps that support the gesture. A three-finger swipe opens Alt+Tab. Continue moving left or right to change the selection, then lift the last finger to activate the selected window. This window switcher needs updated Nexus versions on both the PC and the phone. Windows must be unlocked and remote control enabled both globally and for this phone under Devices. A regular Nexus process cannot send input to apps running as administrator. The UAC secure desktop is unavailable to the trackpad.
- **Remote control.** The Remote tab on an iPhone or an Android phone locks the PC, puts it or its display to sleep, shuts it down (as Shut down in the Start menu does), sets the volume, and presses the Play/Pause, Next, and Previous media keys. Settings › Phone remote turns it off for all phones, and a phone's page under Devices for that one.
- **Calls and messages.** Phone › Calls asks the phone in the section's menu to dial a number or open a ready message; on the phone you tap Call or Send.
- **The phone's photos, contacts, and calendar.** Phone › Phone data: Photos (thumbnails, and Download for the originals), Contacts (search, call, message), and Calendar (14 days); Refresh downloads the data from the phone again. Nexus has to be open on the iPhone.
- **Sound.** Media › Sound: "PC sound → <device>" plays the PC's sound on a phone or on another computer (on Windows 11 without Nexus's own sounds), and plays on the PC the sound a phone or another computer sends from its Media tab. The PC can be muted while the other device plays. The switch also works on a running stream. The phone's sound plays with a reserve that follows how evenly the phone sends it, without clicks.
- **Presence and lock.** The PC tells trusted devices whether it is in use, idle, or locked, and shows theirs on a device's page. Settings › Lock when away locks the PC when the chosen phone goes away, like Dynamic Lock.
- **Window customization.** Settings › Sections in the Nexus window lets you hide Share, Screen, Phone, and Media or choose which tabs and features to show. Devices and Settings are always available. The PC name, startup switch, language, and incoming files folder are on the first Settings screen. Phone remote, away lock, and drivers open on their own pages.
- **Russian.** Settings › Language: System, English, or Русский, after Nexus restarts.
- **Feedback.** Settings › About › Feedback: the address `nexus_app_feedback@proton.me`, Write an email (opens the mail app with a subject and the Nexus version), and Copy address. The app version is in Settings › About. The log is in About › Maintenance: Show Log opens it in a window of its own with the Verbose switch.
- **Support Nexus.** Settings › About: Boosty and Tribute open the donation pages in the browser.
- **Update.** Settings › About › Check for updates: Nexus goes to the internet (to `github.com`) only from this button and from Update. An installed copy downloads `Nexus-<v>-Setup.exe`, checks the list's signature and the SHA-256, and runs the installer silently: it closes Nexus and brings it back into the tray, with no administrator rights. The portable exe downloads the new exe next to itself, swaps places with it, and restarts; the old file (`.old`) is deleted at the next start. The portable exe's folder must be writable.
- **Nexus Direct (experimental).** For two trusted Windows PCs, select Nexus Direct on one and approve the connection on the other. Both need a free Wi-Fi adapter. For Linux, start on Windows and confirm on Linux. For a trusted Android 10 or later device, iPhone or iPad, select Nexus Direct on its card and confirm the connection on the mobile device. Either side can start the connection. On iPhone or iPad, copy the password from Nexus, join the indicated network in Wi-Fi settings and return to the app. Without a shared network, choose Confirm for a new Mac or select Nexus Direct on the card of a trusted Mac detected over Bluetooth. The button is hidden when LAN is available or a direct connection is active. A trusted Mac and PC can connect automatically when Wi-Fi is free at both ends. The PC creates a temporary Wi-Fi Direct access point for the other device and closes it after the session.

- **Do Not Disturb.** Settings › Quiet mode syncs the Windows Do Not Disturb setting with trusted devices. Availability depends on the system interface in the installed Windows version.

### Requirements

- Windows 11 x64 (build 22000 or later) for Setup and Portable.
- .NET SDK 10. The window uses the installed Windows App Runtime.
- Rust ([rustup](https://rustup.rs)) with the MSVC build tools, only for `nexus_ffi.dll`. A PC that only runs the window does not need Rust.
- For the phone microphone in other apps: a virtual microphone, such as [VB-CABLE](https://vb-audio.com/Cable/) or Virtual Audio Cable.
- For iPhone notifications: Bluetooth 4.0 (LE) on the PC.
- For pairing: Windows Hello with a PIN (Settings › Accounts › Sign-in options). Without it Nexus says Hello is not set up and does not confirm a new device.
- For the installer: [Inno Setup 6](https://jrsoftware.org/isdl.php) (`winget install JRSoftware.InnoSetup`).
- To build the virtual display driver: Visual Studio with C++ (v143) and the [Windows Driver Kit](https://learn.microsoft.com/windows-hardware/drivers/download-the-wdk). Without the WDK the build goes on with a warning, and Nexus has no display driver.
- Nexus Direct with Windows needs Bluetooth LE on both devices and a free Wi-Fi Direct adapter that can host a group on the PC.

### Build

First the core library, from the repository root:

```powershell
cargo build -p nexus-ffi --release --target x86_64-pc-windows-msvc
```

Then the app, from `nexus-windows`. The build copies `nexus_ffi.dll` next to the program when it finds it in `target\x86_64-pc-windows-msvc\release\` or `nexus-windows\native\`.

```powershell
dotnet build src\Nexus.App\Nexus.App.csproj
```

The program lands in `nexus-windows\app\`, the display driver in `app\NexusDisplay\`. `Scripts\build-display-driver.ps1` builds it (the Windows Driver Kit headers are needed). The package is not signed at build time and carries no certificate: `NexusDisplaySetup.exe` signs it on the PC the driver is installed on (see First launch). Until the driver sources change, the built package is left in place, so an installed adapter does not stop the build. When Nexus from this folder is running, the build closes it before it replaces the files (and so does `Scripts\package-portable.ps1`), so there are no warnings about files in use; a Nexus run from another folder is left alone. Start Nexus again after the build.

The Windows app does not build on a Mac: there is no .NET SDK or Windows toolchain there.

### Install and run

```powershell
dotnet run --project src\Nexus.App\Nexus.App.csproj
```

One file to hand to another PC, together with the Explorer menu item:

```powershell
.\Scripts\package-portable.ps1
```

The script writes `dist\Nexus-<version>-Portable.exe` and prints its size. When that file is running, it is left in place and the new file is `dist\Nexus-<version>-Portable.updated.exe`.

The build is not signed, so the first time a downloaded copy runs, SmartScreen shows "Windows protected your PC": click More info, then Run anyway. This is needed once.

An installer with a Start menu shortcut and removal from Settings › Apps:

```powershell
.\Scripts\build-installer.ps1
```

The script first builds the same `dist\Nexus-<version>-Portable.exe` (with `-NoBuild` it takes the one already built) and packs it with Inno Setup from `installer\Nexus.iss` into `dist\Nexus-<version>-Setup.exe`, next to the portable one; once installed the program is `Nexus.App.exe`. The installer puts Nexus in `%LOCALAPPDATA%\Programs\Nexus` for the current user only, with no administrator password; the wizard speaks Russian or English, after the Windows language. It can add a desktop icon. A new version installs over the old one: the installer closes the Nexus from that folder; after a silent install (`/VERYSILENT`) it starts it again in the tray, and the wizard offers to start it with a box. Uninstalling closes the Nexus from that folder and removes what it wrote for itself: autostart, the notification registration, and the Explorer menu item. Settings and the device key in `%LOCALAPPDATA%\Nexus` stay, and so does the Nexus Display driver if it was installed: it is removed separately (see Good to know). The installer is not signed either, and SmartScreen asks once.

Uninstall Nexus is in Settings › About › Maintenance. The window lists what this PC has and asks for an administrator once if the Nexus Display driver or Nexus Camera is there: the driver with its certificate, the camera registration, autostart, notifications, the Explorer menu, `%LOCALAPPDATA%\Nexus`. The box "Also remove the device key and the list of trusted devices" is on by default. Once Nexus quits, an installed copy is removed by its `unins000.exe`, and the portable one deletes its exe. A plain uninstall from Settings › Apps removes the same, but keeps `%LOCALAPPDATA%\Nexus` and the key, so a reinstall keeps its pairings.

### Tests

```powershell
dotnet test Nexus.sln
```

Each feature's tests live in `tests\Nexus.<Name>.Tests`.

To check Direct on a paired Mac and PC, run `dotnet run --project tests\Nexus.Direct.Tests -- --radio` alongside the [other computer’s test](../nexus-macos/README.md#tests). Each computer needs exactly one trusted peer of the other platform. This checks BLE and the temporary group on the PC. The Mac stays on its network.

### First launch

- Keep Windows Firewall on. On the first inbound connection Windows asks on its own: allow Nexus. mDNS (UDP 5353) is usually allowed already.
- Administrator rights are not needed: `app.manifest` requests `asInvoker`. The one exception is installing the Nexus Display driver for the virtual display: Windows asks for an administrator once. The install signs the driver on this PC itself: it makes its own self-signed certificate "Nexus Display Driver (this PC)", signs the driver with it, trusts only the public half (the machine's `Root` and `TrustedPublisher` stores), and deletes the private key at once. Nothing else can be signed with that certificate afterwards, not by you and not by whoever built Nexus. The build computer's certificate that older versions trusted is removed. An antivirus may warn about the new trusted certificate. To remove it, run `NexusDisplay\NexusDisplaySetup.exe uninstall <NexusDisplay folder>` as an administrator: it removes the device, every Nexus Display driver package, and the certificate.
- Nexus listens on a random TCP port and publishes it in the `_nexus._tcp` record, field `port`. Nexus Direct temporarily listens on TCP port 47629 at the group address.
- Remote control, calls, photos, contacts, calendar, and sound ask Windows for no permission. The phone needs Nexus running and the matching switches on under Settings › Share from this iPhone (Share from this phone on Android).
- For numbers and `sms:` links in other apps to open Phone › Calls, pick Nexus for `tel:` and `sms:` in Settings › Apps › Default apps.
- iPhone notifications: on Phone › Notifications turn on Show iPhone notifications and pick the iPhone. If it is not listed, open Nexus on the iPhone and keep it on screen, press Search, then Pair, and confirm pairing on the iPhone. The iPhone asks once whether to share notifications with this PC: allow it. If it did not ask, tap ⓘ next to the PC in Settings › Bluetooth on the iPhone and turn on Share System Notifications.

### Good to know

- The sections are in the pane on the left, as on the Mac: Devices, Share, Screen, Phone, and Settings at the bottom, with monochrome icons; under them My devices, with the online dot and the battery. Devices shows how many devices wait for confirmation. A section's tabs are under the page title, and at the right of the title is the section's one device menu (all devices in Share, the computers in Screen, the phones in Phone, and only those online; in Files also unconfirmed ones nearby that can take files); the choice and the tab are kept per section. Drag the pane's right edge to change its width. The window is at least 880×600, uses Mica, and follows the system theme, also when Windows switches between light and dark while Nexus is open. A launch by hand shows the Nexus animation for about a second, as on the Mac and the phones, before the app; a sign-in launch, opening a Nexus that already runs, sending files from the menu, and the window coming back from the tray or from minimized show none. An error shows as a bar at the top of every page: it can be closed and goes away by itself after 10 seconds.
- Lock when away hears the phone over Bluetooth while Nexus is open on it; An iPhone the PC has already recognized is heard with Nexus in the background too, until iOS changes its Bluetooth address (about every 15 minutes). An iPhone paired on the Notifications tab counts as near while it is connected. So does an iPhone connected to the PC over classic Bluetooth (calls, music, Phone Link), as with Windows Dynamic Lock. While Lock when away is on, Bluetooth scans without the one-minute pauses. An iPhone paired on the Notifications tab is also heard from its paired address. A connection makes up no signal: Settings › Lock when away › Bluetooth signal shows "Signal: … dBm" while the signal is heard, "Connected over Bluetooth, no signal heard" while only the connection holds, and "Not heard for … s" when the phone is not heard. A phone close by is −50 to −70 dBm; about −90 dBm counts as far.
- `python3 assets/localization/localize.py` builds the Russian strings from `ru.py` and `ru_windows.py` into `src\Nexus.Localization\ru.json`; `--check-windows` lists the strings without a translation.
- A command without the window, for a check with a Mac:

  ```powershell
  dotnet run --project src\Nexus.Cli -- listen --port 8765 --dir $env:USERPROFILE\Downloads
  dotnet run --project src\Nexus.Cli -- send --host <ip> --port 8765 C:\path\to\file
  ```

  Without the window, pairing and files are accepted on their own. Check the key fingerprint in the log.
- Bluetooth on the PC scans briefly, 4 s every 20 s. After finding a Mac, the PC keeps the BLE connection open, reads fresh details every 12 seconds and replies even if its own advertisement is invisible. With Nexus updated on both computers, Find and Stop work both ways over this connection even when the Mac cannot see the PC’s advertisement.
- An iPhone paired with the PC for its notifications stays on the list while locked, and a Find device ring reaches it while that link is up. Over the same link the PC writes its details to the iPhone, so the iPhone sees the PC over BLE and rings it without Wi-Fi.
- Files dragged with the pointer wait in `%LOCALAPPDATA%\Nexus\pointer-drop` and are removed after an hour.
- Private keys are never written to the log.
- The tray icon comes back by itself when Explorer restarts or was not ready yet after sign-in. Nexus takes the icon from its own exe, so a cleaned temporary folder does not affect the portable app.
- iPhone notifications arrive while Nexus runs (in the tray too). Windows keeps the connection and restores it by itself when the iPhone is near again; the list is then built again, and notifications that were on the iPhone before do not pop up. The chosen iPhone and the switches are kept in `%LOCALAPPDATA%\Nexus\phone-notifications.json`.
- Nexus registers its pop-up notifications with Windows itself, without a package: at start it writes its name and icon to `HKCU\Software\Classes\AppUserModelId\Nexus.App`. After the first notification Nexus shows up in Settings › System › Notifications, where it can be turned off or set up. The portable app works the same way; if the exe moves to another folder, the entry is updated at the next start.
- While the phone camera or microphone runs, Nexus turns off background Wi-Fi scanning: it stalled frames for a fraction of a second. Windows turns it back on by itself after the stream stops.
- Nexus Camera gives apps every phone frame at the phone's own pace. The camera source lives in the Windows Camera Frame Server service: after a Nexus update the new `NexusCamera.dll` is picked up once that service restarts (or after a reboot).
- The virtual monitor appears when the Mac starts showing it and goes away when the Mac window closes. It also goes away when Nexus quits or crashes. The earlier Virtual Display Driver is no longer needed and can be removed with winget.
