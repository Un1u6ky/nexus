# Nexus для iPhone и iPad · Nexus for iPhone and iPad

[Русский](#русский) · [English](#english)

## Русский

### Что это

Приложение Nexus для iPhone и iPad на SwiftUI. Сеть, доверие и файлы идут через Rust-ядро ([nexus-core](../nexus-core)) по `NXS1`. Xcode сам собирает ядро под iOS и iPadOS при каждой сборке. Общее описание проекта: [README.md](../README.md).

### Что умеет

- **Заставка.** Запуск вручную открывается секундной анимацией знака Nexus, как на Mac: фон, логотип, световой импульс, название с полоской, затем приложение. Запуск в фоне, открытие уже работающего Nexus и возврат из фона идут без неё.
- **Устройства.** Вкладка Devices: сверху This iPhone с моделью, системой и зарядом, затем подтверждённые устройства с зарядом прямо в строке; в конце — Add device и Blocked с числом заблокированных. Нажатие на устройство открывает его страницу: состояние, заряд, Find device (Play sound, повторное нажатие останавливает звук), About this device (модель, система, батарея, когда обновлено) и кнопки Remove и Block. «Файлы» переключает на «Обмен › Файлы» и выбирает получателя. «Пульт» и «Медиа» переключают на соответствующие вкладки с выбранным компьютером. В «Разрешениях» можно настроить общий буфер и приём ссылок и текста от компьютера. На странице Add device — «Ищу новые устройства в этой сети» и ожидающие подтверждения (у них оранжевая точка) с кнопками Confirm и Block; число ожидающих стоит красным в строке Add device, а не на вкладке. Новое сопряжение подтверждается Face ID, Touch ID или паролем iPhone. Подтверждение спрашивают оба устройства, и оба показывают один и тот же шестизначный код сопряжения; разрешайте на обоих, только если коды совпали. Блокировка подтверждённого устройства разрывает сопряжение и скрывает вас из его списков после доставки по сети. Для этого Nexus должен быть обновлён на обоих устройствах.
- **Отвязка устройств.** При удалении подтверждённого устройства Nexus разрывает сопряжение на обоих устройствах. Если второе устройство выключено или Nexus закрыт, отзыв сохраняется до следующей встречи в сети. Для повторного сопряжения снова подтвердите устройства.
- **Файлы** в обе стороны. Share › Files: карточка Send to (под именем точка, Online или Offline и Trusted или Not confirmed) раскрывает список устройств, под ней кнопки Files и Photos, ниже идущие передачи и три недавние (плитка по типу файла, имя, «Отправлено на» или «Получено с» и время); All показывает последние 25, они сохраняются после перезапуска. Файлы — единственное, что можно отправить на неподтверждённое устройство: iPhone сначала предупреждает, а на той стороне спросят, принять ли файлы. Буфер, ссылки, медиа, пульт, сведения об устройстве и Find device работают только с подтверждёнными. При первом запуске Nexus один раз предлагает выбрать папку для полученных файлов: выберите «На iPhone → Загрузки», и файлы будут видны прямо там в «Файлах». Если отказаться, файлы лежат в папке Nexus: «На iPhone → Nexus». Папку можно сменить в настройках. Отдельно полученные фотографии поддерживаемых форматов также автоматически копируются в «Фото» после разрешения iOS. Кнопка Show in Files у полученного файла открывает «Файлы» прямо на нём. Из системного меню «Поделиться» Nexus принимает файл и спрашивает, на какой компьютер его отправить. Для видео в «Фото» выберите «Поделиться» → Nexus, дождитесь импорта и откройте Nexus, чтобы выбрать компьютер. Можно выбрать несколько видео или видео вместе с фото. Для импорта видео нужна общая группа приложения (App Group).
- **Буфер обмена** с компьютерами и Android: текст и фото. Под переключателем видно, с какими компьютерами сейчас общий буфер. С iPhone буфер уходит кнопкой Paste: в фоне iOS останавливает приложение, и само оно копирование не видит. В истории дата и время видны под именем устройства. Записи можно удалить по одной или очистить весь список. Кнопка «Копировать» кладёт запись в местный буфер и при включённой синхронизации отправляет её доступным доверенным устройствам. Чтобы получить пропущенную копию, откройте Nexus на iPhone и нажмите «Копировать» в истории на устройстве, которое её отправляет.
- **Камера и микрофон для компьютера.** iPhone снимает камеру и микрофон и шлёт их на доверенный Mac или ПК. Компьютер включает их, пока Nexus на экране, и экран при этом не гаснет. Микрофон продолжает работать и когда Nexus свёрнут или iPhone заблокирован. Камеру у свёрнутого приложения iOS отключает: через 20 секунд вне экрана она останавливается.
- **Найти устройство.** iPhone пищит по команде с другого устройства и сам вызывает звук на другом. Команда идёт по Bluetooth и по сети. Свёрнутый или заблокированный iPhone тоже пищит, если его вызывает Mac или другой iPhone: iOS прячет объявление в фоновую область, которую видят только устройства Apple. Windows и Linux, с которыми iPhone сопряжён для уведомлений, находят его и свёрнутым или заблокированным, пока связь открыта; по ней же iPhone видит такой компьютер и звонит ему без Wi-Fi. Android находит iPhone, только пока Nexus на экране. После смахивания из списка приложений команда не дойдёт, пока Nexus снова не откроют. iOS приостанавливает свёрнутые приложения, поэтому в фоне эта функция работает в узких рамках: чтобы найти iPhone вдали от компьютера или после смахивания Nexus, надёжнее «Локатор» (Find My).
- **Пульт для компьютера.** Вкладка Remote: медиаклавиши (любой плеер на Mac или ПК с Windows), громкость, Mute, блокировка, сон компьютера и его дисплея и выключение (после подтверждения; кнопка доступна, когда компьютер с новой версией Nexus сообщил, что умеет выключаться). Те же Play/Pause и перемотка есть на экране блокировки, пока iPhone играет звук компьютера.
- **Сенсорная панель для Mac, Windows и Linux.** На вкладке «Пульт» выберите доверенный Mac или ПК с Windows или Linux и нажмите «Сенсорная панель» под его именем. Панель откроется горизонтально. Ведите одним пальцем, чтобы двигать курсор, или двумя, чтобы прокручивать. Тап одним, двумя и тремя пальцами нажимает левую, правую и среднюю кнопки мыши соответственно. Для перетаскивания удерживайте кнопку над панелью. Свайп тремя пальцами влево открывает следующий рабочий стол Mac, вправо — предыдущий. Значок клавиатуры открывает клавиатуру iPhone для ввода текста на компьютере. На Windows нужно разблокировать сеанс и разрешить пульт для этого телефона в Nexus. Щипок двумя пальцами плавно приближает или отдаляет содержимое около курсора в приложениях Mac с поддержкой щипка. На Windows 11 с поддержкой виртуальной точной сенсорной панели щипок плавно приближает содержимое в приложениях с поддержкой этого жеста. На Windows свайп тремя пальцами открывает Alt+Tab. Двигайте пальцы влево или вправо, чтобы выбрать окно, и отпустите все три пальца, чтобы подтвердить выбор. На Linux в GNOME и KDE Plasma свайп влево переключает на следующий рабочий стол, вправо — на предыдущий. Рабочий стол должен быть разблокирован. Подтвердите доступ к мыши и клавиатуре, если Linux его запросит. Щипок приближает содержимое под курсором в приложениях с поддержкой жестов тачпада, если Nexus на Linux доступен `/dev/uinput` при запуске.
- **Ссылки (handoff).** Share › Links открывает ссылку в браузере компьютера или кладёт текст в его буфер. В «Командах» есть действие Open on Computer. Список Recent хранит последние 5 ссылок и текстов и остаётся после перезапуска. Ссылка с Mac открывается на iPhone. Записи можно удалить по одной или очистить весь список. По долгому нажатию запись можно открыть, если это ссылка, скопировать или удалить. Дата и время видны под именем устройства.
- **Уведомления.** Колокольчик рядом с шестерёнкой на каждой вкладке; красная точка на нём значит, что пришло новое. Что прислали компьютеры: уведомления, номер для звонка, сообщение для отправки. Ссылки сюда не попадают: они открываются сразу и остаются в Share › Links, в списке Recent, где ссылку можно открыть ещё раз долгим нажатием. iOS не даёт приложению звонить и отправлять SMS само, поэтому iPhone показывает своё «Позвонить» или готовое сообщение, а нажимаете вы. Пока Nexus свёрнут, но жив, приходит уведомление; касание делает то же самое.
- **Фото, контакты и календарь на Mac.** Settings › Share from this iPhone включает Photos, Contacts и Calendar. Mac видит их, пока Nexus открыт на iPhone; выбранные на Mac фото приходят туда оригиналами.
- **Звук компьютера на iPhone.** Mac или ПК с Windows играет свой звук через iPhone: динамик, наушники, AirPods, и с выключенным экраном тоже.
- **Камера и микрофон на вкладке Media.** Карточки Camera и Microphone: под названием Connected или Not connected, справа кнопка Stop, которая подсвечивается, пока компьютер подключён; у подключённого микрофона видна шкала громкости.
- **Звук iPhone на Mac.** На вкладке Media в разделе Sound выберите компьютер и нажмите Start в карточке Start sending (или Пункт управления → долгое нажатие на «Запись экрана» → Nexus). Звук приложений на экране играет на Mac. Пока идёт трансляция, вверху горит красный индикатор, а выбор компьютера заблокирован: другой компьютер выбирается после остановки трансляции. Apple Music, Netflix и другой защищённый звук iOS не отдаёт. Переключатель «Глушить этот iPhone во время передачи» убирает громкость iPhone в ноль сразу, как трансляция началась, и возвращает её, когда трансляция остановлена и Nexus на экране. Переключатель «Mute this iPhone while sending» работает и во время трансляции. Если iOS сама завершила трансляцию, Nexus замечает это за несколько секунд, снимает статус отправки и возвращает громкость.
- **Второй монитор для компьютера.** На Mac, ПК с Windows или Linux нажмите Add Display в Nexus, и на вкладке Media в разделе Second display появится этот компьютер с кнопкой Use as Display. iPhone становится ещё одним монитором компьютера в альбомной ориентации, размером своего экрана в пикселях без полосы рядом с Dynamic Island и такой же у другого края, где экран скруглён. Касание — щелчок, перетаскивание держит кнопку, удержание полсекунды — правый щелчок, двумя пальцами — прокрутка, тремя — полоска с кнопкой Disconnect. Доверенный iPhone компьютер пускает без вопроса. Когда Nexus уходит в фон, монитор пропадает. Сам iPhone монитором своего экрана не делится.
- **Дополнительные функции iPad.** В «Экране» можно подключиться к уже демонстрируемому экрану доверенного Mac, Windows или Linux, управлять касанием, мышью, трекпадом и клавиатурой, пользоваться вторым монитором компьютера. На обеих вкладках видны только готовые к подключению доверенные компьютеры. Удалённое управление iPad и создание дополнительного системного монитора на нём недоступны. Сенсорная панель и команды управления компьютером объединены в «Пульте». При первом новом подключении к экрану Mac или Windows нужно разрешение на компьютере с обновлённым Nexus. В «Телефоне» доступны уведомления Android через обновлённый Nexus (разрешите их передачу на телефоне), баннеры, ответы и автоматическое копирование одноразовых кодов. Код хранится локально в буфере две минуты. При подключении по Bluetooth уведомления Android приходят и в свёрнутый Nexus без Wi-Fi; состояние соединения видно на странице уведомлений. Для работы со свёрнутым Android включите там фоновую работу Nexus. После принудительного закрытия приложения iPadOS не гарантирует доставку. Там же — запрос звонка и сообщения с подтверждением на телефоне, чтение контактов, календаря и фото с разрешения телефона, получение оригиналов фото обычной передачей файлов. В «Медиа» можно отдавать камеру и микрофон iPad компьютеру и передавать звук в обе стороны. В «Обмене» доступны перетаскивание и вставка файлов для доверенного получателя. Системные виртуальные устройства и общий курсор iPadOS не предоставляет.
- **Присутствие.** iPhone сообщает компьютерам, на экране ли Nexus, в фоне или телефон заблокирован; у подтверждённых устройств видно их состояние.
- **Чего нет, потому что iOS не даёт:** чтение чужих уведомлений, SMS и iMessage, звонок и отправка без касания, снятие звука iPhone без системной трансляции и защищённого звука (Apple Music, Netflix), работа в фоне после того, как iOS приостановила Nexus.
- **Лог.** Settings › Log, в самом низу настроек: подключения, подтверждения, передачи, решения о входящих файлах и ошибки; Copy log копирует его для письма.
- **Обратная связь.** Settings › Feedback (отдельная страница в Settings): адрес `nexus_app_feedback@proton.me`, кнопки «Написать письмо» (открывает почту с темой и версией Nexus) и «Скопировать адрес». В самом низу настроек написана версия приложения.
- **Поддержать Nexus.** Settings › About (отдельная страница рядом с Feedback): кнопки Boosty и Tribute открывают страницы донатов в браузере. Сборка для App Store прячет страницу флагом `NEXUS_STORE_BUILD`: App Store принимает чаевые только через In-App Purchase.
- **Проверка обновлений.** Settings, отдельная карточка под About, с номером версии: «Проверить обновления» показывает «Вышла версия X» и ссылку на страницу выпуска; Nexus выходит в интернет (на `github.com`) только по этой кнопке. Поставить `.ipa` изнутри приложения iOS не даёт: новую версию ставьте так же, как эту. Если Nexus установлен из source в SideStore, обновление предлагает уже SideStore (см. «Готовый .ipa без Xcode»).

- **Фокусирование.** В настройках включите синхронизацию «Не беспокоить» и разрешите доступ к состоянию фокусирования. Пока Nexus работает, iPhone сообщает состояние доверенным устройствам. Для применения входящего запроса напрямую нужны команды `Nexus Focus On` и `Nexus Focus Off`, которые создаёт Nexus на Mac и которые можно синхронизировать через iCloud. Автоматическое изменение доступно через Mac с включённым «На всех устройствах» в настройках Apple.

### Что нужно

- Mac с Xcode. Command Line Tools, которыми собирается приложение Mac, iPhone-сборку не делают.
- Rust ([rustup](https://rustup.rs)). Нужные цели `aarch64-apple-ios` и `aarch64-apple-ios-sim` скрипт сборки добавляет сам.
- iPhone с iOS 17 или новее либо iPad с iPadOS 17 или новее (Liquid Glass — с iPadOS 26).
- Apple ID. Бесплатного хватает, чтобы поставить на свой iPhone или iPad.

### Сборка

Откройте `nexus-ios/Nexus.xcodeproj` в Xcode. Перед компиляцией Xcode запускает `Scripts/build-core.sh`: тот собирает `libnexus_ffi.a` под телефон или под симулятор.

Проверить, что всё компилируется, можно из терминала, без подписи и без телефона:

```bash
cd nexus-ios
xcodebuild -project Nexus.xcodeproj -scheme Nexus -configuration Debug \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

### Установка и запуск

1. Один раз откройте Xcode, чтобы он докачал компоненты.
2. Подключите iPhone или iPad кабелем и нажмите на устройстве «Доверять».
3. Вверху Xcode вместо симулятора выберите свой iPhone или iPad.
4. Цели Nexus, NexusBroadcast и NexusShare → Signing & Capabilities: включите Automatically manage signing и выберите свою Apple ID в Team у всех трёх. Чтобы Team не попал в файл проекта и в git, вместо этого создайте `nexus-ios/Local.xcconfig` со строкой `DEVELOPMENT_TEAM = ваш Team ID`: git этот файл не отслеживает. Если Xcode скажет, что bundle id `local.nexus.ios` занят, поменяйте настройку `NEXUS_BUNDLE_ID` на уровне проекта (Build Settings → User-Defined), например на `local.nexus.ios.123`: из неё берутся id приложения, расширений (`.broadcast` и `.share`) и App Group (`group.…`). Если Xcode не даёт App Group для бесплатной Apple ID, общая группа потребуется для передачи звука iPhone и импорта видео из меню «Поделиться».
5. Нажмите Run. Если iPhone пишет, что разработчик не доверенный: «Настройки → Основные → VPN и управление устройством» → доверить своей Apple ID.

С бесплатной Apple ID установка живёт около 7 дней, потом нажмите Run снова.

### Готовый .ipa без Xcode

Возьмите `Nexus-<версия>.ipa` из артефактов ручного запуска GitHub Actions или со страницы релиза, если файл к нему приложен. Он не подписан Apple: на iPhone его ставят своей Apple ID через [AltStore](https://altstore.io) или [Sideloadly](https://sideloadly.io) на Mac или Windows.

1. Поставьте AltStore или Sideloadly на компьютер и войдите своей Apple ID (бесплатной достаточно).
2. Подключите iPhone и откройте в программе скачанный `Nexus-<версия>.ipa`.
3. На iPhone: «Настройки → Основные → VPN и управление устройством» → доверить своей Apple ID. На iOS 16 и новее ещё включите «Настройки → Конфиденциальность и безопасность → Режим разработчика».

Если хотите обновлять подпись прямо на iPhone, установите [SideStore](https://docs.sidestore.io/docs/installation/prerequisites.html) и импортируйте в него IPA Nexus. SideStore может обновлять подпись в фоне, когда iOS это позволяет. Для обновления нужны Wi-Fi и активный LocalDevVPN.

**Обновления через SideStore source.** У Nexus есть свой source: `https://github.com/Un1u6ky/nexus/releases/latest/download/sidestore.json` (тот же адрес добавляется и в AltStore). В SideStore откройте Sources → + и вставьте адрес: Nexus появится в списке этого source. Нажмите Get у Nexus — так он установится из source, а не ручным импортом .ipa, и дальше SideStore сам заметит новую версию при проверке source и покажет обновление в My Apps; останется нажать Update там. Nexus, импортированный в SideStore вручную отдельным .ipa, с source не связывается: чтобы получать обновления, поставьте его заново из source. Обновление подписи бесплатной Apple ID (7 дней) SideStore по-прежнему делает сам при refresh — это отдельно от версии приложения.

С бесплатной Apple ID подпись живёт 7 дней: AltStore продлевает её сам, пока компьютер с AltStore в той же сети; в Sideloadly поставьте .ipa заново. Программа переподписывает и App Group, обычно под новым именем вместе с новым идентификатором приложения (например `group.local.nexus.ios.<команда>`). Nexus берёт имя группы из профиля подписи, поэтому звук iPhone на компьютер работает, если она её выдала.

Собрать такой .ipa самому (нужны Xcode и Rust):

```bash
nexus-ios/Scripts/build-ipa.sh
```

Файл появится в `nexus-ios/build/Nexus-<версия>.ipa`. На GitHub его собирает workflow «iPhone .ipa», только если запустить его вручную (Actions › iPhone .ipa › Run workflow): файл остаётся артефактом запуска. Релиз этот workflow не запускает, `.ipa` можно приложить к релизу вручную.

### Тесты

Тесты лежат в `NexusDeviceTests`. В Xcode: Product → Test (⌘U), на подключённом iPhone или iPad либо в симуляторе. Тесты запускаются внутри приложения Nexus и на английском, какой бы язык ни стоял на телефоне: они сверяют английский текст.

### Первый запуск

Разрешите локальную сеть, Bluetooth, камеру, микрофон и уведомления. Без локальной сети iPhone не увидит компьютеры, без Bluetooth не будет «найти устройство», без уведомлений Nexus не напомнит о звонке и ссылке в фоне. При получении первой фотографии iOS запрашивает разрешение на добавление в «Фото». Фото, контакты и календарь iOS спрашивает, когда вы включаете их в Settings › Share from this iPhone.

### Полезно знать

- Язык: Settings › Language открывает Настройки iOS, где у Nexus свой язык (русский или английский).

- На iPhone разделы — четыре вкладки внизу экрана: Devices (страница каждого устройства со сведениями и Find device, Add device и Blocked), Share (Files, Clipboard, Links; между ними можно перелистывать свайпом влево и вправо), Media (Camera and microphone и Sound) и Remote. Заголовок вкладки стоит в одной строке с колокольчиком и шестерёнкой. Настройки по порядку: этот iPhone, папка для файлов, «Разделы в окне Nexus», язык, Access for this iPhone, Feedback, About и Log. Приложение работает и в вертикальной, и в горизонтальной ориентации: экран поворачивается вместе с iPhone.
- На iPad шесть разделов: «Устройства», «Обмен», «Экран», «Телефон», «Медиа» и «Пульт». Они находятся слева в сворачиваемой панели в обеих ориентациях; в узком окне остаются значки. В широком окне список устройств и сведения о выбранном устройстве, а также отправка файлов и история передач видны рядом. Можно открыть несколько окон кнопкой «Новое окно», каждое со своим разделом и выбранными устройствами. Клавиатура: ⌘1–⌘6 — разделы, ⌘⌃S — боковая панель, ⌘, — настройки, ⌘N — новое окно. Мышь и трекпад работают с системными элементами интерфейса.
- В «Настройки › Разделы в окне Nexus» можно скрыть вкладки «Обмен», «Медиа» и «Пульт» целиком или выбрать отдельные функции. Например, в «Медиа» можно оставить только виртуальный монитор. По умолчанию всё показано, «Устройства» доступны всегда. Выбор сохраняется на iPhone и применяется сразу. Скрытие меняет интерфейс. Настройки доступа, системное меню «Поделиться» и активные сеансы продолжают работать.
- В фоне iOS приостанавливает камеру. Если вернуться в Nexus в течение 20 секунд, захват возобновится. После этого срока Nexus останавливает камеру. Уже подключённый микрофон может продолжать работу в фоне. Пункт управления и Центр уведомлений сами по себе не останавливают захват.
- Передача файлов, которая уже идёт, продолжается около полуминуты после ухода Nexus с экрана; если за это время не закончилась, обрывается. Закрытое в переключателе программ приложение обрывает её сразу.
- Пункт Remote camera на Mac скрыт: системная камера для других программ на Mac требует платный Apple Developer Program. Картинку с iPhone на Mac видно в OBS, а на Windows — как камеру Nexus Camera.
- В Пункте управления, в «Аудио и видео», для камеры Nexus есть Портрет, Студийный свет, Реакции и подсветка краёв. Часть из них работает только при меньшей частоте кадров: в 1080p 60 к/с их может не быть.

## English

### What it is

The Nexus app for iPhone and iPad, in SwiftUI. The network, trust, and files go through the Rust core ([nexus-core](../nexus-core)) over `NXS1`. Xcode builds the core for iOS and iPadOS on every build. Project overview: [README.md](../README.md).

### What it does

- **Launch animation.** A launch by hand opens with a one-second animation of the Nexus mark, as on the Mac: the background, the logo, a light pulse, the name with a bar, then the app. A launch in the background, opening a Nexus that already runs, and coming back from the background show none.
- **Devices.** The Devices tab: This iPhone first with its model, system, and battery, then the confirmed devices with their battery right in the row; then Add device and Blocked with the number of blocked devices. A tap on a device opens its page: the state, the battery, Find device (Play sound; a second tap stops it), About this device (model, system, battery, when it was updated), and Remove and Block. Files switches to Share › Files and selects the recipient. Remote and Media switch to their tabs with the computer selected. Permissions control shared clipboard and incoming links and text from computers. Add device shows "Looking for new devices on this network…" and the devices waiting for confirmation (an orange dot), each with Confirm and Block; the number of waiting devices is drawn in red on the Add device row, not on the tab. A new pairing is confirmed with Face ID, Touch ID, or the iPhone passcode. Both devices ask for the confirmation and show the same six-digit pairing code; allow on both only if the codes match. Blocking a confirmed device ends the pairing and hides you from its lists once the block is delivered over the network. This requires an updated Nexus on both devices.
- **Unpairing devices.** Removing a confirmed device unpairs the two devices. If the other device is offline or Nexus is closed, Nexus keeps the revocation and delivers it when the two apps can reach each other again. To pair again, confirm the devices again.
- **Files** both ways. Share › Files: the Send to card (under the name a dot, Online or Offline, and Trusted or Not confirmed) drops down the list of devices, Files and Photos sit under it, then running transfers and the three most recent ones (a tile for the kind of file, the name, Sent to or Received from, and the time); All shows the last 25, kept after a restart. Files are the one thing that can go to a device that is not confirmed: the iPhone warns first, and the other side asks whether to accept them. The clipboard, links, media, the remote, device details, and Find device work only with confirmed devices. On first launch Nexus asks once where received files go: pick On My iPhone › Downloads and they show up right there in Files. Without it, they go to the Nexus folder, which Files lists under On My iPhone › Nexus. The folder can be changed in Settings. Supported photos received as individual files are also copied automatically to Photos once iOS grants permission. Show in Files on a received file opens Files right on it. From the system Share sheet, Nexus takes a file and asks which computer should get it. In Photos, choose Share → Nexus for videos, wait for the import, then open Nexus to pick a computer. You can select multiple videos or a mix of photos and videos. Video import requires the App Group.
- **Clipboard** with computers and Android: text and photos. The line under the switch names the computers that share the clipboard now. From the iPhone the clipboard leaves with the Paste button: iOS stops the app in the background, so it cannot see copies on its own. The history shows the date and time below the source device name. Delete an entry or clear the whole list. Copy puts an entry on the local clipboard and, while sync is on, sends it to reachable trusted devices. To receive a missed copy, open Nexus on the iPhone and click Copy in the history on the sending device.
- **Camera and microphone for a computer.** The iPhone captures its camera and microphone and sends them to a trusted Mac or PC. A computer turns them on while Nexus is on screen, and the screen stays awake meanwhile. The microphone keeps going when Nexus leaves the screen or the iPhone is locked. iOS turns the camera off for an app that is off screen: after 20 seconds away it stops.
- **Find device.** The iPhone beeps on another device's command and rings other devices. The command goes over Bluetooth and over the network. A backgrounded or locked iPhone beeps too when a Mac or another iPhone rings it: iOS moves the advertisement into a background area that only Apple devices see. Windows and Linux paired with the iPhone for its notifications find it backgrounded or locked too while that link is up; over the same link the iPhone sees such a computer and rings it without Wi-Fi. Android finds the iPhone only while Nexus is on screen. After a swipe away from the app switcher the command does not arrive until Nexus is opened again. iOS suspends apps in the background, so this feature works within narrow limits there: to find an iPhone away from the computer, or after Nexus was swiped away, Find My is the more reliable choice.
- **A remote for a computer.** The Remote tab: media keys (any player on a Mac or a Windows PC reacts), volume, Mute, lock, sleep for the computer and its display, and Shut down (after a confirmation; the button turns on once a computer with a new Nexus says it can shut down). The same Play/Pause and skip are on the lock screen while the iPhone plays the computer's sound.
- **Trackpad for Mac, Windows, and Linux.** In Remote, select a trusted Mac, Windows PC, or Linux PC and tap Trackpad below its name. The panel opens in landscape. Move one finger to point or two to scroll. Tap with one, two, or three fingers to left-click, right-click, or middle-click. Hold a button above the panel to drag. Swipe left with three fingers for the next Mac desktop or right for the previous one. Tap the keyboard icon to type on the computer. On Windows, unlock the session and allow remote control for this phone in Nexus. Pinching with two fingers smoothly magnifies content around the pointer in Mac apps that support trackpad pinch gestures. On Windows 11 with precision touchpad injection support, pinch to smoothly magnify content in apps that support the gesture. On Windows, swipe with three fingers to open Alt+Tab, move left or right to select a window, and lift all three fingers to confirm. On Linux with GNOME or KDE Plasma, swipe left for the next workspace or right for the previous one. Unlock the desktop and grant mouse and keyboard access if prompted. If Nexus on Linux can open `/dev/uinput` at startup, pinch to zoom content under the pointer in apps that support touchpad gestures.
- **Links (handoff).** Share › Links opens a link in the computer's browser or puts text on its clipboard. Shortcuts has an Open on Computer action. The Recent list keeps the last 5 links and texts and is still there after a restart. A link from the Mac opens on the iPhone. Delete individual entries or clear the whole list. Touch and hold an entry to open its link, copy it, or delete it. The date and time appear below the device name.
- **Notifications.** The bell next to the gear on every tab; a red dot on it means something new arrived. What computers sent: notifications, a number to call, a message to send. Links do not go here: they open at once and stay under Share › Links, in Recent, where a touch and hold opens a link again. iOS lets no app call or send an SMS by itself, so the iPhone shows its own Call prompt or a ready message and you tap. While Nexus is in the background but alive, a notification comes; a tap does the same.
- **Photos, contacts, and calendar on the Mac.** Settings › Share from this iPhone turns on Photos, Contacts, and Calendar. The Mac sees them while Nexus is open on the iPhone; photos picked on the Mac arrive there as originals.
- **Computer sound on the iPhone.** A Mac or a Windows PC plays its sound through the iPhone: speaker, headphones, AirPods, with the screen off too.
- **Camera and microphone on the Media tab.** The Camera and Microphone cards: Connected or Not connected under the name, and Stop on the right, which lights up while a computer is connected; a connected microphone shows a level bar.
- **iPhone sound on the Mac.** On the Media tab under Sound pick a computer and tap Start on the Start sending card (or Control Center → touch and hold Screen Recording → Nexus). The sound of the apps on screen plays on the Mac. A red indicator shows at the top while the broadcast runs, and the choice of computer is locked: pick another computer after the broadcast stops. iOS keeps Apple Music, Netflix, and other protected sound out. Mute this iPhone while sending turns the iPhone's volume to zero as soon as the broadcast starts and brings it back once the broadcast stopped and Nexus is on screen. The "Mute this iPhone while sending" switch also works during a broadcast. When iOS ends the broadcast by itself, Nexus notices within a few seconds, clears the sending state, and brings the volume back.
- **A second display for a computer.** On a Mac, Windows PC, or Linux computer press Add Display in Nexus, and the Media tab lists that computer under Second display with Use as Display. The iPhone becomes one more monitor of the computer, in landscape, at its own screen size in pixels less the strip beside the Dynamic Island and one as wide at the other end, where the screen is round. A tap clicks, a drag holds the button, a half-second hold is a right click, two fingers scroll, and three fingers show a bar with Disconnect. The computer lets a trusted iPhone in without asking. When Nexus goes to the background, the monitor goes away. The iPhone does not offer a monitor of its own.
- **Additional iPad features.** Screen connects to a trusted Mac, Windows, or Linux computer already sharing its screen, with touch, mouse, trackpad, and keyboard input, a second display. Both tabs list trusted computers ready to connect. Remote input on iPad and creating an extra system display on it are unavailable. The trackpad and computer controls are combined in Remote. A new connection to a Mac or Windows desktop asks for approval on the updated host. Phone shows Android notifications from an updated Nexus (enable sharing on the phone), banners, replies, and automatic copying of one-time codes. Codes stay in the local clipboard for two minutes. With Bluetooth connected, Android notifications reach Nexus in the background without Wi-Fi; the notifications page shows the connection state. Enable background operation on Android to receive them while Nexus is off screen there too. iPadOS does not guarantee delivery after the app is force-quit. It also has call and message requests confirmed on the phone, reading contacts, calendar, and photos with permission on the phone, and downloading photo originals through file transfer. Media shares the iPad’s camera and microphone with a computer and streams sound in both directions. Share also supports dragging and pasting files to a trusted recipient. iPadOS does not provide system-wide virtual devices or the shared pointer.
- **Presence.** The iPhone tells computers whether Nexus is on screen, in the background, or the phone is locked; confirmed devices show theirs.
- **Not there, because iOS does not allow it:** reading other apps' notifications, SMS, and iMessage; calling or sending without a tap; capturing the iPhone's sound without the system broadcast, or protected sound (Apple Music, Netflix); working in the background once iOS suspended Nexus.
- **Log.** Settings › Log, at the very bottom of Settings: connections, pairings, transfers, answers to incoming files, and errors; Copy log copies it for an email.
- **Feedback.** Settings › Feedback (its own page in Settings): the address `nexus_app_feedback@proton.me`, Write an email (opens the mail app with a subject and the Nexus version), and Copy address. The app version is at the very bottom of Settings.
- **Support Nexus.** Settings › About (its own page next to Feedback): Boosty and Tribute open the donation pages in the browser. An App Store build hides the page with the `NEXUS_STORE_BUILD` flag: the App Store takes tips only through In-App Purchase.
- **Check for updates.** Settings, its own card under About, with the version: Check for updates shows "Version X is out." and a link to the release page; Nexus goes to the internet (to `github.com`) only from this button. iOS does not let an app install an `.ipa`: install a new version the way you installed this one. When Nexus was installed from the SideStore source, SideStore is the one to offer the update (see "A ready .ipa without Xcode").

- **Focus.** In Settings, enable Share Do Not Disturb and allow Focus status access. While Nexus runs, the iPhone shares its status with trusted devices. To apply a request directly, use the `Nexus Focus On` and `Nexus Focus Off` shortcuts that Nexus creates on the Mac and that can sync through iCloud. Automatic changes are available through a Mac with Share Across Devices enabled in Apple settings.

### Requirements

- A Mac with Xcode. The Command Line Tools that build the Mac app cannot build for iPhone.
- Rust ([rustup](https://rustup.rs)). The build script adds the `aarch64-apple-ios` and `aarch64-apple-ios-sim` targets itself.
- An iPhone with iOS 17 or newer or an iPad with iPadOS 17 or newer (Liquid Glass on iPadOS 26 and later).
- An Apple ID. A free one is enough for your own iPhone or iPad.

### Build

Open `nexus-ios/Nexus.xcodeproj` in Xcode. Before compiling, Xcode runs `Scripts/build-core.sh`, which builds `libnexus_ffi.a` for the phone or the simulator.

To check that everything compiles from a terminal, without signing or a phone:

```bash
cd nexus-ios
xcodebuild -project Nexus.xcodeproj -scheme Nexus -configuration Debug \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

### Install and run

1. Open Xcode once so it downloads its components.
2. Connect the iPhone or iPad with a cable and tap Trust on the device.
3. At the top of Xcode pick your iPhone or iPad instead of a simulator.
4. Nexus, NexusBroadcast, and NexusShare targets → Signing & Capabilities: turn on Automatically manage signing and pick your Apple ID as the Team on all three. To keep the team out of the project file and out of git, create `nexus-ios/Local.xcconfig` with the line `DEVELOPMENT_TEAM = your team ID` instead: git ignores that file. If Xcode says the bundle id `local.nexus.ios` is taken, change the project-level `NEXUS_BUNDLE_ID` setting (Build Settings → User-Defined), for example to `local.nexus.ios.123`: the app id, the extension IDs (`.broadcast` and `.share`), and the app group (`group.…`) all come from it. If Xcode gives no app group to a free Apple ID, the App Group is required for sending iPhone sound and importing videos from the Share sheet.
5. Press Run. If the iPhone says the developer is not trusted: Settings → General → VPN & Device Management → trust your Apple ID.

With a free Apple ID the install lasts about 7 days; then press Run again.

### A ready .ipa without Xcode

Download `Nexus-<version>.ipa` from the artifacts of a manually triggered GitHub Actions run, or from the release page if it is attached there. Apple has not signed it: people install it on an iPhone with their own Apple ID through [AltStore](https://altstore.io) or [Sideloadly](https://sideloadly.io) on a Mac or a Windows PC.

1. Install AltStore or Sideloadly on the computer and sign in with your Apple ID (a free one is enough).
2. Connect the iPhone and open the downloaded `Nexus-<version>.ipa` in that program.
3. On the iPhone: Settings → General → VPN & Device Management → trust your Apple ID. On iOS 16 and later also turn on Settings → Privacy & Security → Developer Mode.

To refresh the signature on your iPhone, install [SideStore](https://docs.sidestore.io/docs/installation/prerequisites.html) and import the Nexus IPA into it. SideStore can refresh in the background when iOS allows it. Refreshing requires Wi-Fi and an active LocalDevVPN connection.

**Updates through a SideStore source.** Nexus has its own source: `https://github.com/Un1u6ky/nexus/releases/latest/download/sidestore.json` (the same address can be added to AltStore too). In SideStore open Sources → + and paste the address: Nexus appears in that source's list. Tap Get on Nexus — that installs it from the source instead of by importing an .ipa by hand, and from then on SideStore notices a new version when it checks the source and shows the update in My Apps; you tap Update there. A Nexus imported into SideStore by hand as a separate .ipa is not linked to the source: install it again from the source to receive updates. Refreshing the free Apple ID signature (7 days) is still SideStore's own job on refresh — that is separate from the app version.

With a free Apple ID the signature lasts 7 days: AltStore renews it on its own while the computer running AltStore is on the same network; with Sideloadly install the .ipa again. The program signs the app group again too, usually under a new name that follows the new bundle id (for example `group.local.nexus.ios.<team>`). Nexus reads the group name from the signing profile, so the iPhone's sound reaches a computer when it grants one.

To build such an .ipa yourself (Xcode and Rust needed):

```bash
nexus-ios/Scripts/build-ipa.sh
```

It lands in `nexus-ios/build/Nexus-<version>.ipa`. On GitHub the "iPhone .ipa" workflow builds it only when run by hand (Actions › iPhone .ipa › Run workflow): the file stays an artifact of that run. The workflow runs independently of releases. The `.ipa` can be attached to a release manually.

### Tests

The tests are in `NexusDeviceTests`. In Xcode: Product → Test (⌘U), on a connected iPhone or iPad, or in the simulator. They run inside the Nexus app and in English, whatever the phone's language: they compare the English text.

### First launch

Allow Local Network, Bluetooth, the camera, the microphone, and notifications. Without Local Network the iPhone does not see the computers, without Bluetooth there is no Find device, and without notifications Nexus cannot remind you of a call or a link in the background. When the first photo arrives, iOS asks for permission to add it to Photos. iOS asks for Photos, Contacts, and Calendar when you turn them on in Settings › Share from this iPhone.

### Good to know

- Language: Settings › Language opens iOS Settings, where Nexus has its own language (Russian or English).

- On iPhone, the sections are four tabs at the bottom of the screen: Devices (each device's own page with its details and Find device, Add device, and Blocked), Share (Files, Clipboard, Links; swipe left or right to move between them), Media (Camera and microphone, and Sound), and Remote. The tab's title sits on the same line as the bell and the gear. Settings, in order: this iPhone, the save folder, Sections in the Nexus window, the language, Access for this iPhone, Feedback, About, and Log. The app works in portrait and in landscape: the screen turns with the iPhone.
- On iPad, the six sections (Devices, Share, Screen, Phone, Media, Remote) sit in a collapsible sidebar on the left in both orientations; narrow windows show icons. Wide windows show the device list alongside its details, and file sending alongside transfer history. New window opens another window with its own section and selected devices. Keyboard shortcuts: ⌘1–⌘6 for sections, ⌘⌃S for the sidebar, ⌘, for settings, and ⌘N for a new window. Mouse and trackpad work with the system controls.
- Settings → Sections in the Nexus window lets you hide Share, Media, and Remote or choose individual features, for example to keep only the virtual display in Media. Everything is shown by default, and Devices is always available. Changes apply immediately and are saved on the iPhone. Hiding pages changes the interface. Access settings, the system Share sheet, and active sessions keep working.
- iOS pauses the camera in the background. Return to Nexus within 20 seconds to resume capture. After that, Nexus stops the camera. An already connected microphone can keep running in the background. Opening Control Center or Notification Center by itself does not stop capture.
- A file transfer that is already running goes on for about half a minute after Nexus leaves the screen; if it has not finished by then, it breaks. Closing the app in the app switcher breaks it at once.
- The Mac hides Remote camera: a system camera for other apps on a Mac needs a paid Apple Developer Program membership. The iPhone picture shows in OBS on a Mac and as the Nexus Camera on Windows.
- Control Center › Video Effects offers Portrait, Studio Light, Reactions, and Edge Light for the Nexus camera. Some of them need a lower frame rate: at 1080p 60 fps they may be missing.
