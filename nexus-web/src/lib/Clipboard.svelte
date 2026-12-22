<script lang="ts">
  import { onDestroy, onMount } from 'svelte';
  import { ApiError, clipboardDevices, sendClipboard, sendClipboardImage, type ClipboardImageEvent, type ClipboardTextEvent, type NexusDevice } from './api';
  import { translate, type Language, type MessageKey } from './i18n';

  export let language: Language;
  export let events: ClipboardTextEvent[] = [];
  export let images: ClipboardImageEvent[] = [];

  let devices: NexusDevice[] = [];
  let selected = '';
  let text = '';
  let busy = false;
  let error = '';
  let notice = '';
  let copied: ClipboardTextEvent | null = null;
  let copiedTimer: ReturnType<typeof setTimeout> | null = null;
  let imageInput: HTMLInputElement | null = null;
  let imageBusy = false;
  let imageNotice = '';
  let imageError = '';

  $: t = (key: MessageKey, values: Record<string, string> = {}) => translate(language, key, values);
  $: deviceName = (id: string) => devices.find((device) => device.deviceId === id)?.name ?? id.slice(0, 8);

  onMount(async () => {
    try {
      devices = await clipboardDevices();
      selected = devices[0]?.deviceId ?? '';
    } catch (_error) {
      error = t('networkError');
    }
  });

  onDestroy(() => {
    if (copiedTimer) clearTimeout(copiedTimer);
  });

  async function send() {
    if (!selected || !text.trim() || busy) return;
    busy = true;
    error = '';
    notice = '';
    try {
      await sendClipboard(selected, text);
      notice = t('sent', { name: deviceName(selected) });
      text = '';
    } catch (sendError) {
      if (sendError instanceof ApiError && sendError.status === 403) error = t('clipboardDenied');
      else if (sendError instanceof ApiError && sendError.status === 400) error = t('clipboardTooLong');
      else if (sendError instanceof ApiError && sendError.status === 409) error = t('deviceOffline');
      else error = t('networkError');
    } finally {
      busy = false;
    }
  }

  async function sendImage() {
    const file = imageInput?.files?.[0];
    if (!file || !selected || imageBusy) return;
    if (file.size > 20_000_000) {
      imageError = t('imageTooLarge');
      imageNotice = '';
      return;
    }
    imageBusy = true;
    imageNotice = '';
    imageError = '';
    try {
      await sendClipboardImage(selected, file);
      imageNotice = t('imageSent', { name: deviceName(selected) });
      if (imageInput) imageInput.value = '';
    } catch (sendError) {
      if (sendError instanceof ApiError && sendError.status === 403) imageError = t('clipboardDenied');
      else if (sendError instanceof ApiError && sendError.status === 409) imageError = t('deviceOffline');
      else imageError = t('imageFailed');
    } finally {
      imageBusy = false;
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
    <div class="section-heading"><h3>{t('sendClipboard')}</h3></div>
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
        <textarea bind:value={text} placeholder={t('clipboardPlaceholder')} maxlength="1000000"></textarea>
        <div class="clipboard-actions">
          {#if notice}<span class="notice">{notice}</span>{/if}
          <button class="primary" on:click={send} disabled={busy || !text.trim() || !selected}>{busy ? t('sending') : t('send')}</button>
        </div>
      </div>
    {/if}
    {#if error}<p class="error">{error}</p>{/if}
  </section>

  <section class="card">
    <div class="section-heading"><h3>{t('sendImage')}</h3></div>
    {#if devices.length === 0}
      <p class="secondary section-note">{t('noDevices')}</p>
    {:else}
      <div class="clipboard-form">
        <label class="setting-row">
          <span>{t('imagePlaceholder')}</span>
          <input bind:this={imageInput} type="file" accept="image/png" disabled={imageBusy} aria-label={t('imagePlaceholder')} />
        </label>
        <div class="clipboard-actions">
          {#if imageNotice}<span class="notice">{imageNotice}</span>{/if}
          <button class="primary" on:click={sendImage} disabled={imageBusy || !selected}>{imageBusy ? t('sending') : t('sendImage')}</button>
        </div>
      </div>
    {/if}
    {#if imageError}<p class="error">{imageError}</p>{/if}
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
