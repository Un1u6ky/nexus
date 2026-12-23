<script lang="ts">
  import { onMount } from 'svelte';
  import { ApiError, handoff, handoffDevices, type HandoffEvent, type NexusDevice } from './api';
  import Icon from './Icon.svelte';
  import { translate, type Language, type MessageKey } from './i18n';
  import { handoffHistoryKey, read, write } from './storage';

  interface SentLink {
    id: string;
    at: number;
    text: string;
    url: string | null;
    deviceId: string;
    deviceName: string;
  }

  export let language: Language;
  export let standalone: boolean;
  export let events: HandoffEvent[] = [];

  let devices: NexusDevice[] = [];
  let selected = '';
  let value = '';
  let busy = false;
  let error = '';
  let notice = '';
  let copiedKey = '';
  let copiedTimer: ReturnType<typeof setTimeout> | null = null;
  let history: SentLink[] = loadHistory();

  $: t = (key: MessageKey, values: Record<string, string> = {}) => translate(language, key, values);
  $: deviceName = (id: string) => {
    const device = devices.find((item) => item.deviceId === id);
    if (!device) return id.slice(0, 8);
    if (device.platform === 'web') return `${device.name} · ${t('webBrowser')}`;
    return device.name;
  };
  $: deviceLabel = (device: NexusDevice) => {
    if (device.host) return `${device.name} · ${t('thisComputer')}`;
    if (device.platform === 'web') return `${device.name} · ${t('webBrowser')}`;
    return device.name;
  };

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
    const text = value.trim();
    const name = deviceName(selected);
    try {
      await handoff(selected, text);
      const record: SentLink = {
        id: crypto.randomUUID(),
        at: Math.floor(Date.now() / 1000),
        text,
        url: linkOf(text),
        deviceId: selected,
        deviceName: name,
      };
      history = [record, ...history].slice(0, 60);
      persistHistory();
      notice = t('handoffSent', { name });
      value = '';
    } catch (sendError) {
      if (sendError instanceof ApiError && sendError.status === 403) error = t('clipboardDenied');
      else if (sendError instanceof ApiError && sendError.status === 409) error = t('deviceOffline');
      else error = t('networkError');
    } finally {
      busy = false;
    }
  }

  function linkOf(text: string): string | null {
    if (/\s/.test(text)) return null;
    if (/^(https?|mailto|tel|sms):/i.test(text)) return text;
    return text.includes('.') ? `https://${text}` : null;
  }

  function loadHistory(): SentLink[] {
    try {
      const saved = JSON.parse(read(handoffHistoryKey) ?? '[]') as unknown;
      if (!Array.isArray(saved)) return [];
      return saved.filter((item): item is SentLink => {
        if (!item || typeof item !== 'object') return false;
        const entry = item as Partial<SentLink>;
        return typeof entry.id === 'string' && typeof entry.at === 'number' && typeof entry.text === 'string' && typeof entry.deviceName === 'string';
      }).slice(0, 60);
    } catch (_error) {
      return [];
    }
  }

  function persistHistory() {
    write(handoffHistoryKey, JSON.stringify(history.slice(0, 60)));
  }

  function removeHistory(id: string) {
    history = history.filter((item) => item.id !== id);
    persistHistory();
  }

  function clearHistory() {
    history = [];
    persistHistory();
  }

  async function copyHistory(item: SentLink) {
    try {
      await navigator.clipboard.writeText(item.text);
      copiedKey = `history-${item.id}`;
      if (copiedTimer) clearTimeout(copiedTimer);
      copiedTimer = setTimeout(() => { copiedKey = ''; }, 1500);
    } catch (_error) {
      // Clipboard access refused; the text stays selectable.
    }
  }

  async function copyEvent(event: HandoffEvent) {
    const text = event.text || event.url;
    if (!text) return;
    try {
      await navigator.clipboard.writeText(text);
      copiedKey = event.url ? `${event.at}-${event.url}` : `${event.at}-text`;
      if (copiedTimer) clearTimeout(copiedTimer);
      copiedTimer = setTimeout(() => { copiedKey = ''; }, 1500);
    } catch (_error) {
      // Clipboard access refused; the text stays selectable.
    }
  }

  function clock(at: number): string {
    return new Date(at * 1000).toLocaleTimeString(language === 'ru' ? 'ru-RU' : 'en-US', { hour: '2-digit', minute: '2-digit' });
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
            {#each devices as device}<option value={device.deviceId}>{deviceLabel(device)}</option>{/each}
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

  <section class="card">
    <div class="section-heading">
      <div>
        <h3>{t('handoffHistory')}</h3>
        {#if history.length > 0}<p class="secondary section-note">{history.length}</p>{/if}
      </div>
      {#if history.length > 0}
        <button class="secondary-button compact-button" on:click={clearHistory}>{t('clearHistory')}</button>
      {/if}
    </div>
    {#if history.length === 0}
      <p class="secondary section-note">{t('handoffHistoryEmpty')}</p>
    {:else}
      {#each history as item (item.id)}
        <article class="clipboard-event">
          <header><strong>{item.deviceName}</strong><span>{clock(item.at)}</span></header>
          {#if item.url}
            <p class="handoff-url">{item.text}</p>
            <div class="button-row">
              <button class="secondary-button" on:click={() => copyHistory(item)}>{copiedKey === `history-${item.id}` ? t('copied') : t('copy')}</button>
              <a class="secondary-button" href={item.url} target="_blank" rel="noopener noreferrer"><Icon name="handoff" size={17} />{t('openLink')}</a>
              <button class="secondary-button" on:click={() => removeHistory(item.id)}>{t('delete')}</button>
            </div>
          {:else}
            <pre>{item.text}</pre>
            <div class="button-row">
              <button class="secondary-button" on:click={() => copyHistory(item)}>{copiedKey === `history-${item.id}` ? t('copied') : t('copy')}</button>
              <button class="secondary-button" on:click={() => removeHistory(item.id)}>{t('delete')}</button>
            </div>
          {/if}
        </article>
      {/each}
    {/if}
  </section>

  {#if events.length > 0}
    <section class="card">
      <div class="section-heading"><h3>{t('handoffReceived')}</h3><span class="count-badge">{events.length}</span></div>
      {#each events as event}
        <article class="clipboard-event">
          <header><strong>{deviceName(event.deviceId)}</strong><span>{clock(event.at)}</span></header>
          {#if event.url}
            <p class="handoff-url">{event.url}</p>
            <div class="button-row">
              <button class="secondary-button" on:click={() => copyEvent(event)}>{copiedKey.endsWith(event.url ?? '') ? t('copied') : t('copy')}</button>
              <a class="primary action-link" href={event.url} target="_blank" rel="noopener noreferrer"><Icon name="handoff" size={17} />{t('openLink')}</a>
            </div>
          {:else if event.text}
            <pre>{event.text}</pre>
            <div class="button-row">
              <button class="secondary-button" on:click={() => copyEvent(event)}>{copiedKey.endsWith('-text') ? t('copied') : t('copy')}</button>
            </div>
          {/if}
        </article>
      {/each}
    </section>
  {/if}
</div>
