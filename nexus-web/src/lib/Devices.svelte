<script lang="ts">
  import { deviceCommand, webBrowsers, type SessionState, type WebBrowserDevice } from './api';
  import { translate, type Language, type MessageKey } from './i18n';

  export let language: Language;
  export let state: SessionState;
  export let socketConnected: boolean;
  let browsers: WebBrowserDevice[] = [];
  let wasAllowed = false;
  let commandNotice = '';
  let commandError = '';
  let commandBusy = false;
  let volume = 0.5;
  $: t = (key: MessageKey) => translate(language, key);
  $: shownBrowsers = browsers.length > 0
    ? browsers
    : state.browser
      ? [{ deviceId: state.browser.deviceId, name: state.browser.name, platform: 'web' as const, connected: true, current: true }]
      : [];

  const deviceButtons: Array<[string, MessageKey]> = [
    ['lock', 'lock'],
    ['sleep', 'sleep'],
    ['display-sleep', 'displaySleep'],
    ['shutdown', 'shutDown'],
    ['volume-down', 'volumeDown'],
    ['volume-up', 'volumeUp'],
    ['mute', 'mute'],
  ];
  const mediaButtons: Array<[string, MessageKey]> = [
    ['play-pause', 'playPause'],
    ['next', 'nextTrack'],
    ['previous', 'previousTrack'],
  ];

  $: if (!state.permissions.deviceInfo) {
    wasAllowed = false;
    browsers = [];
  } else if (!wasAllowed) {
    wasAllowed = true;
    void loadBrowsers();
  }

  async function loadBrowsers() {
    try {
      const listed = await webBrowsers();
      browsers = state.permissions.deviceInfo ? listed : [];
    } catch (_error) {
      browsers = [];
    }
  }

  async function run(action: string, value?: number) {
    if (commandBusy) return;
    if (action === 'shutdown' && !confirm(t('shutDownConfirm'))) return;
    commandBusy = true;
    commandNotice = '';
    commandError = '';
    try {
      await deviceCommand(action, value);
      commandNotice = t('commandSent');
    } catch (_error) {
      commandError = t('commandFailed');
    } finally {
      commandBusy = false;
    }
  }
</script>

<div class="page-stack">
  <section class="card">
    <div class="section-heading"><h3>{t('devices')}</h3><span class="secondary">{1 + shownBrowsers.length}</span></div>
    <div class="device-list">
      <article class="device-row">
        <div class="platform-icon computer" aria-hidden="true"><svg viewBox="0 0 24 24"><rect x="3" y="4" width="18" height="12" rx="2"/><path d="M8 20h8m-4-4v4"/></svg></div>
        <div class="device-copy"><strong>{state.host.name || t('thisComputer')}</strong><span class="secondary">{state.host.platform ? `${t('thisComputer')} · ${state.host.platform}` : t('thisComputer')}</span></div>
        <span class:online={socketConnected} class="status-dot" title={socketConnected ? t('connected') : t('reconnecting')}></span>
      </article>
      {#each shownBrowsers as browser}
        <article class="device-row">
          <div class="platform-icon browser" aria-hidden="true"><svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="9"/><path d="M3 12h18M12 3a14 14 0 0 1 0 18M12 3a14 14 0 0 0 0 18"/></svg></div>
          <div class="device-copy"><strong>{browser.name}</strong><span class="secondary">{browser.current || browser.deviceId === state.browser?.deviceId ? `${t('thisBrowser')} · ${t('webBrowser')}` : t('webBrowser')}</span></div>
          <span class:online={browser.current || browser.deviceId === state.browser?.deviceId ? socketConnected : browser.connected} class="status-dot" title={browser.current || browser.deviceId === state.browser?.deviceId ? (socketConnected ? t('connected') : t('reconnecting')) : (browser.connected ? t('connected') : t('disconnected'))}></span>
        </article>
      {/each}
    </div>
  </section>
  {#if shownBrowsers.length <= 1}
    <p class="secondary page-note">{t('noExtraDevices')}</p>
  {/if}
  {#if state.permissions.deviceControl}
    <section class="card">
      <div class="section-heading"><h3>{t('deviceCommands')}</h3></div>
      <p class="secondary section-note">{t('deviceCommandsHelp')}</p>
      <div class="command-grid">
        {#each deviceButtons as [action, label]}
          <button class="secondary-button" disabled={commandBusy} on:click={() => run(action)}>{t(label)}</button>
        {/each}
        {#each mediaButtons as [action, label]}
          <button class="secondary-button" disabled={commandBusy} on:click={() => run(action)}>{t(label)}</button>
        {/each}
      </div>
      <label class="setting-row">
        <span>{t('setVolume')}</span>
        <input type="range" min="0" max="1" step="0.05" bind:value={volume} on:change={() => run('set-volume', volume)} />
      </label>
      {#if commandNotice}<p class="notice">{commandNotice}</p>{/if}
      {#if commandError}<p class="error">{commandError}</p>{/if}
    </section>
  {/if}
  {#if state.permissions.deviceInfo}
    <section class="card">
      <h3>{t('capabilities')}</h3>
      {#if state.host.capabilities.length}
        <div class="capability-list">{#each state.host.capabilities as capability}<span class="capability">{capability}</span>{/each}</div>
      {:else}<p class="secondary">{t('noCapabilities')}</p>{/if}
    </section>
  {/if}
</div>
