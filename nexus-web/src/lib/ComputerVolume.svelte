<script lang="ts">
  import { onMount } from 'svelte';
  import { deviceCommand, requestDeviceState, type DeviceState } from './api';
  import { translate, type Language, type MessageKey } from './i18n';
  import Icon from './Icon.svelte';

  export let language: Language;
  export let deviceState: DeviceState | null;
  export let device = '';
  export let disabled = false;

  let draft: number | null = null;
  let sending = false;
  let failed = false;
  let waiting = true;
  let mounted = false;
  let pending: ReturnType<typeof setTimeout> | undefined;
  let refreshDevice = '';
  $: t = (key: MessageKey) => translate(language, key);
  $: level = draft ?? deviceState?.volume;
  $: if (deviceState?.volume == null || disabled) draft = null;
  $: if (deviceState) waiting = false;
  $: if (mounted && device !== refreshDevice) {
    refreshDevice = device;
    waiting = true;
    draft = null;
    failed = false;
    refresh();
  }

  function refresh() {
    if (!document.hidden) void requestDeviceState(device || undefined).catch(() => undefined);
  }

  onMount(() => {
    mounted = true;
    refresh();
    const initialWait = setTimeout(() => { waiting = false; }, 2500);
    const timer = setInterval(refresh, 2000);
    document.addEventListener('visibilitychange', refresh);
    return () => {
      mounted = false;
      document.removeEventListener('visibilitychange', refresh);
      clearInterval(timer);
      clearTimeout(initialWait);
      clearTimeout(pending);
    };
  });

  async function commit(value: number) {
    clearTimeout(pending);
    draft = value;
    failed = false;
    sending = true;
    try {
      await deviceCommand('set-volume', value, device || undefined);
      if (!mounted) return;
      // The host reads the output after the audio driver has applied the change.
      pending = setTimeout(() => {
        draft = null;
        refresh();
      }, 500);
    } catch {
      failed = true;
      draft = null;
    } finally {
      sending = false;
    }
  }
</script>

<div class="computer-volume">
  {#if deviceState?.volume != null && level != null}
    <label class="volume-row">
      <span class="row-with-icon"><Icon name={deviceState.muted ? 'mute' : 'volume'} size={18} />{t('controlVolumeCurrent')}</span>
      <strong>{deviceState.muted ? `${t('controlMuted')} · ` : ''}{Math.round(level * 100)}%</strong>
      <input type="range" min="0" max="1" step="0.01" value={level}
        disabled={disabled || sending} aria-label={t('controlVolumeCurrent')}
        on:input={(event) => {
          clearTimeout(pending);
          const value = event.currentTarget.valueAsNumber;
          draft = value === deviceState?.volume ? null : value;
        }}
        on:pointercancel={() => { draft = null; }}
        on:change={(event) => commit(event.currentTarget.valueAsNumber)} />
    </label>
  {:else}
    <p class="secondary small">{t(deviceState ? 'noOutputVolume' : waiting ? 'volumeLoading' : 'controlVolumeUnknown')}</p>
  {/if}
  {#if failed}<p class="error">{t('commandFailed')}</p>{/if}
</div>
