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
- Новое сопряжение подтверждает человек на принимающем устройстве: Face ID, Touch ID или пароль на Mac и iPhone, Windows Hello на Windows, отпечаток, лицо или код экрана на Android, пароль пользователя через polkit на Linux. Окно подтверждения показывает имя, платформу и отпечаток ключа просящего устройства.
- Все соединения NXS1 (файлы, буфер, сообщения фич, камера, микрофон, звук) идут по взаимному TLS 1.3. Сертификат самоподписанный и закреплён: его отпечаток должен совпасть с подписанным `HELLO`. Системные центры сертификации не участвуют.
- Экран (NXRD) и общий курсор идут по UDP, но закрыты AES-256-GCM ключом из ECDH двух доверенных устройств. Пакет от ключа не из списка доверенных отбрасывается.
- Команда «найти устройство» подписана ключом отправителя, живёт около 30 секунд и не повторяется. Звук включает только доверенное устройство.

### Что может доверенное устройство

Доверие в Nexus широкое: подтверждая устройство, человек пускает его почти во всё, что включено. Доверенное устройство может:

- присылать файлы без вопроса: файлы от доверенного устройства принимаются сразу, файлы от чужого — только после ответа человека;
- получать и менять буфер обмена, пока синхронизация буфера включена;
- смотреть экран и управлять мышью и клавиатурой, пока на компьютере включён показ экрана; отдельного вопроса при подключении нет;
- перетаскивать файлы общим курсором и вести курсор и клавиатуру, пока общий курсор включён;
- блокировать компьютер, усыплять его, менять громкость и управлять медиа, если включено «Разрешить доверенным телефонам управлять»;
- смотреть фото, контакты и календарь телефона, если на телефоне включены соответствующие переключатели;
- присылать уведомления, ссылки (они открываются в браузере, если включено «Открывать ссылки с доверенных устройств»), просьбы позвонить и написать сообщение — их всё равно подтверждает касание на телефоне;
- включать звук поиска;
- получать сведения об устройстве: модель, систему, заряд батареи.

Поэтому доверять стоит только своим устройствам, а лишние удалять.

### Посторонний в той же сети

Кто угодно в той же Wi-Fi или в той же сети Tailscale:

- **видит объявления Nexus**: mDNS `_nexus._tcp`, `_nexusrd._udp`, `_nexusptr._udp` и UDP-пробы присутствия. В них имя устройства (в нём часто есть имя владельца), платформа, постоянный идентификатор, отпечаток ключа, список возможностей и адреса устройства, включая адреса Tailscale. По постоянному идентификатору устройство можно узнать в другой сети;
- **может спросить порт 47623**, показывает ли компьютер экран (вид `14`, Probe). Ответ (`15`, Present) уходит только тому, чей ключ в списке доверенных; чужому — тишина. Отправителя с подменённым адресом ответ не раскрывает больше, чем объявление `_nexusrd._udp` в той же сети;
- **не видит содержимое**: файлы, буфер, сообщения фич, экран, курсор, камера и звук зашифрованы. Видны только размеры и время пакетов и открытый 28-байтный заголовок NXRD;
- **может попросить сопряжение**: на устройстве появится окно подтверждения. Если человек по ошибке нажмёт «Разрешить», чужое устройство станет доверенным со всеми правами выше. Частые просьбы могут раздражать;
- **может слать любые байты**: пакеты обнаружения, `HELLO` и пакеты NXRD разбираются ещё до проверки доверия. Ошибка в этом разборе — самое вероятное место для уязвимости, поэтому этот код надо особенно тщательно проверять и фаззить;
- **может мешать**: забить сеть, рвать соединения. От отказа в обслуживании в локальной сети Nexus не защищает.

### Посторонний рядом по Bluetooth

- Телефон и компьютер объявляют сервис Nexus по Bluetooth LE. В объявлении и в читаемой характеристике лежат постоянный идентификатор, порт, IPv4-адреса и имя устройства. Любой рядом может это прочитать и узнать устройство при следующей встрече.
- Команда поиска по Bluetooth проверяется так же, как по сети: подпись, срок, доверенный ключ.
- Уведомления iPhone на Windows и Linux идут по ANCS через обычное системное сопряжение Bluetooth. Их защищает шифрование Bluetooth, а не Nexus.

### Кража или потеря устройства

- **Кто разблокировал украденное доверенное устройство, получает все права этого устройства** (см. «Что может доверенное устройство»). Поэтому после потери удалите или заблокируйте его на всех остальных устройствах: «Удалить» забывает устройство, «Заблокировать» ещё и не пускает его снова. Это нужно сделать на каждом устройстве отдельно.
- **Где лежит ключ устройства:**
  - Mac и iPhone — в связке ключей;
  - Windows — в `identity.json`, закрытый DPAPI учётной записи пользователя;
  - Linux — в Secret Service (связка ключей GNOME, KWallet), закрытой паролем входа; в `identity.json` только отметка `privateKeyStore: "secret-service"`. Если Secret Service не запущен (например, без графического сеанса), ключ остаётся в `identity.json` с правами `0600`;
  - Android — в `identity.json`, зашифрованный AES-256-GCM ключом из Android Keystore (StrongBox, если он есть в телефоне, иначе TEE). Ключ Keystore не покидает защищённое железо, поэтому одного файла мало, чтобы получить ключ устройства.

  Ключ Android Keystore не переносится в резервную копию и на новый телефон, поэтому `identity.json` в копию больше не входит. После восстановления или переноса телефон получает новый ключ, и его нужно заново подтвердить на остальных устройствах. Файл, который нельзя открыть, Nexus откладывает как `identity-unreadable-<время>.json` и создаёт новый ключ. Перед записью ядро один раз открывает только что зашифрованный ключ: если хранилище не вернуло тот же ключ, он остаётся в файле с правами 0600, а не запирается насовсем. Включайте шифрование диска (FileVault, BitLocker, LUKS) и блокировку экрана.
- Список доверенных устройств, история и кэши (например, контакты телефона на компьютере) лежат в папке данных Nexus без отдельного шифрования.

### Чего Nexus не защищает

- **От вредоносной программы под той же учётной записью**, на любом из доверенных устройств. Она может читать папку данных и управлять Nexus.
- **От человека с доступом к разблокированному доверенному устройству.**
- **От взломанной или изменённой системы**, включая подменённый Nexus.
- **От анализа трафика**: по размеру и времени пакетов видно, что идёт передача, экран или звук.
- **От отказа в обслуживании** в локальной сети.
- **Драйвер виртуального монитора на Windows.** `NexusDisplaySetup.exe` добавляет самоподписанный сертификат сборочного компьютера в доверенные `Root` и `TrustedPublisher`. Тот, кто получит закрытый ключ этого сертификата, сможет подписывать программы, которым этот компьютер будет доверять. Ставьте драйвер, только собранный вами или тем, кому вы доверяете.

### Известные ограничения

- **Отпечаток на сопряжении не с чем сравнить.** Окно подтверждения показывает отпечаток просящего устройства, но само просящее устройство свой отпечаток в окне не показывает (только `nexus` в командной строке). На деле первое сопряжение держится на том, что человек узнаёт устройство по имени и платформе. Злоумышленник в той же сети может назваться так же, как ваше устройство. Нужно: показывать на обоих экранах один и тот же короткий код из обоих ключей.
- **Постоянный идентификатор в объявлениях** позволяет узнавать устройство в разных сетях и рядом по Bluetooth.
- **Пакеты, разобранные до проверки доверия**, не проверяются фаззингом.
- **На Linux Secret Service — программное хранилище**, а не TPM: ключ закрыт паролем входа, но программа под той же учётной записью в открытом сеансе может его прочитать. Без Secret Service ключ лежит в файле.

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
- A new pairing is confirmed by the person on the receiving device: Face ID, Touch ID, or the password on the Mac and iPhone, Windows Hello on Windows, a fingerprint, face, or screen passcode on Android, the user's password through polkit on Linux. The confirmation window shows the name, the platform, and the key fingerprint of the requesting device.
- Every NXS1 connection (files, clipboard, feature messages, camera, microphone, sound) runs over mutual TLS 1.3. The certificate is self-signed and pinned: its fingerprint must match the signed `HELLO`. System certificate authorities play no part.
- The screen (NXRD) and the shared pointer run over UDP but are sealed with AES-256-GCM using a key from the ECDH of the two trusted devices. A packet from a key that is not in the trusted list is dropped.
- The find-device command is signed with the sender's key, lives for about 30 seconds, and is not repeated. Only a trusted device starts the sound.

### What a trusted device can do

Trust in Nexus is broad: by confirming a device, a person lets it into almost everything that is turned on. A trusted device can:

- send files without asking: files from a trusted device are accepted at once, files from a stranger only after the person answers;
- receive and change the clipboard while clipboard sync is on;
- view the screen and control the mouse and keyboard while screen sharing is on on the computer; there is no separate prompt when it connects;
- drag files with the shared pointer and drive the pointer and keyboard while the shared pointer is on;
- lock the computer, put it to sleep, change the volume, and control media if "Let trusted phones control" is on;
- view the phone's photos, contacts, and calendar if the matching switches are on on the phone;
- send notifications, links (they open in the browser if "Open links from trusted devices" is on), and requests to call or write a message — those still need a tap on the phone;
- start the find sound;
- get device info: model, system, battery charge.

So trust only your own devices, and remove the ones you no longer need.

### A stranger on the same network

Anyone on the same Wi-Fi or the same Tailscale network:

- **sees Nexus's announcements**: mDNS `_nexus._tcp`, `_nexusrd._udp`, `_nexusptr._udp`, and the UDP presence probes. They hold the device name (it often contains the owner's name), the platform, a permanent identifier, the key fingerprint, the capability list, and the device's addresses, including Tailscale addresses. The permanent identifier lets the device be recognized on another network;
- **can ask port 47623** whether the computer shares its screen (kind `14`, Probe). The answer (`15`, Present) goes only to a sender whose key is in the trusted list; anyone else gets silence. Even to a spoofed address the answer gives away no more than the `_nexusrd._udp` announcement on the same network;
- **does not see the content**: files, the clipboard, feature messages, the screen, the pointer, the camera, and sound are encrypted. Only the sizes and timing of packets and the 28-byte NXRD header in the clear are visible;
- **can ask to pair**: a confirmation window appears on the device. If the person presses Allow by mistake, the stranger's device becomes trusted with all the rights above. Frequent requests can be a nuisance;
- **can send any bytes**: discovery packets, `HELLO`, and NXRD packets are parsed before trust is checked. A bug in that parsing is the most likely place for a vulnerability, so this code needs especially careful review and fuzzing;
- **can get in the way**: flood the network, break connections. Nexus does not protect against denial of service on the local network.

### A stranger nearby over Bluetooth

- The phone and the computer announce a Nexus service over Bluetooth LE. The announcement and a readable characteristic hold the permanent identifier, the port, the IPv4 addresses, and the device name. Anyone nearby can read them and recognize the device next time.
- The find command over Bluetooth is checked the same way as over the network: signature, expiry, trusted key.
- iPhone notifications on Windows and Linux come over ANCS through ordinary system Bluetooth pairing. Bluetooth encryption protects them, not Nexus.

### A stolen or lost device

- **Whoever unlocks a stolen trusted device gets all of that device's rights** (see What a trusted device can do). So after a loss, remove or block it on every other device: Remove forgets the device, Block also keeps it from coming back. This has to be done on each device separately.
- **Where the device key lives:**
  - Mac and iPhone — in the keychain;
  - Windows — in `identity.json`, sealed with the user account's DPAPI;
  - Linux — in the Secret Service (the GNOME keyring, KWallet), locked with the sign-in password; `identity.json` holds only the marker `privateKeyStore: "secret-service"`. If no Secret Service runs (for example, without a graphical session), the key stays in `identity.json` with `0600` permissions;
  - Android — in `identity.json`, encrypted with AES-256-GCM by a key from Android Keystore (StrongBox if the phone has it, otherwise the TEE). The Keystore key never leaves the secure hardware, so the file alone does not give the device key.

  The Android Keystore key does not go into a backup or to a new phone, so `identity.json` is no longer part of the backup. After a restore or a move, the phone gets a new key and has to be confirmed again on the other devices. A file that cannot be opened is set aside as `identity-unreadable-<time>.json`, and Nexus makes a new key. Before it writes the file, the core opens the freshly sealed key once: if the store does not give the same key back, the key stays in the 0600 file instead of being locked away for good. Turn on disk encryption (FileVault, BitLocker, LUKS) and a screen lock.
- The list of trusted devices, history, and caches (for example, the phone's contacts on a computer) live in the Nexus data folder without separate encryption.

### What Nexus does not protect against

- **Malware under the same user account** on any of the trusted devices. It can read the data folder and drive Nexus.
- **A person with access to an unlocked trusted device.**
- **A compromised or modified system**, including a replaced Nexus.
- **Traffic analysis**: the size and timing of packets show that a transfer, a screen, or sound is running.
- **Denial of service** on the local network.
- **The Windows virtual display driver.** `NexusDisplaySetup.exe` adds a self-signed certificate of the build computer to the trusted `Root` and `TrustedPublisher` stores. Whoever gets that certificate's private key can sign programs that this computer will trust. Install only a driver built by you or by someone you trust.

### Known limitations

- **The pairing fingerprint has nothing to compare against.** The confirmation window shows the requesting device's fingerprint, but the requesting device does not show its own fingerprint in its window (only the `nexus` command line does). In practice the first pairing rests on the person recognizing the device by name and platform. An attacker on the same network can take the same name as your device. Needed: show the same short code, derived from both keys, on both screens.
- **The permanent identifier in announcements** lets the device be recognized on different networks and nearby over Bluetooth.
- **Packets parsed before the trust check** are not fuzzed.
- **On Linux the Secret Service is a software store**, not a TPM: the key is locked with the sign-in password, but a program under the same account in an open session can read it. Without a Secret Service the key lives in the file.
