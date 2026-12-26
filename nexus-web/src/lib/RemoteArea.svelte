<script lang="ts">
  import { onMount } from 'svelte';
  import Control from './Control.svelte';
  import Remote from './Remote.svelte';
  import { remoteDevices, type DeviceState, type NexusDevice, type Permissions } from './api';
  import { translate, type Language, type MessageKey } from './i18n';

  export let language: Language;
  export let permissions: Permissions;
  export let platform = '';
  export let deviceState: DeviceState | null = null;

  let devices: NexusDevice[] = [];
  let selectedDevice = '';

  $: t = (key: MessageKey) => translate(language, key);
  $: deviceLabel = (device: NexusDevice) => {
    if (device.host) return `${device.name} · ${t('thisComputer')}`;
    return device.name;
  };

  onMount(() => {
    void remoteDevices().then((list) => {
      devices = list;
      if (!list.some((device) => device.deviceId === selectedDevice)) selectedDevice = list[0]?.deviceId ?? '';
    }).catch(() => { /* the action itself reports the same error */ });
  });
</script>

<div class="page-stack">
  {#if devices.length > 0}
    <section class="card">
      <label class="setting-row">
        <span>{t('targetComputer')}</span>
        <select bind:value={selectedDevice}>
          {#each devices as device}<option value={device.deviceId}>{deviceLabel(device)}</option>{/each}
        </select>
      </label>
    </section>
  {/if}

  {#if permissions.remoteInput}
    <Remote {language} {platform} device={selectedDevice} />
  {/if}
  {#if permissions.deviceControl}
    <Control {language} {deviceState} device={selectedDevice} />
  {/if}
</div>
