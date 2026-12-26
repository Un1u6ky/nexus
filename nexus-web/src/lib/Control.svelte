<script lang="ts">
  import { deviceCommand, type DeviceState } from './api';
  import ComputerVolume from './ComputerVolume.svelte';
  import Icon from './Icon.svelte';
  import { translate, type Language, type MessageKey } from './i18n';

  export let language: Language;
  export let deviceState: DeviceState | null = null;
  export let device = '';

  let busy = '';
  let notice = '';
  let error = '';

  $: t = (key: MessageKey) => translate(language, key);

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

  async function run(action: string) {
    if (busy) return;
    if (action === 'shutdown' && !confirm(t('shutDownConfirm'))) return;
    busy = action;
    notice = '';
    error = '';
    try {
      await deviceCommand(action, undefined, device);
      notice = t('commandSent');
    } catch (_error) {
      error = t('commandFailed');
    } finally {
      busy = '';
    }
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
    <ComputerVolume {language} {deviceState} {device} disabled={!!busy} />
    <div class="control-tile-grid compact">
      <button class="control-tile" disabled={!!busy} on:click={() => run('volume-down')}>
        <span class="control-tile-icon"><Icon name="volume" size={20} /></span><span>{t('volumeDown')}</span>
      </button>
      <button class="control-tile" disabled={!!busy} on:click={() => run('volume-up')}>
        <span class="control-tile-icon"><Icon name="volume" size={20} /></span><span>{t('volumeUp')}</span>
      </button>
      <button class:active-mute={deviceState?.muted === true} aria-pressed={deviceState?.muted ?? false} class="control-tile" disabled={!!busy} on:click={() => run('mute')}>
        <span class="control-tile-icon"><Icon name="mute" size={20} /></span><span>{deviceState?.muted ? t('unmute') : t('mute')}</span>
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
