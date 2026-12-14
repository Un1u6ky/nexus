# Конфиденциальность / Privacy

[Русский](#русский) · [English](#english)

## Русский

Действует с 12 ноября 2026 года.

### Коротко

Nexus работает только между вашими устройствами. У него нет учётных записей, сервера и облака, нет аналитики, рекламы и отчётов о сбоях. Разработчик Nexus не получает никаких ваших данных.

### Что Nexus читает

Nexus читает данные только для функции, которой вы пользуетесь, и только с разрешения системы, если оно нужно:

- **файлы и папки**, которые вы отправляете;
- **буфер обмена** — текст и картинки, пока включена синхронизация буфера;
- **экран и ввод компьютера** — пока включён показ экрана, общий курсор или виртуальный монитор;
- **ввод на сенсорной панели телефона** — жесты и набранный текст при управлении доверенным Mac, для которого включены пульт и Универсальный доступ;
- **камеру и микрофон телефона** — только когда вы их запустили, и только пока Nexus открыт на телефоне (на iPhone микрофон может продолжать работать в фоне, система показывает это значком);
- **звук устройства** — когда вы отправляете звук компьютера на телефон или звук телефона на компьютер;
- **уведомления** — на Android с доступом к уведомлениям; уведомления iPhone на Windows и Linux приходят по Bluetooth от самой системы iPhone (ANCS);
- **фото, контакты и календарь телефона** — только если они включены в настройках Nexus на телефоне и компьютер их запросил;
- **сведения об устройстве** — модель, версию системы, заряд батареи;
- **состояние** — используется ли устройство, заблокировано ли оно, включён ли режим «Не беспокоить».

На старых версиях Android поиск устройств по Bluetooth требует разрешения на местоположение. Nexus не определяет и не сохраняет, где вы находитесь.

### Куда это уходит

- **Только на ваши доверенные устройства**, напрямую: по локальной сети, по сети вроде Tailscale или по Bluetooth. Соединения зашифрованы.
- **В локальную сеть и рядом по Bluetooth** Nexus объявляет о себе, чтобы ваши устройства находили друг друга. В объявлении есть имя устройства, платформа, сменяемый идентификатор, список возможностей и сетевые адреса. Постоянного идентификатора и отпечатка ключа в нём нет: идентификатор меняется каждые 15 минут и при смене сети, и узнать в нём ваше устройство могут только ваши доверенные устройства. Это видно любому в той же сети или рядом. Выберите имя устройства, которое вам не жалко показывать.
- **Через Tailscale и похожие сети** трафик может идти через их узлы; он остаётся зашифрованным Nexus, а остальное определяет политика этой сети.
- **В GitHub при проверке или скачивании обновления.** Nexus обращается к GitHub по кнопке «Проверить обновления» или «Обновить». На iPhone доступна проверка версии и ссылка на релиз. GitHub видит IP-адрес и время запроса. Запрос не содержит идентификатор устройства или версию Nexus. Автоматической проверки обновлений нет. Если Nexus поставлен на iPhone из source в SideStore, это уже SideStore сам обращается к GitHub за `sidestore.json` и файлом новой версии, когда проверяет source; Nexus в этом не участвует.

### Что хранится на устройстве

В папке данных Nexus на каждом устройстве:

- ключ и идентификатор устройства (на Mac и iPhone ключ — в связке ключей, на Windows он закрыт средствами системы, на Android — ключом из Android Keystore, на Linux — в Secret Service);
- список доверенных и заблокированных устройств;
- настройки;
- история: ссылки, а также уведомления, просьбы позвонить и написать сообщение, присланные с компьютера;
- последние сведения о других устройствах (модель, заряд);
- на компьютере — копия контактов телефона, чтобы показать их без телефона рядом;
- на Android — журнал соединений (последние 400 строк).

Полученные файлы сохраняются в выбранную вами папку. Файлы, перетащенные общим курсором, временно лежат в папке данных и удаляются при следующем запуске, если им больше часа.

### Как удалить данные

- Удалите устройство из списка доверенных — оно перестанет получать что-либо.
- На Mac, Windows и Linux выберите «Удалить Nexus» в настройках. По умолчанию Nexus удаляет данные, ключ устройства и список доверия. При удалении только приложения или его папки данных ключ в системном хранилище может остаться. Полученные файлы остаются, где вы их сохранили.

Разработчику удалять нечего: у него ваших данных нет.

### Дети

Nexus не собирает данные ни о ком, в том числе о детях.

### Изменения

Если что-то в этом тексте изменится, новая версия появится в этом файле, а изменения — в [CHANGELOG.md](CHANGELOG.md).

### Вопросы

Создайте issue в репозитории Nexus на GitHub. О проблемах безопасности сообщайте по правилам из [SECURITY.md](SECURITY.md).

## English

Effective 12 November 2026.

### In short

Nexus works only between your own devices. It has no accounts, no server, and no cloud; no analytics, no ads, and no crash reports. The developer of Nexus receives none of your data.

### What Nexus reads

Nexus reads data only for the feature you use, and only with the system's permission when one is needed:

- **files and folders** you send;
- **the clipboard** — text and pictures, while clipboard sync is on;
- **a computer's screen and input** — while screen sharing, the shared pointer, or the virtual display is on;
- **phone trackpad input** — gestures and typed text while controlling a trusted Mac with remote control and Accessibility enabled;
- **a phone's camera and microphone** — only when you started them, and only while Nexus is open on the phone (on the iPhone the microphone can keep running in the background; the system shows an indicator);
- **a device's sound** — when you send a computer's sound to a phone or a phone's sound to a computer;
- **notifications** — on Android with notification access; iPhone notifications on Windows and Linux come over Bluetooth from the iPhone's own system (ANCS);
- **a phone's photos, contacts, and calendar** — only if they are turned on in Nexus's settings on the phone and a computer asked for them;
- **device info** — model, system version, battery charge;
- **state** — whether the device is in use, whether it is locked, whether Do Not Disturb is on.

On older Android versions, finding devices over Bluetooth requires the location permission. Nexus does not determine or store where you are.

### Where it goes

- **Only to your trusted devices**, directly: over the local network, over a network such as Tailscale, or over Bluetooth. The connections are encrypted.
- **To the local network and nearby over Bluetooth**, Nexus announces itself so your devices can find each other. The announcement holds the device name, the platform, a rotating identifier, the capability list, and network addresses. It holds no permanent identifier and no key fingerprint: the identifier changes every 15 minutes and on another network, and only your trusted devices can recognize your device in it. Anyone on the same network or nearby can see it. Pick a device name you do not mind showing.
- **Over Tailscale and similar networks** traffic may pass through their nodes; it stays encrypted by Nexus, and the rest is governed by that network's policy.
- **To GitHub when you check for or download an update.** Nexus contacts GitHub when you press Check for updates or Update. On iPhone, Nexus checks for a new version and links to the release. GitHub sees your IP address and the time of the request. The request contains no device identifier or Nexus version. Nexus does not check for updates automatically. If Nexus was installed on an iPhone from a SideStore source, SideStore itself contacts GitHub for `sidestore.json` and the new version's file when it checks the source; Nexus takes no part in that.

### What is stored on the device

In the Nexus data folder on each device:

- the device key and identifier (on the Mac and iPhone the key is in the keychain; on Windows it is sealed by the system, on Android by a key from Android Keystore, on Linux it is in the Secret Service);
- the list of trusted and blocked devices;
- settings;
- history: links, and notifications, call requests, and message requests sent from a computer;
- the latest info about other devices (model, battery);
- on a computer, a copy of the phone's contacts, to show them without the phone nearby;
- on Android, a connection log (the last 400 lines).

Received files are saved in the folder you chose. Files dragged with the shared pointer stay in the data folder for a while and are removed at the next launch once they are older than an hour.

### How to delete data

- Remove a device from the trusted list — it stops receiving anything.
- On Mac, Windows, and Linux, choose Uninstall Nexus in Settings. By default Nexus removes its data, device key, and trust list. Removing only the app or its data folder can leave the key in the system key store. Received files stay where you saved them.

The developer has nothing to delete: they have none of your data.

### Children

Nexus collects data about no one, children included.

### Changes

If anything in this text changes, the new version appears in this file, and the changes in [CHANGELOG.md](CHANGELOG.md).

### Questions

Open an issue in the Nexus repository on GitHub. Report security problems as described in [SECURITY.md](SECURITY.md).
