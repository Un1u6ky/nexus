# Изменения / Changelog

[Русский](#русский) · [English](#english)

## Русский

Здесь записано, что меняется от версии к версии. Новые записи — сверху. Номера версий: `основная.дополнительная`, например 1.0, 1.1, 2.0.

### 2.0

- **Nexus Web.** На Mac, Windows и Linux в приложении включается локальный сервер, и браузер или установленная из него PWA на любом устройстве получает доступ к компьютеру по локальной сети. Браузер сопрягается одноразовым восьмизначным кодом и получает отдельные разрешения: устройства, файлы, буфер обмена, «Продолжение», экран с управлением, тачпад со скрытой клавиатурой, управление громкостью, прослушивание звука компьютера и передача камеры и микрофона браузера компьютеру. Сервер выключен по умолчанию, в интернет не ходит, а первое подключение требует установить локальный сертификат и сверить отпечаток.
- **Nexus Direct.** Доверенные устройства соединяются без общей сети — напрямую, в том числе после подготовки по Bluetooth; новое устройство без общей сети подтверждается по шестизначному коду. По прямому маршруту идут файлы, буфер обмена, камера и микрофон, удалённый экран и виртуальный монитор. На странице устройства видны текущий маршрут (LAN или Nexus Direct), задержка, число возобновлённых передач и кнопка «Проверить соединение».
- **Звонки, сообщения и гарнитура.** Компьютер на Mac, Windows или Linux может работать Bluetooth-гарнитурой (HFP) сопряжённого Android или iPhone: отвечать, отклонять и завершать звонок, удерживать его и выключать микрофон. На Windows и Linux звук звонка идёт через компьютер, на Mac звонком можно управлять, а звук остаётся на телефоне. На Mac, Windows и Linux доступны управление звонками Android, журнал звонков с перезвоном, переписка и отправка SMS; история хранится на компьютере после перезапуска, а «Доставлено» появляется после отчёта о доставке. Входящий звонок открывается в отдельном окне, даже когда Nexus свёрнут.
- **«Не беспокоить» на всех устройствах.** Режим синхронизируется между Mac, Windows, iPhone, iPad, Android и Linux по локальной сети и по Bluetooth: изменение на одном устройстве доходит до остальных, побеждает последнее. На компьютерах синхронизация включается в «Телефон › Уведомления»; на iPhone и iPad для этого есть действие в «Командах» и личная автоматизация, на Mac — «Команды».
- **iPad.** Собственное рабочее пространство с разделами «Устройства», «Обмен», «Экран», «Телефон», «Медиа» и «Пульт», адаптивная компоновка и многооконность. iPad смотрит экран компьютера и управляет им, принимает уведомления Android по сети и Bluetooth, отправляет запросы звонка и сообщения, читает фотографии, контакты и календарь, отдаёт и принимает камеру, микрофон и звук.
- **Поделиться на iPhone и iPad.** В системном меню «Поделиться» Nexus принимает видео и ссылки; получателя можно выбрать прямо в окне отправки, а ссылку при недоступном устройстве можно отправить позже.
- **Планшеты Android.** Рабочее пространство с шестью разделами, боковой панелью и карточкой устройства, поддержкой складных экранов и многооконности. Экран компьютера открывается с управлением с планшета, файлы, фотографии и видео можно перетаскивать из других приложений, а в «Телефон › Данные › Фото» фотографии и видео выбираются сеткой миниатюр.
- **Медиа на компьютерах.** Камера, микрофон и звук собраны в разделе «Медиа». Mac, Windows и Linux показывают и передают друг другу камеру, микрофон и звук, а также принимают камеру и микрофон телефона или браузера.
- **Передача файлов.** Прерванная передача продолжается с уже принятых байтов, а не начинается заново. На странице устройства видны маршрут, задержка и число возобновлённых передач; на Linux Nexus подаёт короткие звуковые сигналы при начале отправки, входящем запросе и завершении передачи.
- **Bluetooth.** Windows и Linux стали видны по Bluetooth LE, ключи присутствия автоматически обновляются по Bluetooth, а iPad получает уведомления Android в фоне по BLE.
- **Релизы.** Официальные релизы собираются и подписываются в GitHub Actions из одного коммита: workflow проверяет версии и changelog, подписывает `latest.json`, пишет `sidestore.json` и `SHA256SUMS`, загружает файлы в черновик, скачивает их обратно и сверяет по SHA-256 до публикации.
- **Исправления.** Устранено падение при выборе файла на Windows, камера Windows кодирует поток с реальной частотой кадров, окно Windows не замирает при определении имени компьютера для Nexus Web, плагин Nexus Camera для OBS не переустанавливается без изменений, заголовок окна macOS не остаётся поверх заставки запуска, ярлыки на карточке устройства на macOS открывают вкладку с выбранным устройством, iPhone и iPad заново ищут компьютеры в локальной сети после смены сети, а AppImage для Linux несёт платформенную тему GTK.

### 1.3

- **Обновления через SideStore.** В релиз рядом с `latest.json` кладётся `sidestore.json` — source для SideStore и AltStore. Nexus, установленный на iPhone из этого source, обновляется через SideStore: он замечает новую версию и показывает обновление, когда его проверяет.
- **Одна сборка для всех Mac.** DMG и PKG подходят для Mac с Apple Silicon и Intel. Обновление приложения переустанавливает Nexus Microphone только при изменении драйвера или его подписи.
- **История буфера обмена и ссылок.** В истории буфера видны устройство-источник и время. Записи можно отправлять повторно, удалять по одной или очищать всю историю. Эти же действия доступны для ссылок в «Продолжении».
- **Настройка разделов.** На всех пяти платформах в настройках можно скрывать разделы приложения. На iPhone и Android кнопки на карточке устройства открывают «Файлы» или «Медиа» с этим устройством.
- **Фото и видео на iPhone.** Видео можно отправлять через системное меню «Поделиться». При наличии разрешения полученные фотографии сохраняются также в медиатеку «Фото».
- **Блокировка устройств.** При блокировке ранее сопряжённого устройства Nexus отзывает доверие с обеих сторон. Заблокированное устройство перестаёт видеть то, которое его заблокировало.
- **Обнаружение по Bluetooth.** Исправлено обнаружение между macOS и Linux.
- **Windows.** Требуется Windows 11 x64, сборка 22000 или новее.

### 1.2 — 7 декабря 2026

- **Телефон как тачпад и клавиатура.** На iPhone и Android откройте «Пульт», выберите доверенный Mac, Windows или Linux и нажмите «Сенсорная панель». Поддерживаются движение указателя, три кнопки мыши, прокрутка, щипок и ввод текста.
- **Отзыв сопряжения.** При удалении доверенного устройства Nexus отзывает сопряжение и на второй стороне. Если устройство не в сети, оно получит отзыв при следующем подключении.
- **Удаление Nexus из настроек.** На Mac, Windows и Linux можно удалить приложение и отдельно выбрать, удалять ли ключ устройства и список доверенных устройств.
- **Поиск устройства.** Кнопка поиска сбрасывается, когда найденное устройство останавливает звук. Список устройств Windows обновляется без мерцания.
- **Безопасность.** Усилена защита уведомлений и подтверждения сопряжения на Android, обновлена проверка подписи обновлений macOS и исправлена уязвимость в зависимости Rust.

### 1.1 — 4 декабря 2026

- **Обновление из настроек** на Mac, Windows, Linux и Android: «Проверить обновления» и «Обновить» в Settings › About. Nexus выходит в интернет (на `github.com`) только по этим кнопкам, проверяет подпись списка `latest.json` ключом выпусков и SHA-256 скачанного файла. На iPhone Nexus только сообщает о новой версии и даёт ссылку на релиз. Версия 1.0 этого не умеет, поэтому с 1.0 на 1.1 обновляются вручную.
- **Телефон как второй монитор**: iPhone или Android показывает новый монитор Mac, Windows или Linux. На компьютере — «Добавить монитор», на телефоне — Медиа › Второй монитор. Касания работают как мышь.
- **Mac на Intel**: отдельная сборка `Nexus-1.1-Intel.dmg` и `Nexus-1.1-Intel.pkg`. Каждый `.pkg` теперь ставится только на Mac своего типа.
- **Портативная версия для Windows** (`Nexus-1.1.0-Portable.exe`) больше не закрывается сразу после запуска. В 1.0 она открывалась, только если файл переименовать в `Nexus.App.exe`.
- **Android и Windows** находят друг друга по Bluetooth за несколько секунд, а не примерно за минуту.
- **Меню устройств** на Mac, Windows и Linux показывает только устройства в сети; на вкладке «Файлы» видны и неподтверждённые устройства рядом, которые могут принять файл. На Mac «Настройки» закреплены внизу бокового списка; календарь на Windows умещается на странице.
- **Передача файлов**: отмена на стороне получателя в самом конце передачи больше не обрывает соединение, и следующая отправка проходит.

### 1.0 — 1 декабря 2026

Первая публичная версия. Приложения для macOS, Windows, iPhone, Android и Linux на общем ядре на Rust.

- **Передача файлов и папок** между всеми пятью системами, с проверкой SHA-256 и кнопкой, которая ведёт к полученному файлу.
- **Буфер обмена**: текст и картинки между всеми пятью системами.
- **Удалённый стол**: экран и управление между Mac, Windows и Linux, видео HEVC, в одной сети и по mesh-сети вроде Tailscale.
- **Виртуальный монитор**: экран другого компьютера как второй монитор, 60 или 120 Гц, на Mac, Windows (свой драйвер Nexus Display) и Linux (GNOME на Wayland).
- **Общий курсор и клавиатура** между Mac, Windows и Linux, с переносом файлов курсором.
- **Камера и микрофон телефона** (iPhone и Android) на компьютере: Nexus Camera и Nexus Microphone.
- **Звук компьютера на телефоне и звук телефона на компьютере.**
- **Телефон как пульт**: медиаклавиши, громкость, блокировка и сон компьютера.
- **Фото, контакты и календарь телефона** на компьютере.
- **Уведомления телефона на компьютере**, включая уведомления iPhone по Bluetooth (ANCS) на Windows и Linux.
- **Звонок и SMS через телефон**, ссылки и текст на другом устройстве (handoff).
- **Найти устройство** звуком, по сети и по Bluetooth.
- **Сведения об устройстве**: модель, система, заряд батареи.
- **Присутствие** и блокировка компьютера, когда телефон ушёл; одинаковый режим «Не беспокоить» на Linux и Android.
- **Доверие по ключу**: сопряжение подтверждается биометрией или паролем, а оба устройства показывают один и тот же шестизначный код из обоих ключей; все соединения зашифрованы. В объявлениях по сети и Bluetooth вместо постоянного идентификатора сменяемый. Ключ устройства хранится в системном хранилище на всех пяти системах: связка ключей, DPAPI, Android Keystore, Secret Service.
- **Русский язык** во всех приложениях.
- **Обратная связь** в настройках: письмо на nexus_app_feedback@proton.me; внизу настроек — версия приложения. На Mac настройки — страница в боковом списке.
- Лицензия GPL-3.0-or-later.

## English

This file records what changes from version to version. New entries go on top. Version numbers are `major.minor`, for example 1.0, 1.1, 2.0.

### 2.0

- **Nexus Web.** On the Mac, Windows, and Linux, the app can run a local server and let a browser or the PWA installed from it on any device reach the computer over the local network. The browser is paired with a one-time eight-digit code and gets separate permissions: devices, files, the clipboard, Handoff, the screen with input, a touchpad with a hidden keyboard, volume control, listening to the computer's sound, and the browser's camera and microphone for the computer. The server is off by default, never goes to the internet, and the first connection needs the local certificate installed and its fingerprint checked.
- **Nexus Direct.** Trusted devices connect without a shared network — directly, including setup over Bluetooth; a new device without a shared network is confirmed with a six-digit code. Files, the clipboard, camera and microphone, remote screen, and virtual display use the direct route. The device page shows the current route (LAN or Nexus Direct), latency, the number of resumed transfers, and a Check connection button.
- **Calls, messages, and headset.** A Mac, Windows PC, or Linux PC can act as a Bluetooth headset (HFP) for a paired Android phone or iPhone: answer, decline, and end a call, hold it, and mute the microphone. On Windows and Linux call audio goes through the computer; on the Mac the computer controls the call and audio stays on the phone. On the Mac, Windows, and Linux you can control Android calls, call back from the log, read conversations, and send SMS; history stays on the computer across restarts, and Delivered appears only after a delivery report. An incoming call opens in a separate window even when Nexus is minimized.
- **Do Not Disturb everywhere.** The mode syncs between the Mac, Windows, iPhone, iPad, Android, and Linux over the local network and Bluetooth: a change on one device reaches the others, and the latest change wins. On computers synchronization is enabled in Phone › Notifications; on the iPhone and iPad it uses a Shortcuts action and a personal automation, and on the Mac Shortcuts.
- **iPad.** A workspace of its own with the Devices, Share, Screen, Phone, Media, and Remote sections, an adaptive layout, and multitasking. The iPad views and controls a computer's screen, receives Android notifications over the network and Bluetooth, requests calls and messages, reads photos, contacts, and the calendar, and sends and receives camera, microphone, and sound.
- **Share on iPhone and iPad.** In the system share sheet Nexus accepts videos and links; the recipient can be picked right in the share sheet, and a link can be sent later if no device is available.
- **Android tablets.** A workspace with six sections, a sidebar, and a device pane, with foldable screens and multi-window support. A computer's screen opens with input from the tablet, files, photos, and videos can be dropped in from other apps, and Phone › Data › Photos selects photos and videos in a thumbnail grid.
- **Media between computers.** Camera, microphone, and sound now live in the Media section. The Mac, Windows, and Linux show and send each other camera, microphone, and sound, and also take in a phone's or a browser's camera and microphone.
- **File transfer.** An interrupted transfer resumes from the bytes already received instead of starting over. The device page shows the route, latency, and number of resumed transfers; on Linux Nexus plays short chimes when sending starts, an incoming request arrives, and a transfer succeeds.
- **Bluetooth.** Windows and Linux are now visible over Bluetooth LE, presence keys refresh over Bluetooth automatically, and the iPad receives Android notifications in the background over BLE.
- **Releases.** Official releases are built and signed in GitHub Actions from a single commit: the workflow checks versions and the changelog, signs `latest.json`, writes `sidestore.json` and `SHA256SUMS`, uploads the files to a draft, downloads them back, and verifies SHA-256 before publishing.
- **Fixes.** Fixed a crash when picking a file on Windows, the Windows camera encodes at its actual frame rate, the Windows window no longer stalls while resolving the computer name for Nexus Web, the Nexus Camera plug-in for OBS is not reinstalled when unchanged, the macOS title bar no longer stays over the launch splash, device card shortcuts on the Mac open the tab with the selected device, the iPhone and iPad rediscover computers on the local network after a network change, and the Linux AppImage bundles the GTK platform theme.

### 1.3

- **Updates through SideStore.** Each release now also carries `sidestore.json`, a source for SideStore and AltStore. A Nexus installed on an iPhone from that source updates through SideStore: it notices a new version and shows the update when it checks the source.
- **One build for every Mac.** The DMG and PKG support both Apple silicon and Intel Macs. App updates reinstall Nexus Microphone only when the driver or its signature changes.
- **Clipboard and link history.** Clipboard history shows the source device and time for each item. Resend or delete individual items, or clear the history. The same actions are available for links in Handoff.
- **Customize app sections.** Settings let you hide app sections on all five platforms. On iPhone and Android, shortcuts on a device card open Files or Media with that device selected.
- **Photos and videos on iPhone.** Send videos from the system share sheet. With permission, received photos are also saved to the Photos library.
- **Block devices.** Blocking a previously paired device revokes trust on both sides. The blocked device stops seeing the device that blocked it.
- **Bluetooth discovery.** Fixed discovery between macOS and Linux.
- **Windows.** Nexus requires Windows 11 x64, build 22000 or later.

### 1.2 — December 7, 2026

- **Use your phone as a trackpad and keyboard.** On iPhone or Android, open Remote, select a trusted Mac, Windows PC, or Linux PC, and tap Trackpad. Use it to move the pointer, click any of the three mouse buttons, scroll, pinch, and type.
- **Revoke a pairing.** Removing a trusted device also revokes the pairing on the other device. If it is offline, it receives the revocation when it reconnects.
- **Uninstall from Settings.** On Mac, Windows, and Linux, you can uninstall Nexus and choose whether to remove the device key and the trusted-device list.
- **Find a device.** The Find button resets when the other device stops playing its sound. The Windows device list updates without flickering.
- **Security.** This release hardens Android notifications and pairing approval, updates macOS update signature verification, and fixes a vulnerability in a Rust dependency.

### 1.1 — December 4, 2026

- **Update from Settings** on the Mac, Windows, Linux, and Android: Check for updates and Update in Settings › About. Nexus goes to the internet (to `github.com`) only from these buttons, checks the signature of the `latest.json` list with the release key and the SHA-256 of the downloaded file. On the iPhone Nexus only says that a new version is out and links the release. Version 1.0 cannot do this, so going from 1.0 to 1.1 is by hand.
- **A phone as a second monitor**: an iPhone or an Android phone shows a new monitor of a Mac, Windows, or Linux computer. Add Display on the computer, Media › Second display on the phone. Touches work as a mouse.
- **Intel Macs**: a separate build, `Nexus-1.1-Intel.dmg` and `Nexus-1.1-Intel.pkg`. Each `.pkg` now installs only on its own kind of Mac.
- **The portable Windows app** (`Nexus-1.1.0-Portable.exe`) no longer closes right after it starts. In 1.0 it opened only when renamed to `Nexus.App.exe`.
- **Android and Windows** find each other over Bluetooth in a few seconds instead of about a minute.
- **The device menus** on the Mac, Windows, and Linux list only devices that are online; the Files tab also lists unconfirmed devices nearby that can take a file. On the Mac, Settings is pinned to the bottom of the sidebar; the Windows calendar fits the page.
- **File transfer**: a cancel on the receiving side at the very end of a transfer no longer drops the connection, so the next send goes through.

### 1.0 — December 1, 2026

The first public version. Apps for macOS, Windows, iPhone, Android, and Linux on a shared Rust core.

- **File and folder transfer** between all five systems, with a SHA-256 check and a button that leads to the received file.
- **Clipboard**: text and pictures between all five systems.
- **Remote desktop**: screen and control between Mac, Windows, and Linux, HEVC video, on one network and over a mesh network such as Tailscale.
- **Virtual display**: another computer's screen as a second monitor, 60 or 120 Hz, on Mac, Windows (Nexus's own Nexus Display driver), and Linux (GNOME on Wayland).
- **Shared pointer and keyboard** between Mac, Windows, and Linux, with dragging files across.
- **The phone's camera and microphone** (iPhone and Android) on a computer: Nexus Camera and Nexus Microphone.
- **A computer's sound on a phone and a phone's sound on a computer.**
- **The phone as a remote**: media keys, volume, locking the computer and putting it to sleep.
- **The phone's photos, contacts, and calendar** on a computer.
- **The phone's notifications on a computer**, including iPhone notifications over Bluetooth (ANCS) on Windows and Linux.
- **Calls and SMS through the phone**, links and text on another device (handoff).
- **Find a device** by sound, over the network and over Bluetooth.
- **Device info**: model, system, battery charge.
- **Presence** and locking the computer when the phone goes away; the same Do Not Disturb mode on Linux and Android.
- **Trust by key**: pairing is confirmed with biometrics or a password, and both devices show the same six-digit code made from both keys; every connection is encrypted. Announcements on the network and over Bluetooth carry a rotating identifier in place of a permanent one. The device key lives in the system store on all five systems: the keychain, DPAPI, Android Keystore, the Secret Service.
- **Russian** in every app.
- **Feedback** in Settings: a mail to nexus_app_feedback@proton.me; the app version at the bottom of Settings. On the Mac, Settings is a page in the sidebar.
- Licensed under GPL-3.0-or-later.
