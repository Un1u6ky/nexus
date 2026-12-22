<script lang="ts">
  import { onMount } from 'svelte';
  import { replyNotification, trustedDevices, type NexusDevice, type ShownNotification } from './api';
  import { translate, type Language, type MessageKey } from './i18n';

  export let language: Language;
  export let items: ShownNotification[] = [];
  export let enabled: boolean;
  export let permission: NotificationPermission;
  export let onToggle: () => void;

  let devices: NexusDevice[] = [];
  let drafts: Record<string, string> = {};
  let sending = '';
  let sent = '';
  let failed = '';

  $: t = (key: MessageKey) => translate(language, key);
  $: deviceName = (id: string) => devices.find((device) => device.deviceId === id)?.name ?? '';

  async function send(item: ShownNotification) {
    const text = (drafts[item.key] ?? '').trim();
    if (!text || sending) return;
    sending = item.key;
    sent = '';
    failed = '';
    try {
      await replyNotification(item.deviceId, item.id, text);
      sent = item.key;
      drafts = { ...drafts, [item.key]: '' };
    } catch (_error) {
      failed = item.key;
    } finally {
      sending = '';
    }
  }

  onMount(async () => {
    try {
      devices = (await trustedDevices()).filter((device) => !device.host);
    } catch (_error) {
      // Without device information the sender is left out; the notification itself still shows.
      devices = [];
    }
  });

  function clock(at: number): string {
    return new Date(at * 1000).toLocaleTimeString(language === 'ru' ? 'ru-RU' : 'en-US', { hour: '2-digit', minute: '2-digit' });
  }
</script>

<div class="page-stack">
  <section class="card">
    <div class="section-heading"><h3>{t('notifications')}</h3></div>
    <label class="setting-row">
      <span>{t('enableNotifications')}</span>
      <input type="checkbox" checked={enabled} on:change={onToggle} disabled={permission === 'denied'} />
    </label>
    {#if permission === 'denied'}
      <p class="secondary section-note">{t('notificationsBlocked')}</p>
    {:else if enabled}
      <p class="secondary section-note">{t('notificationsOn')}</p>
    {:else}
      <p class="secondary section-note">{t('notificationsOff')}</p>
    {/if}
  </section>

  <section class="card">
    <div class="section-heading"><h3>{t('received')}</h3></div>
    {#if items.length === 0}
      <p class="secondary section-note">{t('noNotifications')}</p>
    {:else}
      {#each items as item}
        <article class="clipboard-event">
          <header>
            <strong>{item.title || item.app || t('webBrowser')}</strong>
            <span>{[item.app, deviceName(item.deviceId), clock(item.time)].filter(Boolean).join(' · ')}</span>
          </header>
          {#if item.body}<pre>{item.body}</pre>{/if}
          {#if item.reply && !item.dismissed}
            <form class="reply-form" on:submit|preventDefault={() => send(item)}>
              <input bind:value={drafts[item.key]} placeholder={t('replyPlaceholder')} maxlength="4096" aria-label={t('replyPlaceholder')} />
              <button class="secondary-button" disabled={sending === item.key || !(drafts[item.key] ?? '').trim()}>{sending === item.key ? t('sending') : t('send')}</button>
            </form>
            {#if sent === item.key}<p class="secondary small">{t('replySent')}</p>{/if}
            {#if failed === item.key}<p class="error small">{t('replyFailed')}</p>{/if}
          {/if}
          {#if item.dismissed}<p class="secondary small">{t('dismissed')}</p>{/if}
        </article>
      {/each}
    {/if}
  </section>
</div>
