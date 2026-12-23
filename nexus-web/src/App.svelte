<script lang="ts">
  import { onMount } from 'svelte';
  import { ApiError, currentSession, disconnect, openSession, publicInfo, type ClipboardImageEvent, type ClipboardTextEvent, type CommandEvent, type DeviceState, type DeviceStateEvent, type HandoffEvent, type MediaEvent, type NotificationEvent, type NotificationPost, type PublicInfo, type Section, type SessionState, type ShownNotification, type SharedFileEvent, type TransferEvent } from './lib/api';
  import { systemLanguage, translate, type Language, type MessageKey } from './lib/i18n';
  import { bootstrapUrlsKey, credentialKey, handoffHistoryKey, languageKey, notificationsKey, read, remove, serverUrlsKey, themeKey, transfersKey, write } from './lib/storage';
  import type { Theme } from './lib/theme';
  import Pairing from './lib/Pairing.svelte';
  import Overview from './lib/Overview.svelte';
  import Devices from './lib/Devices.svelte';
  import Files from './lib/Files.svelte';
  import Clipboard from './lib/Clipboard.svelte';
  import Notifications from './lib/Notifications.svelte';
  import Media from './lib/Media.svelte';
  import Screen from './lib/Screen.svelte';
  import Remote from './lib/Remote.svelte';
  import Handoff from './lib/Handoff.svelte';
  import Control from './lib/Control.svelte';
  import Icon from './lib/Icon.svelte';
  import Settings from './lib/Settings.svelte';

  type Phase = 'loading' | 'pairing' | 'ready' | 'offline';
  interface InstallPrompt extends Event {
    prompt: () => Promise<void>;
    userChoice: Promise<{ outcome: 'accepted' | 'dismissed' }>;
  }

  let phase: Phase = 'loading';
  let info: PublicInfo | null = null;
  let state: SessionState | null = null;
  let section: Section = 'overview';
  let clipboardEvents: ClipboardTextEvent[] = [];
  let clipboardImages: ClipboardImageEvent[] = [];
  let fileEvents: SharedFileEvent[] = [];
  let handoffEvents: HandoffEvent[] = [];
  let transferEvents: TransferEvent[] = loadTransfers();
  let lastMedia: MediaEvent | null = null;
  let deviceState: DeviceState | null = null;
  let shownNotifications: ShownNotification[] = [];
  let notificationsEnabled = read(notificationsKey) === 'on';
  let notificationPermission: NotificationPermission = typeof Notification === 'undefined' ? 'denied' : Notification.permission;
  let languagePreference: 'system' | Language = read(languageKey) === 'en' || read(languageKey) === 'ru' ? read(languageKey) as Language : 'system';
  let language: Language;
  let theme: Theme = read(themeKey) === 'light' || read(themeKey) === 'dark' ? read(themeKey) as Theme : 'system';
  let socketConnected = false;
  let socket: WebSocket | null = null;
  let reconnectTimer: ReturnType<typeof setTimeout> | null = null;
  let offlineTimer: ReturnType<typeof setTimeout> | null = null;
  let reconnectAttempts = 0;
  let connectionGeneration = 0;
  let manualDisconnect = false;
  let installPrompt: InstallPrompt | null = null;
  let installing = false;
  let pwaReady = false;
  let standalone = false;
  let storagePersistent = true;
  let serverUrls: string[] = loadServerUrls();
  let bootstrapUrls: string[] = loadBootstrapUrls();

  $: language = languagePreference === 'system' ? systemLanguage() : languagePreference;
  $: sections = state?.sections ?? [];
  $: otherServerUrls = serverUrls.filter((url) => {
    try {
      return new URL(url).origin !== location.origin;
    } catch (_error) {
      return false;
    }
  }).slice(0, 6);
  $: certificateSetupUrl = bootstrapUrls.find((url) => {
    try {
      return new URL(url).hostname === location.hostname;
    } catch (_error) {
      return false;
    }
  }) ?? bootstrapUrls[0] ?? `http://${location.hostname}:47625/`;
  // A permission taken away removes its section; the page falls back to Overview.
  $: if (state && !sections.includes(section)) section = 'overview';
  // Data received under a permission is not kept once the owner takes the permission away.
  $: if (state && !state.permissions.clipboard) {
    clipboardEvents = [];
    clipboardImages = [];
  }
  $: if (state && !state.permissions.notifications) shownNotifications = [];
  $: if (state && !state.permissions.media) lastMedia = null;
  $: if (state && !state.permissions.files) {
    transferEvents = [];
    fileEvents = [];
    remove(transfersKey);
  }
  $: if (state && !state.permissions.handoff) {
    handoffEvents = [];
    remove(handoffHistoryKey);
  }
  $: if (state && !state.permissions.deviceControl) deviceState = null;
  $: t = (key: MessageKey, values: Record<string, string> = {}) => translate(language, key, values);
  $: if (typeof document !== 'undefined') {
    document.documentElement.lang = language;
    document.documentElement.dataset.theme = theme;
    document.title = `${t(section)} — Nexus`;
  }

  onMount(() => {
    standalone = window.matchMedia('(display-mode: standalone)').matches || (navigator as Navigator & { standalone?: boolean }).standalone === true;
    try {
      localStorage.setItem('nexus-web-storage-check', '1');
      localStorage.removeItem('nexus-web-storage-check');
    } catch (_error) {
      storagePersistent = false;
    }
    const install = (event: Event) => {
      event.preventDefault();
      installPrompt = event as InstallPrompt;
    };
    const online = () => {
      if (phase === 'ready') void refreshSession();
      else if (phase === 'offline') void boot(true);
    };
    const wakeOffline = () => { if (phase === 'offline' && document.visibilityState !== 'hidden') void boot(true); };
    window.addEventListener('beforeinstallprompt', install);
    window.addEventListener('online', online);
    window.addEventListener('focus', wakeOffline);
    window.addEventListener('pageshow', wakeOffline);
    document.addEventListener('visibilitychange', wakeOffline);
    if ('serviceWorker' in navigator && window.isSecureContext) {
      const hadController = !!navigator.serviceWorker.controller;
      navigator.serviceWorker.addEventListener('controllerchange', () => {
        // A new shell replaced the old one: reload once instead of keeping stale screens in memory.
        if (hadController) location.reload();
      });
      navigator.serviceWorker.register('/sw.js')
        .then((registration) => {
          void registration.update().catch(() => undefined);
          return navigator.serviceWorker.ready;
        })
        .then(() => { pwaReady = true; })
        .catch(() => { pwaReady = false; });
    }
    void boot();
    return () => {
      manualDisconnect = true;
      connectionGeneration += 1;
      socket?.close();
      if (reconnectTimer) clearTimeout(reconnectTimer);
      if (offlineTimer) clearTimeout(offlineTimer);
      window.removeEventListener('beforeinstallprompt', install);
      window.removeEventListener('online', online);
      window.removeEventListener('focus', wakeOffline);
      window.removeEventListener('pageshow', wakeOffline);
      document.removeEventListener('visibilitychange', wakeOffline);
    };
  });

  async function boot(silent = false) {
    if (!silent) {
      if (offlineTimer) {
        clearTimeout(offlineTimer);
        offlineTimer = null;
      }
      phase = 'loading';
    }
    try {
      info = await publicInfo();
      if (info.urls && info.urls.length > 0) {
        serverUrls = info.urls;
        write(serverUrlsKey, JSON.stringify(serverUrls));
      }
      if (info.bootstrapUrls && info.bootstrapUrls.length > 0) {
        bootstrapUrls = info.bootstrapUrls;
        write(bootstrapUrlsKey, JSON.stringify(bootstrapUrls));
      }
      try {
        startReady(await currentSession());
        return;
      } catch (error) {
        if (!(error instanceof ApiError) || error.status !== 401) throw error;
      }
      const credential = read(credentialKey);
      if (credential) {
        try {
          startReady(await openSession(credential));
          return;
        } catch (error) {
          if (error instanceof ApiError && error.status === 401) remove(credentialKey);
          else if (!(error instanceof ApiError)) throw error;
        }
      }
      if (offlineTimer) {
        clearTimeout(offlineTimer);
        offlineTimer = null;
      }
      phase = 'pairing';
    } catch (_error) {
      phase = 'offline';
      scheduleOfflineRetry();
    }
  }

  function loadServerUrls(): string[] {
    try {
      const saved = JSON.parse(read(serverUrlsKey) ?? '[]') as unknown;
      return Array.isArray(saved) ? saved.filter((url): url is string => typeof url === 'string' && url.startsWith('https://')).slice(0, 12) : [];
    } catch (_error) {
      return [];
    }
  }

  function loadBootstrapUrls(): string[] {
    try {
      const saved = JSON.parse(read(bootstrapUrlsKey) ?? '[]') as unknown;
      return Array.isArray(saved) ? saved.filter((url): url is string => typeof url === 'string' && url.startsWith('http://')).slice(0, 12) : [];
    } catch (_error) {
      return [];
    }
  }

  function scheduleOfflineRetry() {
    if (offlineTimer) clearTimeout(offlineTimer);
    offlineTimer = setTimeout(() => {
      offlineTimer = null;
      if (phase === 'offline' && !manualDisconnect) void boot(true);
    }, 2500);
  }

  function startReady(next: SessionState) {
    if (offlineTimer) {
      clearTimeout(offlineTimer);
      offlineTimer = null;
    }
    state = next;
    phase = 'ready';
    manualDisconnect = false;
    section = 'overview';
    connectEvents();
  }

  function paired(credential: string, next: SessionState) {
    write(credentialKey, credential);
    startReady(next);
  }

  function connectEvents() {
    const generation = ++connectionGeneration;
    socket?.close();
    socketConnected = false;
    socket = new WebSocket(`wss://${location.host}/api/v1/events`);
    socket.onopen = () => {
      if (generation !== connectionGeneration) return;
      socketConnected = true;
      reconnectAttempts = 0;
    };
    socket.onmessage = (event) => {
      if (generation !== connectionGeneration || typeof event.data !== 'string') return;
      try {
        const message = JSON.parse(event.data) as SessionState | ClipboardTextEvent | ClipboardImageEvent | TransferEvent | NotificationEvent | MediaEvent | SharedFileEvent | HandoffEvent | CommandEvent | DeviceStateEvent;
        if (message.type === 'state') state = message;
        else if (message.type === 'event' && message.kind === 'clipboard') clipboardEvents = [message, ...clipboardEvents].slice(0, 50);
        else if (message.type === 'event' && message.kind === 'clipboard-image') clipboardImages = [message, ...clipboardImages].slice(0, 20);
        else if (message.type === 'event' && message.kind === 'transfer') { transferEvents = mergeTransfer(transferEvents, message); persistTransfers(); }
        else if (message.type === 'event' && message.kind === 'notification') receiveNotification(message);
        else if (message.type === 'event' && message.kind === 'media') lastMedia = message;
        else if (message.type === 'event' && message.kind === 'file') fileEvents = [message, ...fileEvents.filter((item) => item.id !== message.id)].slice(0, 100);
        else if (message.type === 'event' && message.kind === 'handoff') handoffEvents = [message, ...handoffEvents].slice(0, 50);
        else if (message.type === 'event' && message.kind === 'device-state') deviceState = { volume: message.volume, muted: message.muted, actions: message.actions };
      } catch (_error) {
        // A non-JSON message carries no state and is ignored.
      }
    };
    socket.onclose = () => {
      if (generation !== connectionGeneration) return;
      socketConnected = false;
      if (!manualDisconnect && phase === 'ready') scheduleReconnect();
    };
    socket.onerror = () => { socketConnected = false; };
  }

  function scheduleReconnect() {
    if (reconnectTimer || manualDisconnect) return;
    const delay = Math.min(1000 * 2 ** reconnectAttempts, 15000);
    reconnectAttempts = Math.min(reconnectAttempts + 1, 4);
    reconnectTimer = setTimeout(() => {
      reconnectTimer = null;
      void refreshSession();
    }, delay);
  }

  async function refreshSession() {
    if (manualDisconnect) return;
    try {
      state = await currentSession();
      phase = 'ready';
      connectEvents();
    } catch (error) {
      if (error instanceof ApiError && error.status === 401) {
        const credential = read(credentialKey);
        if (credential) {
          try {
            state = await openSession(credential);
            phase = 'ready';
            connectEvents();
            return;
          } catch (reconnectError) {
            if (reconnectError instanceof ApiError && reconnectError.status === 401) {
              remove(credentialKey);
              connectionGeneration += 1;
              socket?.close();
              phase = 'pairing';
              return;
            }
          }
        } else {
          phase = 'pairing';
          return;
        }
      }
      scheduleReconnect();
    }
  }

  async function disconnectHere() {
    manualDisconnect = true;
    connectionGeneration += 1;
    socket?.close();
    socketConnected = false;
    if (reconnectTimer) clearTimeout(reconnectTimer);
    reconnectTimer = null;
    try { await disconnect(); } catch (_error) { /* Local removal is still explicit and complete. */ }
    remove(credentialKey);
    state = null;
    clipboardEvents = [];
    clipboardImages = [];
    fileEvents = [];
    handoffEvents = [];
    shownNotifications = [];
    lastMedia = null;
    deviceState = null;
    phase = 'pairing';
  }

  /// Keeps the notification list the way the Mac app does: a repeated post updates its entry,
  /// a dismiss marks the phone's entries, and the list stops at 100.
  function receiveNotification(event: NotificationEvent) {
    let post: NotificationPost;
    try {
      post = JSON.parse(event.json) as NotificationPost;
    } catch (_error) {
      return;
    }
    if (post.kind === 'dismiss' && post.id) {
      shownNotifications = shownNotifications.map((item) => item.id === post.id && item.deviceId === event.deviceId ? { ...item, dismissed: true } : item);
      return;
    }
    if (post.kind !== 'post' || !post.id) return;
    const entry: ShownNotification = {
      key: crypto.randomUUID(),
      id: post.id,
      deviceId: event.deviceId,
      app: post.app ?? '',
      title: post.title ?? '',
      body: post.body ?? '',
      time: post.time ?? event.at,
      dismissed: false,
      reply: post.reply === true,
    };
    const repeated = shownNotifications.find((item) => item.id === entry.id && item.deviceId === entry.deviceId && item.title === entry.title && item.body === entry.body);
    shownNotifications = [entry, ...shownNotifications.filter((item) => item !== repeated)].slice(0, 100);
    if (!repeated) void showBrowserNotification(entry);
  }

  async function showBrowserNotification(entry: ShownNotification) {
    if (!notificationsEnabled || typeof Notification === 'undefined' || Notification.permission !== 'granted') return;
    const title = entry.title || entry.app || 'Nexus';
    const options: NotificationOptions = { body: entry.body, tag: entry.key, icon: '/icons/icon-192.png', data: { url: '/' } };
    try {
      const registration = await navigator.serviceWorker?.getRegistration();
      if (registration) await registration.showNotification(title, options);
      else new Notification(title, options);
    } catch (_error) {
      // The list still shows it when the browser refuses.
    }
  }

  async function toggleNotifications() {
    if (typeof Notification === 'undefined') return;
    if (notificationsEnabled) {
      notificationsEnabled = false;
      write(notificationsKey, 'off');
      return;
    }
    const permission = Notification.permission === 'granted' ? 'granted' : await Notification.requestPermission();
    notificationPermission = permission;
    notificationsEnabled = permission === 'granted';
    write(notificationsKey, notificationsEnabled ? 'on' : 'off');
  }

  /// Progress events repeat for one transfer; the row keeps its place and takes the newest values.
  function mergeTransfer(list: TransferEvent[], event: TransferEvent): TransferEvent[] {
    const index = list.findIndex((item) => item.transferId === event.transferId);
    if (index === -1) return [event, ...list].slice(0, 50);
    const next = [...list];
    next[index] = { ...next[index], ...event };
    return next;
  }

  /// The finished transfers stay in the browser after a reload or a disconnect.
  function loadTransfers(): TransferEvent[] {
    try {
      const saved = JSON.parse(read(transfersKey) ?? '[]') as TransferEvent[];
      return Array.isArray(saved) ? saved.filter((event) => event && event.transferId && event.state !== 'progress').slice(0, 50) : [];
    } catch (_error) {
      return [];
    }
  }

  function persistTransfers() {
    write(transfersKey, JSON.stringify(transferEvents.filter((event) => event.state !== 'progress').slice(0, 50)));
  }

  function changeLanguage(value: 'system' | Language) {
    languagePreference = value;
    write(languageKey, value);
  }

  function changeTheme(value: Theme) {
    theme = value;
    write(themeKey, value);
  }

  async function install() {
    if (!installPrompt || installing) return;
    installing = true;
    try {
      await installPrompt.prompt();
      const choice = await installPrompt.userChoice;
      if (choice.outcome === 'accepted') {
        installPrompt = null;
        standalone = true;
      }
    } finally {
      installing = false;
    }
  }

  function browserName(): string {
    const ua = navigator.userAgent;
    if (/iPad/.test(ua) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1)) return 'iPad';
    if (/iPhone/.test(ua)) return 'iPhone';
    if (/Android/.test(ua)) return 'Android browser';
    if (/Windows/.test(ua)) return 'Windows browser';
    if (/Mac OS X/.test(ua)) return 'Mac browser';
    if (/Linux/.test(ua)) return 'Linux browser';
    return 'Web browser';
  }
</script>

{#if phase === 'loading'}
  <main class="center-page"><img class="loading-logo" src="/favicon.svg" alt="Nexus" /><p class="secondary">{t('loading')}</p><span class="spinner"></span></main>
{:else if phase === 'offline'}
  <main class="center-page"><img class="loading-logo" src="/favicon.svg" alt="Nexus" /><h1>{t('offlineTitle')}</h1><p class="secondary centered-copy">{t('offlineBody')}</p><button class="primary" on:click={() => boot()}>{t('retry')}</button>
    {#if otherServerUrls.length > 0}
      <div class="offline-addresses">
        <p class="secondary small">{t('offlineOtherAddresses')}</p>
        {#each otherServerUrls as url}
          <a href={url}>{url}</a>
        {/each}
      </div>
    {/if}
    {#if certificateSetupUrl}
      <div class="offline-addresses">
        <p class="secondary small">{t('offlineCertificateHint')}</p>
        <a href={certificateSetupUrl}>{t('offlineCertificateLink')}</a>
      </div>
    {/if}
  </main>
{:else if phase === 'pairing' && info}
  <Pairing {language} {info} initialName={browserName()} onPaired={paired} />
{:else if phase === 'ready' && state && info}
  <div class="app-shell">
    <aside class="sidebar">
      <div class="brand"><img src="/favicon.svg" alt="" /><strong>Nexus</strong></div>
      <nav aria-label="Nexus">
        {#each sections as item}
          <button class:active={section === item} class="nav-item" on:click={() => section = item} aria-current={section === item ? 'page' : undefined}>
            <span class="nav-symbol"><Icon name={item} size={19} /></span><span>{t(item as MessageKey)}</span>
          </button>
        {/each}
      </nav>
      <div class="sidebar-foot"><span class:online={socketConnected} class="status-dot"></span><span>{socketConnected ? t('connected') : t('reconnecting')}</span></div>
    </aside>
    <div class="workspace">
      <header class="topbar"><div><p class="eyebrow">Nexus Web</p><h1>{t(section)}</h1></div><span class:online={socketConnected} class="status-pill">{socketConnected ? t('connected') : t('reconnecting')}</span></header>
      <main class="content">
        {#if section === 'overview'}<Overview {language} {state} {socketConnected} />
        {:else if section === 'devices'}<Devices {language} {state} {socketConnected} />
        {:else if section === 'files'}<Files {language} events={transferEvents} fileEvents={fileEvents} />
        {:else if section === 'clipboard'}<Clipboard {language} events={clipboardEvents} images={clipboardImages} />
        {:else if section === 'handoff'}<Handoff {language} {standalone} events={handoffEvents} />
        {:else if section === 'notifications'}<Notifications {language} items={shownNotifications} enabled={notificationsEnabled} permission={notificationPermission} onToggle={toggleNotifications} />
        {:else if section === 'media'}<Media {language} event={lastMedia} />
        {:else if section === 'screen'}<Screen {language} canControl={state.permissions.remoteInput} />
        {:else if section === 'remote'}<Remote {language} platform={state.host.platform} />
        {:else if section === 'control'}<Control {language} {deviceState} />
        {:else}<Settings {language} {languagePreference} {theme} {state} {info} installAvailable={!!installPrompt} {installing} {pwaReady} {standalone} {storagePersistent} onLanguage={changeLanguage} onTheme={changeTheme} onInstall={install} onDisconnect={disconnectHere} />{/if}
      </main>
    </div>
    <nav class="bottom-nav" aria-label="Nexus">
      {#each sections as item}
        <button class:active={section === item} on:click={() => section = item} aria-current={section === item ? 'page' : undefined}><span class="nav-symbol"><Icon name={item} size={20} /></span><span>{t(item as MessageKey)}</span></button>
      {/each}
    </nav>
  </div>
{/if}
