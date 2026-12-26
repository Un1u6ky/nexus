# Nexus Web: оболочка браузера · Nexus Web browser shell

[Русский](#русский) · [English](#english)

## Русский

### Что это

Nexus Web подключается к локальному серверу Nexus на Mac, Windows или Linux. Откройте его в браузере или установите как PWA, в том числе на iPhone, iPad и Android. На узком экране разделы доступны на нижней панели, на широком — в боковой панели. Порядок разделов: «Устройства», «Обмен», «Медиа», «Показ экрана», «Пульт» и последние «Настройки». Есть светлая и тёмная темы, русский и английский языки.

- **Устройства.** Карточка компьютера с именем, системой, возможностями и состоянием защищённого соединения, список сопряжённых браузеров и разрешения этого браузера. В нативном Nexus браузер отображается как устройство `web`. Он принимает файлы, буфер обмена и ссылки.
- **Обмен.** Внутри вкладки «Файлы», «Буфер» и «Продолжение». В «Файлах» или «Настройках» выберите папку, если браузер поддерживает File System Access API. На iPhone и iPad нажмите «Сохранить в Файлы», затем в системном меню выберите «Сохранить в Файлы» и папку. На Android кнопка «Поделиться» открывает доступные приложения и хранилища. Если после подготовки файла появилась кнопка «Поделиться», нажмите её ещё раз. Для больших файлов используйте «Скачать»: место сохранения выбирает браузер. «Буфер» отправляет текст сразу на все видимые устройства онлайн и показывает полученное, а «Продолжение» открывает ссылки на другом устройстве и хранит историю отправленного. В «Файлах» и «Продолжении» для отправки предлагаются только устройства онлайн.
- **Пульт.** Одна страница объединяет тачпад и управление компьютером, без отдельных вкладок. Тачпад поддерживает захват указателя, прокрутку, масштабирование, системные жесты, кнопки мыши и скрытую клавиатуру; ниже — блокировка, сон, выключение, громкость и медиаклавиши. Вверху выбирается онлайн-компьютер (Windows, Mac или Linux), к которому относится управление. «Медиа» и управление показывают громкость и состояние звука компьютера: при прослушивании его динамики по умолчанию отключаются, это можно изменить переключателем. Громкость воспроизведения в браузере регулируется отдельно.
- **Медиа.** Разрешите доступ в браузере, чтобы передавать камеру и микрофон на компьютер по отдельности или вместе. В блоке «Это устройство» выбирается онлайн-компьютер (Windows, Mac или Linux), на который они отправляются. Устанавливать Nexus на телефон не нужно. Safari на iPhone и iPad и Chrome на Android не передают звук других приложений. Звук компьютера можно слушать в браузере, регулируя его громкость отдельно от громкости компьютера.
- **Показ экрана.** H.264 с выбором качества, статистикой и выбором онлайн-компьютера (Windows, Mac или Linux), чей экран показывать, а также виртуальный монитор. В полноэкранном режиме изображение помещается между вырезами и скруглёнными краями экрана. Для просмотра достаточно разрешения на экран. Управление экраном требует отдельного разрешения на ввод.

Оболочка не хранит ключи. Сеанс живёт в cookie `nexus_web_session`, сохранённое доверие браузера лежит в его локальном хранилище, а сервер, разрешения и список сопряжённых браузеров принадлежат настольному приложению Nexus на компьютере.

### Стек

Svelte 5, TypeScript и Vite. Без runtime-зависимостей: собранные файлы встраиваются в крейт `nexus-web` через `include_dir`.

### Сборка и проверки

```bash
npm ci
npm run dev     # только интерфейс без API ядра; для проверки функций собирайте dist и запускайте Nexus
npm run build   # пишет dist/
npm run check   # svelte-check
npm test        # node --test tests/*.test.js
```

Папка `dist/` уже собрана и лежит в репозитории: Rust-крейт `nexus-core/crates/nexus-web` встраивает её при сборке. После правок здесь выполните `npm run build` и снова соберите ядро: `cargo build -p nexus-ffi --release`.

### Как устроено

- `src/App.svelte` — фазы (загрузка, сопряжение, работа, офлайн), навигация по разделам из ответа сервера и события WSS.
- `src/lib/api.ts` — запросы и типы API `nexus.web.v1`; описанные маршруты перечислены в `nexus-core/docs/architecture.md`.
- `src/lib/` — страницы и общие части: `Pairing`, `Devices`, `Share`, `Files`, `Clipboard`, `Handoff`, `Media`, `Screen`, `RemoteArea`, `Remote`, `Control`, `Settings`, `Icon`, `i18n`, `storage`, `theme`, `vision`, `downloads`; `src/audio-worklet.js` собирает PCM микрофона блоками по 20 мс.
- `public/sw.js` кеширует только оболочку (HTML, JS, CSS, значки), но не ответы API и не данные.

### Безопасность

Браузер подключается по HTTPS с локальным сертификатом Nexus; сторонних шрифтов, CDN, STUN/TURN и push-сервисов нет. Код сопряжения, cookie и содержимое передач не попадают в URL, `localStorage` и журналы. Разрешения на буфер, файлы, экран, ввод, медиа и управление выдаёт владелец компьютера в разделе Nexus Web нативного приложения. Подробности: `nexus-core/docs/security.md`.

## English

### What it is

Nexus Web connects to the local Nexus server on macOS, Windows, or Linux. Open it in a browser or install it as a PWA, including on iPhone, iPad, and Android. Narrow screens show the sections on the bottom bar, wide screens in the sidebar. The order is Devices, Share, Media, Screen, Remote, and Settings last. Light and dark themes and English and Russian are available.

- **Devices.** The computer card with its name, system, capabilities, and secure connection state, the paired browsers, and this browser's permissions. Native Nexus lists a paired browser as a `web` device. It can receive files, clipboard content, and links.
- **Share.** Holds the Files, Clipboard, and Handoff tabs. Choose a folder in Files or Settings if the browser supports the File System Access API. On iPhone and iPad tap Save to Files, then select Save to Files and a folder in the share sheet. On Android, Share opens available apps and storage providers. If Share appears after the file is prepared, tap it again. For large files use Download and let the browser handle the destination. Clipboard sends text to every visible online device and shows what arrives, while Handoff opens links on another device and keeps the history of what was sent. Files and Handoff offer only online devices.
- **Remote.** One page combines the touchpad and computer controls without separate tabs. The touchpad supports pointer lock, scrolling, pinch, system gestures, mouse buttons, and a hidden keyboard; below it are lock, sleep, shutdown, volume, and media keys. An online computer (Windows, Mac, or Linux) is chosen at the top for the controls. Media and the controls show the volume and mute state reported by the computer: listening mutes its speakers by default, and the switch changes this. Playback volume in the browser has a separate slider.
- **Media.** Grant access in the browser to share camera and microphone with a computer, separately or together. The This device card chooses which online computer (Windows, Mac, or Linux) receives them. No Nexus installation is needed on the phone. Safari on iPhone and iPad and Chrome on Android cannot share audio from other apps. The computer's sound can be played in the browser with its own playback volume.
- **Screen.** View an H.264 stream with quality settings and statistics or use a view-only virtual monitor, choosing which online computer (Windows, Mac, or Linux) shares its screen. In full screen the picture fits clear of display cutouts and rounded corners. Viewing needs screen permission alone. Controlling the screen requires separate input permission.

The shell keeps no keys. The session lives in the `nexus_web_session` cookie, the browser's saved trust sits in its local storage, and the server, the permissions, and the list of paired browsers belong to the Nexus desktop app on the computer.

### Stack

Svelte 5, TypeScript, and Vite. No runtime dependencies: the built files are embedded into the `nexus-web` crate through `include_dir`.

### Build and checks

```bash
npm ci
npm run dev     # UI only without the core API; build dist and run Nexus to test the real features
npm run build   # writes dist/
npm run check   # svelte-check
npm test        # node --test tests/*.test.js
```

`dist/` is already built and committed: the Rust crate `nexus-core/crates/nexus-web` embeds it at build time. After changing anything here, run `npm run build` and build the core again: `cargo build -p nexus-ffi --release`.

### How it is made

- `src/App.svelte` — the phases (loading, pairing, ready, offline), navigation over the sections the server sends, and the WSS events.
- `src/lib/api.ts` — the requests and types of the `nexus.web.v1` API; the routes are listed in `nexus-core/docs/architecture.md`.
- `src/lib/` — pages and shared parts: `Pairing`, `Devices`, `Share`, `Files`, `Clipboard`, `Handoff`, `Media`, `Screen`, `RemoteArea`, `Remote`, `Control`, `Settings`, `Icon`, `i18n`, `storage`, `theme`, `vision`, `downloads`; `src/audio-worklet.js` gathers microphone PCM in 20 ms blocks.
- `public/sw.js` caches only the shell (HTML, JS, CSS, icons), never API responses or data.

### Security

The browser connects over HTTPS with Nexus's local certificate; there are no third-party fonts, CDNs, STUN/TURN, or push services. The pairing code, cookies, and transfer contents never appear in URLs, `localStorage`, or logs. The owner grants permissions for the clipboard, files, screen, input, media, and device control in the native app's Nexus Web section. Details: `nexus-core/docs/security.md`.
