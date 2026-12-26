<script lang="ts">
  import { onDestroy, onMount } from 'svelte';
  import { webBrowsers, type SessionState, type WebBrowserDevice } from './api';
  import Icon from './Icon.svelte';
  import { capabilityLabel, translate, type Language, type MessageKey } from './i18n';

  export let language: Language;
  export let state: SessionState;
  export let socketConnected: boolean;
  let browsers: WebBrowserDevice[] = [];
  let wasAllowed = false;
  let pollTimer: ReturnType<typeof setInterval> | null = null;
  let loading = false;
  $: t = (key: MessageKey) => translate(language, key);
  $: shownBrowsers = browsers.length > 0
    ? browsers.map((browser) => browser.deviceId === state.browser?.deviceId
      ? { ...browser, name: state.browser.name, connected: socketConnected, current: true }
      : browser)
    : state.browser
      ? [{ deviceId: state.browser.deviceId, name: state.browser.name, platform: 'web' as const, connected: socketConnected, current: true }]
      : [];
  $: permissionKeys = Object.keys(state.permissions) as Array<keyof SessionState['permissions']>;

  const permissionIcons: Record<keyof SessionState['permissions'], string> = {
    deviceInfo: 'devices',
    files: 'files',
    clipboard: 'clipboard',
    handoff: 'handoff',
    screen: 'screen',
    remoteInput: 'remote',
    media: 'media',
    deviceControl: 'control',
  };

  $: if (!state.permissions.deviceInfo) {
    wasAllowed = false;
    browsers = [];
  } else if (!wasAllowed) {
    wasAllowed = true;
    void loadBrowsers();
  }

  onMount(() => {
    pollTimer = setInterval(() => {
      if (state.permissions.deviceInfo && document.visibilityState !== 'hidden') void loadBrowsers();
    }, 2000);
  });

  onDestroy(() => {
    if (pollTimer) clearInterval(pollTimer);
  });

  async function loadBrowsers() {
    if (loading) return;
    loading = true;
    try {
      const listed = await webBrowsers();
      browsers = state.permissions.deviceInfo ? listed : [];
    } catch (_error) {
      // Keep the previous list; the next poll retries.
    } finally {
      loading = false;
    }
  }
</script>

<div class="page-stack devices-page">
  <section class="hero-card device-hero">
    <div class="hero-heading">
      <div class="platform-icon computer"><Icon name="computer" /></div>
      <div>
        <p class="eyebrow">{t('thisComputer')}</p>
        <h2>{state.host.name || t('thisComputer')}</h2>
        <p class="secondary">{state.host.platform ? `${state.host.platform} · ${t('localOnly')}` : t('localOnly')}</p>
      </div>
      <span class:online={socketConnected} class="status-pill">{socketConnected ? t('connected') : t('reconnecting')}</span>
    </div>
    {#if state.permissions.deviceInfo}
      <div class="device-capabilities">
        <span class="eyebrow">{t('capabilities')}</span>
        {#if state.host.capabilities.length}
          <div class="capability-list">
            {#each state.host.capabilities as capability}
              <span class="capability">{capabilityLabel(language, capability)}</span>
            {/each}
          </div>
        {:else}
          <p class="secondary small">{t('noCapabilities')}</p>
        {/if}
      </div>
    {/if}
    <div class="secure-note">
      <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M7 10V7a5 5 0 0 1 10 0v3m-11 0h12a2 2 0 0 1 2 2v8H4v-8a2 2 0 0 1 2-2Z" /></svg>
      <div><strong>{t('secureConnection')}</strong><p class="secondary">{t('noCloud')}</p></div>
    </div>
  </section>

  <section class="devices-section">
    <div class="section-heading"><h3>{t('browsers')}</h3><span class="count-badge">{shownBrowsers.length}</span></div>
    <div class="device-list">
      {#each shownBrowsers as browser}
        {@const icon = /ipad|tablet/i.test(browser.name) ? 'tablet' : /iphone|android|phone/i.test(browser.name) ? 'phone' : 'browser'}
        <article class="device-row card">
          <div class={`platform-icon ${icon}`} aria-hidden="true"><Icon name={icon} size={22} /></div>
          <div class="device-copy">
            <strong>{browser.name}</strong>
            <span class="secondary">
              {browser.current ? t('thisBrowser') : t('webBrowser')} · {browser.connected ? t('connected') : t('disconnected')}
            </span>
          </div>
          <span class:online={browser.connected} class="status-dot"></span>
        </article>
      {/each}
    </div>
    {#if shownBrowsers.length <= 1}
      <p class="secondary page-note">{t('noExtraDevices')}</p>
    {/if}
  </section>

  <section class="card">
    <div class="section-heading"><h3>{t('permissions')}</h3></div>
    <p class="secondary section-note">{t('permissionsHelp')}</p>
    <div class="permission-grid">
      {#each permissionKeys as key}
        <div class:granted={state.permissions[key]} class="permission-tile">
          <span class="permission-icon"><Icon name={permissionIcons[key]} size={18} /></span>
          <span class="permission-name">{t(key)}</span>
          <span class="permission-state">{state.permissions[key] ? t('allowed') : t('denied')}</span>
        </div>
      {/each}
    </div>
  </section>
</div>
