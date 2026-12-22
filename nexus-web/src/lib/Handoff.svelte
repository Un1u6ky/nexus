<script lang="ts">
  import { onMount } from 'svelte';
  import { ApiError, handoff, handoffDevices, type NexusDevice } from './api';
  import { translate, type Language, type MessageKey } from './i18n';

  export let language: Language;
  export let standalone: boolean;

  let devices: NexusDevice[] = [];
  let selected = '';
  let value = '';
  let busy = false;
  let error = '';
  let notice = '';

  $: t = (key: MessageKey, values: Record<string, string> = {}) => translate(language, key, values);
  $: deviceName = (id: string) => devices.find((device) => device.deviceId === id)?.name ?? id.slice(0, 8);

  onMount(async () => {
    try {
      devices = await handoffDevices();
      selected = devices[0]?.deviceId ?? '';
    } catch (_error) {
      error = t('networkError');
    }
  });

  function useTab() {
    value = location.href;
  }

  async function send() {
    if (!selected || !value.trim() || busy) return;
    busy = true;
    error = '';
    notice = '';
    try {
      await handoff(selected, value);
      notice = t('handoffSent', { name: deviceName(selected) });
      value = '';
    } catch (sendError) {
      if (sendError instanceof ApiError && sendError.status === 403) error = t('clipboardDenied');
      else if (sendError instanceof ApiError && sendError.status === 409) error = t('deviceOffline');
      else error = t('networkError');
    } finally {
      busy = false;
    }
  }
</script>

<div class="page-stack">
  <section class="card">
    <div class="section-heading"><h3>{t('handoff')}</h3></div>
    <p class="secondary section-note">{t('handoffHelp')}</p>
    {#if devices.length === 0}
      <p class="secondary section-note">{t('noDevices')}</p>
    {:else}
      <div class="clipboard-form">
        <label class="setting-row">
          <span>{t('sendTo')}</span>
          <select bind:value={selected}>
            {#each devices as device}<option value={device.deviceId}>{device.host ? `${device.name} · ${t('thisComputer')}` : device.name}</option>{/each}
          </select>
        </label>
        <textarea bind:value={value} placeholder={t('handoffPlaceholder')} rows="3"></textarea>
        <div class="clipboard-actions">
          {#if notice}<span class="notice">{notice}</span>{/if}
          {#if !standalone}<button class="secondary-button" on:click={useTab}>{t('sendCurrentTab')}</button>{/if}
          <button class="primary" on:click={send} disabled={busy || !value.trim() || !selected}>{busy ? t('sending') : t('send')}</button>
        </div>
      </div>
    {/if}
    {#if error}<p class="error">{error}</p>{/if}
  </section>
</div>
