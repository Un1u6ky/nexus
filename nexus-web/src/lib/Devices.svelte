<script lang="ts">
  import { onDestroy, onMount } from 'svelte';
  import { webBrowsers, type SessionState, type WebBrowserDevice } from './api';
  import Icon from './Icon.svelte';
  import { translate, type Language, type MessageKey } from './i18n';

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

<div class="page-stack">
  <section class="card">
    <div class="section-heading">
      <div>
        <h3>{t('devices')}</h3>
        <p class="secondary section-note">{t('permissionsHelp')}</p>
      </div>
      <span class="count-badge">{1 + shownBrowsers.length}</span>
    </div>
    <div class="device-list">
      <article class="device-row device-row-card">
        <div class="platform-icon computer" aria-hidden="true"><Icon name="computer" size={22} /></div>
        <div class="device-copy">
          <strong>{state.host.name || t('thisComputer')}</strong>
          <span class="secondary">{state.host.platform ? `${t('thisComputer')} · ${state.host.platform}` : t('thisComputer')}</span>
        </div>
        <span class:online={socketConnected} class="status-dot" title={socketConnected ? t('connected') : t('reconnecting')}></span>
      </article>
      {#each shownBrowsers as browser}
        <article class="device-row device-row-card">
          <div class="platform-icon browser" aria-hidden="true"><Icon name="browser" size={22} /></div>
          <div class="device-copy">
            <strong>{browser.name}</strong>
            <span class="secondary">
              {browser.current || browser.deviceId === state.browser?.deviceId ? `${t('thisBrowser')} · ${t('webBrowser')}` : t('webBrowser')}
            </span>
          </div>
          <span
            class:online={browser.current || browser.deviceId === state.browser?.deviceId ? socketConnected : browser.connected}
            class="status-dot"
            title={browser.current || browser.deviceId === state.browser?.deviceId
              ? (socketConnected ? t('connected') : t('reconnecting'))
              : (browser.connected ? t('connected') : t('disconnected'))}
          ></span>
        </article>
      {/each}
    </div>
  </section>
  {#if shownBrowsers.length <= 1}
    <p class="secondary page-note">{t('noExtraDevices')}</p>
  {/if}
  {#if state.permissions.deviceInfo}
    <section class="card">
      <div class="section-heading"><h3>{t('capabilities')}</h3></div>
      {#if state.host.capabilities.length}
        <div class="capability-list">{#each state.host.capabilities as capability}<span class="capability">{capability}</span>{/each}</div>
      {:else}<p class="secondary">{t('noCapabilities')}</p>{/if}
    </section>
  {/if}
</div>
