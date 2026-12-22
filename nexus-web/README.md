# Nexus Web: оболочка браузера · Nexus Web browser shell

[Русский](#русский) · [English](#english)

## Русский

### Что это

PWA-оболочка Nexus Web: браузерная часть локального сервера Nexus на Mac, Windows и Linux. Здесь экран сопряжения и разделы Overview, Devices, Files, Clipboard, Handoff, Notifications, Media, Screen, Remote и Settings, светлая и тёмная темы, русский и английский языки. Media передаёт камеру и микрофон в обе стороны и звук компьютера (WebCodecs/Web Audio), Screen показывает экран H.264 с выбором качества и статистикой, Remote даёт pointer lock, тачпад, кнопки мыши, прокрутку, клавиатуру и отпускание ввода.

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
- `src/lib/` — страницы и общие части: `Pairing`, `Overview`, `Devices`, `Files`, `Clipboard`, `Handoff`, `Notifications`, `Media`, `Screen`, `Remote`, `Settings`, `i18n`, `storage`, `theme`, `vision`; `src/audio-worklet.js` собирает PCM микрофона блоками по 20 мс.
- `public/sw.js` кеширует только оболочку (HTML, JS, CSS, значки), но не ответы API и не данные.

### Безопасность

Браузер подключается по HTTPS с локальным сертификатом Nexus; сторонних шрифтов, CDN, STUN/TURN и push-сервисов нет. Код сопряжения, cookie и содержимое передач не попадают в URL, `localStorage` и журналы. Разрешения на буфер, файлы, экран, ввод, медиа, уведомления и управление выдаёт владелец компьютера в разделе Nexus Web нативного приложения. Подробности: `nexus-core/docs/security.md`.

## English

### What it is

The Nexus Web PWA shell: the browser side of the local Nexus server on macOS, Windows, and Linux. It holds the pairing screen and the Overview, Devices, Files, Clipboard, Handoff, Notifications, Media, Screen, Remote, and Settings sections, the light and dark themes, and English and Russian. Media carries browser and phone camera/microphone and computer sound both ways (WebCodecs/Web Audio), Screen shows an H.264 screen stream with quality selection and statistics, and Remote provides pointer lock, a touchpad, mouse buttons, scrolling, a keyboard, and input release.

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
- `src/lib/` — pages and shared parts: `Pairing`, `Overview`, `Devices`, `Files`, `Clipboard`, `Handoff`, `Notifications`, `Media`, `Screen`, `Remote`, `Settings`, `i18n`, `storage`, `theme`, `vision`; `src/audio-worklet.js` gathers microphone PCM in 20 ms blocks.
- `public/sw.js` caches only the shell (HTML, JS, CSS, icons), never API responses or data.

### Security

The browser connects over HTTPS with Nexus's local certificate; there are no third-party fonts, CDNs, STUN/TURN, or push services. The pairing code, cookies, and transfer contents never appear in URLs, `localStorage`, or logs. The owner grants permissions for the clipboard, files, screen, input, media, notifications, and device control in the native app's Nexus Web section. Details: `nexus-core/docs/security.md`.
