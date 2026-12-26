<script lang="ts">
  import { onDestroy, onMount } from 'svelte';
  import { ApiError, clipboardDevices, sendClipboard, type ClipboardImageEvent, type ClipboardTextEvent, type NexusDevice } from './api';
  import Icon from './Icon.svelte';
  import { translate, type Language, type MessageKey } from './i18n';

  export let language: Language;
  export let events: ClipboardTextEvent[] = [];
  export let images: ClipboardImageEvent[] = [];

  let devices: NexusDevice[] = [];
  let text = '';
  let busy = false;
  let error = '';
  let notice = '';
  let pasteError = '';
  let copied: ClipboardTextEvent | null = null;
  let copiedTimer: ReturnType<typeof setTimeout> | null = null;

  $: t = (key: MessageKey, values: Record<string, string> = {}) => translate(language, key, values);
  $: recipients = devices.filter((device) => !device.current);
  $: deviceName = (id: string) => {
    const device = devices.find((item) => item.deviceId === id);
    if (!device) return id.slice(0, 8);
    if (device.host) return device.name || t('thisComputer');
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
      devices = await clipboardDevices();
    } catch (_error) {
      error = t('networkError');
    }
  });

  onDestroy(() => {
    if (copiedTimer) clearTimeout(copiedTimer);
  });

  async function pasteFromClipboard() {
    pasteError = '';
    notice = '';
    if (!navigator.clipboard?.readText) {
      pasteError = t('clipboardPasteUnsupported');
      return;
    }
    try {
      const pasted = await navigator.clipboard.readText();
      if (!pasted) {
        pasteError = t('clipboardPasteEmpty');
        return;
      }
      text = pasted;
      notice = t('clipboardPasted');
    } catch (_error) {
      pasteError = t('clipboardPasteDenied');
    }
  }

  async function send() {
    if (recipients.length === 0 || !text.trim() || busy) return;
    busy = true;
    error = '';
    notice = '';
    pasteError = '';
    try {
      const targets = recipients;
      const results = await Promise.allSettled(targets.map((device) => sendClipboard(device.deviceId, text)));
      const sent = targets.filter((_, index) => results[index].status === 'fulfilled');
      const failure = results.find((result): result is PromiseRejectedResult => result.status === 'rejected')?.reason;
      if (sent.length > 0) {
        notice = t('sent', { name: sent.map((device) => deviceName(device.deviceId)).join(', ') });
        text = '';
      }
      if (failure) {
        if (failure instanceof ApiError && failure.status === 403) error = t('clipboardDenied');
        else if (failure instanceof ApiError && failure.status === 400) error = t('clipboardTooLong');
        else if (failure instanceof ApiError && failure.status === 409) error = t('deviceOffline');
        else error = t('networkError');
      }
    } finally {
      busy = false;
    }
  }

  async function copy(event: ClipboardTextEvent) {
    if (!event.text) return;
    try {
      await navigator.clipboard.writeText(event.text);
      copied = event;
      if (copiedTimer) clearTimeout(copiedTimer);
      copiedTimer = setTimeout(() => { copied = null; }, 1500);
    } catch (_error) {
      // The browser blocks the clipboard without a secure context or a touch.
    }
  }

  function size(bytes: number): string {
    if (bytes >= 1_000_000_000) return `${(bytes / 1_000_000_000).toFixed(1)} GB`;
    if (bytes >= 1_000_000) return `${(bytes / 1_000_000).toFixed(1)} MB`;
    return `${(bytes / 1_000).toFixed(1)} KB`;
  }

  function clock(at: number): string {
    return new Date(at * 1000).toLocaleTimeString(language === 'ru' ? 'ru-RU' : 'en-US', { hour: '2-digit', minute: '2-digit' });
  }
</script>

<div class="page-stack">
  <section class="card">
    <div class="section-heading">
      <h3>{t('sendClipboard')}</h3>
      <button class="secondary-button compact-button paste-button" on:click={pasteFromClipboard} type="button">
        <Icon name="paste" size={17} />{t('paste')}
      </button>
    </div>
    {#if recipients.length === 0}
      <p class="secondary section-note">{t('noDevices')}</p>
    {:else}
      <p class="secondary section-note">{t('clipboardRecipients', { names: recipients.map(deviceLabel).join(', ') })}</p>
      <div class="clipboard-form">
        <textarea bind:value={text} placeholder={t('clipboardPlaceholder')} maxlength="1000000" aria-label={t('clipboardPlaceholder')}></textarea>
        {#if pasteError}<p class="error">{pasteError}</p>{/if}
        <div class="clipboard-actions">
          {#if notice}<span class="notice">{notice}</span>{/if}
          <button class="primary" on:click={send} disabled={busy || !text.trim() || recipients.length === 0}>{busy ? t('sending') : t('send')}</button>
        </div>
      </div>
    {/if}
    {#if error}<p class="error">{error}</p>{/if}
  </section>

  <section class="card">
    <div class="section-heading"><h3>{t('received')}</h3></div>
    {#if events.length === 0 && images.length === 0}
      <p class="secondary section-note">{t('nothingReceived')}</p>
    {:else}
      {#each events as event}
        <article class="clipboard-event">
          <header><strong>{t('fromDevice', { name: deviceName(event.deviceId) })}</strong><span>{clock(event.at)}</span></header>
          {#if event.text !== null}
            <pre>{event.text}</pre>
            <div class="button-row"><button class="secondary-button" on:click={() => copy(event)}>{copied === event ? t('copied') : t('copy')}</button></div>
          {:else}
            <p class="secondary">{t('tooLarge', { size: size(event.bytes) })}</p>
          {/if}
        </article>
      {/each}
      {#each images as entry}
        <figure class="image-entry">
          <img src={`/api/v1/clipboard/images/${entry.id}`} alt="" loading="lazy" />
          <figcaption>{t('fromDevice', { name: deviceName(entry.deviceId) })} · {clock(entry.at)} · {size(entry.bytes)}</figcaption>
        </figure>
      {/each}
    {/if}
  </section>
</div>
