<script lang="ts">
  import { onMount } from 'svelte';
  import type { PublicInfo, SessionState } from './api';
  import { chooseDownloadFolder, downloadFolderName, folderPickerSupported, forgetDownloadFolder } from './downloads';
  import { translate, type Language, type MessageKey } from './i18n';
  import type { Theme } from './theme';

  export let language: Language;
  export let languagePreference: 'system' | Language;
  export let theme: Theme;
  export let state: SessionState;
  export let info: PublicInfo;
  export let installAvailable: boolean;
  export let installing: boolean;
  export let pwaReady: boolean;
  export let standalone: boolean;
  export let storagePersistent: boolean;
  export let onLanguage: (value: 'system' | Language) => void;
  export let onTheme: (value: Theme) => void;
  export let onInstall: () => void;
  export let onDisconnect: () => void;

  let confirming = false;
  let downloadFolder: string | null = null;
  let downloadFolderError = '';
  const pickerSupported = folderPickerSupported();
  let folderBusy = false;
  $: t = (key: MessageKey) => translate(language, key);
  $: isAppleMobile = /iPhone|iPad|iPod/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);

  onMount(async () => {
    downloadFolder = await downloadFolderName();
  });

  async function chooseFolder() {
    if (folderBusy) return;
    folderBusy = true;
    downloadFolderError = '';
    try {
      const name = await chooseDownloadFolder();
      if (name) downloadFolder = name;
    } catch (error) {
      if (!(error instanceof DOMException && error.name === 'AbortError')) downloadFolderError = t('downloadFolderFailed');
    } finally {
      folderBusy = false;
    }
  }

  async function resetFolder() {
    await forgetDownloadFolder();
    downloadFolder = null;
    downloadFolderError = '';
  }
</script>

<div class="page-stack settings-stack">
  <section class="card">
    <h3>{t('appearance')}</h3>
    <div class="setting-row">
      <label for="language">{t('language')}</label>
      <select id="language" value={languagePreference} on:change={(event) => onLanguage(event.currentTarget.value as 'system' | Language)}>
        <option value="system">{t('system')}</option><option value="en">{t('english')}</option><option value="ru">{t('russian')}</option>
      </select>
    </div>
    <div class="setting-row">
      <label for="theme">{t('theme')}</label>
      <select id="theme" value={theme} on:change={(event) => onTheme(event.currentTarget.value as Theme)}>
        <option value="system">{t('themeSystem')}</option><option value="light">{t('light')}</option><option value="dark">{t('dark')}</option>
      </select>
    </div>
  </section>

  <section class="card">
    <h3>{t('app')}</h3>
    {#if standalone}
      <p class="secondary setting-note">{t('installed')}</p>
    {:else}
      <p class="secondary setting-note">{isAppleMobile ? t('iosInstall') : t('installBrowser')}</p>
      {#if installAvailable}<button class="secondary-button" on:click={onInstall} disabled={installing}>{installing ? t('installing') : t('install')}</button>{/if}
    {/if}
    <div class="cache-note"><span class:online={pwaReady} class="status-dot"></span><span>{pwaReady ? t('offlineReady') : t('serviceWorkerPending')}</span></div>
  </section>

  <section class="card">
    <h3>{t('downloads')}</h3>
    {#if pickerSupported}
      <div class="setting-row">
        <span>{t('downloadFolder')}</span>
        <strong>{downloadFolder ?? t('downloadFolderDefault')}</strong>
      </div>
      <p class="secondary setting-note">{t('downloadFolderHint')}</p>
      <div class="button-row">
        {#if downloadFolder}<button class="secondary-button" on:click={resetFolder} disabled={folderBusy}>{t('resetFolder')}</button>{/if}
        <button class="secondary-button" on:click={chooseFolder} disabled={folderBusy}>{downloadFolder ? t('changeFolder') : t('chooseFolder')}</button>
      </div>
      {#if downloadFolderError}<p class="error">{downloadFolderError}</p>{/if}
    {:else}
      <p class="secondary setting-note">{t('downloadFolderUnsupported')}</p>
    {/if}
  </section>

  <section class="card">
    <h3>{t('connection')}</h3>
    <dl class="detail-list">
      <div><dt>{t('localAddress')}</dt><dd>{location.host}</dd></div>
      <div><dt>{t('apiVersion')}</dt><dd>{state.apiVersion}</dd></div>
      <div><dt>{t('certificate')}</dt><dd><code>{info.certificateFingerprint}</code></dd></div>
    </dl>
    <p class="secondary setting-note">{t('savedTrust')}</p>
    {#if !storagePersistent}<p class="warning">{t('storageUnavailable')}</p>{/if}
  </section>

  <section class="card danger-card">
    <h3>{t('disconnectAction')}</h3>
    <p class="secondary setting-note">{t('disconnectHelp')}</p>
    {#if confirming}
      <p>{t('disconnectConfirm')}</p>
      <div class="button-row"><button class="secondary-button" on:click={() => confirming = false}>{t('cancel')}</button><button class="danger-button" on:click={onDisconnect}>{t('disconnectAction')}</button></div>
    {:else}
      <button class="danger-outline" on:click={() => confirming = true}>{t('disconnectAction')}</button>
    {/if}
  </section>
</div>
