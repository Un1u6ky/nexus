<script lang="ts">
  import { onMount } from 'svelte';
  import { ApiError, currentSession, disconnect, openSession, publicInfo, type ClipboardImageEvent, type ClipboardTextEvent, type CommandEvent, type DeviceState, type DeviceStateEvent, type HandoffEvent, type PublicInfo, type RemoteTab, type Section, type SessionState, type ShareTab, type SharedFileEvent, type TransferEvent } from './lib/api';
  import { systemLanguage, translate, type Language, type MessageKey } from './lib/i18n';
  import { bootstrapUrlsKey, credentialKey, handoffHistoryKey, languageKey, read, remove, serverUrlsKey, themeKey, transfersKey, write } from './lib/storage';
  import type { Theme } from './lib/theme';
  import Pairing from './lib/Pairing.svelte';
  import Devices from './lib/Devices.svelte';
  import Share from './lib/Share.svelte';
  import Media from './lib/Media.svelte';
  import Screen from './lib/Screen.svelte';
  import RemoteArea from './lib/RemoteArea.svelte';
  import Icon from './lib/Icon.svelte';
  import Settings from './lib/Settings.svelte';

  type Phase = 'loading' | 'pairing' | 'ready' | 'offline';
  interface InstallPrompt extends Event {
    prompt: () => Promise<void>;
    userChoice: Promise<{ outcome: 'accepted' | 'dismissed' }>;
  }

  const sectionTitles: Record<Section, MessageKey> = {
    devices: 'devices',
    share: 'share',
    media: 'mediaTab',
    screen: 'screen',
    remote: 'remoteSection',
    settings: 'settings',
  };
  const navTitles: Record<Section, MessageKey> = { ...sectionTitles, screen: 'screenTab' };

  let phase: Phase = 'loading';
  let info: PublicInfo | null = null;
  let state: SessionState | null = null;
  let section: Section = 'devices';
  let shareTab: ShareTab = 'files';
  let remoteTab: RemoteTab = 'touchpad';
  let clipboardEvents: ClipboardTextEvent[] = [];
  let clipboardImages: ClipboardImageEvent[] = [];
  let fileEvents: SharedFileEvent[] = [];
  let handoffEvents: HandoffEvent[] = [];
  let transferEvents: TransferEvent[] = loadTransfers();
  let deviceState: DeviceState | null = null;
  let stateExpiry: ReturnType<typeof setTimeout> | undefined;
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
  // A permission taken away removes its section; the page falls back to Devices.
  $: if (state && !sections.includes(section)) section = 'devices';
  // Data received under a permission is not kept once the owner takes the permission away.
  $: if (state && !state.permissions.clipboard) {
    clipboardEvents = [];
    clipboardImages = [];
  }
  $: if (state && !state.permissions.files) {
    transferEvents = [];
    fileEvents = [];
    remove(transfersKey);
  }
  $: if (state && !state.permissions.handoff) {
    handoffEvents = [];
    remove(handoffHistoryKey);
  }
  $: if (!socketConnected || !state?.permissions.deviceControl) deviceState = null;
  $: t = (key: MessageKey, values: Record<string, string> = {}) => translate(language, key, values);
  $: if (typeof document !== 'undefined') {
    document.documentElement.lang = language;
    document.documentElement.dataset.theme = theme;
    document.title = `${t(sectionTitles[section])} — Nexus`;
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
      clearTimeout(stateExpiry);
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
    section = 'devices';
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
        const message = JSON.parse(event.data) as SessionState | ClipboardTextEvent | ClipboardImageEvent | TransferEvent | SharedFileEvent | HandoffEvent | CommandEvent | DeviceStateEvent;
        if (message.type === 'state') state = message;
        else if (message.type === 'event' && message.kind === 'clipboard') clipboardEvents = [message, ...clipboardEvents].slice(0, 50);
        else if (message.type === 'event' && message.kind === 'clipboard-image') clipboardImages = [message, ...clipboardImages].slice(0, 20);
        else if (message.type === 'event' && message.kind === 'transfer') { transferEvents = mergeTransfer(transferEvents, message); persistTransfers(); }
        else if (message.type === 'event' && message.kind === 'file') fileEvents = [message, ...fileEvents.filter((item) => item.id !== message.id)].slice(0, 100);
        else if (message.type === 'event' && message.kind === 'handoff') handoffEvents = [message, ...handoffEvents].slice(0, 50);
        else if (message.type === 'event' && message.kind === 'device-state' && state?.permissions.deviceControl) {
          deviceState = { volume: message.volume, muted: message.muted, actions: message.actions };
          clearTimeout(stateExpiry);
          stateExpiry = setTimeout(() => { deviceState = null; }, 6000);
        }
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
    deviceState = null;
    phase = 'pairing';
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

  function navigate(item: Section) {
    section = item;
    window.scrollTo(0, 0);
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
      <div class="brand"><img src="/favicon.svg" alt="" /><strong>Nexus Web</strong></div>
      <nav aria-label="Nexus">
        {#each sections as item (item)}
          <button class:active={section === item} class="nav-item" on:click={() => navigate(item)} aria-current={section === item ? 'page' : undefined}>
            <span class="nav-symbol" data-section={item}><Icon name={item} size={17} /></span><span>{t(sectionTitles[item])}</span>
          </button>
        {/each}
      </nav>
    </aside>
    <div class="workspace">
      <header class="topbar">
        <h1>{t(sectionTitles[section])}</h1>
        <span class="host-status" title={socketConnected ? t('connected') : t('reconnecting')}>
          <span class:online={socketConnected} class="status-dot"></span>
          <span>{socketConnected ? state.host.name || t('connected') : t('reconnecting')}</span>
        </span>
      </header>
      <main class="content">
        {#if section === 'devices'}
          <Devices {language} {state} {socketConnected} />
        {:else if section === 'share'}
          <Share {language} bind:tab={shareTab} permissions={state.permissions} {standalone} events={transferEvents} {fileEvents} clipboardEvents={clipboardEvents} clipboardImages={clipboardImages} {handoffEvents} />
        {:else if section === 'media'}
          <Media {language} {deviceState} canControl={state.permissions.deviceControl} />
        {:else if section === 'screen'}
          <Screen {language} canControl={state.permissions.remoteInput} />
        {:else if section === 'remote'}
          <RemoteArea {language} bind:tab={remoteTab} permissions={state.permissions} platform={state.host.platform} {deviceState} />
        {:else}
          <Settings {language} {languagePreference} {theme} {state} {info} installAvailable={!!installPrompt} {installing} {pwaReady} {standalone} {storagePersistent} onLanguage={changeLanguage} onTheme={changeTheme} onInstall={install} onDisconnect={disconnectHere} />
        {/if}
      </main>
    </div>
    <nav class="bottom-nav" aria-label="Nexus">
      {#each sections as item (item)}
        <button class:active={section === item} on:click={() => navigate(item)} aria-current={section === item ? 'page' : undefined}>
          <Icon name={item} size={22} />{t(navTitles[item])}
        </button>
      {/each}
    </nav>
  </div>
{/if}
