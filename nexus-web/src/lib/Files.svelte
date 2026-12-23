<script lang="ts">
  import { onMount } from 'svelte';
  import { ApiError, cancelTransfer, fileDevices, uploadFile, type NexusDevice, type SharedFileEvent, type TransferEvent } from './api';
  import { downloadFolderName, saveIntoDownloadFolder } from './downloads';
  import Icon from './Icon.svelte';
  import { translate, type Language, type MessageKey } from './i18n';

  export let language: Language;
  /// Transfer events from the computer, newest first.
  export let events: TransferEvent[] = [];
  /// Files sent to this browser device by the computer or another browser.
  export let fileEvents: SharedFileEvent[] = [];

  type Phase = 'uploading' | 'sending' | 'done' | 'failed' | 'cancelled';

  interface UploadRow {
    key: string;
    name: string;
    device: string;
    upload: number;
    phase: Phase;
    transferId?: string;
    bytes?: number;
    sha256?: string;
    saved?: boolean;
    error?: string;
  }

  let devices: NexusDevice[] = [];
  let selected = '';
  let rows: UploadRow[] = [];
  let busy = false;
  let input: HTMLInputElement | null = null;
  let abort: (() => void) | null = null;
  let downloadNotice = '';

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
      devices = await fileDevices();
      selected = devices[0]?.deviceId ?? '';
    } catch (_error) {
      // The send reports the same error when it is tried.
    }
  });

  /// The newest transfer event for a row: by id once the answer gave one, by name and device before.
  function progressOf(row: UploadRow): TransferEvent | undefined {
    return events.find((event) => row.transferId
      ? event.transferId === row.transferId
      : event.name === row.name && event.deviceId === row.device);
  }

  async function upload() {
    const file = input?.files?.[0];
    if (!file || !selected || busy) return;
    busy = true;
    const row: UploadRow = { key: crypto.randomUUID(), name: file.name, device: selected, upload: 0, phase: 'uploading' };
    rows = [row, ...rows];
    const update = (change: Partial<UploadRow>) => {
      rows = rows.map((item) => item.key === row.key ? { ...item, ...change } : item);
    };
    const handle = uploadFile(selected, file, (fraction) => update({ upload: fraction, phase: fraction >= 1 ? 'sending' : 'uploading' }));
    abort = handle.abort;
    try {
      const result = await handle.promise;
      update({ phase: 'done', upload: 1, transferId: result.transferId, bytes: result.bytes, sha256: result.sha256, saved: result.saved });
    } catch (error) {
      if (error instanceof ApiError && error.code === 'cancelled') update({ phase: 'cancelled' });
      else if (error instanceof ApiError && error.status === 403) update({ phase: 'failed', error: t('filesDenied') });
      else if (error instanceof ApiError && error.status === 413) update({ phase: 'failed', error: t('fileTooBig') });
      else update({ phase: 'failed', error: t('transferFailed') });
    } finally {
      busy = false;
      abort = null;
      if (input) input.value = '';
    }
  }

  async function cancel(row: UploadRow) {
    if (row.phase === 'uploading') {
      abort?.();
      return;
    }
    const progress = progressOf(row);
    if (progress && progress.state === 'progress') {
      try {
        await cancelTransfer(progress.transferId);
      } catch (_error) {
        // The server refuses a transfer it did not start; the row then keeps its own state.
      }
    }
  }

  function size(bytes: number): string {
    if (bytes >= 1_000_000_000) return `${(bytes / 1_000_000_000).toFixed(1)} GB`;
    if (bytes >= 1_000_000) return `${(bytes / 1_000_000).toFixed(1)} MB`;
    return `${(bytes / 1_000).toFixed(1)} KB`;
  }

  function stateOf(row: UploadRow, progress: TransferEvent | undefined): Phase {
    if (row.phase === 'sending' && progress) {
      if (progress.state === 'completed') return 'done';
      if (progress.state === 'failed') return 'failed';
      if (progress.state === 'cancelled') return 'cancelled';
    }
    return row.phase;
  }

  function browserDownload(href: string, name: string) {
    const link = document.createElement('a');
    link.href = href;
    link.download = name;
    link.rel = 'noopener';
    document.body.appendChild(link);
    link.click();
    link.remove();
  }

  async function downloadFile(href: string, name: string) {
    downloadNotice = '';
    // Only fetch the whole file when a chosen folder can receive it; otherwise let the browser
    // stream its normal download without holding the file in memory.
    if (await downloadFolderName()) {
      try {
        const response = await fetch(href, { credentials: 'same-origin' });
        if (response.ok) {
          const blob = await response.blob();
          const folder = await saveIntoDownloadFolder(blob, name);
          if (folder) {
            downloadNotice = t('savedToFolder', { name: folder });
            return;
          }
        }
      } catch (_error) {
        // The normal link download below still works when fetching for the chosen folder fails.
      }
    }
    browserDownload(href, name);
  }

  function clock(at: number): string {
    return new Date(at * 1000).toLocaleTimeString(language === 'ru' ? 'ru-RU' : 'en-US', { hour: '2-digit', minute: '2-digit' });
  }
</script>

<div class="page-stack">
  {#if downloadNotice}<p class="notice">{downloadNotice}</p>{/if}
  {#if fileEvents.length > 0}
    <section class="card received-files-card">
      <div class="section-heading"><h3>{t('receivedFiles')}</h3><span class="count-badge">{fileEvents.length}</span></div>
      {#each fileEvents as file}
        <article class="clipboard-event">
          <header><strong>{file.name}</strong><span>{deviceName(file.deviceId)} · {clock(file.at)}</span></header>
          <div class="transfer-meta">
            <span>{size(file.bytes)}</span>
            <button class="primary download-button" on:click={() => downloadFile(`/api/v1/files/inbox/${file.id}`, file.name)}><Icon name="files" size={17} />{t('download')}</button>
          </div>
        </article>
      {/each}
    </section>
  {/if}

  <section class="card">
    <div class="section-heading"><h3>{t('sendFile')}</h3></div>
    {#if devices.length === 0}
      <p class="secondary section-note">{t('noDevices')}</p>
    {:else}
      <div class="clipboard-form">
        <label class="setting-row">
          <span>{t('sendTo')}</span>
          <select bind:value={selected} disabled={busy}>
            {#each devices as device}<option value={device.deviceId}>{deviceLabel(device)}</option>{/each}
          </select>
        </label>
        <input bind:this={input} type="file" disabled={busy} aria-label={t('chooseFile')} />
        <div class="clipboard-actions">
          <button class="primary" on:click={upload} disabled={busy || !selected}>{busy ? t('sendingToDevice') : t('sendFile')}</button>
        </div>
      </div>
    {/if}
  </section>

  <section class="card">
    <div class="section-heading"><h3>{t('uploads')}</h3></div>
    {#if rows.length === 0}
      <p class="secondary section-note">{t('noTransfers')}</p>
    {:else}
      {#each rows as row}
        {@const progress = progressOf(row)}
        {@const phase = stateOf(row, progress)}
        <article class="clipboard-event">
          <header>
            <strong>{row.name}</strong>
            <span>{deviceName(row.device)}</span>
          </header>
          {#if phase === 'uploading' || phase === 'sending'}
            <progress max="1" value={row.phase === 'uploading' ? row.upload : progress && progress.total ? (progress.done ?? 0) / progress.total : 0}></progress>
            <div class="transfer-meta">
              {#if row.phase === 'uploading'}
                <span>{t('uploading')} {Math.round(row.upload * 100)}%</span>
              {:else if progress && progress.total}
                <span>{size(progress.done ?? 0)} / {size(progress.total)}</span>
                {#if progress.speed}<span>{size(progress.speed)}/s</span>{/if}
              {:else}
                <span>{t('sendingToDevice')}</span>
              {/if}
              <button class="secondary-button" on:click={() => cancel(row)}>{t('cancelTransfer')}</button>
            </div>
          {:else if phase === 'done'}
            <p class="secondary">{row.saved ? t('savedOnComputer') : t('transferDone')}{#if row.sha256} · SHA-256 {row.sha256.slice(0, 16)}…{/if}</p>
          {:else if phase === 'cancelled'}
            <p class="secondary">{t('transferCancelled')}</p>
          {:else}
            <p class="error">{row.error ?? progress?.message ?? t('transferFailed')}</p>
          {/if}
        </article>
      {/each}
    {/if}
  </section>

  <section class="card">
    <div class="section-heading"><h3>{t('transferActivity')}</h3></div>
    {#if events.length === 0}
      <p class="secondary section-note">{t('noTransfers')}</p>
    {:else}
      {#each events as event}
        <article class="clipboard-event">
          <header><strong>{event.name ?? event.transferId.slice(0, 8)}</strong><span>{event.deviceId ? deviceName(event.deviceId) : ''}</span></header>
          {#if event.state === 'progress'}
            <progress max="1" value={event.total ? (event.done ?? 0) / event.total : 0}></progress>
            <div class="transfer-meta">
              <span>{size(event.done ?? 0)} / {size(event.total ?? 0)}</span>
              {#if event.speed}<span>{size(event.speed)}/s</span>{/if}
            </div>
          {:else if event.state === 'completed'}
            <div class="transfer-meta">
              <span>{t('transferDone')}{#if event.sha256} · SHA-256 {event.sha256.slice(0, 16)}…{/if}</span>
              {#if event.downloadable}<button class="secondary-button" on:click={() => downloadFile(`/api/v1/files/received/${event.transferId}`, event.name ?? 'file')}>{t('download')}</button>{/if}
            </div>
          {:else if event.state === 'cancelled'}
            <p class="secondary">{t('transferCancelled')}</p>
          {:else}
            <p class="error">{event.message ?? t('transferFailed')}</p>
          {/if}
        </article>
      {/each}
    {/if}
  </section>
</div>
