# Изменения / Changelog

[Русский](#русский) · [English](#english)

## Русский

Здесь записано, что меняется от версии к версии. Новые записи — сверху. Номера версий: `основная.дополнительная`, например 1.0, 1.1, 2.0.

### Не выпущено

- **Обновления через SideStore.** В релиз рядом с `latest.json` кладётся `sidestore.json` — source для SideStore и AltStore. Nexus, установленный на iPhone из этого source, обновляется через SideStore: он замечает новую версию и показывает обновление, когда его проверяет.

### 1.3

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

### Unreleased

- **Updates through SideStore.** Each release now also carries `sidestore.json`, a source for SideStore and AltStore. A Nexus installed on an iPhone from that source updates through SideStore: it notices a new version and shows the update when it checks the source.

### 1.3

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
