<div align="center">

<img src="assets/AppIcon.svg" alt="Nexus" width="120">

<h1 align="center"><a href="https://nexus-devices.pages.dev/">Nexus</a></h1>

<p align="center">
  <strong>Ваши устройства — одна сеть. Без аккаунта, облака и сервера.</strong><br>
  <strong>Your devices, one network. No account, cloud, or server.</strong>
</p>

<p align="center">
  <a href="#русский">🇷🇺 Русский</a> · <a href="#english">🇬🇧 English</a>
</p>

<p align="center">
  <a href="https://github.com/Un1u6ky/nexus/releases"><img src="https://img.shields.io/github/v/release/Un1u6ky/nexus?style=for-the-badge&amp;label=release&amp;color=4C5BFF" alt="Latest release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0--or--later-4C5BFF?style=for-the-badge" alt="License: GPL-3.0-or-later"></a>
  <a href="https://github.com/Un1u6ky/nexus/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/Un1u6ky/nexus/ci.yml?branch=main&amp;style=for-the-badge&amp;label=CI&amp;color=4C5BFF" alt="CI"></a>
</p>

<p align="center">
  <a href="nexus-macos/README.md"><img src="https://img.shields.io/badge/macOS-000000?style=flat-square&amp;logo=apple&amp;logoColor=white" alt="macOS"></a>
  <a href="nexus-windows/README.md"><img src="https://img.shields.io/badge/Windows-0078D4?style=flat-square&amp;logo=windows&amp;logoColor=white" alt="Windows"></a>
  <a href="nexus-ios/README.md"><img src="https://img.shields.io/badge/iOS%20%2F%20iPadOS-000000?style=flat-square&amp;logo=apple&amp;logoColor=white" alt="iPhone and iPad"></a>
  <a href="nexus-android/README.md"><img src="https://img.shields.io/badge/Android-34A853?style=flat-square&amp;logo=android&amp;logoColor=white" alt="Android"></a>
  <a href="nexus-linux/README.md"><img src="https://img.shields.io/badge/Linux-FCC624?style=flat-square&amp;logo=linux&amp;logoColor=black" alt="Linux"></a>
</p>

</div>

<details>
<summary>Структура репозитория · Repository layout</summary>

```text
nexus/
├── nexus-core      # Rust: протокол, доверие, сеть, файлы / protocol, trust, network, files
├── nexus-cli       # Rust: команда без окна / command line, no window
├── nexus-web       # Svelte: PWA-оболочка Nexus Web / Nexus Web PWA shell
├── nexus-macos     # SwiftUI
├── nexus-windows   # C# / WinUI 3
├── nexus-ios       # SwiftUI
├── nexus-android   # Kotlin
└── nexus-linux     # C++ / Qt 6
```

</details>

## Русский

**Содержание**

- [Что это](#что-это)
- [Как выглядит](#как-выглядит)
- [Что умеет](#что-умеет)
- [Как это работает](#как-это-работает)
- [Где что собирается](#где-что-собирается)
- [Сборка и релизы в GitHub Actions](#сборка-и-релизы-в-github-actions)
- [Ядро и CLI](#ядро-и-cli)
- [Как создан Nexus](#как-создан-nexus)
- [Поддержать проект](#поддержать-проект)
- [Лицензия](#лицензия)

### Что это

Nexus связывает свои устройства: Mac, ПК на Windows, iPhone, iPad, телефон на Android и Linux. Он передаёт файлы, синхронизирует буфер обмена, показывает экран одного компьютера на другом, ведёт один курсор на два компьютера и превращает телефон в камеру и микрофон для компьютера. Аккаунт, облако и сервер не нужны: устройства находят друг друга в локальной сети, запоминают друг друга по ключу и говорят напрямую.

[Сайт Nexus](https://nexus-devices.pages.dev/) · [Документация](nexus-core/docs/README.md) · [Релизы на GitHub](https://github.com/Un1u6ky/nexus/releases)

### Как выглядит

<p align="center">
  <img src="assets/screenshots/macos-devices.png" alt="Nexus на Mac: устройства" width="100%">
</p>
<p align="center">
  <img src="assets/screenshots/macos-share.png" alt="Nexus на Mac: передача файлов" width="49%">
  <img src="assets/screenshots/macos-phone.png" alt="Nexus на Mac: камера и звук телефона" width="49%">
</p>
<p align="center">
  <img src="assets/screenshots/windows-devices.png" alt="Nexus на Windows: устройства" width="49%">
  <img src="assets/screenshots/linux-devices.png" alt="Nexus на Linux: устройства" width="49%">
</p>
<p align="center">
  <img src="assets/screenshots/ios-devices.png" alt="Nexus на iPhone: устройства" width="32%">
  <img src="assets/screenshots/ios-share.png" alt="Nexus на iPhone: передача файлов" width="32%">
  <img src="assets/screenshots/ios-media.png" alt="Nexus на iPhone: микрофон для компьютера" width="32%">
</p>
<p align="center">
  <img src="assets/screenshots/android-devices.png" alt="Nexus на Android: устройства" width="32%">
  <img src="assets/screenshots/android-share.png" alt="Nexus на Android: передача файлов" width="32%">
  <img src="assets/screenshots/android-media.png" alt="Nexus на Android: микрофон для компьютера" width="32%">
</p>

### Что умеет

| Возможность | macOS | Windows | iPhone | iPad | Android | Linux |
| --- | --- | --- | --- | --- | --- | --- |
| Передача файлов и папок | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Буфер обмена: текст и фото, история с повторной отправкой | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Удалённый стол: экран и управление | ✅ | ✅ | — | смотрит и управляет | планшет смотрит и управляет | ✅ |
| Виртуальный монитор: экран другого компьютера или телефона как второй монитор, 60 или 120 Гц | ✅ | ✅, со своим драйвером Nexus Display | только монитор | только монитор | только монитор | показывает монитор другого ПК, создаёт свой в GNOME на Wayland |
| Общий курсор и клавиатура | ✅ | ✅ | — | — | — | ✅ |
| Перенос файлов курсором между компьютерами | ✅ | ✅ | — | — | — | с Linux; на Linux — в загрузки |
| Камера телефона на компьютере | в OBS | ✅ | отдаёт | отдаёт | отдаёт | ✅ |
| Микрофон телефона на компьютере | ✅ | через виртуальный микрофон | отдаёт | отдаёт | отдаёт | ✅ |
| Камера и микрофон компьютера на другом компьютере | отдаёт и принимает | отдаёт и принимает | — | — | — | отдаёт и принимает |
| Найти устройство (звук) | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Сведения об устройстве: модель, система, батарея | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Подтверждение сопряжения биометрией | ✅ | ✅ | ✅ | ✅ | ✅ | паролем |
| Продолжение: ссылка или текст на другом устройстве, с историей | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Телефон как пульт: медиаклавиши, громкость, блокировка, сон, выключение | управляется | управляется | пульт | пульт | пульт | управляется |
| Телефон как сенсорная панель и клавиатура для Mac, Windows и Linux, с масштабированием и переключением окон или рабочих столов | принимает ввод | принимает ввод | управляет | управляет | управляет | принимает ввод |
| Фото, контакты и календарь телефона на компьютере | смотрит | смотрит | отдаёт | отдаёт и смотрит | отдаёт, планшет смотрит | смотрит |
| Открыть номер или черновик SMS для подтверждения на телефоне | просит | просит | показывает | просит и показывает | показывает, планшет просит | просит |
| Управление звонками Android, журнал звонков, чтение и отправка SMS | ✅ | ✅ | — | — | с разрешения | ✅ |
| Компьютер как Bluetooth-гарнитура телефона (HFP) | управление звонками; звук на телефоне | через пакет гарнитуры Windows | через систему | — | через систему | через PipeWire 1.4+ |
| Уведомления телефона на компьютере | принимает, на Android можно ответить | принимает, на Android можно ответить; все уведомления iPhone — по Bluetooth (ANCS) | через Nexus — нет; все — по Bluetooth на Windows и Linux | принимает Android по LAN и BLE, отвечает и копирует коды | отдаёт, планшет принимает по LAN и отвечает | принимает; iPhone — по Bluetooth (ANCS), Android — через Nexus |
| Звук компьютера на телефоне | отдаёт | отдаёт | играет | играет и отдаёт | играет | отдаёт |
| Звук телефона на компьютере (трансляция iOS, захват звука Android) | играет | играет | отдаёт | отдаёт и играет | отдаёт | играет |
| Звук компьютера на другом компьютере | отдаёт и играет | отдаёт и играет | — | отдаёт и играет | планшет отдаёт и играет | отдаёт и играет |
| Синхронизация «Не беспокоить» | через «Команды» | ✅ | с подтверждением в «Командах», автоматически через Mac или личную автоматизацию | с подтверждением в «Командах», автоматически через Mac или личную автоматизацию | ✅ | ✅ |
| Присутствие и блокировка компьютера, когда телефон ушёл | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Обратная связь: письмо на nexus_app_feedback@proton.me из настроек | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Поддержать Nexus: Boosty и Tribute в Settings › About | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Обновление по кнопке в Settings (About или карточка под ним), с проверкой подписи | ✅ | ✅ | только сообщает о новой версии; установленную из source в SideStore обновляет сам SideStore | только сообщает о новой версии; установленную из source в SideStore обновляет сам SideStore | ✅ | ✅ |
| Удаление из настроек: драйверы, данные, ключ устройства и само приложение | ✅ | ✅ | — (удаляется системой) | — (удаляется системой) | — (удаляется системой) | ✅ |
| Nexus Web: браузерный доступ к компьютеру | сервер | сервер | браузер / PWA | браузер / PWA | браузер / PWA | сервер |
| Nexus Direct без общей сети | напрямую с Apple, подключение к Windows, Android и Linux | точка для всех платформ, подключение к Windows | напрямую с Apple, подключение к Android, Windows и Linux¹ | напрямую с Apple, подключение к Android, Windows и Linux¹ | точка для Apple, Android и Linux, подключение к Windows, Android и Linux | точка для Apple, Android и Linux, подключение к Windows, Android и Linux |

«Отдаёт» значит, что телефон снимает камеру или микрофон и шлёт на компьютер. «Только монитор» значит, что телефон показывает новый монитор компьютера в альбомной ориентации, до выреза камеры, и касания работают как мышь, а своего монитора не отдаёт.

Новые строки внизу таблицы сделаны для Mac, Windows, iPhone, Android и Linux; протокол у них общий. Приложения Mac, Windows, iPhone, Android и Linux есть и на русском: язык выбирается в настройках. Android отдаёт свои уведомления на компьютер через доступ к уведомлениям, а свой звук — только из приложений, которые это разрешают.

На iPhone набор номера и отправку сообщения из приложения Nexus нужно подтвердить. Приложение не читает журнал звонков, SMS, iMessage и уведомления других приложений. Windows и Linux получают все уведомления iPhone прямо у системы по Bluetooth через ANCS, открытый протокол Apple для аксессуаров, как Phone Link; Nexus на iPhone для этого не нужен. Звук приложений iPhone передаётся через системную трансляцию, без защищённого звука вроде Apple Music. На Windows звук телефона уходит в уже установленный виртуальный микрофон, например Virtual Audio Cable: свой звуковой драйвер Windows ставит, только если он подписан через платную подписку. На Linux камера и микрофон телефона видны другим программам как Nexus Camera и Nexus Microphone без драйверов от Nexus: камера через модуль v4l2loopback, микрофон через PipeWire. Mac и Windows также отдают друг другу свою камеру, микрофон и звук: в разделе «Медиа» выбирается другой компьютер, его камера видна здесь же (а на Windows — ещё и как Nexus Camera), его микрофон — как микрофон, а звук играет в динамики; и наоборот, когда этот компьютер попросят. Полный список с планами: [nexus-core/docs/features.md](nexus-core/docs/features.md).

На Mac, Windows и Linux в «Настройки › Разделы в окне Nexus» можно скрыть разделы целиком или выбрать отдельные функции: «Обмен», «Экран», «Телефон» и «Медиа». Например, в разделе «Экран» можно оставить только виртуальный монитор. На iPhone и Android в «Настройки › Разделы в окне Nexus» можно настроить вкладки «Обмен», «Медиа» и «Пульт». На телефоне из карточки устройства можно перейти в «Обмен › Файлы» с выбранным получателем и настроить разрешения. Из карточки компьютера доступны ещё вкладки «Пульт» и «Медиа» с этим компьютером. На iPad пять основных разделов Mac («Устройства», «Обмен», «Экран», «Телефон», «Медиа») и отдельный «Пульт» с сенсорной панелью и управлением компьютером. В Nexus доступны удалённый экран компьютера и данные телефона. iPad поддерживает многооконность и адаптивную компоновку. На Android-планшете и раскрытом складном телефоне доступны те же шесть разделов; при переходе на узкое окно приложение автоматически возвращается к четырём вкладкам телефона.

**Nexus Web** — браузерный доступ к компьютеру на Mac, Windows и Linux: локальный сервер внутри приложения, отдельная HTTPS/WSS-сессия и PWA-оболочка.

<details>
<summary>Подробнее о Nexus Web</summary>

В разделе Nexus Web (в боковой панели над настройками) включается сервер, показываются локальный адрес и QR-код, одноразовый восьмизначный код и список сопряжённых браузеров с разрешениями; там же видно, что браузер использует экран, ввод, камеру, микрофон или звук, и есть кнопка «Остановить». Первое подключение требует один раз установить локальный сертификат через bootstrap-адрес (HTTP, порт 47625) и сверить отпечаток; обходить предупреждение браузера о сертификате нельзя. В браузере доступны «Устройства» (обзор компьютера и список браузеров), «Обмен» (вкладки «Файлы», «Буфер», «Продолжение»), «Медиа», «Показ экрана», «Пульт» (объединённые тачпад и управление компьютером) и последние «Настройки»; раздел появляется, пока разрешена хотя бы одна его функция. В «Настройках» — установка PWA, язык, тема, папка загрузок (через File System Access API, где браузер это поддерживает) и отключение; «Устройства» показывают компьютер и браузеры, подключённые через Nexus Web, а не все доверенные устройства компьютера. Буфер обмена передаётся как текст и PNG-изображения и уходит сразу на все видимые устройства онлайн, Handoff отправляет ссылку или текст и хранит историю отправленного, файлы идут с прогрессом, отменой и SHA-256 и возобновляются после обрыва; в «Файлах» и «Продолжении» для отправки доступны только устройства онлайн. полученное компьютером можно скачать, пока работает сервер, в выбранную папку загрузок, где браузер это позволяет. Управление компьютером (`device-control`) работает через тот же обработчик приложения, что у доверенного телефона, а «Управление» и «Медиа» показывают громкость компьютера и состояние звука. Камеру и микрофон браузера можно передавать выбранному онлайн-компьютеру (Windows, Mac или Linux) как Nexus Camera и Nexus Microphone, а системный звук компьютера — слушать в браузере; на самом компьютере он по умолчанию отключается на время прослушивания, а веб-камеру или микрофон можно остановить из вкладки Media на Mac. При разрешении `screen` браузер смотрит экран выбранного онлайн-компьютера (Windows, Mac или Linux) (H.264 720p–4K, 30–120 к/с, с адаптивным снижением качества; выбирается режим удалённого рабочего стола (основной дисплей и управление) или отдельного виртуального монитора, а в полноэкранном режиме картинка учитывает вырезы и безопасные отступы; где Fullscreen API недоступен, показ занимает окно PWA), при `remote-input` — управляет мышью, клавиатурой, касанием и стилусом через pointer lock и область тачпада. Без WebCodecs/H.264 страница честно говорит, что экран или камера не показываются. Сопряжённый браузер показывается в нативном Nexus как устройство web и может получать от компьютера файлы, буфер и Handoff; в браузере есть раздел «Пульт» с тачпадом, скрытой клавиатурой и управлением компьютером, управление прямо на основном экране и виртуальный монитор для просмотра, тачпад с жестами macOS, Windows и Linux, скрытая клавиатура, не показывающая набранный в браузере текст и вставка текста из буфера кнопкой. Сервер выключен по умолчанию, работает только в локальной сети и в интернет не ходит. На iPhone, iPad и Android можно пользоваться браузером или установить [PWA](nexus-web/README.md). На мобильных устройствах можно выбрать место сохранения через «Поделиться», если браузер поддерживает передачу файлов. Камеру и микрофон можно передавать без установки приложения. Звук других приложений мобильному браузеру недоступен.

</details>

¹ При отправке файлов, запуске камеры или микрофона и выборе экрана для доверенного устройства поблизости Nexus сам предложит прямое подключение, если нет общей сети. На iPhone и iPad с бесплатной учётной записью Apple при первом подключении к Android, Windows или Linux выберите сеть Wi-Fi и вставьте пароль из Nexus. iOS может автоматически выбрать сохранённую сеть. [Сборка с Hotspot Configuration](nexus-ios/README.md) запрашивает подключение из приложения.

### Как это работает

- **Ядро на Rust** (`nexus-core`) держит личность устройства, ключи, доверие, сопряжение, сессию `NXS1` поверх TCP + TLS 1.3, поиск в сети через mDNS `_nexus._tcp` и сами байты файлов. Все пять приложений вызывают его через C ABI из `nexus-core/include/nexus.h`.
- **Доверие по ключу.** Новое устройство подтверждается один раз; окно подтверждения показывает отпечаток его ключа и шестизначный код, который в это же время показывает и само устройство. Смена имени — то же устройство, смена ключа — новое. В объявлениях по сети и Bluetooth нет постоянного идентификатора: вместо него сменяемый, который узнают только доверенные устройства.
- **Отвязка устройств.** При удалении подтверждённого устройства Nexus разрывает сопряжение на обоих устройствах. Если второе устройство выключено или Nexus закрыт, отзыв сохраняется до следующей встречи в сети. Для повторного сопряжения снова подтвердите устройства. Блокировка подтверждённого устройства разрывает сопряжение и скрывает вас из его списков после доставки по сети. Для этого Nexus должен быть обновлён на обоих устройствах.
- **Сеть.** Файлы, буфер, камера и микрофон идут по Wi-Fi или Ethernet в одной сети или по mesh-сети вроде Tailscale. Передача файлов и папок при обрыве соединения сама продолжается с уже принятых мест. На странице устройства видны текущий маршрут (LAN или Nexus Direct), задержка связи и число возобновлённых передач; кнопка «Проверить соединение» измеряет задержку ping. Экран и курсор идут отдельным зашифрованным UDP-каналом; удалённый стол находится и по mesh-сети: Nexus спрашивает компьютер по адресу из передачи файлов. У каждой сессии экрана и курсора свой ключ, а записанные пакеты повторно не принимаются. Пакеты этого канала — версии 2: сборки Nexus со старой версией их не видят, поэтому экран, виртуальный монитор и общий курсор работают, когда Nexus обновлён на обоих компьютерах.
- **Nexus Web** — дополнительный транспорт для браузеров, не часть NXS1. Локальный сервер в приложении (`nexus-web`) отдаёт встроенную PWA-оболочку и API по HTTPS/WSS на порту `47624`, а HTTP-порт `47625` — только страницу установки локального сертификата и сам сертификат. У браузера свои сессии, cookie, одноразовый код и восемь отдельных разрешений; он не становится доверенным устройством NXS1, хотя нативное приложение показывает его как виртуальное устройство `web` для отправки ему файлов, буфера и Handoff через локальный сервер.
- **Bluetooth** показывает, что устройство рядом, передаёт команду «Найти устройство» и помогает подготовить Nexus Direct. Без общей сети новое устройство можно подтвердить по шестизначному коду. Если одно из устройств пропустило смену ключа присутствия, Nexus автоматически обновляет ключи по Bluetooth без повторного подтверждения. Для этого оба устройства должны по-прежнему доверять друг другу и использовать обновлённый Nexus. Файлы по Bluetooth не передаются.
- **Экран у каждой системы свой.** Захват экрана, видео и ввод остаются в Swift, C#, C++ и Kotlin, а не в Rust.

Для проверки Nexus Direct в общей сети включите «Только Nexus Direct» в «Настройках отладки» рядом с журналом на обоих устройствах и перезапустите Nexus. Режим отключает обычный LAN-маршрут NXS1 внутри приложения.

**Документация:** [архитектура](nexus-core/docs/architecture.md) · [протокол NXS1](nexus-core/docs/protocol.md) · [C ABI](nexus-core/docs/ffi.md) · [модель угроз](nexus-core/docs/security.md) · [каталог фич](nexus-core/docs/features.md). Все документы и навигация — в [nexus-core/docs](nexus-core/docs/README.md).

**Проект:** [безопасность](SECURITY.md) · [конфиденциальность](PRIVACY.md) · [изменения](CHANGELOG.md) · [ошибки и участие](CONTRIBUTING.md).

### Где что собирается

| Приложение | Собирается на | Чем | Как |
| --- | --- | --- | --- |
| macOS | Mac | Swift из Command Line Tools, Xcode не обязателен | [nexus-macos/README.md](nexus-macos/README.md) |
| Windows | Windows | .NET SDK 10 | [nexus-windows/README.md](nexus-windows/README.md) |
| iPhone / iPad | Mac | Xcode | [nexus-ios/README.md](nexus-ios/README.md) |
| Android | Mac, Windows или Linux | Gradle из терминала, Android Studio не обязательна | [nexus-android/README.md](nexus-android/README.md) |
| Linux | Linux | CMake, Qt 6 и пакеты из `Scripts/install-deps.sh` | [nexus-linux/README.md](nexus-linux/README.md) |

Для Nexus на Windows нужна Windows 11 x64 (сборка 22000 и новее).

Готовые сборки Mac и Windows не подписаны Apple и Microsoft. На Mac при первом запуске откройте «Системные настройки → Конфиденциальность и безопасность → Всё равно открыть» (или `xattr -dr com.apple.quarantine /Applications/Nexus.app`), на Windows в окне SmartScreen — «Подробнее → Выполнить в любом случае». Подробно — в README каждой системы.

С одного Mac собираются три приложения: macOS, iPhone и Android. На Windows собираются приложение Windows и тот же Android APK. APK и на Mac, и на Windows собирается одной командой Gradle без Android Studio: хватает JDK 17, Android SDK с NDK, Rust и Gradle. Приложение Windows собирается только на Windows: портативный `Nexus-<версия>-Portable.exe` (`nexus-windows/Scripts/package-portable.ps1`) или установщик `Nexus-<версия>-Setup.exe` (`nexus-windows/Scripts/build-installer.ps1`, Inno Setup). Неподписанный `.ipa` для iPhone собирается локально, в каждом запуске CI и в релизе; для установки через AltStore или Sideloadly см. [nexus-ios/README.md](nexus-ios/README.md). Для Mac рядом с бандлом можно собрать установщик `.pkg` (`nexus-macos/Scripts/build-pkg.sh`) или портативный образ `.dmg` (`nexus-macos/Scripts/build-dmg.sh`); каждый из этих файлов подходит и для Intel, и для Apple silicon, см. [nexus-macos/README.md](nexus-macos/README.md). Для Linux установщик собирает `nexus-linux/Scripts/build-package.sh` через nfpm: `.deb` на Ubuntu и Debian, `.rpm` на Fedora, пакет Arch на Arch и Manjaro (каждый на своей системе), а `Scripts/build-appimage.sh` — портативный AppImage без установки, см. [nexus-linux/README.md](nexus-linux/README.md).

Рядом со сборками в каждом [релизе](https://github.com/Un1u6ky/nexus/releases) лежат `SHA256SUMS` (проверка: `shasum -a 256 -c SHA256SUMS --ignore-missing` на Mac, `sha256sum -c SHA256SUMS --ignore-missing` на Linux) и `THIRD-PARTY-LICENSES-<система>.txt` — список чужого кода в сборке этой системы и его лицензии. Списки пишет `python3 assets/licenses/third_party.py <папка> --appimage <распакованный AppImage>`: крейты Rust он берёт из `Cargo.lock` (файлы лицензий крейтов или уведомление в `assets/licenses/extra/rust/<имя>.txt`), остальное — из `assets/licenses/extra`.

Для обновления из настроек релиз содержит `latest.json` и `latest.json.sig`: список файлов с их SHA-256, подписанный ключом выпусков Ed25519. Закрытый ключ хранится офлайн у мейнтейнера, а его копия для автоматического релиза — в GitHub Actions Secret `NEXUS_UPDATE_SIGNING_KEY_BASE64` (доступен только задаче публикации `.github/workflows/release.yml`, не CI и не pull request). По кнопке «Проверить обновления» в Settings › About Nexus скачивает список с GitHub и проверяет подпись и версию. На Mac, Windows, Linux и Android кнопка «Обновить» скачивает файл и проверяет его хеш перед установкой. На iPhone Nexus показывает новую версию и ссылку на релиз; а если Nexus установлен из Nexus source в SideStore, обновление предлагает уже SideStore. Релиз рядом с `latest.json` несёт ещё и `sidestore.json` — source для SideStore (тот же адрес работает и в AltStore): SideStore смотрит его при проверке source и показывает обновление, когда выходит новая версия. Подробно — в [features.md](nexus-core/docs/features.md) и [security.md](nexus-core/docs/security.md).

### Сборка и релизы в GitHub Actions

Каждый push в любую ветку и каждый pull request запускают CI (`.github/workflows/ci.yml`), который вызывает общий сборочный workflow `.github/workflows/build.yml`. CI выполняет clippy и тесты Rust, `cargo deny`, Miri, фаззинг, тесты приложений и собирает все приложения и установщики на GitHub-hosted runners: macOS (`Nexus-<версия>.dmg`, `Nexus-<версия>.pkg` и `Nexus-<версия>.app.zip`), Windows (`Nexus-<версия>-Portable.exe` и `Nexus-<версия>-Setup.exe`), iPhone (неподписанный ad-hoc `Nexus-<версия>.ipa`), Android (`Nexus-<версия>.apk`), Linux (AppImage, `.deb`, `.rpm` и пакет Arch). Результаты лежат в GitHub Actions Artifacts запуска (Actions → нужный запуск → Artifacts) и хранятся 7 дней. Обычный push не создаёт GitHub Release, не публикует файлы в релизах, не генерирует `SHA256SUMS` и не требует секретов. Устаревшие CI-запуски той же ветки отменяются новым push; релизные запуски не отменяются. Ручной запуск CI — Actions → CI → Run workflow.

Официальный релиз запускается push тега версии `v<версия>` (например, `v1.3`; `v1.3.0` тоже поддержан, если версия в исходниках и `CHANGELOG.md` совпадает) или вручную: Actions → Release → Run workflow с существующим тегом. Workflow `.github/workflows/release.yml` проверяет формат тега и совпадение версий в `Cargo.toml`, `nexus-windows/Directory.Build.props`, Info.plist Mac, CMake Linux, Gradle Android и Xcode iOS, затем собирает все платформы из одного commit SHA тега. Mac-приложение подписывается сертификатом «Nexus Release», release APK — ключом Android, `latest.json` — ключом выпусков Ed25519; пишутся `THIRD-PARTY-LICENSES-*.txt` и `sidestore.json`. После сборки `SHA256SUMS` генерируется по всем публикуемым файлам, проверяется `sha256sum --strict --check SHA256SUMS`, создаётся черновик GitHub Release, файлы загружаются, скачиваются обратно и повторно сверяются по SHA-256 и побайтно; только после этого черновик публикуется. При любой ошибке сборки, подписи, загрузки или проверки релиз остаётся черновиком, а уже опубликованный релиз workflow не перезаписывает. Ручной запуск с `dry_run = true` проходит все шаги до проверки черновика, но не публикует его (черновик потом можно удалить вручную).

Проверка `SHA256SUMS` вручную: `sha256sum --strict --check SHA256SUMS` на Linux или `shasum -a 256 -c SHA256SUMS` на Mac; если скачана только часть файлов, добавьте `--ignore-missing`. Повреждённый или подменённый файл даёт ошибку и ненулевой код возврата.

Как настроить секреты Release, написано в [CONTRIBUTING.md](CONTRIBUTING.md#секреты-релиза).

<details>
<summary>Ограничения и диагностика</summary>

Сборки Mac и Windows не подписаны Apple и Microsoft и не нотаризованы; Mac-релиз подписан самоподписанным «Nexus Release» (это нужно для обновлений и сохранения разрешений), Windows остаётся неподписанным, iOS `.ipa` — ad-hoc для AltStore и Sideloadly, App Store и Developer ID не поддерживаются; `.rpm` и пакет Arch собираются в контейнерах Fedora и Arch на Ubuntu-runner (нужен Docker Hub). Ошибки видны в шагах запуска Actions; частые причины: не задан обязательный секрет Release, тег не совпадает с версией в исходниках или `CHANGELOG.md`, устарел кэш или `Cargo.lock`, не подписан APK, не скачался образ контейнера, не сошлась `SHA256SUMS`. Локальные сборщики из README систем не изменились.

</details>

### Ядро и CLI

Нужен Rust ([rustup](https://rustup.rs)). Команды из корня репозитория:

```bash
cargo test --workspace
cargo build -p nexus-ffi --release
cargo build -p nexus-cli --release
```

`cargo test` не собирает статическую библиотеку. Её собирает `cargo build -p nexus-ffi --release`: Mac и Linux линкуют `target/release/libnexus_ffi.a`. iPhone и Android собирают ядро сами под свою платформу. Оболочка Nexus Web (`nexus-web/dist`) уже собрана и встраивается в крейт `nexus-web`; если менять её исходники в `nexus-web/`, нужен Node.js: `npm ci && npm run build` в `nexus-web/`, затем снова собрать `nexus-ffi`. Тесты оболочки — `npm test` там же, тесты сервера — `cargo test -p nexus-web`.

Проверки, которые CI (GitHub Actions, `.github/workflows/ci.yml`) делает на каждый push, можно запустить и у себя:

```bash
cargo deny check
cargo +nightly miri test -p nexus-ffi --lib miri_
cd fuzz && cargo +nightly fuzz run frame -- -max_total_time=60
```

`cargo deny` и `cargo fuzz` ставятся через `cargo install cargo-deny cargo-fuzz`, Miri — `rustup component add miri --toolchain nightly`. Цели фаззинга: `frame`, `feature`, `find`, `probe`, `mdns_txt`, `media`, `clipboard`. Что именно они проверяют, описано в [security.md](nexus-core/docs/security.md).

Команда `nexus` без окна. Слушать и принимать всё подряд:

```bash
./target/release/nexus --data-dir /tmp/nexus-peer --save-dir ~/Downloads --name "Nexus" \
  receive --auto-accept --auto-files
```

Отправить файл на `host:port`:

```bash
./target/release/nexus --data-dir /tmp/nexus-sender --name "Nexus Send" \
  send 127.0.0.1:PORT ~/some-file
```

Подписать релиз для обновления из Настроек (ключ — `~/.nexus-release/update-signing.key`, вне репозитория):

```bash
Scripts/sign-release.sh "<папка с файлами релиза>" 1.3 notes.txt
```

### Как создан Nexus

Замысел, архитектура, протоколы, разделение кода по платформам и все решения о том, что входит в проект, принадлежат автору. При написании кода использовались ИИ-помощники (Claude, Cursor). Автор ставил задачи, выбирал и проверял решения, правил код и тестировал его на реальных устройствах.

### Поддержать проект

<p align="center">
  <strong>Nexus бесплатен. Если он вам помогает, можно поддержать разработку:</strong><br><br>
  <a href="https://boosty.to/un1u6ky/donate"><img src="https://img.shields.io/badge/Boosty-Donate-F15A24?style=for-the-badge" alt="Boosty"></a>
  <a href="https://web.tribute.tg/d/UwQ"><img src="https://img.shields.io/badge/Tribute-Donate-4C5BFF?style=for-the-badge" alt="Tribute"></a>
</p>

Те же кнопки есть в каждом приложении, в Settings › About.

### Лицензия

Nexus распространяется по лицензии GNU General Public License версии 3 или, по вашему выбору, любой более поздней версии (GPL-3.0-or-later). Полный текст — в файле [LICENSE](LICENSE).

## English

**Contents**

- [What it is](#what-it-is)
- [What it looks like](#what-it-looks-like)
- [What it does](#what-it-does)
- [How it works](#how-it-works)
- [Where each app builds](#where-each-app-builds)
- [Building and releasing in GitHub Actions](#building-and-releasing-in-github-actions)
- [Core and CLI](#core-and-cli)
- [How Nexus is made](#how-nexus-is-made)
- [Support the project](#support-the-project)
- [License](#license)

### What it is

Nexus connects your own devices: a Mac, a Windows PC, an iPhone, an iPad, an Android phone, and Linux. It sends files, syncs the clipboard, shows one computer's screen on another, drives two computers with one pointer, and turns a phone into a camera and microphone for a computer. No account, cloud, or server is needed: devices find each other on the local network, remember each other by key, and talk directly.

[Nexus website](https://nexus-devices.pages.dev/) · [Documentation](nexus-core/docs/README.md) · [GitHub Releases](https://github.com/Un1u6ky/nexus/releases)

### What it looks like

<p align="center">
  <img src="assets/screenshots/macos-devices.png" alt="Nexus on a Mac: devices" width="100%">
</p>
<p align="center">
  <img src="assets/screenshots/macos-share.png" alt="Nexus on a Mac: file transfer" width="49%">
  <img src="assets/screenshots/macos-phone.png" alt="Nexus on a Mac: the phone's camera and sound" width="49%">
</p>
<p align="center">
  <img src="assets/screenshots/windows-devices.png" alt="Nexus on Windows: devices" width="49%">
  <img src="assets/screenshots/linux-devices.png" alt="Nexus on Linux: devices" width="49%">
</p>
<p align="center">
  <img src="assets/screenshots/ios-devices.png" alt="Nexus on an iPhone: devices" width="32%">
  <img src="assets/screenshots/ios-share.png" alt="Nexus on an iPhone: file transfer" width="32%">
  <img src="assets/screenshots/ios-media.png" alt="Nexus on an iPhone: microphone for a computer" width="32%">
</p>
<p align="center">
  <img src="assets/screenshots/android-devices.png" alt="Nexus on Android: devices" width="32%">
  <img src="assets/screenshots/android-share.png" alt="Nexus on Android: file transfer" width="32%">
  <img src="assets/screenshots/android-media.png" alt="Nexus on Android: microphone for a computer" width="32%">
</p>

### What it does

| Feature | macOS | Windows | iPhone | iPad | Android | Linux |
| --- | --- | --- | --- | --- | --- | --- |
| Files and folders | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Clipboard: text and photos, with history and resending | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Remote desktop: screen and control | ✅ | ✅ | — | views and controls | tablet views and controls | ✅ |
| Virtual display: another computer's or a phone's screen as a second monitor, 60 or 120 Hz | ✅ | ✅, with its own Nexus Display driver | display only | display only | display only | shows another PC’s display, creates its own in GNOME on Wayland |
| Shared pointer and keyboard | ✅ | ✅ | — | — | — | ✅ |
| Dragging files across computers with the pointer | ✅ | ✅ | — | — | — | from Linux; into Linux they go to Downloads |
| Phone camera on a computer | in OBS | ✅ | sends | sends | sends | ✅ |
| Phone microphone on a computer | ✅ | via a virtual mic | sends | sends | sends | ✅ |
| A computer's camera and microphone on another computer | sends and receives | sends and receives | — | — | — | sends and receives |
| Find device (a sound) | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Device details: model, system, battery | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Biometric pairing confirmation | ✅ | ✅ | ✅ | ✅ | ✅ | password |
| Handoff: a link or text on another device, with history | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| A phone as a remote: media keys, volume, lock, sleep, shut down | controlled | controlled | remote | remote | remote | controlled |
| Phone as a trackpad and keyboard for Mac, Windows, and Linux, with pinch-to-zoom and window or desktop switching | receives input | receives input | controls | controls | controls | receives input |
| The phone's photos, contacts, and calendar on a computer | views | views | shares | shares and views | shares, tablet views | views |
| Open the dialer or an SMS draft for confirmation on the phone | asks | asks | shows | asks and shows | shows, tablet asks | asks |
| Control Android calls, view call history, read and send SMS | ✅ | ✅ | — | — | with permission | ✅ |
| Computer as a Bluetooth phone headset (HFP) | controls; audio on phone | via the Windows headset package | via the OS | — | via the OS | via PipeWire 1.4+ |
| A phone's notifications on a computer | receives, can answer Android | receives, can answer Android; all iPhone notifications over Bluetooth (ANCS) | none through Nexus; all over Bluetooth to Windows and Linux | receives Android over LAN and BLE, can reply and copy codes | sends, tablet receives over LAN and replies | receives; iPhone over Bluetooth (ANCS), Android through Nexus |
| A computer's sound on the phone | sends | sends | plays | plays and sends | plays | sends |
| The phone's sound on a computer (iOS broadcast, Android audio capture) | plays | plays | sends | sends and plays | sends | plays |
| A computer's sound on another computer | sends and plays | sends and plays | — | sends and plays | tablet sends and plays | sends and plays |
| Do Not Disturb sync | through Shortcuts | ✅ | with confirmation in Shortcuts, automatic through a Mac or a personal automation | with confirmation in Shortcuts, automatic through a Mac or a personal automation | ✅ | ✅ |
| Presence, and locking the computer when the phone goes away | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Feedback: a mail to nexus_app_feedback@proton.me from Settings | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Support Nexus: Boosty and Tribute in Settings › About | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Update from a button in Settings (About, or the card under it), with a signature check | ✅ | ✅ | only tells about a new version; SideStore itself updates a copy installed from its source | only tells about a new version; SideStore itself updates a copy installed from its source | ✅ | ✅ |
| Uninstall from Settings: drivers, data, the device key, and the app itself | ✅ | ✅ | — (the system removes it) | — (the system removes it) | — (the system removes it) | ✅ |
| Nexus Web: browser access to a computer | server | server | browser / PWA | browser / PWA | browser / PWA | server |
| Nexus Direct without a shared network | peer-to-peer with Apple, joins Windows, Android and Linux | hosts for all platforms, joins Windows | peer-to-peer with Apple, joins Android, Windows and Linux¹ | peer-to-peer with Apple, joins Android, Windows and Linux¹ | hosts for Apple, Android and Linux, joins Windows, Android and Linux | hosts for Apple, Android and Linux, joins Windows, Android and Linux |

"Sends" means the phone captures the camera or microphone and sends it to a computer. "Display only" means the phone shows a computer's new monitor in landscape, up to the camera cut-out, with touches working as a mouse, and offers no monitor of its own.

The new rows at the bottom are built for Mac, Windows, iPhone, Android, and Linux; they share one protocol. The Mac, Windows, iPhone, Android, and Linux apps also come in Russian: the language is picked in their settings. Android sends its notifications to a computer through notification access, and its own sound only from apps that allow it.

On iPhone, confirm outgoing calls and messages requested through the Nexus app. The app cannot read call history, SMS, iMessage, or other apps’ notifications. Windows and Linux receive all of an iPhone's notifications straight from the system over Bluetooth through ANCS, Apple's open protocol for accessories, as Phone Link does; Nexus on the iPhone is not needed for that. The iPhone streams app audio through the system broadcast, without protected sound such as Apple Music. On Windows the phone sound goes to an already installed virtual microphone, such as Virtual Audio Cable: Windows installs an audio driver of its own only when it is signed through a paid subscription. On Linux the phone camera and microphone show in other apps as the Nexus Camera and the Nexus Microphone with no driver of Nexus's own: the camera through the v4l2loopback module, the microphone through PipeWire. A Mac and a Windows PC also send each other their own camera, microphone, and sound: pick the other computer in Media, and its camera shows here (and on Windows also as Nexus Camera), its microphone as a microphone, and its sound through the speakers; and the other way round when this computer is asked. The full list with plans: [nexus-core/docs/features.md](nexus-core/docs/features.md).

On Mac, Windows, and Linux, Settings › Sections in the Nexus window lets you hide whole sections or choose which features to show in each: Share, Screen, Phone, and Media. For example, you can keep only the virtual display in Screen. On iPhone and Android, Settings › Sections in the Nexus window lets you customize Share, Media, and Remote. On a phone, the device card opens Share › Files with the recipient selected and includes per-device permissions. A computer card also switches to Remote and Media with that computer selected. On iPad, Devices, Share, Screen, Phone, and Media match the Mac sections, with a separate Remote section for the trackpad and computer controls. A computer’s shared screen and phone data are available within Nexus. iPad supports multiple windows and an adaptive workspace. Android tablets and unfolded foldables use the same six sections; a narrow window automatically switches back to the four phone tabs.

**Nexus Web** is browser access to a computer on macOS, Windows, and Linux: a local server inside the app, a separate HTTPS/WSS session, and a PWA shell.

<details>
<summary>More about Nexus Web</summary>

The Nexus Web section (in the sidebar above Settings) turns the server on and shows the local address and QR code, the one-time eight-digit code, and the list of paired browsers with their permissions; it also shows when a browser uses the screen, input, camera, microphone, or sound, with a Stop button. The first connection needs the local certificate installed once through the bootstrap address (HTTP, port 47625) and the fingerprint checked; bypassing the browser's certificate warning is not allowed. The browser has Devices (the computer overview and browser list), Share (the Files, Clipboard, and Handoff tabs), Media, Screen, Remote (the touchpad and computer controls combined), and Settings last; a section appears while any of its features is allowed. Settings also hold PWA installation, language, theme, a download folder (through the File System Access API where the browser supports it), and disconnect; Devices shows the computer and the browsers connected through Nexus Web, not every trusted device of the computer. The clipboard is carried as text and PNG images and goes to every visible online device, Handoff sends a link or text and keeps sent history, files go with progress, cancel, and SHA-256 and resume after a break; Files and Handoff list only online devices. what the computer received can be downloaded while the server runs, into the chosen download folder where the browser supports it. Device control (`device-control`) takes the app's own handler, the same as a trusted phone's, and Remote and Media show the computer’s volume and mute state. The browser's camera and microphone can be shared with the chosen online computer (Windows, Mac, or Linux) as Nexus Camera and Nexus Microphone, and the computer's sound can be heard in the browser; the sound is muted on the computer by default while listening, and a browser camera or microphone can be stopped from the Media tab on the Mac. With the `screen` permission the browser watches the screen of a chosen online computer (Windows, Mac, or Linux) (H.264 720p–4K, 30–120 fps, adaptive quality drop; the page chooses a remote desktop mode (main display and control) or a separate virtual monitor, and in full screen the picture keeps clear of cutouts and safe insets; where the Fullscreen API is unavailable the viewer fills the PWA window); with `remote-input` it controls the mouse, keyboard, touch, and stylus through pointer lock and a touchpad area. Without WebCodecs/H.264 the page honestly says the screen or camera cannot be shown. A paired browser is shown in native Nexus as a web device and can receive files, clipboard, and Handoff from the computer; the browser has Remote with the touchpad, computer controls, and a hidden keyboard, direct control on the main display and a view-only virtual monitor, a touchpad with macOS, Windows, and Linux gestures, a hidden keyboard that shows no typed text in the browser, and a Paste button for clipboard text. The server is off by default, works only on the local network, and does not go to the internet. On iPhone, iPad, and Android use a browser or install the [PWA](nexus-web/README.md). On mobile devices the share sheet offers save destinations where file sharing is supported. Camera and microphone sharing work without installing an app. Mobile browsers cannot capture audio from other apps.

</details>

¹ When you send files, start a camera or microphone, or select a screen for a nearby trusted device without a shared network, Nexus offers a direct connection. On iPhone and iPad with a free Apple ID, select the Wi-Fi network and paste the password from Nexus the first time you connect to Android, Windows or Linux. iOS may rejoin the saved network automatically. A [build with Hotspot Configuration](nexus-ios/README.md) requests the connection in the app.

### How it works

- **The Rust core** (`nexus-core`) holds the device identity, keys, trust, pairing, the `NXS1` session over TCP + TLS 1.3, network discovery over mDNS `_nexus._tcp`, and the file bytes. All five apps call it through the C ABI in `nexus-core/include/nexus.h`.
- **Trust by key.** A new device is confirmed once; the confirmation window shows its key fingerprint and a six-digit code that the device itself shows at the same time. A new name is the same device; a new key is a new device. Announcements on the network and over Bluetooth carry no permanent identifier: a rotating one takes its place, and only trusted devices recognize it.
- **Unpairing devices.** Removing a confirmed device unpairs the two devices. If the other device is offline or Nexus is closed, Nexus keeps the revocation and delivers it when the two apps can reach each other again. To pair again, confirm the devices again. Blocking a confirmed device ends the pairing and hides you from its lists once the block is delivered over the network. This requires an updated Nexus on both devices.
- **Network.** Files, clipboard, camera, and microphone go over Wi-Fi or Ethernet on one network, or over a mesh network such as Tailscale. A file or folder transfer continues from the bytes already received if its connection drops. A device page shows the current route (LAN or Nexus Direct), link latency, and the number of resumed transfers; Check connection measures the ping round-trip. The screen and the pointer use a separate encrypted UDP channel; remote desktop is found over a mesh network too: Nexus asks the computer at the file-transfer address. Each screen and pointer session has its own key, and recorded packets are not taken again. This channel's packets are version 2: Nexus builds with the old version do not see them, so the screen, the virtual display, and the shared pointer work once Nexus is updated on both computers.
- **Nexus Web** is an additional transport for browsers, not part of NXS1. A local server in the app (`nexus-web`) serves the embedded PWA shell and the API over HTTPS/WSS on port `47624`, while HTTP port `47625` serves only the page for installing the local certificate and the certificate itself. A browser has its own sessions, cookie, one-time code, and eight separate permissions; it does not become a trusted NXS1 device, though the native app shows it as a virtual `web` device for sending it files, clipboard, and Handoff through the local server.
- **Bluetooth** shows nearby devices, carries the Find device command and helps set up Nexus Direct. Without a shared network, you can confirm a new device with a six-digit code. If a device misses a presence key change, Nexus automatically refreshes the keys over Bluetooth without another confirmation. Both devices must still trust each other and run an updated version of Nexus. Files never travel over Bluetooth.
- **Each system keeps its own screen.** Screen capture, video, and input stay in Swift, C#, C++, and Kotlin, not in Rust.

To test Nexus Direct on a shared network, turn on Nexus Direct only in Debug settings next to the log on both devices and restart Nexus. This disables the ordinary NXS1 LAN route within the app.

**Documentation:** [architecture](nexus-core/docs/architecture.md) · [NXS1 protocol](nexus-core/docs/protocol.md) · [C ABI](nexus-core/docs/ffi.md) · [threat model](nexus-core/docs/security.md) · [feature catalog](nexus-core/docs/features.md). All documents and navigation: [nexus-core/docs](nexus-core/docs/README.md).

**Project:** [security](SECURITY.md) · [privacy](PRIVACY.md) · [changelog](CHANGELOG.md) · [bugs and contributing](CONTRIBUTING.md).

### Where each app builds

| App | Builds on | With | How |
| --- | --- | --- | --- |
| macOS | Mac | Swift from the Command Line Tools; Xcode is optional | [nexus-macos/README.md](nexus-macos/README.md) |
| Windows | Windows | .NET SDK 10 | [nexus-windows/README.md](nexus-windows/README.md) |
| iPhone / iPad | Mac | Xcode | [nexus-ios/README.md](nexus-ios/README.md) |
| Android | Mac, Windows, or Linux | Gradle from a terminal; Android Studio is optional | [nexus-android/README.md](nexus-android/README.md) |
| Linux | Linux | CMake, Qt 6, and the packages from `Scripts/install-deps.sh` | [nexus-linux/README.md](nexus-linux/README.md) |

Nexus for Windows requires Windows 11 x64 (build 22000 or later).

The ready-made Mac and Windows builds are not signed by Apple or Microsoft. On the Mac, at first launch open System Settings → Privacy & Security → Open Anyway (or run `xattr -dr com.apple.quarantine /Applications/Nexus.app`); on Windows, in the SmartScreen window choose More info → Run anyway. Details are in each system's README.

One Mac builds three apps: macOS, iPhone, and Android. Windows builds the Windows app and the same Android APK. On both a Mac and Windows the APK is one Gradle command without Android Studio: JDK 17, the Android SDK with the NDK, Rust, and Gradle are enough. The Windows app builds only on Windows: the portable `Nexus-<version>-Portable.exe` (`nexus-windows/Scripts/package-portable.ps1`) or the installer `Nexus-<version>-Setup.exe` (`nexus-windows/Scripts/build-installer.ps1`, Inno Setup). The unsigned `.ipa` for iPhone builds locally, in every CI run, and in a release; for AltStore or Sideloadly installation, see [nexus-ios/README.md](nexus-ios/README.md). For the Mac an installer `.pkg` (`nexus-macos/Scripts/build-pkg.sh`) or a portable `.dmg` (`nexus-macos/Scripts/build-dmg.sh`) can be built next to the bundle; both formats support Intel and Apple silicon Macs; see [nexus-macos/README.md](nexus-macos/README.md). For Linux `nexus-linux/Scripts/build-package.sh` builds the installer with nfpm: a `.deb` on Ubuntu and Debian, an `.rpm` on Fedora, an Arch package on Arch and Manjaro (each on its own system), and `Scripts/build-appimage.sh` builds a portable AppImage that needs no install; see [nexus-linux/README.md](nexus-linux/README.md).

Next to the builds, each [release](https://github.com/Un1u6ky/nexus/releases) carries `SHA256SUMS` (check with `shasum -a 256 -c SHA256SUMS --ignore-missing` on a Mac, `sha256sum -c SHA256SUMS --ignore-missing` on Linux) and `THIRD-PARTY-LICENSES-<system>.txt`: the code of others in that system's build, with its licenses. `python3 assets/licenses/third_party.py <folder> --appimage <extracted AppImage>` writes them: the Rust crates from `Cargo.lock` (their license files, or a notice in `assets/licenses/extra/rust/<name>.txt`), the rest from `assets/licenses/extra`.

Updates from Settings use the release assets `latest.json` and `latest.json.sig`: the list of files with their SHA-256, signed with the Ed25519 release key. The private key is kept offline by the maintainer, and its copy for automatic releases lives in the GitHub Actions Secret `NEXUS_UPDATE_SIGNING_KEY_BASE64` (available only to the publishing job of `.github/workflows/release.yml`, never to CI or pull requests). Check for updates in Settings › About fetches the list from GitHub and verifies the signature and version. On Mac, Windows, Linux, and Android, Update downloads the file and verifies its hash before installation. On iPhone, Nexus shows the new version and links to the release; and when Nexus was installed from the Nexus source in SideStore, SideStore is the one to offer the update. Each release also carries `sidestore.json` next to `latest.json`: a source for SideStore (the same address works in AltStore). SideStore reads it when it checks the source and shows an update when a new version is out. More in [features.md](nexus-core/docs/features.md) and [security.md](nexus-core/docs/security.md).

### Building and releasing in GitHub Actions

Every push to any branch and every pull request runs CI (`.github/workflows/ci.yml`), which calls the shared build workflow `.github/workflows/build.yml`. CI runs clippy and Rust tests, `cargo deny`, Miri, fuzzing, the apps' tests, and builds every app and installer on GitHub-hosted runners: macOS (`Nexus-<version>.dmg`, `Nexus-<version>.pkg`, and `Nexus-<version>.app.zip`), Windows (`Nexus-<version>-Portable.exe` and `Nexus-<version>-Setup.exe`), iPhone (unsigned ad-hoc `Nexus-<version>.ipa`), Android (`Nexus-<version>.apk`), and Linux (AppImage, `.deb`, `.rpm`, and Arch package). Results are in the run's GitHub Actions Artifacts (Actions → the run → Artifacts) and stay for 7 days. A normal push creates no GitHub Release, publishes no files to releases, generates no `SHA256SUMS`, and needs no secrets. Older CI runs for the same branch are cancelled by a new push; release runs are never cancelled. To run CI by hand: Actions → CI → Run workflow.

An official release starts with a version tag push `v<version>` (for example `v1.3`; `v1.3.0` is accepted too when the sources and `CHANGELOG.md` agree) or by hand: Actions → Release → Run workflow with an existing tag. `.github/workflows/release.yml` checks the tag format and that every version agrees in `Cargo.toml`, `nexus-windows/Directory.Build.props`, the Mac Info.plist, Linux CMake, Android Gradle, and Xcode iOS, then builds every platform from the single commit SHA of the tag. The Mac app is signed with the "Nexus Release" certificate, the release APK with the Android key, and `latest.json` with the Ed25519 release key; `THIRD-PARTY-LICENSES-*.txt` and `sidestore.json` are written. After the builds, `SHA256SUMS` is generated over every published file and checked with `sha256sum --strict --check SHA256SUMS`; a GitHub Release draft is created, the files are uploaded, downloaded back, and checked again by SHA-256 and byte for byte; only then is the draft published. On any build, signing, upload, or verification failure the release stays a draft, and an already published release is never overwritten. A manual run with `dry_run = true` goes through all steps up to checking the draft but does not publish it (delete the draft by hand afterwards).

Check `SHA256SUMS` by hand with `sha256sum --strict --check SHA256SUMS` on Linux or `shasum -a 256 -c SHA256SUMS` on a Mac; when only some files were downloaded, add `--ignore-missing`. A damaged or replaced file fails the check with a non-zero exit code.

How to set up the Release secrets is in [CONTRIBUTING.md](CONTRIBUTING.md#release-secrets).

<details>
<summary>Limitations and diagnostics</summary>

Mac and Windows builds are not signed by Apple or Microsoft and are not notarized; a Mac release is signed with the self-signed "Nexus Release" certificate (needed for updates and kept permissions), Windows remains unsigned, and the iOS `.ipa` is ad-hoc for AltStore and Sideloadly — App Store and Developer ID are not supported; `.rpm` and the Arch package build in Fedora and Arch containers on an Ubuntu runner (Docker Hub is required). Failures show in the Actions steps; common causes are a missing required release secret, a tag that does not match the sources or `CHANGELOG.md`, a stale cache or `Cargo.lock`, an unsigned APK, a container image that could not be pulled, or a `SHA256SUMS` mismatch. The local builders in the platform READMEs are unchanged.

</details>

### Core and CLI

Rust ([rustup](https://rustup.rs)) is required. Run these from the repository root:

```bash
cargo test --workspace
cargo build -p nexus-ffi --release
cargo build -p nexus-cli --release
```

`cargo test` does not build the static library. `cargo build -p nexus-ffi --release` does: the Mac and Linux apps link `target/release/libnexus_ffi.a`. The iPhone and Android builds compile the core for their own platform. The Nexus Web shell (`nexus-web/dist`) is prebuilt and embedded into the `nexus-web` crate; to change its sources in `nexus-web/`, Node.js is needed: run `npm ci && npm run build` in `nexus-web/`, then build `nexus-ffi` again. The shell tests are `npm test` there, and the server tests are `cargo test -p nexus-web`.

The checks CI (GitHub Actions, `.github/workflows/ci.yml`) runs on every push can be run locally too:

```bash
cargo deny check
cargo +nightly miri test -p nexus-ffi --lib miri_
cd fuzz && cargo +nightly fuzz run frame -- -max_total_time=60
```

Install `cargo deny` and `cargo fuzz` with `cargo install cargo-deny cargo-fuzz`, and Miri with `rustup component add miri --toolchain nightly`. The fuzz targets are `frame`, `feature`, `find`, `probe`, `mdns_txt`, `media`, and `clipboard`. What each one checks is in [security.md](nexus-core/docs/security.md).

The `nexus` command has no window. Listen and accept everything:

```bash
./target/release/nexus --data-dir /tmp/nexus-peer --save-dir ~/Downloads --name "Nexus" \
  receive --auto-accept --auto-files
```

Send a file to `host:port`:

```bash
./target/release/nexus --data-dir /tmp/nexus-sender --name "Nexus Send" \
  send 127.0.0.1:PORT ~/some-file
```

Sign a release for Update in Settings (the key is `~/.nexus-release/update-signing.key`, outside the repository):

```bash
Scripts/sign-release.sh "<folder with the release files>" 1.3 notes.txt
```

### How Nexus is made

The idea, the architecture, the protocols, the split between platforms, and every decision about what goes into the project are the author's. AI assistants (Claude, Cursor) were used to write code. The author set the tasks, chose and reviewed the solutions, edited the code, and tested it on real devices.

### Support the project

<p align="center">
  <strong>Nexus is free. If it helps you, you can support its development:</strong><br><br>
  <a href="https://boosty.to/un1u6ky/donate"><img src="https://img.shields.io/badge/Boosty-Donate-F15A24?style=for-the-badge" alt="Boosty"></a>
  <a href="https://web.tribute.tg/d/UwQ"><img src="https://img.shields.io/badge/Tribute-Donate-4C5BFF?style=for-the-badge" alt="Tribute"></a>
</p>

Every app has the same buttons in Settings › About.

### License

Nexus is licensed under the GNU General Public License, version 3 or (at your option) any later version (GPL-3.0-or-later). The full text is in [LICENSE](LICENSE).
