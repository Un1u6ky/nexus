<script lang="ts">
  import { onDestroy, onMount } from 'svelte';
  import { deviceCommand, deviceState as fetchDeviceState, requestDeviceState, type DeviceState } from './api';
  import Icon from './Icon.svelte';
  import { translate, type Language, type MessageKey } from './i18n';

  export let language: Language;
  export let deviceState: DeviceState | null = null;

  let localState: DeviceState | null = null;
  let loaded = false;
  let busy = '';
  let notice = '';
  let error = '';
  let volume = 0.5;
  let adjusting = false;
  let refreshTimer: ReturnType<typeof setInterval> | null = null;
  let followTimer: ReturnType<typeof setTimeout> | null = null;

  $: t = (key: MessageKey) => translate(language, key);
  $: reported = deviceState ?? localState;
  $: if (reported && reported.volume !== null && reported.volume !== undefined && !adjusting) {
    volume = Math.min(1, Math.max(0, reported.volume));
  }

  const power: Array<{ action: string; label: MessageKey; icon: string; danger?: boolean }> = [
    { action: 'lock', label: 'lock', icon: 'lock' },
    { action: 'sleep', label: 'sleep', icon: 'sleep' },
    { action: 'display-sleep', label: 'displaySleep', icon: 'display' },
    { action: 'shutdown', label: 'shutDown', icon: 'shutdown', danger: true },
  ];
  const media: Array<{ action: string; label: MessageKey; icon: string }> = [
    { action: 'previous', label: 'previousTrack', icon: 'prev' },
    { action: 'play-pause', label: 'playPause', icon: 'play' },
    { action: 'next', label: 'nextTrack', icon: 'next' },
  ];

  onMount(() => {
    void refresh();
    refreshTimer = setInterval(() => {
      if (document.visibilityState !== 'hidden') void requestDeviceState().catch(() => undefined);
    }, 2000);
  });

  onDestroy(() => {
    if (refreshTimer) clearInterval(refreshTimer);
    if (followTimer) clearTimeout(followTimer);
  });

  async function refresh() {
    try {
      const next = await fetchDeviceState();
      localState = next;
      loaded = true;
      if (next.volume !== null && !adjusting) volume = next.volume;
    } catch (_error) {
      // The state request below may still refresh it.
    }
    try {
      await requestDeviceState();
    } catch (_error) {
      // The computer may be offline; the next poll retries.
    }
  }

  function followUp() {
    if (followTimer) clearTimeout(followTimer);
    followTimer = setTimeout(() => {
      followTimer = null;
      void requestDeviceState().catch(() => undefined);
    }, 450);
  }

  async function run(action: string, value?: number) {
    if (busy) return;
    if (action === 'shutdown' && !confirm(t('shutDownConfirm'))) return;
    busy = action;
    notice = '';
    error = '';
    try {
      await deviceCommand(action, value);
      notice = t('commandSent');
      followUp();
    } catch (_error) {
      error = t('commandFailed');
    } finally {
      busy = '';
    }
  }

  function setVolume() {
    adjusting = false;
    void run('set-volume', volume);
  }
</script>

<div class="page-stack control-page">
  <section class="card control-intro">
    <div class="control-intro-icon"><Icon name="control" size={26} /></div>
    <div>
      <h3>{t('deviceCommands')}</h3>
      <p class="secondary section-note">{t('deviceCommandsHelp')}</p>
    </div>
  </section>

  <section class="card">
    <div class="section-heading"><h3>{t('controlPower')}</h3><span class="secondary small">{t('controlPowerHint')}</span></div>
    <div class="control-tile-grid">
      {#each power as item}
        <button
          class:control-danger={item.danger}
          class="control-tile"
          disabled={!!busy}
          on:click={() => run(item.action)}
        >
          <span class="control-tile-icon"><Icon name={item.icon} size={24} /></span>
          <span>{t(item.label)}</span>
        </button>
      {/each}
    </div>
  </section>

  <section class="card">
    <div class="section-heading">
      <h3>{t('controlSound')}</h3>
      <span class="secondary small">
        {#if reported?.volume !== null && reported?.volume !== undefined}
          {t('controlVolumeCurrent')} · {Math.round((reported.muted ? 0 : volume) * 100)}%{reported.muted ? ` · ${t('controlMuted')}` : ''}
        {:else if loaded}
          {t('controlVolumeUnknown')}
        {:else}
          {t('controlSoundHint')}
        {/if}
      </span>
    </div>
    <label class="setting-row volume-row">
      <span>{t('controlVolumeCurrent')}</span>
      <input
        type="range"
        min="0"
        max="1"
        step="0.05"
        bind:value={volume}
        disabled={!!busy || reported?.volume === null}
        on:pointerdown={() => { adjusting = true; }}
        on:pointerup={() => { adjusting = false; }}
        on:touchstart={() => { adjusting = true; }}
        on:touchend={() => { adjusting = false; }}
        on:change={setVolume}
        aria-label={t('setVolume')}
      />
    </label>
    <div class="control-tile-grid compact">
      <button class="control-tile" disabled={!!busy} on:click={() => run('volume-down')}>
        <span class="control-tile-icon"><Icon name="volume" size={20} /></span><span>{t('volumeDown')}</span>
      </button>
      <button class="control-tile" disabled={!!busy} on:click={() => run('volume-up')}>
        <span class="control-tile-icon"><Icon name="volume" size={20} /></span><span>{t('volumeUp')}</span>
      </button>
      <button class:active-mute={reported?.muted === true} class="control-tile" disabled={!!busy} on:click={() => run('mute')}>
        <span class="control-tile-icon"><Icon name="mute" size={20} /></span><span>{reported?.muted ? t('controlMuted') : t('mute')}</span>
      </button>
    </div>
  </section>

  <section class="card">
    <div class="section-heading"><h3>{t('controlMedia')}</h3><span class="secondary small">{t('controlMediaHint')}</span></div>
    <div class="control-media-row">
      {#each media as item}
        <button class="control-tile" disabled={!!busy} on:click={() => run(item.action)}>
          <span class="control-tile-icon"><Icon name={item.icon} size={22} /></span>
          <span>{t(item.label)}</span>
        </button>
      {/each}
    </div>
  </section>

  {#if notice}<p class="notice control-notice">{notice}</p>{/if}
  {#if error}<p class="error">{error}</p>{/if}
</div>
