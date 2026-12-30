# Nexus для Android · Nexus for Android

[Русский](#русский) · [English](#english)

## Русский

### Что это

Приложение Nexus для телефона на Android, на Kotlin. Сеть, доверие и файлы идут через Rust-ядро ([nexus-core](../nexus-core)) по `NXS1`. Сборка сама собирает ядро под телефон (`libnexus_ffi.so`). Общее описание проекта: [README.md](../README.md).

Исходники окна и `FeatureHub` (сообщения фич) — в `nexus-app`, вызовы ядра через JNI, схемы сообщений и русский перевод (`L`) — в `core`, общие детали Material 3 — в `ui`, каждая возможность — в своей папке `features/<name>`.

### Что умеет

- **Разделы в окне Nexus.** В настройках можно скрыть вкладки «Обмен», «Медиа» и «Пульт» целиком или выбрать отдельные функции. Например, на вкладке «Пульт» можно оставить только сенсорную панель. «Устройства» и настройки доступны всегда. Выбор сохраняется после перезапуска. На планшете и раскрытом складном смартфоне окно автоматически переходит к боковой панели «Устройства», «Обмен», «Экран», «Телефон», «Медиа» и «Пульт». В настройках разделов планшета используется тот же порядок: «Обмен», «Экран», «Телефон», «Медиа» и «Пульт». Панель с названием Nexus плавно сворачивается до значков, а заголовок раздела и колокольчик уведомлений находятся над рабочей областью справа. Внутри разделов вкладки переключаются кнопками и свайпом. На узком внешнем экране остаются четыре вкладки телефона.

- **Заставка.** Запуск вручную открывается секундной анимацией знака Nexus, как на Mac: фон, логотип, световой импульс, название с полоской, затем приложение. Запуск в фоне, открытие уже работающего Nexus и возврат из фона идут без неё.
- **Nexus Direct.** Сначала создайте пару в общей сети. На Android 10 и новее без общей сети отправьте файл доверенному устройству или откройте его страницу в «Устройствах» и нажмите «Подключиться» в карточке Nexus Direct. Для Mac, iPhone и iPad сеть создаёт Android, для Windows — ПК. Между двумя Android на совместимых устройствах Nexus старается сохранить подключение к интернету по Wi-Fi. Если телефон не поддерживает Wi-Fi Direct, он может попросить другой Android или Linux создать сеть. Обновите Nexus на обоих устройствах и подтвердите системные запросы. В карточках второго экрана и удалённого стола так же можно подключиться к доверенному компьютеру рядом по Bluetooth; после подключения экран откроется сам. Через две минуты простоя соединение закрывается.
- **Устройства.** Вкладка Devices: сверху This phone с моделью, системой и зарядом, затем подтверждённые устройства с зарядом прямо в строке; в конце — Add device и Blocked с числом заблокированных. У неподтверждённого устройства рядом только по Bluetooth кнопка Confirm работает без общей сети и показывает тот же код на обоих устройствах. Нажатие на устройство открывает его страницу: состояние, заряд, Find device (Play sound, повторное нажатие останавливает звук), About this device (модель, система, батарея, когда обновлено), карточка Nexus Direct для доверенного устройства рядом без LAN, раздел «Соединение» (маршрут LAN или Nexus Direct, последняя задержка ping, число возобновлённых передач и кнопка «Проверить соединение») и кнопки Remove и Block. «Файлы» переключает на «Обмен › Файлы» и выбирает получателя. «Пульт» и «Медиа» переключают на соответствующие вкладки с выбранным компьютером. В «Разрешениях» можно настроить общий буфер и приём ссылок и текста от компьютера. На странице Add device — «Ищу новые устройства в этой сети» и ожидающие подтверждения (у них оранжевая точка) с кнопками Confirm и Block; число ожидающих стоит красным в строке Add device, а не на вкладке. У подтверждённого устройства зелёная точка, пока оно в сети, и серая, когда его нет. Новое сопряжение подтверждается отпечатком или лицом, если Android разрешает использовать эту биометрию для операций с ключами, либо кодом экрана блокировки. На Android 8–10 код вводится в отдельном системном окне. Подтверждение спрашивают оба устройства, и оба показывают один и тот же шестизначный код сопряжения; разрешайте на обоих, только если коды совпали. Блокировка подтверждённого устройства разрывает сопряжение и скрывает вас из его списков после доставки по сети. Для этого Nexus должен быть обновлён на обоих устройствах. На планшете в вертикальной ориентации сведения и действия выбранного устройства открываются на отдельной странице, а при достаточной ширине горизонтального окна рядом со списком. Кнопка возврата видна в обоих случаях и закрывает карточку, оставляя главный список устройств. Кнопки «Файлы», «Экран» (для компьютера) или «Телефон» (для мобильного устройства), «Медиа» ведут к соответствующим разделам.
- **Отвязка устройств.** При удалении подтверждённого устройства Nexus разрывает сопряжение на обоих устройствах. Если второе устройство выключено или Nexus закрыт, отзыв сохраняется до следующей встречи в сети. Для повторного сопряжения снова подтвердите устройства.
- **Работа в фоне.** Включается в настройках: «Keep running in the background», по умолчанию выключено. Тогда Nexus работает и когда закрыт: в шторке висит уведомление, а ядро, сеть и Bluetooth не засыпают, в том числе после перезагрузки телефона.
- **Файлы** в обе стороны, в том числе когда Nexus закрыт. Share › Files: карточка Send to с выбранным устройством раскрывает список (под именем точка, Online или Offline и Trusted или Not confirmed), под ней кнопки Files и Photos, ниже идущие передачи и три недавние (плитка по типу файла, имя, «Отправлено на» или «Получено с» и время); All показывает последние 25, они сохраняются после перезапуска. Файлы — единственное, что можно отправить на неподтверждённое устройство: телефон сначала предупреждает, а на той стороне спросят, принять ли файлы. Буфер, ссылки, медиа, пульт, сведения об устройстве и Find device работают только с подтверждёнными. Полученный файл сохраняется в «Загрузки/Nexus» или в выбранную папку, а кнопка Show in folder открывает эту папку в «Файлах». Из системного меню «Поделиться» Nexus принимает файл и спрашивает, на какой компьютер его отправить: в этом окне тот же значок и та же точка. На планшете файлы, фото и видео из приложений с поддержкой межприложенческого перетаскивания можно перетащить под кнопки «Файлы» и «Фото» для выбранного доверенного получателя. В широком окне текущие и недавние передачи расположены справа. В многооконном режиме перетаскивание работает и при уменьшении окна.
- **Буфер обмена** с компьютерами и iPhone: текст и фото. С компьютера на телефон он приходит всегда, сам. С телефона уходит кнопкой Paste в приложении или кнопкой Send clipboard прямо в уведомлении Nexus: читать буфер в фоне Android не даёт никому, поэтому нужно одно касание. Фото из буфера компьютера лежит только во временной папке Nexus, не в «Загрузках». Скопированный файл, который не картинка, через буфер не уходит: Paste говорит, что файлы отправляются из Files. Список Recent хранит последние 10 копий и остаётся после перезапуска. В истории видны устройство-источник и время. Записи можно удалить по одной или очистить весь список. Кнопка «Копировать» кладёт запись в местный буфер и при включённой синхронизации отправляет её доступным доверенным устройствам.
- **Камера и микрофон для компьютера.** Телефон снимает камеру и микрофон и шлёт их на доверенный Mac или ПК. Запускается захват, пока Nexus на экране, и всё это время экран не гаснет; после ухода с экрана камера и микрофон продолжают идти под уведомлением Nexus, пока их не остановят. С включённой работой в фоне компьютер включает их и тогда, когда Nexus свёрнут или смахнут из недавних: служба Nexus берёт у Android камеру и микрофон, пока Nexus открыт на экране, и держит их, пока сама работает. Android 11 и новее иначе отказывает в камере и даёт только тишину вместо микрофона. Пока идёт захват, телефон не усыпляет процессор и Wi-Fi.
- **Найти устройство.** Телефон пищит по команде с другого устройства в любой момент, пока включена работа в фоне, и сам вызывает звук на другом. Команда идёт по Bluetooth и по сети. Android глушит скан через 30 минут, а реклама, остановленная раньше, чем Android её запустил, остаётся в стеке Bluetooth мёртвой копией телефона. Nexus перезапускает скан каждые 10 минут, раз в полминуты проверяет рекламу, не останавливает её на полпути запуска и начинает рекламу только после того, как готов его GATT-сервер, поэтому телефон и компьютеры не теряют друг друга по Bluetooth. Мёртвые копии от старых версий убирает выключение и включение Bluetooth. Mac и Windows телефон перечитывает по Bluetooth раз в 20 секунд, а скан, который Android отклонил за слишком частые запуски, запускается снова. Скан слышит только устройства Nexus, и на экране тоже, поэтому другие устройства Bluetooth вокруг не будят приложение.
- **Device.** Модель, система и батарея этого телефона и доверенных устройств рядом.
- **Ссылки.** Share › Links: ссылка откроется в браузере компьютера, другой текст попадёт в его буфер. То же из любого приложения: «Поделиться» → Nexus. Ссылка с компьютера открывается на телефоне. Список Recent хранит последние 5 ссылок и текстов и остаётся после перезапуска. Записи можно удалить по одной или очистить весь список. Долгое нажатие или кнопка «Ещё» открывает меню с действиями «Открыть», «Копировать» и «Удалить». Открыть можно запись со ссылкой.
- **Сенсорная панель.** На вкладке «Пульт» выберите доверенный Mac или ПК с Windows или Linux и откройте «Сенсорная панель». Разрешите пульт для этого телефона в Nexus на компьютере. На Mac также нужен «Универсальный доступ», а на Windows — разблокированный сеанс. Один палец двигает курсор, удержание перетаскивает, два пальца прокручивают, а свайп тремя переключает рабочий стол Mac. Касания одним, двумя и тремя пальцами нажимают левую, правую и среднюю кнопки. Кнопка «Клавиатура» открывает системную клавиатуру прямо на экране тачпада. Набранный текст, Enter и Backspace сразу отправляются на выбранный компьютер. Щипок двумя пальцами на тачпаде плавно приближает или отдаляет содержимое около курсора в приложениях Mac с поддержкой щипка. На Windows 11 с поддержкой виртуальной точной сенсорной панели щипок плавно приближает содержимое в приложениях с поддержкой этого жеста. На Windows свайп тремя пальцами открывает Alt+Tab. Двигайте пальцы влево или вправо, чтобы выбрать окно, и отпустите все три пальца, чтобы подтвердить выбор. На Linux в GNOME и KDE Plasma свайп влево переключает на следующий рабочий стол, вправо — на предыдущий. Рабочий стол должен быть разблокирован. Подтвердите доступ к мыши и клавиатуре, если Linux его запросит. Щипок приближает содержимое под курсором в приложениях с поддержкой жестов тачпада, если Nexus на Linux доступен `/dev/uinput` при запуске.
- **Пульт.** Вкладка Remote: медиаклавиши, громкость, блокировка, выключение экрана, сон и выключение доверенного компьютера. Выключение спрашивает подтверждение и доступно, когда компьютер с новой версией Nexus сообщил, что умеет выключаться.
- **Звонки и SMS.** С доверенного компьютера можно ответить на звонок, отклонить или завершить его, перезвонить из журнала, читать переписку и отправлять SMS через телефон. Для звонков в приложениях доступны действия из уведомления. Статус «Доставлено» появляется только после отчёта о доставке.
- **Запросы с других устройств.** Номера и черновики сообщений для подтверждения на телефоне ждут под колокольчиком рядом с шестерёнкой. Нажмите «Позвонить» в приложении телефона или «Отправить» в «Сообщениях». Пока Nexus свёрнут, запросы приходят уведомлениями. С планшета можно отправить такой запрос доверенному телефону. Уведомления телефона на планшете находятся в разделе «Телефон › Уведомления».
- **Уведомления телефона на компьютере.** Включаются в настройках, Share from this phone › Notifications, после доступа к уведомлениям в настройках Android. Компьютер показывает их и убирает, когда их смахнули на телефоне. Уведомления компьютера телефон не показывает. Входящий звонок тоже приходит на компьютер, пока телефон звонит. Если приложение даёт ответ текстом (мессенджеры), с Mac и Windows можно ответить на уведомление: телефон передаёт текст приложению, как его собственное поле ответа. Обновлённый Nexus на iPad также может получать и отвечать на эти уведомления, принимать ссылки и звук телефона. Уведомления доставляются на iPad по локальной сети и через Bluetooth даже в свёрнутый Nexus; для отправки со свёрнутого Android включите фоновую работу. Android-планшет также принимает уведомления телефона по LAN, показывает список и баннеры, позволяет отвечать и копировать одноразовые коды.
- **Фото, контакты и календарь для компьютера.** Каждый — свой переключатель в Share from this phone, Android один раз спрашивает разрешение. На планшете в «Телефон → Данные → Фото» можно выбирать превью в сетке и скачивать оригиналы фото и видео. Контакты и календарь другого телефона отображаются списками.
- **Не беспокоить.** Настройки › Quiet mode: синхронизация с доверенными устройствами. Для обмена состоянием с iPhone и iPad в обе стороны по Bluetooth обновите Nexus на обоих устройствах. Доступ к уведомлениям Android для этого не нужен; iPad принимает уведомления Android по той же подписке. Для связи со свёрнутым Android включите фоновую работу. Android один раз просит доступ к режиму «Не беспокоить». С Android 15 приложение управляет собственным правилом, а другие активные правила системы могут сохранять режим включённым.
- **Камера и микрофон на вкладке Media.** Карточки Camera и Microphone: под названием Connected или Not connected, справа кнопка Stop, которая подсвечивается, пока компьютер подключён; у подключённого микрофона видна шкала громкости.
- **Звук.** Компьютер может играть свой звук на телефоне, с кнопками на экране блокировки. Телефон может отправить свой звук на выбранный компьютер (Android 10 и новее, после запроса Android): одна карточка: выбор компьютера, кнопка Start справа и переключатель Mute this phone while sending. Планшет также может передавать звук доверенному телефону и воспроизводить его звук.
- **Второй монитор для компьютера.** На Mac, ПК с Windows или Linux нажмите Add Display в Nexus, и на вкладке Media в карточке Second display появится этот компьютер с кнопкой Use as Display. Телефон становится ещё одним монитором компьютера в альбомной ориентации, размером своего экрана в пикселях без полосы рядом с вырезом камеры и такой же у другого края, где экран скруглён; системные полосы скрыты, экран не гаснет. Касание — щелчок, перетаскивание держит кнопку, удержание полсекунды — правый щелчок, двумя пальцами — прокрутка, тремя — полоска с кнопкой Disconnect; кнопка «Назад» тоже отключает. Картинка HEVC декодируется аппаратно (MediaCodec). Доверенный телефон компьютер пускает без вопроса. Когда окно Nexus свёрнуто, монитор пропадает. Сам телефон монитором своего экрана не делится. На планшете в разделе «Экран» также доступен удалённый рабочий стол с касаниями, мышью и аппаратной клавиатурой. Размер виртуального монитора учитывает возможности HEVC-декодера, а для рабочего стола выбирается совместимый декодер.
- **Лог.** Настройки › Log, в самом низу: подключения, подтверждения, передачи, решения о входящих файлах, запросы камеры и микрофона и ошибки; Copy log копирует его.
- **Присутствие.** Телефон сообщает компьютерам, на экране ли Nexus, в фоне или телефон заблокирован, и показывает то же о компьютерах.
- **Русский язык.** Следует языку системы; в настройках можно выбрать System, English или Русский.
- **Обратная связь.** Settings › Feedback (в настройках): адрес `nexus_app_feedback@proton.me`, кнопки «Написать письмо» (открывает почту с темой и версией Nexus) и «Скопировать адрес». В самом низу настроек написана версия приложения.
- **Поддержать Nexus.** Settings › About: кнопки Boosty и Tribute открывают страницы донатов в браузере. Сборка для Google Play прячет раздел через `SHOW_DONATE = false` в `nexus-app/build.gradle.kts`: Play принимает чаевые только через Play Billing.
- **Обновление.** Settings, отдельная карточка под About, с номером версии и кнопкой «Проверить обновления»: Nexus выходит в интернет (на `github.com`) только по этой кнопке и по «Обновить». «Обновить» скачивает APK, проверяет подпись списка и SHA-256 и отдаёт его Android через `PackageInstaller`. В первый раз Android попросит разрешить установку приложений из Nexus. APK должен быть подписан тем же ключом (`nexus-release.jks`), иначе Android его не поставит. Фоновых проверок нет. Сборка для магазина выключает обновление флагом `SELF_UPDATE = false`.

### Что нужно

- Android 8 или новее. APK содержит ядро Nexus для 64-битных архитектур `arm64-v8a` (ARM64) и `x86_64` (x64).
- JDK 17 или новее. Первая сборка тестов скачивает `org.json` для тестов из Maven Central.
- Android SDK: Platform 37, Build-Tools 37, NDK `28.2.13676358`, CMake `3.22.1` и Platform-Tools. Их ставит Android Studio или одни command-line tools: Studio не обязательна.
- Rust ([rustup](https://rustup.rs)) с целями `aarch64-linux-android` и `x86_64-linux-android`.
- [Gradle 9.9.3](https://services.gradle.org/distributions/gradle-9.9.3-bin.zip). Скрипта `gradlew` в каталоге нет, нужная версия записана в `gradle/wrapper/gradle-wrapper.properties`.

### Сборка

Сборка идёт из терминала одной командой Gradle на Mac, Windows и Linux. Первая сборка сама вызывает Rust и кладёт `libnexus_ffi.so` в `core/src/main/jniLibs`. Готовый файл — `nexus-android/app/Nexus.apk`.

В `nexus-android/local.properties` одна строка с путём к SDK. Файл не коммитится, слэши прямые:

```text
sdk.dir=/Users/NAME/Library/Android/sdk
```

На Windows путь вида `C:/Users/NAME/AppData/Local/Android/Sdk`.

**Mac без Android Studio.** Один раз подготовить:

```bash
brew install openjdk@17
rustup target add aarch64-linux-android x86_64-linux-android
```

Android command-line tools: архив «Command line tools only» со страницы [developer.android.com/studio](https://developer.android.com/studio#command-line-tools-only). Распакуйте его так, чтобы получился путь `~/Library/Android/sdk/cmdline-tools/latest/bin/sdkmanager`, и поставьте остальное:

```bash
SDKM=~/Library/Android/sdk/cmdline-tools/latest/bin/sdkmanager
JAVA_HOME=/opt/homebrew/opt/openjdk@17 $SDKM --licenses
JAVA_HOME=/opt/homebrew/opt/openjdk@17 $SDKM "platform-tools" "platforms;android-37" \
  "build-tools;37.0.0" "ndk;28.2.13676358" "cmake;3.22.1"
```

Gradle: распакуйте `gradle-9.9.3-bin.zip` в `~/.gradle/`. Сборка, из `nexus-android`:

```bash
export JAVA_HOME=/opt/homebrew/opt/openjdk@17 ANDROID_HOME=$HOME/Library/Android/sdk
~/.gradle/gradle-9.9.3/bin/gradle :nexus-app:assembleRelease
```

**Windows.** PowerShell, из `nexus-android`. `JAVA_HOME` может указывать на JDK внутри Android Studio. Каталог `bin` Gradle и `%USERPROFILE%\.cargo\bin` должны быть в PATH:

```powershell
$env:JAVA_HOME = "C:\Program Files\Android\Android Studio\jbr"
$env:ANDROID_HOME = "$env:LOCALAPPDATA\Android\Sdk"
gradle :nexus-app:assembleRelease
```

**Android Studio.** File → Open, выберите папку `nexus-android` (не весь репозиторий), дождитесь Gradle Sync. Если Studio предложит создать Gradle Wrapper, согласитесь.

**Release.** `:nexus-app:assembleRelease` собирает APK через R8 (сжатие кода и ресурсов) и подписывает его ключом релизов. Ключ один раз создаёт `./Scripts/make-release-key.sh`: keystore ложится в `~/.android/nexus-release.jks`, путь и пароль — в `~/.gradle/gradle.properties`, в репозиторий они не попадают. Без ключа APK остаётся неподписанным. Android ставит обновление поверх установленного Nexus, только если оно подписано тем же ключом: храните копию keystore и пароль вне компьютера, иначе следующий релиз придётся ставить, удалив приложение. Отладочная сборка подписана ключом Android Studio, поэтому релиз поверх неё не встанет: один раз удалите Nexus и поставьте релиз (ключ устройства будет новым, телефон надо снова подтвердить на компьютерах). Номер версии задаёт `nexusVersionName` в `nexus-app/build.gradle.kts`; `versionCode` выводится из него (1.2.3 → 10203), поэтому каждый релиз поднимает `nexusVersionName`. Классы и методы, которые мост JNI ищет по имени, R8 сохраняет по правилам `core/consumer-rules.pro`; новый вызов из C по имени добавляйте туда же.

### Установка и запуск

Готовый APK на подключённый телефон (`adb` лежит в `platform-tools` внутри SDK):

```bash
adb install -r app/Nexus.apk
```

Перед этим на телефоне: «Настройки → О телефоне», семь раз нажать номер сборки, включить отладку по USB и разрешить её на экране телефона после подключения. APK можно и просто скопировать на телефон и открыть.

Из Android Studio: выберите телефон вверху окна и нажмите Run. Эмулятор: Device Manager → Create Device, Pixel с образом API 35 хватит, потом Run.

### Тесты

Тесты каждой возможности лежат в `features/<name>/src/test`, тесты схем сообщений, перевода и хранилища ключа — в `core/src/test`. Перевод строк между Kotlin и ядром (UTF-16 и UTF-8, эмодзи) проверяет `core/src/test/cpp/utf_test.c`: задача `:core:nativeUtfTest` собирает его компилятором C этого компьютера и запускается вместе с `testDebugUnitTest`; без компилятора C она пропускается с предупреждением. Все сразу:

```bash
~/.gradle/gradle-9.9.3/bin/gradle testDebugUnitTest
```

### Первый запуск

Для Nexus Direct на Android 12 и старше разрешите доступ к точной геопозиции, на Android 13 и новее — к устройствам поблизости.

Разрешите камеру, микрофон, устройства поблизости, Bluetooth и уведомления. Без них не будет камеры, микрофона, «найти устройство» и работы в фоне.

Фото, контакты, календарь и уведомления Nexus не трогает, пока их не включить в настройках, Share from this phone. Тогда Android спросит доступ к фото и видео, контактам или календарю, а для уведомлений откроет страницу «Доступ к уведомлениям», где нужно включить Nexus. Звук телефона на компьютер Android каждый раз разрешает отдельным окном.

В Share from this phone › Calls & messages отдельно включите звонки, журнал и сообщения. Android запросит доступ к состоянию телефона и ответу на звонки, чтению журнала или чтению всех SMS и отправке SMS. Для звонков в приложениях нужен доступ к уведомлениям. Отключение функции прекращает обмен данными и выполнение её команд.

Если включили работу в фоне, в настройках Nexus нажмите «Allow background work»: Android перестанет усыплять сеть Nexus. На Xiaomi, Redmi и POCO ещё нажмите «Open app settings», включите «Автозапуск» и в «Контроле активности» выберите «Нет ограничений», иначе MIUI всё равно закроет Nexus.

### Полезно знать

- Для проверки прямого маршрута в общей сети включите «Настройки › Настройки отладки › Только Nexus Direct» на обоих устройствах и полностью перезапустите Nexus.

- Разделы — вкладки внизу экрана, как на iPhone: Devices (страница каждого устройства со сведениями и Find device, Add device и Blocked), Share (Files, Clipboard, Links; между ними можно перелистывать свайпом влево и вправо), Media (Camera and microphone и Sound) и Remote. Каждая вкладка прокручивается целиком. Колокольчик и шестерёнка — справа вверху на каждой вкладке; настройки выезжают снизу, по порядку: этот телефон, папка для файлов, «Разделы в окне Nexus», язык, Access for this phone, Quiet mode, Background, затем страницы Feedback, About и Log. Оформление — Material 3 Expressive; тема следует тёмному режиму системы, на Android 12 и новее цвета берутся из обоев.
- Фото, контакты, календарь и уведомления уходят на компьютер, только пока Nexus работает. «Медиа › Звук» исключает звонки и защищённый звук. Для разговора через компьютер отдельно подключите Mac или ПК с Windows как Bluetooth-гарнитуру (HFP).
- Nexus не меняет отметки о прочтении и не удаляет SMS на телефоне. Отправленные через Nexus SMS могут не появиться в штатном приложении. Копии переписки и журнала хранятся на компьютере.
- Камеру и микрофон можно включить только на экране: Android не даёт включать их из фона. Уже запущенные, они идут и вне экрана.
- В фоне Bluetooth работает в экономном режиме и ищет только устройства Nexus. Батарея всё равно тратится больше, чем без фоновой работы: если важен каждый процент, её можно выключить.
- После выключения и включения Bluetooth Nexus сам заново запускает своё объявление и службу Bluetooth, поэтому компьютер, который следит за телефоном (Lock when away на Mac), снова его находит.
- Если работу в фоне выключить, Nexus держит радио ещё пять минут после ухода из приложения и потом засыпает до следующего открытия. Идущая передача файла или входящий файл, который ждёт ответа, не дают ему уснуть, пока не закончатся.
- При выключении телефона Nexus сразу отпускает Bluetooth, Wi-Fi и уведомление и не перезапускается до следующей загрузки, поэтому выключение не затягивается и не превращается в перезагрузку.
- Ключ устройства зашифрован ключом из Android Keystore (StrongBox, если есть) и в резервную копию не попадает. После переноса на новый телефон или восстановления из копии Nexus создаёт новый ключ, и телефон нужно заново подтвердить на компьютерах. Поэтому в копию не идёт и ничего другое из Nexus, список доверенных устройств тоже: без ключа он бесполезен. Если Keystore на миг не отвечает (бывает сразу после загрузки), Nexus не трогает ключ и не создаёт новый, а пробует снова при следующем запуске.
- Пункт Remote camera на Mac скрыт: системная камера для других программ на Mac требует платный Apple Developer Program. Картинку с телефона на Mac видно в OBS, а на Windows — как камеру Nexus Camera.

## English

### What it is

The Nexus app for an Android phone, in Kotlin. The network, trust, and files go through the Rust core ([nexus-core](../nexus-core)) over `NXS1`. The build compiles the core for the phone itself (`libnexus_ffi.so`). Project overview: [README.md](../README.md).

The window and `FeatureHub` (feature messages) live in `nexus-app`; the JNI calls into the core, the message schemas, and the Russian lookup (`L`) in `core`; the shared Material 3 pieces in `ui`; and each feature in its own `features/<name>` folder.

### What it does

- **Sections in the Nexus window.** In Settings, hide Share, Media, or Remote, or choose individual features. For example, keep only Trackpad on the Remote tab. Devices and Settings are always available. Your choices survive restarts. On a tablet or an unfolded foldable, the adaptive window switches to a sidebar with Devices, Share, Screen, Phone, Media, and Remote. Tablet section Settings use the same order: Share, Screen, Phone, Media, and Remote. The Nexus sidebar animates when collapsing to icons, and the section title and notification bell sit above the workspace on the right. The subpages switch with buttons or a swipe. The narrow outer screen uses the four phone tabs.

- **Launch animation.** A launch by hand opens with a one-second animation of the Nexus mark, as on the Mac: the background, the logo, a light pulse, the name with a bar, then the app. A launch in the background, opening a Nexus that already runs, and coming back from the background show none.
- **Nexus Direct.** Pair on a shared network first. On Android 10 or later without a shared network, send a file to a trusted device or open its page under Devices and select Connect in the Nexus Direct card. Android hosts for Mac, iPhone and iPad. Windows hosts for Android. Between two Android devices, Nexus tries to preserve Wi-Fi internet access on supported hardware. A phone without Wi-Fi Direct can ask another Android device or a Linux PC to host. Update Nexus on both devices and confirm system prompts. The Second display and Remote desktop cards can also connect to a trusted nearby computer over Bluetooth; the screen opens automatically once connected. The connection closes after two idle minutes.
- **Devices.** The Devices tab: This phone first with its model, system, and battery, then the confirmed devices with their battery right in the row; then Add device and Blocked with the number of blocked devices. For an unconfirmed device nearby only over Bluetooth, Confirm works without a shared network and shows the same code on both devices. A tap on a device opens its page: the state, the battery, Find device (Play sound; a second tap stops it), About this device (model, system, battery, when it was updated), a Nexus Direct card for a trusted nearby device without LAN, a Connection section (route LAN or Nexus Direct, last ping latency, resumed transfer count, and Check connection), and Remove and Block. Files switches to Share › Files and selects the recipient. Remote and Media switch to their tabs with the computer selected. Permissions control shared clipboard and incoming links and text from computers. Add device shows "Looking for new devices on this network…" and the devices waiting for confirmation (an orange dot), each with Confirm and Block; the number of waiting devices is drawn in red on the Add device row, not on the tab. A confirmed device has a green dot while it is on the network and a grey dot while it is away. A new pairing is confirmed with a fingerprint or face if Android allows it to authorize key operations, or with the screen lock. On Android 8–10, the screen lock opens in a separate system dialog. Both devices ask for the confirmation and show the same six-digit pairing code; allow on both only if the codes match. Blocking a confirmed device ends the pairing and hides you from its lists once the block is delivered over the network. This requires an updated Nexus on both devices. On a tablet, the selected device’s details and actions open on a separate page in portrait, and beside the list in a sufficiently wide landscape window. The back button is visible in both layouts and closes the page, leaving the main device list. Files, Screen (for a computer) or Phone (for a mobile device), and Media lead to the relevant sections.
- **Unpairing devices.** Removing a confirmed device unpairs the two devices. If the other device is offline or Nexus is closed, Nexus keeps the revocation and delivers it when the two apps can reach each other again. To pair again, confirm the devices again.
- **Background work.** Turned on in Settings: Keep running in the background, off by default. Nexus then keeps working when it is closed: a notification stays in the shade, and the core, the network, and Bluetooth stay awake, also after the phone restarts.
- **Files** both ways, also while Nexus is closed. Share › Files: the Send to card with the chosen device drops down the list (under the name a dot, Online or Offline, and Trusted or Not confirmed), Files and Photos sit under it, then running transfers and the three most recent ones (a tile for the kind of file, the name, Sent to or Received from, and the time); All shows the last 25, kept after a restart. Files are the one thing that can go to a device that is not confirmed: the phone warns first, and the other side asks whether to accept them. The clipboard, links, media, the remote, device details, and Find device work only with confirmed devices. A received file is saved to Download/Nexus or a chosen folder, and Show in folder opens that folder in the Files app. From the system Share sheet, Nexus takes a file and asks which computer should get it, with the same icon and the same dot. On a tablet, drag files, photos, or videos from apps that support cross-app drag and drop into the area beneath Files and Photos for the selected trusted recipient. Wide windows show active and recent transfers on the right. Drag and drop also works in a narrow tablet window in multi-window mode.
- **Clipboard** with computers and an iPhone: text and photos. From a computer it always arrives on the phone by itself. From the phone it leaves with Paste in the app or with Send clipboard right in the Nexus notification: Android lets no app read the clipboard in the background, so it takes one tap. A photo from a computer's clipboard stays only in Nexus's temporary folder, not in Downloads. A copied file that is not a picture does not go through the clipboard: Paste says that files are sent from Files. The Recent list keeps the last 10 copies and is still there after a restart. The history shows the source device and time. Delete an entry or clear the whole list. Copy puts an entry on the local clipboard and, while sync is on, sends it to reachable trusted devices.
- **Camera and microphone for a computer.** The phone captures its camera and microphone and sends them to a trusted Mac or PC. Capture starts while Nexus is on screen, and the screen stays awake meanwhile; after leaving the screen the camera and the microphone keep going behind the Nexus notification until they are stopped. With background work on, a computer also turns them on while Nexus is in the background or swiped away from recents: the Nexus service takes the camera and the microphone from Android while Nexus is open on screen and keeps them as long as it runs. Otherwise Android 11 and later refuse the camera and hand the microphone only silence. While capture runs, the phone keeps its processor and Wi-Fi awake.
- **Find device.** The phone beeps on another device's command at any time while background work is on, and rings other devices. The command goes over Bluetooth and over the network. Android quiets a scan after 30 minutes, and an advertisement stopped before Android finished starting it stays in the Bluetooth stack as a dead copy of the phone. Nexus starts the scan again every 10 minutes, checks the advertisement every half minute, never stops it halfway through its start, and advertises only once its GATT server is ready, so the phone and the computers do not lose each other over Bluetooth. Turning Bluetooth off and on clears dead copies left by older versions. The phone reads a Mac or a Windows PC over Bluetooth every 20 seconds, and a scan Android turned down for starting too often is started again. The scan hears only Nexus devices, on screen too, so other Bluetooth devices around do not wake the app.
- **Device.** Model, system, and battery of this phone and of trusted devices nearby.
- **Links.** Share › Links: a link opens in the computer's browser, other text lands on its clipboard. The same from any app: Share → Nexus. A link from a computer opens on the phone. The Recent list keeps the last 5 links and texts and is still there after a restart. Delete individual entries or clear the whole list. Touch and hold an entry or tap More to open its link, copy it, or delete it.
- **Trackpad.** In Remote, select a trusted Mac, Windows PC, or Linux PC and open Trackpad. Allow remote control for this phone in Nexus on the computer. The Mac also needs Accessibility permission, and Windows must be unlocked. Move with one finger, hold to drag, scroll with two fingers, or swipe with three to switch Mac desktops. Tap with one, two or three fingers for left, right or middle click. The Keyboard button opens the system keyboard on the trackpad screen. Typed text, Enter and Backspace go directly to the selected computer. Pinching with two fingers on the trackpad smoothly magnifies content around the pointer in Mac apps that support trackpad pinch gestures. On Windows 11 with precision touchpad injection support, pinch to smoothly magnify content in apps that support the gesture. On Windows, swipe with three fingers to open Alt+Tab, move left or right to select a window, and lift all three fingers to confirm. On Linux with GNOME or KDE Plasma, swipe left for the next workspace or right for the previous one. Unlock the desktop and grant mouse and keyboard access if prompted. If Nexus on Linux can open `/dev/uinput` at startup, pinch to zoom content under the pointer in apps that support touchpad gestures.
- **Remote.** The Remote tab: media keys, volume, lock, display off, sleep, and shut down of a trusted computer. Shut down asks first and turns on once a computer with a new Nexus says it can shut down.
- **Calls and SMS.** From a trusted computer, answer, decline or end calls, call back from the log, read conversations and send SMS through the phone. For calls in apps, the controls come from the app’s notification. Delivered appears only after a delivery report.
- **Requests from other devices.** Numbers and drafts awaiting confirmation on the phone appear under the bell next to the gear. Tap Call in the dialer or Send in Messages. When Nexus is in the background, requests appear as notifications. A tablet can send these requests to a trusted phone. Phone notifications on a tablet are in Phone › Notifications.
- **Phone notifications on a computer.** Turned on in Settings, Share from this phone › Notifications, after notification access in Android settings. The computer shows them and removes them when they are swiped away on the phone. The phone does not show a computer's notifications. An incoming call also reaches the computer while the phone rings. When the app takes a typed answer (messengers), the Mac and Windows can answer the notification: the phone hands the text to the app as its own reply field does. An updated Nexus on iPad can also receive and reply to these notifications and receive links and phone sound. Notifications reach iPad over LAN and Bluetooth, including when Nexus is in the background; enable background operation to send while Nexus is off screen on Android. An Android tablet also receives phone notifications over LAN, shows a list and banners, supports replies, and copies one-time codes.
- **Photos, contacts, and calendar for a computer.** Each has its own switch in Share from this phone; Android asks once. On a tablet, select thumbnails in Phone → Data → Photos to download the original photos and videos. The other phone’s contacts and calendar appear as lists.
- **Do Not Disturb.** Settings › Quiet mode syncs the mode with trusted devices. Update Nexus on both devices for two-way Bluetooth sync with iPhone and iPad. This works without access to Android notifications; iPad receives Android notifications over the same subscription. Enable background work to sync while the Android app is in the background. Android asks once for Do Not Disturb access. From Android 15, the app controls its own rule, and other active system rules can keep Do Not Disturb on.
- **Camera and microphone on the Media tab.** The Camera and Microphone cards: Connected or Not connected under the name, and Stop on the right, which lights up while a computer is connected; a connected microphone shows a level bar.
- **Sound.** A computer can play its sound on the phone, with buttons on the lock screen. The phone can send its own sound to a chosen computer (Android 10 and newer, after Android asks): one card with the choice of computer, Start on the right, and the Mute this phone while sending switch. A tablet can also send sound to a trusted phone and play its sound.
- **A second display for a computer.** On a Mac, Windows PC, or Linux computer press Add Display in Nexus, and the Media tab lists that computer on the Second display card with Use as Display. The phone becomes one more monitor of the computer, in landscape, at its own screen size in pixels less the strip beside the camera cut-out and one as wide at the other end, where the screen is round; the system bars are hidden and the screen stays on. A tap clicks, a drag holds the button, a half-second hold is a right click, two fingers scroll, and three fingers show a bar with Disconnect; Back disconnects too. The HEVC picture is decoded in hardware (MediaCodec). The computer lets a trusted phone in without asking. When the Nexus window is closed, the monitor goes away. The phone does not offer a monitor of its own. On a tablet, Screen also opens an existing desktop with touch, a mouse, and a physical keyboard. The virtual-display size accounts for HEVC decoder limits, and the desktop uses a compatible decoder.
- **Log.** Settings › Log, at the very bottom: connections, pairings, transfers, answers to incoming files, camera and microphone requests, and errors; Copy log copies it.
- **Presence.** The phone tells computers whether Nexus is on screen, in the background, or the phone is locked, and shows the same about computers.
- **Russian.** Follows the system language; Settings can pick System, English, or Русский.
- **Feedback.** Settings › Feedback (in Settings): the address `nexus_app_feedback@proton.me`, Write an email (opens the mail app with a subject and the Nexus version), and Copy address. The app version is at the very bottom of Settings.
- **Support Nexus.** Settings › About: Boosty and Tribute open the donation pages in the browser. A Google Play build hides the section with `SHOW_DONATE = false` in `nexus-app/build.gradle.kts`: Play takes tips only through Play Billing.
- **Update.** Settings, its own card under About, with the version and Check for updates: Nexus goes to the internet (to `github.com`) only from this button and from Update. Update downloads the APK, checks the list's signature and the SHA-256, and hands it to Android through `PackageInstaller`. The first time, Android asks to allow installing apps from Nexus. The APK must be signed with the same key (`nexus-release.jks`), or Android refuses it. There are no background checks. A store build turns the update off with `SELF_UPDATE = false`.

### Requirements

- Android 8 or later. The APK includes the Nexus core for the 64-bit `arm64-v8a` (ARM64) and `x86_64` (x64) architectures.
- JDK 17 or newer. The first test build downloads `org.json` for the tests from Maven Central.
- Android SDK: Platform 37, Build-Tools 37, NDK `28.2.13676358`, CMake `3.22.1`, and Platform-Tools. Android Studio installs them, or the command-line tools alone do: Studio is optional.
- Rust ([rustup](https://rustup.rs)) with the `aarch64-linux-android` and `x86_64-linux-android` targets.
- [Gradle 9.9.3](https://services.gradle.org/distributions/gradle-9.9.3-bin.zip). There is no `gradlew` script in the folder; the version is recorded in `gradle/wrapper/gradle-wrapper.properties`.

### Build

The build is one Gradle command from a terminal on a Mac, Windows, or Linux. The first build runs Rust itself and writes `libnexus_ffi.so` into `core/src/main/jniLibs`. The result is `nexus-android/app/Nexus.apk`.

`nexus-android/local.properties` is one line with the SDK path. The file is not committed; use forward slashes:

```text
sdk.dir=/Users/NAME/Library/Android/sdk
```

On Windows the path looks like `C:/Users/NAME/AppData/Local/Android/Sdk`.

**Mac without Android Studio.** Prepare once:

```bash
brew install openjdk@17
rustup target add aarch64-linux-android x86_64-linux-android
```

The Android command-line tools: the "Command line tools only" archive from [developer.android.com/studio](https://developer.android.com/studio#command-line-tools-only). Unpack it so the path is `~/Library/Android/sdk/cmdline-tools/latest/bin/sdkmanager`, then install the rest:

```bash
SDKM=~/Library/Android/sdk/cmdline-tools/latest/bin/sdkmanager
JAVA_HOME=/opt/homebrew/opt/openjdk@17 $SDKM --licenses
JAVA_HOME=/opt/homebrew/opt/openjdk@17 $SDKM "platform-tools" "platforms;android-37" \
  "build-tools;37.0.0" "ndk;28.2.13676358" "cmake;3.22.1"
```

Gradle: unpack `gradle-9.9.3-bin.zip` into `~/.gradle/`. Build, from `nexus-android`:

```bash
export JAVA_HOME=/opt/homebrew/opt/openjdk@17 ANDROID_HOME=$HOME/Library/Android/sdk
~/.gradle/gradle-9.9.3/bin/gradle :nexus-app:assembleRelease
```

**Windows.** PowerShell, from `nexus-android`. `JAVA_HOME` can point at the JDK inside Android Studio. Gradle's `bin` directory and `%USERPROFILE%\.cargo\bin` have to be on PATH:

```powershell
$env:JAVA_HOME = "C:\Program Files\Android\Android Studio\jbr"
$env:ANDROID_HOME = "$env:LOCALAPPDATA\Android\Sdk"
gradle :nexus-app:assembleRelease
```

**Android Studio.** File → Open, choose the `nexus-android` folder (not the whole repository), and wait for Gradle Sync. If Studio offers to create the Gradle Wrapper, accept.

**Release.** `:nexus-app:assembleRelease` builds the APK through R8 (code and resource shrinking) and signs it with the release key. `./Scripts/make-release-key.sh` makes the key once: the keystore goes to `~/.android/nexus-release.jks`, its path and password into `~/.gradle/gradle.properties`, and neither reaches the repository. Without the key the APK stays unsigned. Android installs an update over an installed Nexus only when both are signed with the same key: keep a copy of the keystore and its password off the computer, or the next release can only be installed after removing the app. A debug build is signed with the Android Studio key, so a release does not install over it: remove Nexus once and install the release (the device key is new, so confirm the phone on the computers again). `nexusVersionName` in `nexus-app/build.gradle.kts` sets the version; `versionCode` follows from it (1.2.3 → 10203), so every release raises `nexusVersionName`. The classes and methods the JNI bridge looks up by name are kept by the rules in `core/consumer-rules.pro`; add any new call from C by name there too.

### Install and run

The APK onto a connected phone (`adb` is in `platform-tools` inside the SDK):

```bash
adb install -r app/Nexus.apk
```

On the phone first: Settings → About phone, tap the build number seven times, turn on USB debugging, and allow it on the phone's screen once connected. The APK can also be copied to the phone and opened there.

From Android Studio: pick the phone at the top of the window and press Run. Emulator: Device Manager → Create Device; a Pixel with the API 35 image is enough; then Run.

### Tests

Each feature's tests live in `features/<name>/src/test`, the message schema, translation, and key store tests in `core/src/test`. The string conversion between Kotlin and the core (UTF-16 and UTF-8, emoji) is checked by `core/src/test/cpp/utf_test.c`: the `:core:nativeUtfTest` task builds it with this computer's C compiler and runs with `testDebugUnitTest`; without a C compiler it is skipped with a warning. All at once:

```bash
~/.gradle/gradle-9.9.3/bin/gradle testDebugUnitTest
```

### First launch

For Nexus Direct, allow precise location on Android 12 or earlier and Nearby devices on Android 13 or later.

Allow the camera, microphone, nearby devices, Bluetooth, and notifications. Without them there is no camera, microphone, Find device, or background work.

Nexus does not touch photos, contacts, the calendar, or notifications until you turn them on in Settings, Share from this phone. Android then asks for photos and videos, contacts, or the calendar, and for notifications it opens Notification access, where you turn Nexus on. Android allows the phone's sound on a computer in its own dialog each time.

In Share from this phone › Calls & messages, turn on Calls, Call history and Messages separately. Android asks for permission to read phone state and answer calls, read the call log, or read all SMS conversations and send SMS. Calls in apps need notification access. Turning a feature off stops data sharing and commands for that feature.

With background work on, tap Allow background work in Nexus Settings: Android then stops putting the Nexus network to sleep. On Xiaomi, Redmi, and POCO also tap Open app settings, turn on Autostart, and set Battery saver to No restrictions, or MIUI still closes Nexus.

### Good to know

- To test the direct route on a shared network, turn on Settings › Debug settings › Nexus Direct only on both devices and fully restart Nexus.

- The sections are tabs at the bottom of the screen, as on the iPhone: Devices (each device's own page with its details and Find device, Add device, and Blocked), Share (Files, Clipboard, Links; swipe left or right to move between them), Media (Camera and microphone, and Sound), and Remote. Each tab scrolls as a whole. The bell and the gear sit at the top right on every tab; Settings slides up from the bottom, in order: this phone, the save folder, Sections in the Nexus window, the language, Access for this phone, Quiet mode, Background, then the Feedback, About, and Log pages. The look is Material 3 Expressive; the theme follows the system dark mode, and on Android 12 and newer the colours come from the wallpaper.
- Photos, contacts, the calendar, and notifications reach a computer only while Nexus runs. Media › Sound excludes calls and protected audio. To talk through a computer, connect a Mac or Windows PC separately as a Bluetooth headset (HFP).
- Nexus leaves read status unchanged and does not delete SMS on the phone. SMS sent through Nexus may be missing from the default messaging app. The computer keeps local copies of conversations and call history.
- The camera and the microphone can be turned on only on screen: Android does not let an app start them from the background. Once running, they keep going off screen.
- In the background Bluetooth saves the battery and looks only for Nexus devices. It still uses more battery than no background work: turn it off if every percent matters.
- After Bluetooth is switched off and on again, Nexus starts its advertisement and its Bluetooth service again by itself, so a computer that watches the phone (Lock when away on a Mac) finds it again.
- With background work off, Nexus keeps the radio for five more minutes after you leave the app, then sleeps until it is opened again. A running file transfer, or an incoming file waiting for an answer, keeps it awake until it is over.
- When the phone powers off, Nexus lets go of Bluetooth, Wi-Fi, and its notification at once and does not start again until the next boot, so the power-off is not slowed down and does not turn into a reboot.
- The device key is encrypted with a key from Android Keystore (StrongBox if there is one) and does not go into the backup. After a move to a new phone or a restore from a backup, Nexus makes a new key, and the phone has to be confirmed again on the computers. So nothing else of Nexus goes into the backup either, the list of trusted devices included: without the key it is of no use. If Keystore does not answer for a moment (it happens right after a boot), Nexus leaves the key alone instead of making a new one, and tries again at the next launch.
- The Mac hides Remote camera: a system camera for other apps on a Mac needs a paid Apple Developer Program membership. The phone picture shows in OBS on a Mac and as the Nexus Camera on Windows.
